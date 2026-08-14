# Runbook — build it step by step

Every command you need, in order, from an empty AWS account to a live URL and
back to nothing. Each step says what to run, what you should see, and what to
do when it goes wrong.

**Total hands-on time:** about 5 hours, comfortably split across a weekend.
**Total cost if you tear down after:** well under £1.

A note on how to use this. Don't paste the whole thing into a terminal and
walk away. The verification step after each apply is where the learning is —
that's what turns "I deployed a stack" into "I understand what happens when
someone clicks a link." Read the Terraform file named in each step before you
apply it.

---

## Contents

| Phase | What | Time |
|---|---|---|
| [0](#phase-0--tooling) | Tooling | 15 min |
| [1](#phase-1--aws-account-prep) | AWS account prep (budget, Bedrock access) | 20 min |
| [2](#phase-2--repo-setup) | Repo setup | 10 min |
| [3](#phase-3--configure) | Configure | 15 min |
| [4](#phase-4--first-apply) | First apply | 20 min |
| [5](#phase-5--verify-the-hot-path) | Verify the hot path | 30 min |
| [6](#phase-6--verify-the-analytics-path) | Verify the analytics path | 30 min |
| [7](#phase-7--verify-the-ai-leg) | Verify the AI leg | 60 min |
| [8](#phase-8--the-model-swap-experiment) | The model swap experiment | 30 min |
| [9](#phase-9--cicd-with-oidc) | CI/CD with OIDC | 45 min |
| [10](#phase-10--document-and-rehearse) | Document and rehearse | 60 min |
| [11](#phase-11--keep-it-or-kill-it) | Keep it or kill it | 15 min |
| [A](#appendix-a--troubleshooting) | Troubleshooting | — |

---

## Phase 0 — Tooling

### 0.1 Check what you already have

```bash
aws --version        # want v2.x
terraform version    # want >= 1.7
python3 --version    # want >= 3.9 (only for the helper scripts)
git --version
```

### 0.2 Install anything missing

On macOS:

```bash
brew install awscli terraform git
```

On Ubuntu/WSL:

```bash
# AWS CLI v2
curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o awscliv2.zip
unzip awscliv2.zip && sudo ./aws/install

# Terraform
wget -O- https://apt.releases.hashicorp.com/gpg | \
  sudo gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] \
  https://apt.releases.hashicorp.com $(lsb_release -cs) main" | \
  sudo tee /etc/apt/sources.list.d/hashicorp.list
sudo apt update && sudo apt install terraform
```

### 0.3 Configure AWS credentials

```bash
aws configure
# Access key, secret, region: eu-west-2, output: json
```

**Verify:**

```bash
aws sts get-caller-identity
```

You should see your Account, UserId, and Arn. If this errors, nothing else in
this runbook will work — fix it first.

> **Use an IAM user with admin, not your root account.** If you're currently
> on root credentials, stop and create an IAM user now. An interviewer asking
> "how do you manage AWS credentials?" is a question you want to answer well,
> and the habit matters more than this project does.

**Record your account ID — you'll need it several times:**

```bash
export ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
export AWS_REGION=eu-west-2
echo "$ACCOUNT_ID / $AWS_REGION"
```

---

## Phase 1 — AWS account prep

Two things that are painful to discover later. Do them now.

### 1.1 Set a budget alert

This is the step people skip and then write the horror-story blog post about.
Five minutes.

**Console:** Billing and Cost Management → Budgets → Create budget →
Use a template → **Monthly cost budget** → set to **$5** → your email address.

Or by CLI:

```bash
cat > /tmp/budget.json <<EOF
{
  "BudgetName": "url-shortener-guardrail",
  "BudgetLimit": { "Amount": "5", "Unit": "USD" },
  "TimeUnit": "MONTHLY",
  "BudgetType": "COST"
}
EOF

cat > /tmp/notifications.json <<EOF
[{
  "Notification": {
    "NotificationType": "ACTUAL",
    "ComparisonOperator": "GREATER_THAN",
    "Threshold": 80,
    "ThresholdType": "PERCENTAGE"
  },
  "Subscribers": [{
    "SubscriptionType": "EMAIL",
    "Address": "YOUR_EMAIL@example.com"
  }]
}]
EOF

aws budgets create-budget \
  --account-id "$ACCOUNT_ID" \
  --budget file:///tmp/budget.json \
  --notifications-with-subscribers file:///tmp/notifications.json
```

**Verify:**

```bash
aws budgets describe-budgets --account-id "$ACCOUNT_ID" \
  --query 'Budgets[].BudgetName' --output text
```

### 1.2 Confirm Bedrock model access

> **This step changed in late 2025.** Most tutorials — including Shola's
> article and the first version of this runbook — tell you to go to the
> Bedrock console, open **Model access**, and tick the models you want. That
> page has been **retired**. Serverless foundation models are now enabled
> automatically across commercial regions on first invoke.
>
> Two things still catch people out, so don't skip this phase — just do less
> in it.

**What's still true:**

1. **Anthropic models need a one-time use-case form** on first use in an
   account. Console or API. You'll be asked for company/use-case details;
   "personal portfolio project summarising web analytics" is fine.
2. **Marketplace-served models** need someone with AWS Marketplace permissions
   to invoke once, which enables it account-wide. Doesn't apply to Claude or
   Nova, but worth knowing it exists.
3. **Admins can still restrict access** via IAM policies and SCPs. If you're
   on a work account rather than a personal one, an SCP may block Bedrock
   entirely regardless of what the console says.

**Do the form first.** Bedrock console (`eu-west-2`) → **Model catalog** →
pick a Claude model → open it in the playground. If the use-case form is
outstanding, it prompts you there. Send one message to confirm it works.

**Then list what's actually available to you:**

```bash
aws bedrock list-foundation-models --region eu-west-2 \
  --query "modelSummaries[?contains(modelId,'haiku') || contains(modelId,'nova-micro')].modelId" \
  --output table
```

Note this lists models that *exist* in the region, not necessarily ones you
can *call* — the real test is the `converse` call below.

Then find the exact **inference profile ID** you'll put in your tfvars:

```bash
aws bedrock list-inference-profiles --region eu-west-2 \
  --query "inferenceProfileSummaries[].{id:inferenceProfileId,name:inferenceProfileName}" \
  --output table
```

Look for one starting `eu.anthropic.claude-haiku-…`. **Copy it exactly.**
Model IDs change as AWS ships versions — the default in `variables.tf` is a
best guess at time of writing, not gospel.

Now prove access actually works before you deploy anything:

```bash
aws bedrock-runtime converse \
  --region eu-west-2 \
  --model-id "eu.anthropic.claude-haiku-4-5-20251001-v1:0" \
  --messages '[{"role":"user","content":[{"text":"Say OK and nothing else."}]}]' \
  --inference-config '{"maxTokens":10}'
```

You want JSON back containing `"text": "OK"`. **This single command is now the
whole of "is Bedrock ready?"** — if it works from your CLI, the only thing
that can break it inside Lambda is your IAM policy, which is a much smaller
search space.

If you get `AccessDeniedException` here, see
[Appendix A](#appendix-a--troubleshooting).

> **Why this matters as a story:** most people hit this error inside a Lambda,
> where it's tangled up with IAM roles and packaging. Testing the model call
> in isolation *first* is the debugging instinct interviewers are actually
> probing for.
>
> There's also a second, better story hiding here. Auto-enablement is a
> **recent change** — if you're reading a tutorial written before late 2025,
> its Bedrock setup steps are wrong. Noticing that a doc is stale, checking
> against the live console, and adjusting is a real skill. Say so: *"the
> article told me to enable model access in the console, but AWS retired that
> page — so I verified with a converse call instead."* That's a better signal
> than following instructions successfully.

---

## Phase 2 — Repo setup

### 2.1 Unpack and initialise

```bash
mkdir -p ~/projects && cd ~/projects
unzip ~/Downloads/url-shortener-ai-insights.zip
cd url-shortener-ai-insights

git init
git add -A
git commit -m "Initial scaffold: serverless URL shortener with Bedrock insights"
```

### 2.2 Make the scripts executable

```bash
chmod +x scripts/*.sh
```

### 2.3 Push to GitHub

```bash
gh repo create url-shortener-ai-insights --public --source=. --push
# or create it in the browser, then:
# git remote add origin git@github.com:YOUR_USER/url-shortener-ai-insights.git
# git branch -M main && git push -u origin main
```

**Public, not private.** The point of a portfolio project is that someone can
read the code. Check `.gitignore` covers `terraform.tfvars` and `*.tfstate`
before your first push — state files contain resource IDs and sometimes
secrets.

### 2.4 Read before you build

Genuinely do this — 20 minutes now saves an hour of confusion later.

```bash
ls terraform/
```

| File | What it does |
|---|---|
| `versions.tf` | Provider versions and region |
| `variables.tf` | Every knob, with the reasoning in the descriptions |
| `data.tf` | Zips the Lambda source at apply time |
| `dynamodb.tf` | The links table |
| `api_create.tf` | HTTP API + create-link Lambda + IAM |
| `redirect.tf` | The hot path |
| `firehose_s3.tf` | The analytics path |
| `frontend.tf` | CloudFront + S3 + OAC |
| `weekly_summary.tf` | EventBridge Scheduler + Bedrock + SNS |
| `outputs.tf` | The values you'll use for testing |

---

## Phase 3 — Configure

### 3.1 Create your tfvars

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
```

Edit `terraform.tfvars`:

```hcl
alert_email = "your.real@email.com"

# Paste the EXACT profile ID from step 1.2
bedrock_model_id = "eu.anthropic.claude-haiku-4-5-20251001-v1:0"
```

Use a real inbox you'll check — the SNS confirmation email lands there in
Phase 4 and the weekly summaries after that.

### 3.2 Format, init, validate

```bash
terraform fmt -recursive
terraform init
terraform validate
```

**Expected:** `Success! The configuration is valid.`

`terraform init` downloads the AWS, archive, and null providers — about 600MB
into `.terraform/`, already gitignored.

### 3.3 Commit the formatting

```bash
cd ..
git add -A && git commit -m "terraform fmt"
```

The CI workflow runs `terraform fmt -check`, so an unformatted file fails the
build. Getting this in your muscle memory now is worth it.

---

## Phase 4 — First apply

### 4.1 Read the plan

```bash
cd terraform
terraform plan -out=tfplan
```

**Expected:** `Plan: ~40 to add, 0 to change, 0 to destroy.`

**Actually read it.** Not as a ritual — as the exercise. Scroll through and
for each resource ask "why is this here?" If you can't answer for a resource,
open the file it's in and find out. This is the single highest-value 15
minutes in the whole build, because "walk me through your architecture" is
answered from exactly this mental model.

Things worth noticing in the plan:

- **Three separate IAM roles**, one per Lambda. Why not one shared role?
  (Blast radius. The redirect function has no business creating links.)
- `aws_cloudwatch_log_group` resources declared explicitly — the article calls
  these a teardown trap precisely because Lambda usually creates them outside
  your IaC.
- The Firehose `prefix` containing `!{timestamp:yyyy-MM-dd}` — that's the
  date partitioning, done by Firehose, not by your code.

### 4.2 Apply

```bash
terraform apply tfplan
```

**Expected:** 3–8 minutes. CloudFront is the slow one — distributions take
5–15 minutes to reach `Deployed`, and Terraform waits.

Ends with your outputs:

```
api_base_url      = "https://abc123.execute-api.eu-west-2.amazonaws.com"
click_data_bucket = "url-shortener-ai-clicks-123456789012"
frontend_bucket   = "url-shortener-ai-frontend-123456789012"
frontend_url      = "https://d1234abcd.cloudfront.net"
links_table       = "url-shortener-ai-links"
sns_topic_arn     = "arn:aws:sns:eu-west-2:123456789012:url-shortener-ai-weekly-summary"
```

### 4.3 Confirm the SNS subscription

**Check your inbox now.** Subject: *"AWS Notification - Subscription
Confirmation"*. Click **Confirm subscription**.

Until you do, the weekly summary publishes into the void.

**Verify:**

```bash
aws sns list-subscriptions-by-topic \
  --topic-arn "$(terraform output -raw sns_topic_arn)" \
  --query 'Subscriptions[].SubscriptionArn' --output text
```

An ARN means confirmed. The literal string `PendingConfirmation` means you
haven't clicked the link yet.

### 4.4 Save your outputs

```bash
export API_URL=$(terraform output -raw api_base_url)
export CLICK_BUCKET=$(terraform output -raw click_data_bucket)
export FRONTEND_URL=$(terraform output -raw frontend_url)
echo "$API_URL"
echo "$FRONTEND_URL"
```

---

## Phase 5 — Verify the hot path

### 5.1 Create a link via the API

```bash
curl -sS -X POST "$API_URL/links" \
  -H 'content-type: application/json' \
  -d '{"url":"https://docs.aws.amazon.com/bedrock/"}' | python3 -m json.tool
```

**Expected:**

```json
{
    "short_code": "aB3xY9z",
    "short_url": "https://abc123.execute-api.eu-west-2.amazonaws.com/aB3xY9z",
    "long_url": "https://docs.aws.amazon.com/bedrock/"
}
```

Check the error paths too — knowing your own failure modes is part of the job:

```bash
curl -sS -X POST "$API_URL/links" -H 'content-type: application/json' \
  -d '{"url":"not-a-url"}'          # expect 400 with a clear message

curl -sS -X POST "$API_URL/links" -H 'content-type: application/json' \
  -d 'this is not json'             # expect 400, not a 500 stack trace
```

### 5.2 Confirm the DynamoDB item

```bash
export CODE=aB3xY9z   # your actual code

aws dynamodb get-item \
  --table-name url-shortener-ai-links \
  --key "{\"short_code\":{\"S\":\"$CODE\"}}" \
  --region eu-west-2
```

You should see `long_url`, `click_count: 0`, and `created_at`.

### 5.3 Test the redirect

```bash
curl -sS -i "$API_URL/$CODE" | head -5
```

**Expected:**

```
HTTP/2 302
location: https://docs.aws.amazon.com/bedrock/
```

A 302 with a `location` header. `curl -i` rather than plain `curl` because
you want to *see* the redirect, not follow it.

And a code that doesn't exist:

```bash
curl -sS -i "$API_URL/zzzzzzz" | head -3    # expect 404
```

### 5.4 Confirm the counter incremented

```bash
aws dynamodb get-item \
  --table-name url-shortener-ai-links \
  --key "{\"short_code\":{\"S\":\"$CODE\"}}" \
  --region eu-west-2 \
  --query 'Item.click_count.N' --output text
```

**Expected:** `1`

### 5.5 Look at cold start vs warm

```bash
aws logs tail /aws/lambda/url-shortener-ai-redirect \
  --region eu-west-2 --since 10m --format short | grep REPORT
```

You'll see lines like:

```
REPORT RequestId: ... Duration: 412.33 ms  Billed Duration: 413 ms  Init Duration: 289.11 ms
REPORT RequestId: ... Duration: 24.08 ms   Billed Duration: 25 ms
```

**`Init Duration` only appears on a cold start.** The first invocation pays
~300ms to bootstrap the Python runtime and import boto3; subsequent warm
invocations are ~20ms.

**Write your actual numbers into `docs/DECISIONS.md`.** "Cold start was around
300ms, warm around 25ms" is a specific, credible thing to say. Vague claims
about serverless performance are not.

### 5.6 Checkpoint

- [ ] POST creates a link, bad input returns 400
- [ ] GET returns 302 with the right `Location`
- [ ] Unknown code returns 404
- [ ] `click_count` increments
- [ ] You have real cold/warm numbers written down

**Log a decision:** DynamoDB over RDS. Key-value lookup on the hot path,
single-digit-ms reads, no connection pool to manage from Lambda, cheaper at
low scale.

---

## Phase 6 — Verify the analytics path

This is the phase that matters most for interviews. The hot path/analytics
path split is the most senior-sounding thing in the build.

### 6.1 Generate some traffic

```bash
cd ..                              # repo root
./scripts/generate-traffic.sh
```

Creates five links and clicks them unevenly — 18, 11, 7, 4, 2 — so the weekly
summary has a clear top link and a tail to talk about. Flat traffic gives the
model nothing interesting to say.

### 6.2 Wait for the Firehose buffer

**Five minutes.** Firehose is configured to flush at 5 MiB *or* 300 seconds,
whichever comes first. At this volume you'll always hit the time trigger.

Make the wait useful — go read `terraform/firehose_s3.tf` and find the
`buffering_size` / `buffering_interval` pair. That's the freshness-vs-object-
count trade you'll be asked about.

### 6.3 Confirm objects landed in S3

```bash
aws s3 ls "s3://$CLICK_BUCKET/clicks/" --recursive
```

**Expected:**

```
2026-08-14 14:32:07   3847 clicks/dt=2026-08-14/url-shortener-ai-clicks-1-2026-08-14-14-27-05-...
```

**Look at that key carefully.** `dt=2026-08-14` is the date partition, and
it's a Hive-style partition key — which is exactly why Athena can be layered
on later with no data migration. That's not an accident, it's the design.

### 6.4 Read the raw events

```bash
aws s3 cp "$(aws s3 ls "s3://$CLICK_BUCKET/clicks/" --recursive \
  | head -1 | awk '{print "s3://'"$CLICK_BUCKET"'/"$4}')" - | head -3
```

**Expected** — one JSON object per line:

```json
{"short_code":"aB3xY9z","long_url":"https://...","clicked_at":1755180425,"referer":"","user_agent":"curl/8.4.0","country":""}
```

Note: **one object containing many events**, not one object per event. That's
the anti-pattern the whole Firehose decision exists to avoid.

Count what actually landed:

```bash
aws s3 cp "s3://$CLICK_BUCKET/clicks/" - --recursive 2>/dev/null | wc -l
```

Should roughly match the clicks you generated.

### 6.5 Understand it well enough to explain it

Before moving on, be able to answer these out loud:

**Why is `firehose.put_record` safe on the hot path but a direct S3 write isn't?**
PutRecord is a single API call to a buffering service — single-digit
milliseconds, and Firehose handles batching and delivery asynchronously. A
direct `s3.put_object` on every redirect means a PUT charge per click,
thousands of tiny objects, and the user waiting on S3 durability.

**Why is one object per click an anti-pattern?**
PUT cost per click; listing cost that grows unbounded; terrible query
performance later (Athena scanning a million tiny files is slow and
expensive); and S3 request-rate limits become a real ceiling.

**What do the buffer settings trade off?**
Freshness against object count. Smaller interval means data is queryable
sooner but produces more, smaller objects. 5 minutes at portfolio volume is
generous — a real analytics pipeline might tune this hard.

### 6.6 Something to think about deliberately

Look at `lambdas/redirect/handler.py`. The `firehose.put_record` call is not
wrapped in a try/except. **If Firehose throws, the user's redirect fails.**

Is that right? Arguments both ways: analytics shouldn't break the product, so
catch and log. But silent analytics failure means you lose data without
noticing, so maybe you want it loud.

Decide, implement your choice, and write down the reasoning. Having thought
about it beats having handled it perfectly — this is exactly the kind of thing
an interviewer probes to see whether you reason about failure modes or only
happy paths.

### 6.7 Checkpoint

- [ ] Objects in S3 under `clicks/dt=YYYY-MM-DD/`
- [ ] Multiple events per object, one JSON per line
- [ ] You can explain all three questions in 6.5 without notes
- [ ] You've made a call on the Firehose failure mode and logged it

---

## Phase 7 — Verify the AI leg

Budget two hours. The IAM is where this bites, and that's the point.

### 7.1 Invoke the summary Lambda by hand

Don't wait until Monday.

```bash
aws lambda invoke \
  --function-name url-shortener-ai-weekly-summary \
  --region eu-west-2 \
  --cli-binary-format raw-in-base64-out \
  --payload '{}' \
  /dev/stdout
```

**Expected:**

```json
{"status": "sent", "total_clicks": 42}
```

**If you get an error instead — good.** Read it properly, then go to
[Appendix A](#appendix-a--troubleshooting). The Bedrock IAM error is the best
story in this build and you only get it by hitting it.

### 7.2 Read the logs regardless of outcome

```bash
aws logs tail /aws/lambda/url-shortener-ai-weekly-summary \
  --region eu-west-2 --since 10m --format short
```

### 7.3 Check your email

Subject: *"Your link report, week ending 2026-08-14"*. Something like:

> Traffic was up sharply this week with 42 clicks across 5 links, compared to
> none last week. Thursday was the busiest day with 42 clicks. The standout
> was aB3xY9z, which pulled 18 clicks on its own — more than the bottom three
> links combined.

Below it, the raw totals your code computed.

### 7.4 Audit the model — this is the important step

```bash
aws s3 ls "s3://$CLICK_BUCKET/summaries/"
aws s3 cp "s3://$CLICK_BUCKET/summaries/$(date +%Y-%m-%d).json" - | python3 -m json.tool
```

You get the aggregate and the summary side by side.

**Now check every number in the prose against the aggregate.** Did it say 42?
Was it 42? Did it name the right busiest day? Did it invent anything?

This is the habit worth building. "The model narrates totals my code
computed" is a claim — checking it is the evidence. And this exact file
layout is the foundation of the eval harness level-up, which is the least
commoditised thing in the whole project.

If the model *did* get something wrong, that's more interesting, not less.
Tighten the prompt in `lambdas/weekly_summary/handler.py`, `terraform apply`,
re-invoke, compare. Write up what changed.

### 7.5 Check the actual cost

```bash
aws logs filter-log-events \
  --log-group-name /aws/lambda/url-shortener-ai-weekly-summary \
  --region eu-west-2 --filter-pattern "REPORT" \
  --query 'events[-1].message' --output text
```

The Bedrock spend won't appear in Cost Explorer for up to 24 hours, but you
can reason about it: ~300 input tokens, ~100 output, four invocations a
month. Pennies. Work out your own number rather than repeating "about 3
cents" — being able to derive it is the point.

### 7.6 Checkpoint

- [ ] Lambda returns `{"status": "sent"}`
- [ ] Email arrived and reads like a human wrote it
- [ ] `summaries/*.json` exists with aggregate + summary together
- [ ] You've audited every number in the prose against the totals
- [ ] If you hit the IAM error, you've written down the message and the fix

**Log a decision:** the model-never-sees-raw-events rule, in your own words,
with the three consequences (cost capped, numbers honest, no PII in prompt).

---

## Phase 8 — The model swap experiment

Half an hour that buys you a genuinely senior conversation.

### 8.1 Find the Nova Micro model ID

```bash
aws bedrock list-foundation-models --region eu-west-2 \
  --query "modelSummaries[?contains(modelId,'nova-micro')].modelId" --output text
```

Something like `amazon.nova-micro-v1:0`. Note: **no `eu.` prefix and no
inference profile** — Nova Micro is hosted in London directly. That alone is
worth understanding.

### 8.2 Save the Haiku output first

```bash
aws s3 cp "s3://$CLICK_BUCKET/summaries/$(date +%Y-%m-%d).json" \
  ./haiku-summary.json
```

### 8.3 Swap and redeploy

In `terraform/terraform.tfvars`:

```hcl
bedrock_model_id = "amazon.nova-micro-v1:0"
```

```bash
cd terraform && terraform apply -auto-approve && cd ..
```

**One variable. No code change.** That's the Converse API doing its job — one
call shape across model families. Worth noticing: if the handler had used the
Anthropic-native `InvokeModel` body format, this would have been a rewrite.

### 8.4 Re-run and compare

```bash
aws lambda invoke --function-name url-shortener-ai-weekly-summary \
  --region eu-west-2 --cli-binary-format raw-in-base64-out \
  --payload '{}' /dev/stdout

aws s3 cp "s3://$CLICK_BUCKET/summaries/$(date +%Y-%m-%d).json" - \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["summary"])'
```

Diff it against the Haiku version by eye.

### 8.5 Form an actual opinion

Ask yourself honestly: **is the cheaper one good enough here?**

For "three sentences narrating totals I already computed," probably yes. Write
down which you'd ship and why. Then set your tfvars to whichever you actually
picked — not whichever sounds more impressive.

This is the conversation any senior engineer will engage with, and having run
both means you're describing an experiment rather than repeating an opinion.
Paste both outputs into `docs/DECISIONS.md`.

---

## Phase 9 — CI/CD with OIDC

### 9.1 Bootstrap the role

```bash
./scripts/setup-oidc.sh YOUR_GITHUB_USER/url-shortener-ai-insights
```

Prints the role ARN at the end. Read the script before running it — it grants
real permissions, and "I ran a script someone gave me" is the wrong answer to
"how does your pipeline authenticate?"

### 9.2 Add the repo secrets

GitHub → your repo → Settings → Secrets and variables → Actions → New
repository secret:

| Name | Value |
|---|---|
| `AWS_ROLE_ARN` | `arn:aws:iam::<account>:role/url-shortener-github-actions` |
| `ALERT_EMAIL` | the email receiving the summaries |

**No `AWS_ACCESS_KEY_ID`. No `AWS_SECRET_ACCESS_KEY`.** That's the whole
point. If an interviewer opens your Actions secrets and sees static keys,
that becomes the conversation instead of the one you wanted.

### 9.3 Deploy through the pipeline

```bash
git add -A
git commit -m "Add runbook, scripts, and decision log"
git push
```

Watch it: GitHub → Actions tab. Or:

```bash
gh run watch
```

**Expected:** checkout → configure-aws-credentials → setup-terraform →
fmt check → init → apply. Green in about 3 minutes (nothing to change, so
apply is fast).

### 9.4 Understand your own pipeline

Open `.github/workflows/deploy.yml`. Be able to explain:

- **`permissions: id-token: write`** — without it, no OIDC token is minted and
  the credentials step fails. This is the line people copy without
  understanding.
- **Why one job, not three stages.** A multi-stage pipeline you didn't design
  is spotted in about ten seconds and buys you nothing. One job you can
  explain line by line is worth more.
- **What's missing and why.** No `terraform plan` gate on PRs, no state
  locking, no separate environments. Name these before you're asked. In a team
  you'd add a plan-on-PR job and an S3 backend with DynamoDB locking — say
  that, and you've turned a gap into a design conversation.

### 9.5 A note on state

This project uses **local state**, which is fine for a solo portfolio project
and a deliberate simplification — but your GitHub Actions run has its own
filesystem, so it doesn't share your local state. In practice that means the
pipeline will try to create resources that already exist.

You have two honest options:

**Option A — pipeline as a validator.** Change the apply step to `terraform
plan` only. The pipeline proves the config is valid; you apply locally. Simple
and defensible.

**Option B — add an S3 backend.** The more realistic answer, and a good
level-up:

```bash
aws s3api create-bucket --bucket tfstate-$ACCOUNT_ID \
  --region eu-west-2 --create-bucket-configuration LocationConstraint=eu-west-2
aws s3api put-bucket-versioning --bucket tfstate-$ACCOUNT_ID \
  --versioning-configuration Status=Enabled
```

Then add to `terraform/versions.tf`:

```hcl
terraform {
  backend "s3" {
    bucket       = "tfstate-YOUR_ACCOUNT_ID"
    key          = "url-shortener/terraform.tfstate"
    region       = "eu-west-2"
    use_lockfile = true     # S3-native locking, no DynamoDB table needed
  }
}
```

```bash
cd terraform && terraform init -migrate-state
```

**Pick one and know why.** "I used local state because it's a solo project,
and here's exactly what I'd change on a team" is a perfectly good answer.
Being unable to explain which you're using is not.

---

## Phase 10 — Document and rehearse

The part everyone skips. It's where the offer actually comes from.

### 10.1 Finish the README

Paste your live CloudFront URL at the top. That link *is* the portfolio piece.

### 10.2 Draw the architecture yourself

Don't export from a tool. Open draw.io or Excalidraw and draw it from memory,
then check it against `terraform/`. **The act of drawing it is what makes you
fluent explaining it** — that's the entire point, not the picture.

Export a PNG, drop it in `docs/`, embed it in the README.

### 10.3 Fill in the decision log

Open `docs/DECISIONS.md`. It has pre-filled entries — **rewrite every one in
your own words.** An interviewer can tell the difference between a decision
you made and a paragraph you inherited, and the pre-filled versions are there
as prompts, not answers.

Add your real numbers: cold start times, actual click counts, the Haiku vs
Nova comparison.

### 10.4 Rehearse out loud

Record yourself doing all three, five minutes total:

1. **"Walk me through your architecture."** Start at the user click, end at
   the Monday email the system wrote about itself. Name the three paths as
   deliberate choices.
2. **"What would you change at 10,000 users?"** DynamoDB on-demand →
   provisioned with autoscaling. CloudFront in front of the redirect for edge
   TLS and DDoS protection — noting POST endpoints don't idiomatically cache,
   so this is about edge termination, not caching. API Gateway usage plans or
   a WAF rate-based rule.
3. **"What tradeoffs did you make?"** The four in the README, in your words.

Watch it back. It will be worse than you expect the first time. That is
exactly why you do it now rather than in the interview.

### 10.5 Update your CV and LinkedIn

Live URL, repo link, one line:

> Serverless URL shortener on AWS with AI-generated weekly analytics —
> Lambda, DynamoDB, Firehose, S3, CloudFront, Bedrock, Terraform, GitHub
> Actions.

---

## Phase 11 — Keep it or kill it

### Option A: keep it running

Roughly $1–2/month, and a live URL is worth real money in a job search.

- [ ] Budget alert confirmed active (Phase 1.1)
- [ ] Calendar reminder: monthly check that the site is up and the email lands
- [ ] Check the link before every application round

**A dead link on a CV is worse than no link.**

### Option B: tear it down

```bash
./scripts/teardown.sh
```

Empties both buckets first (Terraform won't delete non-empty buckets),
destroys the stack, then sweeps for stray log groups.

One manual leftover it will remind you about: the GitHub Actions IAM role.

Bedrock needs nothing on teardown — with the Model access page retired there's
no toggle to switch back off, and an enabled-but-unused model costs zero. If
you want Bedrock genuinely locked down afterwards, that's now an IAM or SCP
deny, not a console setting.

**Verify nothing survived:**

```bash
aws s3 ls | grep url-shortener || echo "no buckets"
aws lambda list-functions --region eu-west-2 \
  --query "Functions[?starts_with(FunctionName,'url-shortener')].FunctionName" --output text
aws dynamodb list-tables --region eu-west-2 \
  --query "TableNames[?starts_with(@,'url-shortener')]" --output text
```

Then watch Cost Explorer flatline over the next 48 hours.

> Knowing what a `destroy` misses is the operational detail that separates "I
> followed a tutorial" from "I ran this thing." Whichever option you pick, be
> able to name the leftovers: non-empty S3 buckets, auto-created CloudWatch
> log groups, and any IAM created outside the stack.

---

## Appendix A — Troubleshooting

### `AccessDeniedException` when calling Bedrock

The most common failure. Three distinct causes — work through them in order.

**1. Account-level access.** Note that the old **Model access** page is
retired — serverless foundation models are auto-enabled on first invoke, so
"I forgot to tick the box" is no longer a cause. What's left:

- **Anthropic use-case form not submitted.** Open any Claude model in the
  Bedrock playground; it prompts you if it's outstanding.
- **An SCP or IAM boundary is blocking Bedrock.** Common on work or
  organisation-managed accounts. If `aws bedrock list-foundation-models`
  works but every `converse` call is denied regardless of model, suspect
  this and check with whoever owns the org.

**2. The model ID is wrong or stale.**

```bash
aws bedrock list-inference-profiles --region eu-west-2 --output table
```

Compare exactly against your tfvars. IDs change between model versions.

**3. The IAM policy only names one of the two ARNs.** This is the interesting
one. A cross-region inference profile needs **both**:

```hcl
Resource = [
  "arn:aws:bedrock:eu-west-2:<account>:inference-profile/*",   # the profile you call
  "arn:aws:bedrock:*::foundation-model/anthropic.*"            # the models it routes to
]
```

Grant only the profile → denied on the underlying model. Grant only the model
→ denied on the profile.

Note the foundation-model ARN has an **empty account field**
(`bedrock:*::foundation-model/`) — foundation models are AWS-owned, not
yours. That double colon trips people up constantly.

Isolate which one is failing:

```bash
aws bedrock-runtime converse --region eu-west-2 \
  --model-id "YOUR_PROFILE_ID" \
  --messages '[{"role":"user","content":[{"text":"hi"}]}]' \
  --inference-config '{"maxTokens":10}'
```

If this works from your CLI but fails in Lambda, it's the Lambda's execution
role — account-level access is fine, so the problem is cause 3 above. **Write
this diagnosis down.** "I isolated it by making the same call with my own
credentials first, which ruled out account access and narrowed it to the
role's policy" is a proper answer to "tell me about a hard bug."

### `Error: creating S3 Bucket: BucketAlreadyExists`

Bucket names are globally unique across all of AWS. The scaffold appends your
account ID, which normally handles it. If you still collide, change
`project_name` in tfvars.

### `Error: deleting S3 Bucket: BucketNotEmpty`

Terraform won't delete a bucket with objects. Use `./scripts/teardown.sh`, or:

```bash
aws s3 rm "s3://$CLICK_BUCKET" --recursive
terraform destroy
```

### No objects appearing in S3

1. **Wait 5 full minutes** — that's the buffer interval, and it's the answer
   90% of the time.
2. Check the redirect Lambda logged the PutRecord without error:
   ```bash
   aws logs tail /aws/lambda/url-shortener-ai-redirect --region eu-west-2 --since 15m
   ```
3. Check Firehose's own error stream:
   ```bash
   aws s3 ls "s3://$CLICK_BUCKET/clicks-errors/" --recursive
   ```
4. Check the delivery metrics:
   ```bash
   aws logs tail /aws/kinesisfirehose/url-shortener-ai-clicks --region eu-west-2 --since 30m
   ```

### The weekly email never arrives

```bash
aws sns list-subscriptions-by-topic --topic-arn "$(terraform output -raw sns_topic_arn)"
```

`PendingConfirmation` means you never clicked the link. Confirmation emails
expire after three days — if yours has, `terraform taint
aws_sns_topic_subscription.email && terraform apply` to resend.

Also check spam. AWS notification emails land there routinely.

### `terraform fmt -check` fails in CI

```bash
terraform fmt -recursive && git commit -am "terraform fmt" && git push
```

### CloudFront still shows the old page

CloudFront caches. The scaffold invalidates on content change via a
`null_resource`, but if you edited the HTML outside Terraform:

```bash
aws cloudfront create-invalidation \
  --distribution-id "$(aws cloudfront list-distributions \
    --query "DistributionList.Items[?contains(Comment,'url-shortener')].Id" --output text)" \
  --paths '/*'
```

Invalidations take a couple of minutes to propagate.

### Lambda times out

Check the configured timeout in the relevant `.tf` file (redirect is 3s,
create is 5s, summary is 60s). If the summary Lambda times out, you have more
click data than a single Lambda can chew through — **which is exactly the
signal to add Athena.** Don't just raise the timeout; note that you hit the
real ceiling the level-up exists for. That's a much better story.

### `terraform apply` hangs on CloudFront

Normal. Distributions take 5–15 minutes to reach `Deployed`. Let it run.

---

## Appendix B — Command cheatsheet

```bash
# Environment
export AWS_REGION=eu-west-2
export ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
export API_URL=$(terraform -chdir=terraform output -raw api_base_url)
export CLICK_BUCKET=$(terraform -chdir=terraform output -raw click_data_bucket)

# Create a link
curl -sS -X POST "$API_URL/links" -H 'content-type: application/json' \
  -d '{"url":"https://example.com"}' | python3 -m json.tool

# Test a redirect
curl -sS -i "$API_URL/SHORTCODE" | head -3

# Generate traffic
./scripts/generate-traffic.sh

# Trigger the weekly summary now
aws lambda invoke --function-name url-shortener-ai-weekly-summary \
  --region eu-west-2 --cli-binary-format raw-in-base64-out \
  --payload '{}' /dev/stdout

# Tail any Lambda
aws logs tail /aws/lambda/url-shortener-ai-redirect --region eu-west-2 --follow

# Inspect click data
aws s3 ls "s3://$CLICK_BUCKET/clicks/" --recursive

# Audit the model against the numbers it was given
aws s3 cp "s3://$CLICK_BUCKET/summaries/$(date +%Y-%m-%d).json" - | python3 -m json.tool

# Nuke everything
./scripts/teardown.sh
```
