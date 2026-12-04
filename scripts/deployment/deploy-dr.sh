#!/usr/bin/env bash
# --------------------------------------------------
# Deploy the Hyderabad DR region.
#
#   bash scripts/deployment/deploy-dr.sh
#   bash scripts/deployment/deploy-dr.sh --plan
#   bash scripts/deployment/deploy-dr.sh --auto
#
# Reads the primary stack's outputs and writes the DR
# terraform.tfvars from them, so the AMI ID, database ARN,
# replicated EFS ID and KMS key ARN are always the real current
# values and never a stale copy-paste.
#
# Then it feeds the DR outputs back into the primary tfvars and
# re-applies the primary stack, which is what turns on the DR
# health check, the Route 53 failover record and the replication
# lag alarm.
#
# Expect 20 to 30 minutes. The cross-region read replica is most
# of it.
# --------------------------------------------------

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PRIMARY_DIR="$REPO_ROOT/terraform/environments/primary"
DR_DIR="$REPO_ROOT/terraform/environments/dr"

AUTO_APPROVE=false
PLAN_ONLY=false
SKIP_PRIMARY_UPDATE=false

for arg in "$@"; do
  case "$arg" in
    --auto|--auto-approve) AUTO_APPROVE=true ;;
    --plan) PLAN_ONLY=true ;;
    --skip-primary-update) SKIP_PRIMARY_UPDATE=true ;;
    -h|--help)
      sed -n '3,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) echo "Unknown argument: $arg" >&2; exit 1 ;;
  esac
done

echo "========================================================"
echo " ShopEase: deploying the Hyderabad DR region"
echo "========================================================"

command -v terraform >/dev/null 2>&1 || { echo "terraform not found." >&2; exit 1; }
command -v aws >/dev/null 2>&1 || { echo "aws CLI not found." >&2; exit 1; }

# --------------------------------------------------
# The DR region must be enabled
# --------------------------------------------------

DR_REGION="${DR_REGION:-ap-south-2}"
PRIMARY_REGION="${PRIMARY_REGION:-ap-south-1}"

OPT_IN="$(aws ec2 describe-regions --all-regions --region "$PRIMARY_REGION" \
  --query "Regions[?RegionName=='$DR_REGION'].OptInStatus | [0]" --output text 2>/dev/null || echo "unknown")"

case "$OPT_IN" in
  opted-in|opt-in-not-required) echo "DR region $DR_REGION is enabled ($OPT_IN)." ;;
  *)
    echo "ERROR: the DR region $DR_REGION is not enabled (status: $OPT_IN)." >&2
    echo "Enable it and wait a few minutes:" >&2
    echo "  aws account enable-region --region-name $DR_REGION" >&2
    exit 1
    ;;
esac

# --------------------------------------------------
echo
echo "--- Reading the primary stack outputs ---"
# --------------------------------------------------

if [ ! -d "$PRIMARY_DIR/.terraform" ]; then
  echo "ERROR: the primary stack has not been initialised." >&2
  echo "Run: bash scripts/deployment/deploy-primary.sh" >&2
  exit 1
fi

read_primary_output() {
  terraform -chdir="$PRIMARY_DIR" output -raw "$1" 2>/dev/null || echo ""
}

GOLDEN_AMI_ID="$(read_primary_output golden_ami_id)"
DB_ARN="$(read_primary_output database_arn)"
INSTANCE_PROFILE="$(read_primary_output ec2_instance_profile)"
PRIMARY_ALB="$(read_primary_output alb_dns_name)"
REPLICA_KMS_KEY="$(read_primary_output kms_replica_key_arn)"
DB_SECRET_NAME="$(read_primary_output database_secret_name)"
DR_EFS_ID="$(read_primary_output dr_efs_id)"

# These come out of a JSON object, so jq is used when available
# and a grep fallback when it is not.
read_dr_input() {
  local key="$1"
  local json
  json="$(terraform -chdir="$PRIMARY_DIR" output -json dr_stack_inputs 2>/dev/null || echo '{}')"

  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$json" | jq -r --arg k "$key" '.[$k] // "" | if . == null then "" else . end'
  else
    printf '%s' "$json" | grep -o "\"$key\": *\"[^\"]*\"" | head -n 1 | cut -d'"' -f4
  fi
}

ARTIFACT_BUCKET="$(read_dr_input artifact_bucket)"
ARTIFACT_PREFIX="$(read_dr_input artifact_prefix)"
APP_VERSION="$(read_dr_input app_version)"
ASSETS_BUCKET="$(read_dr_input assets_bucket)"
UPLOADS_BUCKET="$(read_dr_input uploads_bucket)"
DB_NAME="$(read_dr_input db_name)"

if [ -z "$GOLDEN_AMI_ID" ] || [ -z "$DB_ARN" ] || [ -z "$INSTANCE_PROFILE" ]; then
  echo "ERROR: could not read the required outputs from the primary stack." >&2
  echo "       golden_ami_id        = '${GOLDEN_AMI_ID:-missing}'" >&2
  echo "       database_arn         = '${DB_ARN:-missing}'" >&2
  echo "       ec2_instance_profile = '${INSTANCE_PROFILE:-missing}'" >&2
  echo >&2
  echo "Apply the primary stack first: bash scripts/deployment/deploy-primary.sh" >&2
  exit 1
