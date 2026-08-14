# Execution plan — URL shortener with AI click insights

Your build guide for Shola's article. Six sessions, roughly a weekend of real
work plus a follow-up week for the level-ups.

> **This is the overview — the shape of the build and why each session
> matters.** For the actual commands, expected output, and troubleshooting at
> every step, work from [`RUNBOOK.md`](RUNBOOK.md) alongside it.

**Ground rule for the whole build:** at the end of every session, write two or
three sentences in `docs/DECISIONS.md` about what you chose and why. That file
is the actual portfolio artifact. The infrastructure is just what makes it
credible.

---

## Analysis first: what the article is really telling you

Worth separating the advice from the tech, because the advice is the part
most people skip.

**The thesis is sound and slightly contrarian.** "One deep project beats ten"
runs against how most portfolios are built. The mechanism he names is right:
ten shallow projects generate ten shallow questions, one deep project
generates a thirty-minute conversation. Interviews are won in the follow-up
questions, not the first answer.

**The 2026 framing is the sharpest part.** A URL shortener was table stakes
two years ago. What makes this version current is the Bedrock leg — and
specifically that it's *boring* AI. One model, one narrow job, a fixed-size
prompt. No chatbot. That is what most production AI actually looks like, and
it's what almost no junior portfolio shows.

**The strongest single idea is the design rule.** "The model never sees raw
click events — your code counts, the model narrates." That one sentence
answers cost control, output correctness, and data privacy simultaneously. If
you take nothing else from the article, take that pattern; it generalises far
beyond this project.

**Where you should push back a little.** Two things:

- He says CloudWatch log groups are a cleanup trap because Lambda creates them
  outside your template. True — *and* the better answer is to declare them in
  your IaC so they're managed and destroyed with everything else. This
  scaffold does that. Being able to say "I noticed the article's cleanup gap
  and closed it in code" is a stronger story than repeating the warning.
- "Under $2/month" assumes you tear it down or keep traffic tiny. Set an AWS
  Budget alert at $5 on day one anyway. He's right that surprise-bill horror
  stories start with forgotten demos.

**Where this lands for you specifically.** You have SAA-C03 and you teach
DevOps — so the architecture here is not new ground. The differentiator for
you isn't proving you can wire six services together; it's the Bedrock leg and
the eval harness, which are genuinely current, plus having a live URL for a CV
that currently leans on infrastructure and support experience. Given you
already run a Flask/Docker/Helm/ArgoCD multi-cloud project, this one gives you
something structurally different: serverless, event-driven, AI-in-the-loop.
The two together read as range rather than repetition.

One thing worth adding on top of the article: because you mentor, you can get
a second artifact out of this build for free — write it up as a teaching
walkthrough for your CloudBoosta cohort. Same work, two outputs.

---

## Before you start

- [ ] AWS account with billing alerts on. **Set an AWS Budget at $5** — five
      minutes now, saves the horror story later.
- [ ] Terraform ≥ 1.7 installed (`terraform version`)
- [ ] AWS CLI configured (`aws sts get-caller-identity` returns your account)
- [ ] **Prove Bedrock works from your CLI** before you deploy anything (see
      RUNBOOK Phase 1.2). Note the console's *Model access* page is retired —
      serverless models auto-enable on first invoke. What can still stop you:
      the one-time Anthropic use-case form, or an SCP on an org-managed
      account. One `bedrock-runtime converse` call settles it.
- [ ] Empty GitHub repo created
- [ ] Decide your region. Default in the scaffold is `eu-west-2` (London),
      which is what makes the cross-region Bedrock story real. Keep it.

---

## Session 1 — Core write path (~90 min)

**Goal:** POST a long URL, get a short code back, see the row in DynamoDB.

Files: `terraform/versions.tf`, `variables.tf`, `data.tf`, `dynamodb.tf`,
`api_create.tf`, `lambdas/create_short_url/handler.py`

- [ ] `terraform fmt -recursive && terraform init && terraform validate`
      (the CI workflow enforces `fmt -check`, so get in the habit now)
- [ ] `terraform apply` with just these files
- [ ] Test: `curl -X POST <api_base_url>/links -H 'content-type: application/json' -d '{"url":"https://aws.amazon.com"}'`
- [ ] Confirm the item in the DynamoDB console
- [ ] Read the CloudWatch log for the invocation. Note the cold-start duration
      versus the second (warm) call — that's a real number you can quote.

