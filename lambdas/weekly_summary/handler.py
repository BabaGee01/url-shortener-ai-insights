"""
weekly_summary — fired by EventBridge Scheduler once a week.

The design rule that holds this whole project together:
    THE MODEL NEVER SEES RAW CLICK EVENTS.

This code reads the week's click files from S3, does all the counting itself,
and sends Bedrock a small JSON block of totals with a short prompt. The model's
only job is to turn those totals into three sentences a human wants to read.

Why that matters, in the words you'd use in an interview:
  - Cost is capped forever. The prompt is a fixed ~300 tokens regardless of
    whether the week had 50 clicks or 50 million.
  - The numbers stay honest. The model can't miscount what it never counted.
  - No PII goes to the model. Referers and user agents stay in S3.
"""
import json
import os
from collections import Counter
from datetime import datetime, timedelta, timezone

import boto3

s3 = boto3.client("s3")
sns = boto3.client("sns")
bedrock = boto3.client("bedrock-runtime")

CLICK_BUCKET = os.environ["CLICK_BUCKET"]
SNS_TOPIC_ARN = os.environ["SNS_TOPIC_ARN"]
MODEL_ID = os.environ["BEDROCK_MODEL_ID"]

DAY_NAMES = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]


# ---------------------------------------------------------------- aggregation

def _date_prefixes(end: datetime, days: int = 7):
    """Firehose writes to clicks/dt=YYYY-MM-DD/ — walk back N days of prefixes."""
    for offset in range(days):
        day = end - timedelta(days=offset)
        yield day.strftime("clicks/dt=%Y-%m-%d/"), day


def _read_clicks(end: datetime, days: int = 7):
    """Stream every click event in the window. Fine at portfolio scale.

    At real scale this is where you stop reading raw objects in Lambda and put
    Athena over the same date-partitioned data instead — same S3 layout, SQL on
    top, a few cents per query. That's the level-up, not the v1.
    """
    clicks = []
    paginator = s3.get_paginator("list_objects_v2")

    for prefix, _ in _date_prefixes(end, days):
        for page in paginator.paginate(Bucket=CLICK_BUCKET, Prefix=prefix):
            for obj in page.get("Contents", []):
                body = s3.get_object(Bucket=CLICK_BUCKET, Key=obj["Key"])["Body"].read()
                for line in body.decode("utf-8").splitlines():
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        clicks.append(json.loads(line))
                    except json.JSONDecodeError:
                        # Firehose concatenates records; a torn line is not
                        # worth failing the whole weekly job over.
                        continue
    return clicks


def _aggregate(clicks, end: datetime):
    """All the counting happens here, in code. This is the honest part."""
    by_link = Counter()
    by_day = Counter()
    by_country = Counter()
    by_referer = Counter()

    for click in clicks:
        by_link[click.get("short_code", "unknown")] += 1

        ts = click.get("clicked_at")
        if ts:
            day = datetime.fromtimestamp(ts, tz=timezone.utc)
            by_day[day.strftime("%A")] += 1

        country = click.get("country") or "unknown"
        by_country[country] += 1

        referer = click.get("referer") or "direct"
        # Host only — full referer URLs are noise in a summary.
        if "://" in referer:
            referer = referer.split("://", 1)[1].split("/", 1)[0]
        by_referer[referer] += 1

    busiest_day, busiest_count = (by_day.most_common(1) or [("none", 0)])[0]

    return {
        "week_ending": end.strftime("%Y-%m-%d"),
        "total_clicks": len(clicks),
        "unique_links_clicked": len(by_link),
        "top_links": [{"short_code": c, "clicks": n} for c, n in by_link.most_common(5)],
        "busiest_day": {"day": busiest_day, "clicks": busiest_count},
        "clicks_by_day": dict(by_day),
        "top_countries": [{"country": c, "clicks": n} for c, n in by_country.most_common(3)],
        "top_referers": [{"source": r, "clicks": n} for r, n in by_referer.most_common(3)],
    }


# ------------------------------------------------------------------- the model

PROMPT_TEMPLATE = """You are writing a short weekly email about a URL shortener's traffic.

Here are this week's totals and last week's totals, already counted:

THIS WEEK:
{this_week}

LAST WEEK:
{last_week}

Write exactly three sentences for the owner of these links. Cover: overall
volume and how it moved versus last week, the busiest day, and the single most
interesting thing in the data (a standout link, country, or referrer).

Rules:
- Use only the numbers given above. Do not estimate, extrapolate, or invent.
- Plain English. No bullet points, no headings, no preamble.
- If this week had zero clicks, say so plainly in one sentence instead of three.
"""


def _write_summary(this_week: dict, last_week: dict) -> str:
    prompt = PROMPT_TEMPLATE.format(
        this_week=json.dumps(this_week, indent=2),
        last_week=json.dumps(last_week, indent=2),
    )

    # Converse API — one call shape that works across Anthropic, Amazon Nova,
    # and the rest, so swapping Haiku for Nova Micro is a one-variable change
    # in Terraform rather than a code rewrite.
    response = bedrock.converse(
        modelId=MODEL_ID,
        messages=[{"role": "user", "content": [{"text": prompt}]}],
        inferenceConfig={"maxTokens": 300, "temperature": 0.3},
    )
    return response["output"]["message"]["content"][0]["text"].strip()


# ------------------------------------------------------------------- handler

def lambda_handler(event, context):
    now = datetime.now(timezone.utc)

    this_week_clicks = _read_clicks(now, days=7)
    last_week_clicks = _read_clicks(now - timedelta(days=7), days=7)

    this_week = _aggregate(this_week_clicks, now)
    last_week = _aggregate(last_week_clicks, now - timedelta(days=7))

    summary = _write_summary(this_week, last_week)

    # Store the aggregate alongside the summary the model wrote. This costs
    # nothing now and is the entire foundation of the eval harness level-up:
    # once a month you can check the model's claims against these numbers.
    s3.put_object(
        Bucket=CLICK_BUCKET,
        Key=f"summaries/{now.strftime('%Y-%m-%d')}.json",
        Body=json.dumps({"aggregate": this_week, "summary": summary}, indent=2).encode(),
        ContentType="application/json",
    )

    body = (
        f"{summary}\n\n"
        f"---\n"
        f"Totals your code counted (the model only narrated these):\n"
        f"  Total clicks: {this_week['total_clicks']} "
        f"(last week: {last_week['total_clicks']})\n"
        f"  Links clicked: {this_week['unique_links_clicked']}\n"
        f"  Busiest day: {this_week['busiest_day']['day']} "
        f"({this_week['busiest_day']['clicks']} clicks)\n"
    )

    sns.publish(
        TopicArn=SNS_TOPIC_ARN,
        Subject=f"Your link report, week ending {this_week['week_ending']}",
        Message=body,
    )

    return {"status": "sent", "total_clicks": this_week["total_clicks"]}
