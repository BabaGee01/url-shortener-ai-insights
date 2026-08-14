#!/usr/bin/env bash
# Create a handful of short links and click them a random number of times, so
# the weekly summary has something real to describe.
#
# Be honest about this in an interview: it's synthetic traffic for a demo.
# "I generated test clicks with a script" is a fine answer. Pretending a
# portfolio project had organic traffic is not.
#
# Usage:  ./scripts/generate-traffic.sh                 # reads API URL from terraform output
#         ./scripts/generate-traffic.sh https://abc.execute-api...

set -euo pipefail

API_BASE_URL="${1:-}"

if [[ -z "$API_BASE_URL" ]]; then
  echo "No API URL passed, reading from terraform output..."
  API_BASE_URL="$(terraform -chdir=terraform output -raw api_base_url)"
fi
API_BASE_URL="${API_BASE_URL%/}"

echo "Using API: $API_BASE_URL"
echo

TARGETS=(
  "https://docs.aws.amazon.com/bedrock/latest/userguide/what-is-bedrock.html"
  "https://aws.amazon.com/firehose/"
  "https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/bp-general-nosql-design.html"
  "https://developer.hashicorp.com/terraform/language"
  "https://aws.amazon.com/blogs/architecture/"
)

CODES=()

echo "--- Creating short links ---"
for url in "${TARGETS[@]}"; do
  response="$(curl -sS -X POST "$API_BASE_URL/links" \
    -H 'content-type: application/json' \
    -d "{\"url\":\"$url\"}")"

  code="$(printf '%s' "$response" | python3 -c 'import json,sys; print(json.load(sys.stdin)["short_code"])' 2>/dev/null || true)"

  if [[ -z "$code" ]]; then
    echo "FAILED to create link for $url"
    echo "  response: $response"
    exit 1
  fi

  CODES+=("$code")
  echo "  $code  ->  ${url:0:60}..."
done

echo
echo "--- Clicking links ---"
# Uneven distribution on purpose: a flat 10-clicks-each gives the model
# nothing interesting to say. You want a clear top link and a clear tail.
WEIGHTS=(18 11 7 4 2)

total=0
for i in "${!CODES[@]}"; do
  code="${CODES[$i]}"
  clicks="${WEIGHTS[$i]:-3}"

  for ((n = 0; n < clicks; n++)); do
    # -o /dev/null: we want the redirect logged server-side, not followed.
    curl -sS -o /dev/null -w '' "$API_BASE_URL/$code"
    total=$((total + 1))
  done

  echo "  $code  x$clicks"
done

echo
echo "Done. $total clicks across ${#CODES[@]} links."
echo
echo "Firehose buffers for up to 5 minutes before writing to S3."
echo "Wait, then check:"
echo "  aws s3 ls s3://\$(terraform -chdir=terraform output -raw click_data_bucket)/clicks/ --recursive"
