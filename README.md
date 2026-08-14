# Serverless URL shortener with AI-written weekly insights

A short-link service on AWS that reports on itself. You paste a long URL, you
get a short one. Clicks redirect in milliseconds and land in S3 as events.
Every Monday morning a scheduled Lambda reads its own click data, aggregates
it, and asks a model on Amazon Bedrock to turn the totals into three sentences
of plain English — which arrive by email.

**Live demo:** _paste your CloudFront URL here after your first deploy_

> **Building this yourself?** Follow [`docs/RUNBOOK.md`](docs/RUNBOOK.md) —
> every command in order, with expected output and troubleshooting at each
> step. [`docs/EXECUTION-PLAN.md`](docs/EXECUTION-PLAN.md) is the higher-level
> six-session version if you'd rather see the shape first.

---

## Architecture

Three paths, separated on purpose.

```
                             ┌─────────────────────────┐
   Browser ────────────────► │ CloudFront + S3         │  static page
                             │ (OAC, HTTPS, edge cache)│
                             └───────────┬─────────────┘
                                         │ POST /links
                                         ▼
                             ┌─────────────────────────┐    ┌──────────────┐
                             │ API Gateway (HTTP API)  │───►│ create-Lambda│──┐
                             └───────────┬─────────────┘    └──────────────┘  │
                                         │ GET /{code}                        │
                                         ▼                                    ▼
                             ┌─────────────────────────┐         ┌────────────────────┐
   Click ───────────────────►│ redirect-Lambda         │────────►│ DynamoDB           │
                             │ 302 in single-digit ms  │  atomic │ short_code (PK)    │
                             └───────────┬─────────────┘  counter└────────────────────┘
                                         │ PutRecord  ◄── HOT PATH ENDS HERE
                                         ▼
                             ┌─────────────────────────┐
                             │ Amazon Data Firehose    │  buffers 5 MiB / 5 min
                             └───────────┬─────────────┘
                                         ▼
                             ┌─────────────────────────┐
                             │ S3  clicks/dt=YYYY-MM-DD│
                             └───────────┬─────────────┘
                                         │ once a week
                                         ▼
   EventBridge Scheduler ───► ┌─────────────────────────┐    ┌──────────┐    ┌─────┐
   (Mon 08:00 Europe/London)  │ summary-Lambda          │───►│ Bedrock  │───►│ SNS │──► your inbox
                              │ aggregates IN CODE      │    │ (EU CRIS)│    └─────┘
                              └─────────────────────────┘    └──────────┘
```

**Hot path** — redirect Lambda reads DynamoDB, bumps an atomic counter, fires
one `PutRecord` at Firehose, returns a 302. The analytics write is a
single-digit-millisecond API call; Firehose handles buffering and S3 delivery
asynchronously, so nobody's redirect ever waits on analytics.

**Analytics path** — Firehose buffers click events and writes them to S3 under
a date prefix (`clicks/dt=2026-08-04/`). Buffering is configured, not coded.
One S3 object per click would be an anti-pattern: thousands of tiny objects,
PUT charges per click, and a listing cost that grows without bound.

**Weekly AI path** — a scheduled Lambda reads the week's files, counts
everything itself, and sends Bedrock a fixed-size JSON block of totals.

---

## The one design rule

> **The model never sees raw click events. The code does the counting. The
> model only narrates the totals.**

Three consequences worth being able to say out loud:

| | |
|---|---|
| **Cost is capped forever** | The prompt is ~300 tokens whether the week had 50 clicks or 50 million. AI spend does not scale with traffic. |
| **The numbers stay honest** | A model can't miscount what it never counted. Every figure in the email came out of `_aggregate()`. |
| **No PII reaches the model** | Referers, user agents, and IP-derived data stay in S3. |

---

## What it costs

Under **$2/month** at portfolio traffic, and most of that is CloudWatch Logs
and DNS. The Bedrock call is roughly **3 cents a month** — 4 invocations,
~300 tokens in, ~100 out.

Want it at effectively zero? Swap `bedrock_model_id` for an Amazon Nova Micro
model ID. Nova Micro runs directly in `eu-west-2`, so you don't need a
cross-region inference profile at all, and it costs a rounding error. The code
uses the Bedrock **Converse API**, so this is a one-variable change in
`terraform.tfvars` — no code rewrite.

