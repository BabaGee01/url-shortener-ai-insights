"""
redirect — GET /{short_code}

The hot path. Look up the long URL, bump the click counter, drop a click
event onto Firehose, return a 302. The Firehose PutRecord call is the only
"extra" work on this path, and it's a single-digit-millisecond API call —
Firehose does the buffering, batching, and S3 writes asynchronously, so the
redirect itself never waits on analytics.
"""
import json
import os
import time

import boto3

dynamodb = boto3.resource("dynamodb")
firehose = boto3.client("firehose")

table = dynamodb.Table(os.environ["TABLE_NAME"])
STREAM_NAME = os.environ["FIREHOSE_STREAM_NAME"]


def _not_found():
    return {
        "statusCode": 404,
        "headers": {"Content-Type": "text/plain"},
        "body": "Short link not found.",
    }


def lambda_handler(event, context):
    short_code = (event.get("pathParameters") or {}).get("short_code")
    if not short_code:
        return _not_found()

    item = table.get_item(Key={"short_code": short_code}).get("Item")
    if not item:
        return _not_found()

    long_url = item["long_url"]

    # Atomic counter bump — safe under concurrent clicks, no read-modify-write race.
    table.update_item(
        Key={"short_code": short_code},
        UpdateExpression="ADD click_count :incr",
        ExpressionAttributeValues={":incr": 1},
    )

    click_event = {
        "short_code": short_code,
        "long_url": long_url,
        "clicked_at": int(time.time()),
        "referer": (event.get("headers") or {}).get("referer", ""),
        "user_agent": (event.get("headers") or {}).get("user-agent", ""),
        # A real geo lookup is a v2 item — CloudFront viewer headers or a
        # lightweight IP lookup would slot in here without touching the
        # redirect's happy path.
        "country": (event.get("headers") or {}).get("cloudfront-viewer-country", ""),
    }

    # Firehose buffers and batches to S3 for us — no batching code here.
    firehose.put_record(
        DeliveryStreamName=STREAM_NAME,
        Record={"Data": (json.dumps(click_event) + "\n").encode("utf-8")},
    )

    return {
        "statusCode": 302,
        "headers": {"Location": long_url},
        "body": "",
    }
