"""
create_short_url — POST /links

Takes a long URL, generates a short code, writes one item to DynamoDB.
Deliberately small: no auth, no custom-alias support, no validation beyond
"is this a plausible URL". Those are v2 items, not oversights — see the
project README's "what to skip" section for why.
"""
import json
import os
import secrets
import string
import time

import boto3
from botocore.exceptions import ClientError

dynamodb = boto3.resource("dynamodb")
table = dynamodb.Table(os.environ["TABLE_NAME"])
CODE_LENGTH = int(os.environ.get("SHORT_CODE_LENGTH", "7"))
PUBLIC_BASE_URL = os.environ["PUBLIC_BASE_URL"].rstrip("/")

ALPHABET = string.ascii_letters + string.digits


def _generate_code(length: int) -> str:
    # `secrets`, not `random` — short codes are the only thing protecting a
    # link from being guessed, and there's no auth in v1. A CSPRNG here costs
    # nothing and is a detail worth pointing at in a review.
    return "".join(secrets.choice(ALPHABET) for _ in range(length))


def _response(status: int, body: dict) -> dict:
    return {
        "statusCode": status,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body),
    }


def lambda_handler(event, context):
    try:
        payload = json.loads(event.get("body") or "{}")
    except json.JSONDecodeError:
        return _response(400, {"error": "Request body must be valid JSON."})

    long_url = (payload.get("url") or "").strip()
    if not long_url.startswith(("http://", "https://")):
        return _response(400, {"error": "url must start with http:// or https://"})

    # Retry on the (very unlikely) chance of a short-code collision.
    for _ in range(5):
        short_code = _generate_code(CODE_LENGTH)
        try:
            table.put_item(
                Item={
                    "short_code": short_code,
                    "long_url": long_url,
                    "click_count": 0,
                    "created_at": int(time.time()),
                },
                ConditionExpression="attribute_not_exists(short_code)",
            )
            return _response(
                201,
                {
                    "short_code": short_code,
                    "short_url": f"{PUBLIC_BASE_URL}/{short_code}",
                    "long_url": long_url,
                },
            )
        except ClientError as exc:
            if exc.response["Error"]["Code"] != "ConditionalCheckFailedException":
                raise

    return _response(500, {"error": "Could not generate a unique short code, try again."})