fi

echo "  golden AMI        $GOLDEN_AMI_ID"
echo "  database ARN      $DB_ARN"
echo "  instance profile  $INSTANCE_PROFILE"
echo "  credentials secret ${DB_SECRET_NAME:-not set}"
echo "  replica KMS key   ${REPLICA_KMS_KEY:-not set}"
echo "  replicated EFS    ${DR_EFS_ID:-not ready yet}"
echo "  artifact bucket   ${ARTIFACT_BUCKET:-not set}"

if [ -z "$DR_EFS_ID" ] || [ "$DR_EFS_ID" = "null" ]; then
  echo
  echo "NOTE: the replicated EFS ID is not available yet."
  echo "      EFS replication can take a few minutes to report its"
  echo "      destination file system. The DR stack will deploy"
  echo "      without the shared-uploads mount targets; rerun this"
  echo "      script later to add them."
  DR_EFS_ID=""
fi

# --------------------------------------------------
echo
echo "--- Writing the DR terraform.tfvars ---"
# --------------------------------------------------

if [ -f "$DR_DIR/terraform.tfvars" ]; then
  cp "$DR_DIR/terraform.tfvars" "$DR_DIR/terraform.tfvars.bak"
  echo "  previous file saved as terraform.tfvars.bak"
fi

cat > "$DR_DIR/terraform.tfvars" <<TFVARS
# --------------------------------------------------
# Generated by scripts/deployment/deploy-dr.sh
# $(date -u +%Y-%m-%dT%H:%M:%SZ)
#
# Do not edit the values under "from the primary outputs" by
# hand: rerun the script and they are refreshed from the live
# primary stack.
# --------------------------------------------------

project_name   = "shopease"
dr_region      = "$DR_REGION"
primary_region = "$PRIMARY_REGION"

vpc_cidr                = "10.20.0.0/16"
availability_zone_count = 2

public_subnet_cidrs   = ["10.20.1.0/24", "10.20.2.0/24"]
app_subnet_cidrs      = ["10.20.11.0/24", "10.20.12.0/24"]
database_subnet_cidrs = ["10.20.21.0/24", "10.20.22.0/24"]

enable_nat_gateways = true
single_nat_gateway  = true
enable_flow_logs    = true
enable_network_acls = true

admin_cidr = null

# Pilot light capacity. Set dr_desired_capacity to 0 for a cold
# standby that costs nothing to idle.
instance_type       = "t3.small"
dr_min_size         = 1
dr_max_size         = 4
dr_desired_capacity = 1

db_instance_class          = "db.t3.micro"
db_backup_retention_period = 7

# --- from the primary outputs ---
primary_golden_ami_id         = "$GOLDEN_AMI_ID"
primary_db_instance_arn       = "$DB_ARN"
primary_instance_profile_name = "$INSTANCE_PROFILE"
primary_alb_dns_name          = "$PRIMARY_ALB"
replicated_efs_id             = "$DR_EFS_ID"
replica_kms_key_arn           = "$REPLICA_KMS_KEY"
db_secret_name                = "${DB_SECRET_NAME:-shopease/database/credentials}"
db_name                       = "${DB_NAME:-shopease}"
artifact_bucket               = "$ARTIFACT_BUCKET"
artifact_prefix               = "${ARTIFACT_PREFIX:-application}"
app_version                   = "${APP_VERSION:-initial}"
assets_bucket                 = "$ASSETS_BUCKET"
uploads_bucket                = "$UPLOADS_BUCKET"
# --- end primary outputs ---

application_port = 3000
web_port         = 80

notification_email            = null
cloudwatch_log_retention_days = 30
enable_dr_monitoring          = true

common_tags = {
  Project     = "ShopEase"
  Environment = "DR"
  ManagedBy   = "Terraform"
  Owner       = "DevOps-Portfolio"
}
TFVARS

echo "  wrote $DR_DIR/terraform.tfvars"

# Carry the alarm email across from the primary tfvars, if set.
if [ -f "$PRIMARY_DIR/terraform.tfvars" ]; then
  EMAIL_LINE="$(grep -E '^[[:space:]]*notification_email[[:space:]]*=' "$PRIMARY_DIR/terraform.tfvars" | head -n 1 || true)"
  if [ -n "$EMAIL_LINE" ] && ! printf '%s' "$EMAIL_LINE" | grep -q 'null'; then
    EMAIL_VALUE="$(printf '%s' "$EMAIL_LINE" | cut -d'=' -f2- | tr -d ' "')"
    if [ -n "$EMAIL_VALUE" ]; then
      sed -i.sedbak "s|^notification_email            = null|notification_email            = \"$EMAIL_VALUE\"|" "$DR_DIR/terraform.tfvars"
      rm -f "$DR_DIR/terraform.tfvars.sedbak"
      echo "  carried notification_email across from the primary tfvars"
    fi
  fi
