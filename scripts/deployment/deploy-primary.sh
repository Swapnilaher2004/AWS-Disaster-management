#!/usr/bin/env bash
# --------------------------------------------------
# Deploy the Mumbai primary region.
#
#   bash scripts/deployment/deploy-primary.sh
#   bash scripts/deployment/deploy-primary.sh --plan      # plan only
#   bash scripts/deployment/deploy-primary.sh --auto      # no prompt
#
# Expect 20 to 30 minutes on a first run. Most of it is spent
# in three places, none of which can be hurried:
#   the golden AMI build wait   about 8 minutes
#   the AMI snapshot            about 3 minutes
#   the Multi-AZ RDS instance   about 12 minutes
# --------------------------------------------------

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
STACK_DIR="$REPO_ROOT/terraform/environments/primary"

AUTO_APPROVE=false
PLAN_ONLY=false

for arg in "$@"; do
  case "$arg" in
    --auto|--auto-approve) AUTO_APPROVE=true ;;
    --plan) PLAN_ONLY=true ;;
    -h|--help)
      sed -n '3,14p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) echo "Unknown argument: $arg" >&2; exit 1 ;;
  esac
done

echo "========================================================"
echo " ShopEase: deploying the Mumbai primary region"
echo "========================================================"

command -v terraform >/dev/null 2>&1 || { echo "terraform not found." >&2; exit 1; }
command -v aws >/dev/null 2>&1 || { echo "aws CLI not found." >&2; exit 1; }

aws sts get-caller-identity >/dev/null 2>&1 || {
  echo "AWS credentials are not working. Run: aws configure" >&2
  exit 1
}

# --------------------------------------------------
# terraform.tfvars
# --------------------------------------------------

if [ ! -f "$STACK_DIR/terraform.tfvars" ]; then
  echo
  echo "No terraform.tfvars found. Creating one from the example."
  cp "$STACK_DIR/terraform.tfvars.example" "$STACK_DIR/terraform.tfvars"
  echo "  created $STACK_DIR/terraform.tfvars"
else
  echo
  echo "Using the existing $STACK_DIR/terraform.tfvars."
fi

# Printed on every run, not only when the file is created. The
# settings worth changing are worth seeing again, and somebody
# who created the file by copying the example by hand would
# otherwise never be told about them.
echo
echo "  Every value in it is already a working default. Worth setting:"
echo "    notification_email  to receive CloudWatch alarms. Without it"
echo "                        the alarms exist but tell nobody."
echo "    admin_cidr          only if you want SSH as well as Session"
echo "                        Manager. Unset means no port 22 at all."
echo "    single_nat_gateway  true to cut the largest line on the bill,"
echo "                        at the cost of AZ-independent egress."

if grep -qE '^[[:space:]]*notification_email[[:space:]]*=[[:space:]]*null' "$STACK_DIR/terraform.tfvars" 2>/dev/null; then
  echo
  echo "  NOTE: notification_email is null, so no alarm email will be sent."
  echo "        Set it now if you want the monitoring to reach you, then"
  echo "        confirm the subscription from your inbox: an unconfirmed"
  echo "        SNS subscription delivers nothing and looks like working"
  echo "        monitoring."
fi

# --------------------------------------------------
echo
echo "--- terraform init ---"
# --------------------------------------------------

terraform -chdir="$STACK_DIR" init -input=false

echo
echo "--- terraform validate ---"
terraform -chdir="$STACK_DIR" validate

echo
echo "--- terraform plan ---"
terraform -chdir="$STACK_DIR" plan -input=false -out=tfplan

if [ "$PLAN_ONLY" = true ]; then
  echo
  echo "Plan written to $STACK_DIR/tfplan. Nothing was applied."
  exit 0
fi

if [ "$AUTO_APPROVE" = false ]; then
  echo
  echo "This creates billable AWS resources in ap-south-1 and ap-south-2."
  printf 'Apply this plan? (yes/no): '
  read -r CONFIRM
  if [ "$CONFIRM" != "yes" ]; then
    echo "Cancelled. The plan is still at $STACK_DIR/tfplan."
    exit 0
  fi
fi

# --------------------------------------------------
echo
echo "--- terraform apply ---"
echo "This takes 20 to 30 minutes. The long waits are the AMI"
echo "build and the Multi-AZ database, both expected."
# --------------------------------------------------

START_TIME="$(date -u +%s)"

terraform -chdir="$STACK_DIR" apply -input=false tfplan

END_TIME="$(date -u +%s)"
ELAPSED=$(( END_TIME - START_TIME ))

rm -f "$STACK_DIR/tfplan"

# --------------------------------------------------
echo
echo "========================================================"
echo " Primary region deployed in $(( ELAPSED / 60 ))m $(( ELAPSED % 60 ))s"
echo "========================================================"
# --------------------------------------------------

APP_URL="$(terraform -chdir="$STACK_DIR" output -raw application_url 2>/dev/null || echo "")"
TARGET_GROUP="$(terraform -chdir="$STACK_DIR" output -raw target_group_arn 2>/dev/null || echo "")"
REGION="$(terraform -chdir="$STACK_DIR" output -raw aws_account_id >/dev/null 2>&1 && echo "ap-south-1" || echo "ap-south-1")"

echo
echo "Record this for the README: environment rebuild time was"
echo "$(( ELAPSED / 60 )) minutes $(( ELAPSED % 60 )) seconds from an empty account."

if [ -n "$APP_URL" ]; then
  echo
  echo "Application: $APP_URL"
  echo
  echo "--- Waiting for the fleet to answer ---"

  for attempt in $(seq 1 40); do
    CODE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$APP_URL/health" 2>/dev/null || echo "000")"

    if [ "$CODE" = "200" ]; then
      echo "  The application is serving (HTTP 200 after ${attempt} attempt(s))."
      break
    fi

    if [ "$attempt" -eq 40 ]; then
      echo "  Still not answering after about 3 minutes (last status: $CODE)."
      echo "  Check target health:"
      echo "    aws elbv2 describe-target-health --target-group-arn $TARGET_GROUP --region $REGION"
      echo "  And the boot log on an instance, through Session Manager:"
      echo "    sudo tail -100 /var/log/shopease-boot.log"
    fi

    sleep 5
  done
fi

echo
terraform -chdir="$STACK_DIR" output -raw next_steps 2>/dev/null || true
echo
