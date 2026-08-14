# Decision log

Two or three sentences per decision, written the day you made it. This file is
the actual portfolio artifact — the infrastructure is what makes it credible.

Format: what you chose, what you rejected, why. Keep it honest, including the
decisions you're not sure about.

---

## Template

### YYYY-MM-DD — <the decision>

**Chose:** …

**Over:** …

**Because:** …

**Would revisit if:** …

---

## Pre-filled: decisions the scaffold already made for you

Rewrite each of these in your own words once you've built the relevant piece.
Copying them verbatim defeats the purpose — an interviewer can tell.

### DynamoDB over RDS
Key-value lookup on the hot path, single-digit-ms reads, no connection pool to
manage from a Lambda, and far cheaper at low and spiky traffic. Would revisit
if the access pattern grew relational — say, per-user link management with
joins across accounts and campaigns.

### Firehose over direct S3 writes from the redirect Lambda
One S3 object per click is an anti-pattern: a PUT charge per click, thousands
of tiny objects, unbounded listing cost, and poor query performance later.
Firehose buffers to 5 MiB / 5 minutes and writes date-partitioned objects,
with no batching code on my side. The trade is data freshness — a click isn't
queryable for up to five minutes.

### Aggregate in Lambda code, not Athena
A few MB a week doesn't justify a query engine. The S3 layout is already
date-partitioned, so Athena drops in on the same data whenever volume
justifies it. Would revisit at roughly the point a week's data stops fitting
comfortably in Lambda memory.

### The model narrates pre-computed totals; it never sees raw events
Caps AI cost at a fixed ~300-token prompt regardless of traffic, keeps every
number in the email verifiably correct because code produced it, and keeps
referers and user agents out of the prompt entirely.

### Log groups declared in Terraform rather than left to Lambda
Lambda auto-creates log groups outside IaC, which is why they survive a stack
delete and quietly accumulate storage charges. Declaring them explicitly means
`terraform destroy` removes them and retention is set deliberately rather than
defaulting to "never expire."

### One-job CI/CD, OIDC auth
A multi-stage pipeline I didn't design is worse than no pipeline. OIDC over
long-lived access keys because static AWS credentials in repo secrets is a
genuine security problem, not a style preference.