**Understand before moving on:**

- Why `PAY_PER_REQUEST` and not provisioned capacity at this scale
- Why each Lambda gets its own IAM role instead of one shared role
  (blast radius — the redirect function has no business writing new links)
- Why `short_code` is the partition key and what that means for lookup cost
- What `ConditionExpression = attribute_not_exists` is protecting against

**Decision to log:** DynamoDB over RDS. Latency, cost at low scale, no
connection pool to manage from Lambda.

---

## Session 2 — Redirect + analytics path (~90 min)

**Goal:** clicking a short link redirects, and the click lands in S3.

Files: `firehose_s3.tf`, `redirect.tf`, `lambdas/redirect/handler.py`

- [ ] Apply, then click your short URL in a browser — confirm the 302
- [ ] `curl -I <api_base_url>/<code>` to see the `Location` header cleanly
- [ ] Watch `click_count` increment in DynamoDB
- [ ] Wait 5 minutes (the Firehose buffer interval), then:
      `aws s3 ls s3://<click-bucket>/clicks/ --recursive`
- [ ] Download an object and look at the raw JSON lines

**This is the session that matters most for interviews.** The hot
path/analytics path split is the single most senior-sounding thing in the
build. Make sure you can explain:

- Why `firehose.put_record` is safe on the hot path (single-digit ms, async
  delivery downstream) but writing to S3 directly from the redirect would not be
- Why one S3 object per click is an anti-pattern — thousands of tiny objects,
  a PUT charge per click, listing cost that grows unbounded, and terrible
  query performance later
- What the buffering knobs (5 MiB / 300s) actually trade off: data freshness
  against object count

**Deliberately think about:** what happens if the Firehose call fails? Right
now the redirect still returns 302 only if `put_record` didn't raise. Consider
wrapping it in a try/except so analytics failure never breaks a user's
redirect — then log the decision. That's exactly the kind of thing an
interviewer probes, and having thought about it beats having handled it
perfectly.

---

## Session 3 — Front end (~60 min)

**Goal:** one live URL you can put on your CV.

Files: `frontend.tf`, `frontend/index.html`

- [ ] Apply. Open the `frontend_url` output.
- [ ] Shorten a link through the page, click it, confirm the whole loop
- [ ] In the CloudFront console, find the OAC config and the cache behaviour

**Understand:** what Origin Access Control does (the bucket stays fully
private; only CloudFront can read it, enforced by a bucket policy conditioned
on the distribution ARN), why `PriceClass_100` is the right call, and why the
page needs a cache invalidation on redeploy — the scaffold does this in a
`null_resource`, so know what that provisioner is doing.

**Now update your CV/LinkedIn with the live URL.** Don't wait for the whole
thing to be finished. A working link beats a perfect one that isn't up.

---

## Session 4 — The AI leg (~2 hours, budget extra for IAM)

**Goal:** a Monday morning email your system wrote about itself.

Files: `weekly_summary.tf`, `lambdas/weekly_summary/handler.py`

- [ ] Verify your model ID first:
      `aws bedrock list-inference-profiles --region eu-west-2 --output table`
- [ ] Apply, then **confirm the SNS subscription email**
- [ ] Generate test traffic — click your short links 20–30 times across a
      couple of days so there's something to summarise. A `for` loop with
      `curl` is fine and honest; say so if asked.
- [ ] Invoke manually rather than waiting for Monday:
      `aws lambda invoke --function-name url-shortener-ai-weekly-summary --region eu-west-2 /dev/stdout`
- [ ] Read the email. Then read `summaries/<date>.json` in S3 and check every
      number the model wrote against the aggregate it was given.

**Budget time for the IAM policy.** This is where the build bites, and it's
supposed to. A cross-region inference profile needs your policy to name *both*
the profile ARN and the underlying foundation-model ARN. Grant one, get
`AccessDeniedException` on the other. Note that the foundation-model ARN has
an empty account field (`arn:aws:bedrock:*::foundation-model/...`) because
those models are AWS-owned, not yours.

**Do this deliberately:** when you hit the access-denied error, write down the
exact message and how you diagnosed it. That becomes your "hardest thing I
hit" answer, and a debugging story always lands better than a memorised
paragraph.

- [ ] **Then swap the model.** Change `bedrock_model_id` to Amazon Nova Micro,
      apply, invoke again, compare the two summaries side by side. The Converse
      API means this is a one-variable change. Now you have a real opinion on
      when the cheaper model is good enough — which is a conversation any
      senior engineer will engage with, and you'll have actual output to point
      at rather than a claim.