fi

# --------------------------------------------------
echo
echo "--- terraform init and plan ---"
# --------------------------------------------------

terraform -chdir="$DR_DIR" init -input=false
terraform -chdir="$DR_DIR" validate
terraform -chdir="$DR_DIR" plan -input=false -out=tfplan

if [ "$PLAN_ONLY" = true ]; then
  echo
  echo "Plan written to $DR_DIR/tfplan. Nothing was applied."
  exit 0
fi

if [ "$AUTO_APPROVE" = false ]; then
  echo
  echo "This creates billable resources in $DR_REGION, including a"
  echo "cross-region read replica that runs continuously."
  printf 'Apply this plan? (yes/no): '
  read -r CONFIRM
  [ "$CONFIRM" = "yes" ] || { echo "Cancelled."; exit 0; }
fi

echo
echo "--- terraform apply ---"
echo "The cross-region read replica takes most of the 20 to 30 minutes."

START_TIME="$(date -u +%s)"
terraform -chdir="$DR_DIR" apply -input=false tfplan
END_TIME="$(date -u +%s)"
ELAPSED=$(( END_TIME - START_TIME ))

rm -f "$DR_DIR/tfplan"

echo
echo "========================================================"
echo " DR region deployed in $(( ELAPSED / 60 ))m $(( ELAPSED % 60 ))s"
echo "========================================================"

# --------------------------------------------------
# Feed the DR outputs back into the primary stack
# --------------------------------------------------

DR_ALB="$(terraform -chdir="$DR_DIR" output -raw dr_alb_dns_name 2>/dev/null || echo "")"
DR_ALB_ZONE="$(terraform -chdir="$DR_DIR" output -raw dr_alb_zone_id 2>/dev/null || echo "")"
DR_DB_ID="$(terraform -chdir="$DR_DIR" output -raw dr_database_identifier 2>/dev/null || echo "")"
DR_ASG="$(terraform -chdir="$DR_DIR" output -raw dr_autoscaling_group_name 2>/dev/null || echo "")"

echo
echo "DR endpoint: http://$DR_ALB"

if [ "$SKIP_PRIMARY_UPDATE" = true ]; then
  echo
  echo "Skipping the primary stack update, as requested."
  echo "Set these in $PRIMARY_DIR/terraform.tfvars and re-apply:"
  echo "  dr_alb_dns_name  = \"$DR_ALB\""
  echo "  dr_alb_zone_id   = \"$DR_ALB_ZONE\""
  echo "  dr_db_identifier = \"$DR_DB_ID\""
  echo "  dr_asg_name      = \"$DR_ASG\""
  exit 0
fi

echo
echo "--- Updating the primary stack with the DR topology ---"
echo "This turns on the DR health check, the replication lag alarm"
echo "and, if a domain is configured, the Route 53 failover record."

PRIMARY_TFVARS="$PRIMARY_DIR/terraform.tfvars"
[ -f "$PRIMARY_TFVARS" ] || cp "$PRIMARY_DIR/terraform.tfvars.example" "$PRIMARY_TFVARS"

# Drop any previous generated block, then append a fresh one.
# Terraform uses the LAST definition of a variable in a file, so
# appending is enough to override the defaults above.
if grep -q '# --- DR topology, written by deploy-dr.sh ---' "$PRIMARY_TFVARS"; then
  sed -i.sedbak '/# --- DR topology, written by deploy-dr.sh ---/,$d' "$PRIMARY_TFVARS"
  rm -f "$PRIMARY_TFVARS.sedbak"
fi

cat >> "$PRIMARY_TFVARS" <<DRBLOCK

# --- DR topology, written by deploy-dr.sh ---
# $(date -u +%Y-%m-%dT%H:%M:%SZ)
# Terraform takes the last value defined for a variable, so
# these override anything set earlier in this file.
dr_alb_dns_name  = "$DR_ALB"
dr_alb_zone_id   = "$DR_ALB_ZONE"
dr_db_identifier = "$DR_DB_ID"
dr_asg_name      = "$DR_ASG"
DRBLOCK

echo "  updated $PRIMARY_TFVARS"

if [ "$AUTO_APPROVE" = false ]; then
  printf 'Re-apply the primary stack now? (yes/no): '
  read -r CONFIRM_PRIMARY
else
  CONFIRM_PRIMARY="yes"
fi

if [ "$CONFIRM_PRIMARY" = "yes" ]; then
  terraform -chdir="$PRIMARY_DIR" apply -input=false -auto-approve
  echo
  echo "The primary stack now knows about the DR region."
else
  echo
  echo "Skipped. Run this when you are ready:"
  echo "  terraform -chdir=terraform/environments/primary apply"
fi

echo
echo "========================================================"
echo " Both regions are deployed"
echo "========================================================"
echo
terraform -chdir="$DR_DIR" output -raw dr_status 2>/dev/null || true
echo
echo "Next: verify replication, then run the drill."
echo "  bash scripts/testing/replication-test.sh"
echo "  bash scripts/disaster-recovery/failover.sh"
