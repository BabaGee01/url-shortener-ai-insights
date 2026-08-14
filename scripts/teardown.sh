#!/usr/bin/env bash
# Full teardown, including the three things a plain `terraform destroy` misses.
#
# Run from the repo root: ./scripts/teardown.sh

set -euo pipefail

echo "This will DESTROY the entire url-shortener stack."
read -r -p "Type 'destroy' to continue: " confirm
[[ "$confirm" == "destroy" ]] || { echo "Aborted."; exit 1; }

cd "$(dirname "$0")/.."

# --- 1. Empty the buckets first -------------------------------------------
# Terraform (like CloudFormation) refuses to delete a bucket with objects in
# it. This is the single most common reason a destroy half-fails and leaves
# you with a stack you have to unpick by hand.
for output in click_data_bucket frontend_bucket; do
  bucket="$(terraform -chdir=terraform output -raw "$output" 2>/dev/null || true)"
  if [[ -n "$bucket" ]]; then
    echo "Emptying s3://$bucket ..."
    aws s3 rm "s3://$bucket" --recursive --only-show-errors || true
  fi
done

# --- 2. Destroy the stack -------------------------------------------------
echo
echo "Running terraform destroy..."
terraform -chdir=terraform destroy -auto-approve

# --- 3. Check for stray log groups ----------------------------------------
# This repo declares its log groups in Terraform, so destroy should get them.
# Check anyway — if you ever invoked a function before its group was managed,
# Lambda will have auto-created one outside the template.
echo
echo "Checking for stray CloudWatch log groups..."
REGION="${AWS_REGION:-eu-west-2}"
strays="$(aws logs describe-log-groups \
  --region "$REGION" \
  --log-group-name-prefix /aws/lambda/url-shortener-ai \
  --query 'logGroups[].logGroupName' --output text 2>/dev/null || true)"

if [[ -n "$strays" && "$strays" != "None" ]]; then
  echo "Found strays:"
  for lg in $strays; do
    echo "  deleting $lg"
    aws logs delete-log-group --region "$REGION" --log-group-name "$lg" || true
  done
else
  echo "  none found."
fi

echo
echo "================================================================"
echo "Terraform resources destroyed."
echo
echo "Nothing to do for Bedrock: the 'Model access' console page is retired,"
echo "serverless models auto-enable on first invoke, and an unused model costs"
echo "zero. To genuinely block Bedrock afterwards you'd use an IAM deny or an"
echo "SCP — it is no longer a console toggle."
echo
echo "One manual leftover (not a Terraform resource) — the GitHub Actions IAM"
echo "role, if you're done with the repo:"
echo "     aws iam delete-role-policy --role-name url-shortener-github-actions \\"
echo "       --policy-name terraform-iam-management"
echo "     aws iam detach-role-policy --role-name url-shortener-github-actions \\"
echo "       --policy-arn arn:aws:iam::aws:policy/PowerUserAccess"
echo "     aws iam delete-role --role-name url-shortener-github-actions"
echo
echo "Then confirm the bill: Billing console -> Cost Explorer, filter to this"
echo "month. You want to see it flatline over the next 48 hours."
echo "================================================================"