**Decision to log:** the model-never-sees-raw-events rule, in your own words,
with the three consequences.

---

## Session 5 — CI/CD and docs (~60 min)

- [ ] Set up GitHub OIDC: IAM identity provider for
      `token.actions.githubusercontent.com`, then a role your repo can assume.
      **No long-lived access keys in repo secrets** — if an interviewer sees
      `AWS_ACCESS_KEY_ID` in your secrets, that's the conversation you'll have
      instead of the one you wanted.
- [ ] Add `AWS_ROLE_ARN` and `ALERT_EMAIL` as repo secrets
- [ ] Push to `main`, watch the workflow deploy
- [ ] Finish the README: paste your live URL at the top

Keep the pipeline to one job. A three-stage pipeline you didn't design is
spotted in about ten seconds, and it buys you nothing. One job you can explain
line by line is worth more.

- [ ] **Take an architecture screenshot or diagram** for the README. Draw it
      yourself rather than exporting from a tool — the act of drawing it is
      what makes you fluent explaining it.

---

## Session 6 — Rehearse, then decide

- [ ] Explain the whole thing out loud in five minutes. Record yourself. Watch
      it back. It will be worse than you expect the first time; that's the
      point of doing it before an interview rather than during one.
- [ ] Write out your answers to the three questions in the README's interview
      section — in your own words, not the README's
- [ ] Name three things you cut and what you'd add first. Have them ready.

**Then decide: leave it running or tear it down?**

Leaving it up costs a couple of dollars a month and gives you a live URL,
which is worth real money in a job search. If you leave it up:

- [ ] Confirm the $5 budget alert is active
- [ ] Diary a monthly check that it's still up and the weekly email still lands
- [ ] Note that a dead link on a CV is worse than no link — check before every
      application round

If you tear it down: `terraform destroy`, then empty both S3 buckets first
(Terraform won't delete non-empty buckets), and check for stray CloudWatch log
groups. Being able to say *what a destroy misses* is itself the operational
detail that separates "I followed a tutorial" from "I ran this thing."

---

## Level-ups (the week after)

In this order — each one is a distinct interview answer.

1. **Athena over the S3 data.** Same partitioned layout, SQL over months of
    history. Unlocks: *"here's exactly when I'd stop aggregating in code."*
2. **Eval harness.** The handler already stores each week's aggregate next to
    the summary the model wrote (`summaries/*.json`). Add a monthly job that
    checks the model's claims against those numbers. Unlocks the 2026 question
    behind every AI feature: *how do you know the output is good?* Most
    candidates have no answer at all. **Given you're teaching DevOps, this is
    the one to prioritise** — it's the least commoditised thing in the build.
3. **Anomaly alert.** 10× normal traffic on a link → same-day ping. This is
    the honest reason to add an EventBridge bus: a second consumer of click
    events. Adding a bus before you have one is architecture theatre, and
    saying that out loud is itself a good signal.
4. **Route 53 custom domain** — makes the demo land better.
5. **CloudWatch dashboard** — p99 redirect latency, Firehose delivery errors,
    Lambda error rate. Your ops story.

---

## Traps to avoid (from the article, plus a few)

| Trap | Why |
|---|---|
| Adding Cognito auth in v1 | Turns a focused demo into a half-built SaaS. Knowing when to punt is the skill. |
| Copy-pasted CDK/Terraform modules | You must be able to explain every resource. Written-yourself beats sophisticated. |
| A three-stage CI/CD pipeline you cloned | Spotted in ten seconds. One explainable job is worth more. |
| Chasing "production-grade" | Real production cuts 200 things for v1. Name three and what you'd add next. |
| Forgetting to tear down | Set the budget alert on day one, whatever you decide. |
| Long-lived AWS keys in GitHub secrets | Use OIDC. This one is a genuine red flag, not a style preference. |
| Not writing down decisions as you go | You will forget why you chose Firehose over direct writes. Log it same-day. |

---

## Your one-line pitch

> "A serverless URL shortener that reports on itself — redirects on a hot path
> in single-digit milliseconds, streams click events to S3 through Firehose,
> and every Monday a scheduled Lambda aggregates the week in code and has a
> Bedrock model turn the totals into three sentences. The model never sees raw
> events, which caps the AI cost regardless of traffic and keeps the numbers
> honest."
