#!/usr/bin/env bash
# One-time bootstrap: let GitHub Actions assume an AWS role via OIDC, so the
# repo never holds long-lived AWS access keys.
#
# Run this ONCE, locally, with admin credentials. It is deliberately not part
# of the Terraform stack — the thing that grants deploy permissions shouldn't
# be destroyed by the deploy it grants permissions for.
#
# Usage: ./scripts/setup-oidc.sh <github-owner>/<repo-name>

set -euo pipefail

REPO="${1:-}"
ROLE_NAME="${ROLE_NAME:-url-shortener-github-actions}"

if [[ -z "$REPO" ]]; then
  echo "Usage: $0 <github-owner>/<repo-name>"
  echo "Example: $0 Purple-Phoenix/url-shortener-ai-insights"
  exit 1
fi

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
PROVIDER_ARN="arn:aws:iam::${ACCOUNT_ID}:oidc-provider/token.actions.githubusercontent.com"

echo "Account:  $ACCOUNT_ID"
echo "Repo:     $REPO"
echo "Role:     $ROLE_NAME"
echo

# --- 1. The OIDC provider (one per account, shared by every repo) ----------
if aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$PROVIDER_ARN" >/dev/null 2>&1; then
  echo "[1/3] OIDC provider already exists, skipping."
else
  echo "[1/3] Creating OIDC provider..."
  # The thumbprint is no longer used for validation (AWS verifies GitHub's
  # certificate against its own trust store) but the API still requires the
  # parameter. Any valid-format value is accepted; this is GitHub's.
  aws iam create-open-id-connect-provider \
    --url https://token.actions.githubusercontent.com \
    --client-id-list sts.amazonaws.com \
    --thumbprint-list 6938fd4d98bab03faadb97b34396831e3780aea1 \
    >/dev/null
  echo "      created."
fi

# --- 2. The role, trusted only by YOUR repo -------------------------------
# The `sub` condition is the security boundary. Without it, ANY GitHub repo
# in the world could assume this role. Scoping it to repo:OWNER/NAME:* is the
# minimum; scoping further to a specific branch or environment is better.
TRUST_POLICY="$(cat <<EOF
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": { "Federated": "${PROVIDER_ARN}" },
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringEquals": {
        "token.actions.githubusercontent.com:aud": "sts.amazonaws.com"
      },
      "StringLike": {
        "token.actions.githubusercontent.com:sub": "repo:${REPO}:ref:refs/heads/main"
      }
    }
  }]
}
EOF
)"

if aws iam get-role --role-name "$ROLE_NAME" >/dev/null 2>&1; then
  echo "[2/3] Role exists, updating trust policy..."
  aws iam update-assume-role-policy \
    --role-name "$ROLE_NAME" \
    --policy-document "$TRUST_POLICY"
else
  echo "[2/3] Creating role..."
  aws iam create-role \
    --role-name "$ROLE_NAME" \
    --description "GitHub Actions deploy role for $REPO" \
    --assume-role-policy-document "$TRUST_POLICY" \
    >/dev/null
fi
echo "      done."

# --- 3. Permissions -------------------------------------------------------
# PowerUserAccess + limited IAM. Terraform in this project creates IAM roles,
# so PowerUser alone is not enough — it explicitly denies IAM writes.
#
# Yes, this is broad. Say so if asked, and say what you'd do instead: in a
# real org this would be a tightly-scoped policy generated from the plan, or
# a permissions boundary limiting what roles the pipeline can create.
echo "[3/3] Attaching permissions..."

aws iam attach-role-policy \
  --role-name "$ROLE_NAME" \
  --policy-arn arn:aws:iam::aws:policy/PowerUserAccess

aws iam put-role-policy \
  --role-name "$ROLE_NAME" \
  --policy-name terraform-iam-management \
  --policy-document '{
    "Version": "2012-10-17",
    "Statement": [{
      "Effect": "Allow",
      "Action": [
        "iam:CreateRole", "iam:DeleteRole", "iam:GetRole", "iam:PassRole",
        "iam:TagRole", "iam:UntagRole", "iam:ListRoleTags",
        "iam:PutRolePolicy", "iam:DeleteRolePolicy", "iam:GetRolePolicy",
        "iam:ListRolePolicies", "iam:ListAttachedRolePolicies",
        "iam:AttachRolePolicy", "iam:DetachRolePolicy"
      ],
      "Resource": "arn:aws:iam::*:role/url-shortener-ai-*"
    }]
  }'

echo "      done."
echo
echo "================================================================"
echo "Add these as GitHub repo secrets"
echo "  (Settings -> Secrets and variables -> Actions -> New secret):"
echo
echo "  AWS_ROLE_ARN  =  arn:aws:iam::${ACCOUNT_ID}:role/${ROLE_NAME}"
echo "  ALERT_EMAIL   =  <the email that receives the weekly summary>"
echo "================================================================"
