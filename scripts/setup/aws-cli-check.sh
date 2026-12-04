#!/usr/bin/env bash
# --------------------------------------------------
# Preflight check.
#
# Run this BEFORE the first terraform apply. Everything it
# checks is something that otherwise fails partway through a
# deployment, when half the infrastructure already exists and
# the error message is several layers removed from the cause.
#
#   bash scripts/setup/aws-cli-check.sh
# --------------------------------------------------

set -uo pipefail

PRIMARY_REGION="${PRIMARY_REGION:-ap-south-1}"
DR_REGION="${DR_REGION:-ap-south-2}"

PASS=0
WARN=0
FAIL=0

green() { printf '\033[0;32m%s\033[0m\n' "$1"; }
yellow() { printf '\033[0;33m%s\033[0m\n' "$1"; }
red() { printf '\033[0;31m%s\033[0m\n' "$1"; }

pass() { green "  PASS  $1"; PASS=$((PASS + 1)); }
warn() { yellow "  WARN  $1"; WARN=$((WARN + 1)); }
fail() { red "  FAIL  $1"; FAIL=$((FAIL + 1)); }

section() { printf '\n--- %s ---\n' "$1"; }

echo "========================================================"
echo " ShopEase preflight check"
echo "========================================================"

# --------------------------------------------------
section "Required tools"
# --------------------------------------------------

if command -v aws >/dev/null 2>&1; then
  AWS_VERSION="$(aws --version 2>&1)"
  pass "AWS CLI installed: $AWS_VERSION"

  case "$AWS_VERSION" in
    aws-cli/2.*) pass "AWS CLI is version 2" ;;
    *) warn "AWS CLI v2 is recommended. Some commands differ in v1." ;;
  esac
else
  fail "AWS CLI not found. Install it: https://aws.amazon.com/cli/"
fi