Knowing *when the cheaper model is good enough* is itself a senior
conversation. "Three sentences narrating totals I already computed" is exactly
the kind of job a small model does fine.

---

## Deploy

### Prerequisites

- An AWS account and the CLI configured (`aws sts get-caller-identity` works)
- Terraform ≥ 1.7
- **Bedrock reachable from your account.** As of late 2025 the console's
  *Model access* page is retired — serverless foundation models enable
  automatically on first invoke. Two things can still block you: Anthropic
  models require a one-time use-case form on first use, and an SCP or IAM
  boundary can deny Bedrock outright on org-managed accounts. Prove it works
  before deploying anything:

  ```bash
  aws bedrock-runtime converse --region eu-west-2 \
    --model-id "eu.anthropic.claude-haiku-4-5-20251001-v1:0" \
    --messages '[{"role":"user","content":[{"text":"Say OK and nothing else."}]}]' \
    --inference-config '{"maxTokens":10}'
  ```

### Steps

```bash
git clone <your-repo> && cd url-shortener-ai-insights/terraform

cp terraform.tfvars.example terraform.tfvars
# set alert_email; verify bedrock_model_id (see below)

terraform fmt -recursive   # run once and commit — CI enforces `fmt -check`
terraform init
terraform validate
terraform plan     # read this properly — it's ~40 resources, know what they all are
terraform apply
```

Then:

1. **Confirm the SNS subscription.** AWS emails you a link. Until you click it,
   the weekly summary goes nowhere.
2. Open the `frontend_url` output. Shorten something. Click it. Watch the 302.
3. Wait ~5 minutes (Firehose buffer interval), then check the click bucket:
   ```bash
   aws s3 ls s3://$(terraform output -raw click_data_bucket)/clicks/ --recursive
   ```
4. Test the AI leg without waiting until Monday:
   ```bash
   aws lambda invoke --function-name url-shortener-ai-weekly-summary \
     --region eu-west-2 /dev/stdout
   ```

### Verifying the Bedrock model ID

Model IDs move as AWS ships versions. Confirm before you deploy:

```bash
aws bedrock list-inference-profiles --region eu-west-2 \
  --query "inferenceProfileSummaries[].{id:inferenceProfileId,name:inferenceProfileName}" \
  --output table
```

---

## The Bedrock cross-region wrinkle

This is the best story material in the build, so understand it properly.

Claude Haiku is not hosted in `eu-west-2` (London). You reach it through a
**cross-region inference profile** — an EU-scoped profile ID prefixed `eu.`
that routes your request to whichever EU region has capacity. Your data stays
within EU regions, which is the point.

The catch is IAM. A normal `bedrock:InvokeModel` policy names the model ARN.
With an inference profile you must name **both**:

```hcl
Resource = [
  "arn:aws:bedrock:eu-west-2:<account>:inference-profile/*",   # the profile you call
  "arn:aws:bedrock:*::foundation-model/anthropic.*"            # the models it routes to
]
```

Grant only the profile and you get `AccessDeniedException` on the underlying
model. Grant only the model and you get denied on the profile. Both, or
neither works. (Note the foundation-model ARN has an empty account field —
foundation models are AWS-owned, not yours.)

If you want the whole problem to disappear: Nova Micro is hosted in London
directly, no profile needed.

---

## What I deliberately left out

Not oversights. Scope decisions, and I can defend each one.

1. **No authentication.** No Cognito, no user accounts. Adding auth turns a
   focused demo into a half-built SaaS. Knowing when to punt on complexity is
   the skill being demonstrated.
2. **No point-in-time recovery on DynamoDB.** It's a demo table holding
   throwaway links. In production this flips on day one.
3. **CORS is `*`.** Would be locked to the CloudFront domain in production.
4. **No rate limiting.** First thing I'd add at real traffic — see below.
5. **Aggregation in Lambda, not Athena.** A few MB a week does not need a
   query engine. The S3 layout is already date-partitioned, so Athena drops in
   on top of the same data whenever it does.

---

## Cleanup — and what `terraform destroy` misses

**Portfolio is not production. Tear it down when you're done showing it.**

```bash
terraform destroy
```

Then check these by hand, because they are the classic leftovers:

| What | Why it survives | Fix |
|---|---|---|
| **S3 buckets with objects** | Terraform (like CloudFormation) refuses to delete a non-empty bucket | `aws s3 rm s3://<bucket> --recursive` then re-run destroy |
| **CloudWatch log groups** | Lambda creates them on first invoke, outside your template | This repo declares them explicitly so `destroy` gets them — check for strays anyway |
| **The GitHub Actions IAM role** | Created by `scripts/setup-oidc.sh`, deliberately outside the stack | `aws iam delete-role` — see `scripts/teardown.sh` for the full sequence |

> Two notes worth making when someone asks about cleanup:
>
> This repo declares its log groups in Terraform precisely *because* of the
> trap in row two — a deliberate improvement over the version in the article.
>
> Older guides list "disable Bedrock model access" as a fourth leftover. That
> console page is retired; models auto-enable on first invoke and cost nothing
> idle. Restricting Bedrock is now an IAM or SCP concern, not a teardown step.

Fast teardown of everything at once:

```bash
aws s3 rm s3://$(terraform output -raw click_data_bucket) --recursive
aws s3 rm s3://$(terraform output -raw frontend_bucket 2>/dev/null || echo skip) --recursive
terraform destroy -auto-approve
```

---

## Level-ups, in order

1. **Athena over the S3 data.** Same date-partitioned layout, SQL over months
   of history for cents. Gives you the "here's when I'd stop aggregating in
   code" answer with a working example behind it.
2. **An eval harness for the summariser.** `weekly_summary/handler.py` already
   writes each week's aggregate next to the summary the model produced
   (`summaries/YYYY-MM-DD.json`). Add a monthly job that checks the model's
   claims against the stored numbers. *How do you know the AI output is good?*
   is the 2026 question behind every AI feature — having any answer puts you
   ahead of most candidates.
3. **Real-time anomaly alerts.** If a link gets 10× its normal traffic, you
   want a ping that day. This is the honest reason to introduce an EventBridge
   bus: the moment there's a second consumer of click events, a bus earns its
   place. (Before that, it's architecture theatre.)
4. **Route 53 custom domain.** A real short domain makes the demo land better.
5. **CloudWatch dashboard.** p99 redirect latency, Firehose delivery errors,
   Lambda error rate. Your ops story.

---

## Interview prep

**"Walk me through your architecture."**
Start at the user click, end at the Monday email the system wrote about
itself. Name the three paths as deliberate choices, not accidents.

**"What would you change at 10,000 users?"**
- DynamoDB from on-demand to provisioned capacity with autoscaling (on-demand
  is right at low/spiky traffic; provisioned wins on cost once load is
  predictable)
- CloudFront in front of the redirect endpoint for edge TLS termination and
  DDoS protection — noting that POST endpoints don't idiomatically cache, so
  this is about edge termination, not caching
- API Gateway usage plans or a WAF rate-based rule for abuse control
- Firehose buffer tuning: smaller interval for fresher data, larger for fewer
  and bigger S3 objects

**"What tradeoffs did you make?"**
- DynamoDB over RDS — key-value lookup on the hot path, single-digit-ms reads,
  no connection pool to manage from Lambda, cheaper at low scale
- Firehose over direct S3 writes from Lambda — one object per click is an
  anti-pattern, and Firehose gives buffering for free with zero batching code
- Aggregate in code, skip Athena — a few MB a week doesn't justify a query
  engine, and the S3 layout means adding it later costs nothing
- Bedrock summarises pre-computed totals rather than raw events — caps cost,
  keeps numbers honest, keeps PII out of the prompt

**"What's the hardest thing you hit?"**
The Bedrock cross-region inference profile IAM policy. See the section above —
tell it as a debugging story, not a paragraph you memorised.

---

## Repo layout

```
terraform/          # all infra: DynamoDB, Lambdas, API GW, Firehose, S3,
                    #   CloudFront, EventBridge Scheduler, SNS, IAM
lambdas/
  create_short_url/ # POST /links
  redirect/         # GET /{short_code} — the hot path
  weekly_summary/   # the AI leg
frontend/           # one static page
scripts/
  generate-traffic.sh  # create links and click them, so there's data to summarise
  setup-oidc.sh        # one-time: GitHub Actions -> AWS via OIDC, no static keys
  teardown.sh          # destroy, including what `terraform destroy` misses
docs/
  RUNBOOK.md           # step-by-step build guide
  EXECUTION-PLAN.md    # the six-session overview
  DECISIONS.md         # the actual portfolio artifact — fill this in as you go
.github/workflows/  # single-step deploy
```