if command -v terraform >/dev/null 2>&1; then
  TERRAFORM_VERSION="$(terraform version -json 2>/dev/null | grep -o '"terraform_version": *"[^"]*"' | cut -d'"' -f4)"
  [ -z "$TERRAFORM_VERSION" ] && TERRAFORM_VERSION="$(terraform version | head -n 1)"
  pass "Terraform installed: $TERRAFORM_VERSION"

  # 1.10 is the floor: the S3 backend only gained native state
  # locking (use_lockfile) in that release, which is what lets
  # this project skip the DynamoDB lock table entirely.
  MAJOR="$(printf '%s' "$TERRAFORM_VERSION" | cut -d. -f1)"
  MINOR="$(printf '%s' "$TERRAFORM_VERSION" | cut -d. -f2)"
  if [ "${MAJOR:-0}" -gt 1 ] 2>/dev/null || { [ "${MAJOR:-0}" -eq 1 ] && [ "${MINOR:-0}" -ge 10 ]; } 2>/dev/null; then
    pass "Terraform is 1.10 or newer"
  else
    fail "Terraform 1.10 or newer is required. Found $TERRAFORM_VERSION."
  fi
else
  fail "Terraform not found. Install it: https://developer.hashicorp.com/terraform/install"
fi

for tool in curl jq; do
  if command -v "$tool" >/dev/null 2>&1; then
    pass "$tool installed"
  else
    warn "$tool not found. The testing and failover scripts use it."
  fi
done

# --------------------------------------------------
section "AWS credentials"
# --------------------------------------------------

if ! command -v aws >/dev/null 2>&1; then
  warn "Skipping AWS checks because the CLI is missing"
else
  if IDENTITY="$(aws sts get-caller-identity --output json 2>&1)"; then
    ACCOUNT_ID="$(printf '%s' "$IDENTITY" | grep -o '"Account": *"[^"]*"' | cut -d'"' -f4)"
    ARN="$(printf '%s' "$IDENTITY" | grep -o '"Arn": *"[^"]*"' | cut -d'"' -f4)"
    pass "Authenticated as $ARN"
    pass "Account $ACCOUNT_ID"

    case "$ARN" in
      *:root) warn "You are using root credentials. Create an IAM user or role for day-to-day work." ;;
    esac
  else
    fail "Could not authenticate. Run: aws configure"
    printf '        %s\n' "$IDENTITY"
  fi

  # --------------------------------------------------
  section "Regions"
  # --------------------------------------------------

  if aws ec2 describe-availability-zones --region "$PRIMARY_REGION" >/dev/null 2>&1; then
    AZ_COUNT="$(aws ec2 describe-availability-zones --region "$PRIMARY_REGION" \
      --query 'length(AvailabilityZones[?State==`available`])' --output text 2>/dev/null)"
    pass "Primary region $PRIMARY_REGION is reachable with $AZ_COUNT Availability Zones"

    if [ "${AZ_COUNT:-0}" -lt 2 ] 2>/dev/null; then
      fail "At least 2 Availability Zones are needed for a Multi-AZ design"
    fi
  else
    fail "Cannot reach the primary region $PRIMARY_REGION"
  fi

  # ap-south-2 is an opt-in region. Until it is enabled every
  # DR call fails with an opaque authentication error, which is
  # by far the most common way this project goes wrong.
  OPT_IN="$(aws ec2 describe-regions --all-regions --region "$PRIMARY_REGION" \
    --query "Regions[?RegionName=='$DR_REGION'].OptInStatus | [0]" --output text 2>/dev/null)"

  case "$OPT_IN" in
    opted-in|opt-in-not-required)
      pass "DR region $DR_REGION is enabled ($OPT_IN)"

      if aws ec2 describe-availability-zones --region "$DR_REGION" >/dev/null 2>&1; then
        pass "DR region $DR_REGION is reachable"
      else
        fail "DR region $DR_REGION is enabled but not reachable yet. Enabling it can take a few minutes."
      fi
      ;;
    not-opted-in)
      fail "DR region $DR_REGION is NOT enabled. Enable it, then wait a few minutes:"
      printf '        aws account enable-region --region-name %s\n' "$DR_REGION"
      printf '        or: AWS Console > Account > AWS Regions > Enable\n'
      ;;
    *)
      warn "Could not determine the opt-in status of $DR_REGION (got '${OPT_IN:-empty}')"
      ;;
  esac

  # --------------------------------------------------
  section "Service quotas that this project can hit"
  # --------------------------------------------------

  # Five Elastic IPs per region is the default, and this build
  # uses one per NAT Gateway.
  EIP_USED="$(aws ec2 describe-addresses --region "$PRIMARY_REGION" \
    --query 'length(Addresses)' --output text 2>/dev/null || echo "unknown")"
  if [ "$EIP_USED" != "unknown" ]; then
    if [ "$EIP_USED" -le 2 ] 2>/dev/null; then
      pass "Elastic IPs in use in $PRIMARY_REGION: $EIP_USED (this build needs 2 more)"
    else
      warn "Elastic IPs already in use in $PRIMARY_REGION: $EIP_USED. The default quota is 5 and this build needs 2."
    fi
  fi

  VPC_COUNT="$(aws ec2 describe-vpcs --region "$PRIMARY_REGION" \
    --query 'length(Vpcs)' --output text 2>/dev/null || echo "unknown")"
  if [ "$VPC_COUNT" != "unknown" ]; then
    if [ "$VPC_COUNT" -le 3 ] 2>/dev/null; then
      pass "VPCs in $PRIMARY_REGION: $VPC_COUNT (the default quota is 5)"
    else
      warn "VPCs in $PRIMARY_REGION: $VPC_COUNT. The default quota is 5 and this build needs 1 more."
    fi
  fi

  # --------------------------------------------------
  section "Cost warning"
  # --------------------------------------------------

  yellow "  This project creates billable resources that run continuously."
  yellow "  The largest items are NAT Gateways, a Multi-AZ RDS instance, a"
  yellow "  cross-region read replica and two load balancers."
  yellow ""
  yellow "  Rough order of magnitude, both regions deployed:"
  yellow "    200 to 300 USD per month if left running."
  yellow ""
  yellow "  To cut it down:"
  yellow "    single_nat_gateway = true   in both tfvars files"
  yellow "    db_multi_az        = false  in the primary tfvars"
  yellow "    dr_desired_capacity = 0     in the DR tfvars"
  yellow ""
  yellow "  Tear everything down when you are finished:"
  yellow "    bash scripts/cleanup/cleanup.sh"
fi

# --------------------------------------------------
section "Application source"
# --------------------------------------------------

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

if [ -f "$REPO_ROOT/application/app/server.js" ]; then
  pass "Application source found at application/app"
else
  fail "application/app/server.js is missing. Terraform uploads this to S3 for the AMI build."
fi

if [ -f "$REPO_ROOT/application/app/package.json" ]; then
  pass "application/app/package.json found"
else
  fail "application/app/package.json is missing"
fi

# --------------------------------------------------
echo
echo "========================================================"
printf ' %s passed, %s warnings, %s failures\n' "$PASS" "$WARN" "$FAIL"
echo "========================================================"

if [ "$FAIL" -gt 0 ]; then
  red "Fix the failures above before running terraform apply."
  exit 1
fi

if [ "$WARN" -gt 0 ]; then
  yellow "Ready to deploy, with warnings. Review them first."
else
  green "Ready to deploy."
fi

echo
echo "Next: bash scripts/deployment/deploy-primary.sh"
