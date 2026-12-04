#!/usr/bin/env bash
# --------------------------------------------------
# ShopEase failback: Hyderabad back to Mumbai.
#
#   bash scripts/disaster-recovery/failback.sh --check
#   bash scripts/disaster-recovery/failback.sh
#
# Failback is harder than failover and that is worth being
# honest about. Failover promotes a replica that already holds
# the data. Failback has to move data that only exists in
# Hyderabad back to a Mumbai database that does not have it, and
# the promoted DR database cannot simply be demoted.
#
# The sequence this script walks through:
#
#   1. confirm Mumbai is actually healthy again
#   2. create a snapshot of the promoted DR database
#   3. copy that snapshot to Mumbai
#   4. restore it there as the new primary
#   5. re-establish replication Mumbai -> Hyderabad
#   6. move traffic back and scale DR down to a pilot light
#
# Steps 2 to 4 need a maintenance window with writes stopped,
# because anything written to Hyderabad after the snapshot is
# taken will not be in the restored Mumbai database. There is no
# way around that with asynchronous replication: the only
# question is whether you plan the gap or discover it.
#
# This script automates the safe parts and stops at each point
# that needs a human decision.
# --------------------------------------------------

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

PROJECT_NAME="${PROJECT_NAME:-shopease}"
PRIMARY_REGION="${PRIMARY_REGION:-ap-south-1}"
DR_REGION="${DR_REGION:-ap-south-2}"

CHECK_ONLY=false
for arg in "$@"; do
  case "$arg" in
    --check|--dry-run) CHECK_ONLY=true ;;
    -h|--help) sed -n '3,34p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown argument: $arg" >&2; exit 1 ;;
  esac
done

command -v aws >/dev/null 2>&1 || { echo "aws CLI not found." >&2; exit 1; }

stamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }
step() { printf '\n[%s] %s\n' "$(stamp)" "$1"; }

get_parameter() {
  aws ssm get-parameter --name "/$PROJECT_NAME/$1" --region "$2" \
    --query 'Parameter.Value' --output text 2>/dev/null || echo ""
}

echo "========================================================"
echo " ShopEase failback: Hyderabad to Mumbai"
echo "========================================================"

PRIMARY_DIR="$REPO_ROOT/terraform/environments/primary"
DR_DIR="$REPO_ROOT/terraform/environments/dr"

PRIMARY_ALB_DNS="${PRIMARY_ALB_DNS:-$(terraform -chdir="$PRIMARY_DIR" output -raw alb_dns_name 2>/dev/null || get_parameter primary/alb-dns-name "$PRIMARY_REGION")}"
PRIMARY_ASG_NAME="${PRIMARY_ASG_NAME:-$(terraform -chdir="$PRIMARY_DIR" output -raw autoscaling_group_name 2>/dev/null || get_parameter primary/asg-name "$PRIMARY_REGION")}"
PRIMARY_DB_IDENTIFIER="${PRIMARY_DB_IDENTIFIER:-$(terraform -chdir="$PRIMARY_DIR" output -raw database_identifier 2>/dev/null || get_parameter primary/db-identifier "$PRIMARY_REGION")}"

DR_ALB_DNS="${DR_ALB_DNS:-$(terraform -chdir="$DR_DIR" output -raw dr_alb_dns_name 2>/dev/null || echo "")}"
DR_ASG_NAME="${DR_ASG_NAME:-$(terraform -chdir="$DR_DIR" output -raw dr_autoscaling_group_name 2>/dev/null || echo "")}"
DR_DB_IDENTIFIER="${DR_DB_IDENTIFIER:-$(terraform -chdir="$DR_DIR" output -raw dr_database_identifier 2>/dev/null || echo "")}"

echo
echo "  Mumbai endpoint    ${PRIMARY_ALB_DNS:-unknown}"
echo "  Mumbai fleet       ${PRIMARY_ASG_NAME:-unknown}"
echo "  Mumbai database    ${PRIMARY_DB_IDENTIFIER:-unknown}"
echo "  Hyderabad endpoint ${DR_ALB_DNS:-unknown}"
echo "  Hyderabad database ${DR_DB_IDENTIFIER:-unknown}"

# --------------------------------------------------
step "Readiness check"
# --------------------------------------------------

READY=true

check() {
  local label="$1" ok="$2" detail="${3:-}"
  if [ "$ok" = true ]; then
    printf '  PASS  %s\n' "$label"
  else
    printf '  FAIL  %s\n' "$label"
    [ -n "$detail" ] && printf '        %s\n' "$detail"
    READY=false
  fi
}

# Is Mumbai actually back?
if [ -n "$PRIMARY_ALB_DNS" ]; then
  CODE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://$PRIMARY_ALB_DNS/health" 2>/dev/null || echo "000")"
  check "The Mumbai endpoint answers (HTTP $CODE)" "$([ "$CODE" = "200" ] && echo true || echo false)" \
    "Rebuild the primary region before failing back: bash scripts/deployment/deploy-primary.sh"
else
  check "The Mumbai endpoint is known" false "Could not read alb_dns_name from the primary stack"
fi

# Is the Mumbai database healthy?
if [ -n "$PRIMARY_DB_IDENTIFIER" ]; then
  DB_STATUS="$(aws rds describe-db-instances \
    --db-instance-identifier "$PRIMARY_DB_IDENTIFIER" --region "$PRIMARY_REGION" \
    --query 'DBInstances[0].DBInstanceStatus' --output text 2>/dev/null || echo "missing")"
  check "The Mumbai database is available (status: $DB_STATUS)" \
    "$([ "$DB_STATUS" = "available" ] && echo true || echo false)"
else
  check "The Mumbai database is known" false
fi

# Is the DR database currently the live one?
if [ -n "$DR_DB_IDENTIFIER" ]; then
  DR_SOURCE="$(aws rds describe-db-instances \
    --db-instance-identifier "$DR_DB_IDENTIFIER" --region "$DR_REGION" \
    --query 'DBInstances[0].ReadReplicaSourceDBInstanceIdentifier' --output text 2>/dev/null || echo "missing")"

  if [ "$DR_SOURCE" = "None" ] || [ -z "$DR_SOURCE" ]; then
    printf '  INFO  The Hyderabad database is standalone, so a failover did happen.\n'
  else
    printf '  INFO  The Hyderabad database is still a replica of %s.\n' "$DR_SOURCE"
    printf '        No failover is in effect, so there is nothing to fail back.\n'
  fi
fi

# How much data is only in Hyderabad?
DR_LAST_ORDER="unknown"
PRIMARY_LAST_ORDER="unknown"

if [ -n "$DR_ALB_DNS" ]; then
  DR_JSON="$(curl -s --max-time 10 "http://$DR_ALB_DNS/api/orders/stats" 2>/dev/null || echo "")"
  DR_LAST_ORDER="$(printf '%s' "$DR_JSON" | grep -o '"highestOrderId":[0-9]*' | cut -d: -f2)"
  [ -z "$DR_LAST_ORDER" ] && DR_LAST_ORDER="unknown"
fi

if [ -n "$PRIMARY_ALB_DNS" ]; then
  PRIMARY_JSON="$(curl -s --max-time 10 "http://$PRIMARY_ALB_DNS/api/orders/stats" 2>/dev/null || echo "")"
  PRIMARY_LAST_ORDER="$(printf '%s' "$PRIMARY_JSON" | grep -o '"highestOrderId":[0-9]*' | cut -d: -f2)"
  [ -z "$PRIMARY_LAST_ORDER" ] && PRIMARY_LAST_ORDER="unknown"
fi

echo
printf '  Highest order ID in Hyderabad: %s\n' "$DR_LAST_ORDER"
printf '  Highest order ID in Mumbai:    %s\n' "$PRIMARY_LAST_ORDER"

if [ "$DR_LAST_ORDER" != "unknown" ] && [ "$PRIMARY_LAST_ORDER" != "unknown" ]; then
  if [ "$DR_LAST_ORDER" -gt "$PRIMARY_LAST_ORDER" ] 2>/dev/null; then
    echo
    echo "  Hyderabad holds $(( DR_LAST_ORDER - PRIMARY_LAST_ORDER )) orders that Mumbai does not."
    echo "  Those orders are the reason failback needs a snapshot restore"
    echo "  rather than just moving traffic back."
  fi
fi

if [ "$CHECK_ONLY" = true ]; then
  echo
  echo "--- CHECK ONLY: stopping here. Nothing was changed. ---"
  [ "$READY" = true ] && echo "Mumbai looks ready to take traffic back." \
    || echo "Mumbai is NOT ready. Fix the failures above first."
  exit 0
fi

if [ "$READY" != true ]; then
  echo
  echo "ERROR: Mumbai is not ready to take traffic back." >&2
  echo "       Fix the failures above, or rerun with --check to re-test." >&2
  exit 1
fi

# --------------------------------------------------
step "Plan"
# --------------------------------------------------

cat <<PLAN
  The data in Hyderabad has to reach Mumbai before traffic moves
  back. That means a short write outage. The steps are:

    1.  Stop writes to Hyderabad.
    2.  Snapshot the Hyderabad database.
    3.  Copy the snapshot to Mumbai.
    4.  Restore it in Mumbai as the new primary.
    5.  Re-point the Mumbai fleet at the restored database.
    6.  Re-create the Hyderabad replica from Mumbai.
    7.  Move traffic back and scale Hyderabad down.

  Steps 2 to 4 are slow: a cross-region snapshot copy of even a
  small database takes 10 to 20 minutes.

  This script performs steps 1 to 3 and then stops, because
  step 4 replaces the Mumbai database and is not something a
  script should decide to do on its own.
PLAN

echo
printf "Type 'failback' to begin, or anything else to stop: "
read -r CONFIRM
[ "$CONFIRM" = "failback" ] || { echo "Cancelled."; exit 0; }

# --------------------------------------------------
step "Step 1: stopping writes to Hyderabad"
# --------------------------------------------------

if [ -n "$DR_ASG_NAME" ]; then
  echo "  Scaling the Hyderabad fleet to zero so nothing writes during the snapshot."

  aws autoscaling update-auto-scaling-group \
    --auto-scaling-group-name "$DR_ASG_NAME" \
    --min-size 0 --desired-capacity 0 \
    --region "$DR_REGION" --no-cli-pager \
    && echo "  Hyderabad fleet scaled to zero." \
    || echo "  WARN: could not scale the Hyderabad fleet down."

  echo "  Waiting 30 seconds for in-flight requests to finish."
  sleep 30
fi

# --------------------------------------------------
step "Step 2: snapshotting the Hyderabad database"
# --------------------------------------------------

SNAPSHOT_ID="${PROJECT_NAME}-failback-$(date -u +%Y%m%d%H%M%S)"

aws rds create-db-snapshot \
  --db-instance-identifier "$DR_DB_IDENTIFIER" \
  --db-snapshot-identifier "$SNAPSHOT_ID" \
  --region "$DR_REGION" --no-cli-pager >/dev/null || {
    echo "ERROR: could not create the snapshot." >&2
    exit 1
  }

echo "  Snapshot requested: $SNAPSHOT_ID"
echo "  Waiting for it to complete. This usually takes 5 to 15 minutes."

aws rds wait db-snapshot-available \
  --db-snapshot-identifier "$SNAPSHOT_ID" \
  --region "$DR_REGION" || echo "  WARN: the wait timed out. Check the snapshot state."

echo "  Snapshot complete."

# --------------------------------------------------
step "Step 3: copying the snapshot to Mumbai"
# --------------------------------------------------

SOURCE_SNAPSHOT_ARN="$(aws rds describe-db-snapshots \
  --db-snapshot-identifier "$SNAPSHOT_ID" --region "$DR_REGION" \
  --query 'DBSnapshots[0].DBSnapshotArn' --output text 2>/dev/null || echo "")"

PRIMARY_KMS_KEY="$(terraform -chdir="$PRIMARY_DIR" output -raw kms_key_arn 2>/dev/null || echo "")"

COPY_SNAPSHOT_ID="${SNAPSHOT_ID}-mumbai"

if [ -z "$SOURCE_SNAPSHOT_ARN" ]; then
  echo "ERROR: could not resolve the snapshot ARN." >&2
  exit 1
fi

COPY_ARGS=(
  --source-db-snapshot-identifier "$SOURCE_SNAPSHOT_ARN"
  --target-db-snapshot-identifier "$COPY_SNAPSHOT_ID"
  --source-region "$DR_REGION"
  --region "$PRIMARY_REGION"
  --no-cli-pager
)

# A cross-region copy of an encrypted snapshot must be
# re-encrypted with a key that exists in the destination region.
[ -n "$PRIMARY_KMS_KEY" ] && COPY_ARGS+=(--kms-key-id "$PRIMARY_KMS_KEY")

aws rds copy-db-snapshot "${COPY_ARGS[@]}" >/dev/null || {
  echo "ERROR: could not start the cross-region snapshot copy." >&2
  exit 1
}

echo "  Copy requested: $COPY_SNAPSHOT_ID in $PRIMARY_REGION"
echo "  Waiting for it to complete. A cross-region copy takes 10 to 20 minutes."

aws rds wait db-snapshot-available \
  --db-snapshot-identifier "$COPY_SNAPSHOT_ID" \
  --region "$PRIMARY_REGION" || echo "  WARN: the wait timed out. Check the copy state."

echo "  The snapshot is now available in Mumbai."

# --------------------------------------------------
step "Stopping here. The remaining steps replace the Mumbai database."
# --------------------------------------------------

cat <<REMAINING

  The Hyderabad data is now in Mumbai as snapshot:
    $COPY_SNAPSHOT_ID

  What remains is deliberately manual, because it destroys the
  current Mumbai database.

  Step 4. Restore the snapshot in Mumbai.

    Restoring under a NEW identifier is safer than replacing the
    existing one, because the old database stays available if
    something goes wrong:

      aws rds restore-db-instance-from-db-snapshot \\
        --db-instance-identifier ${PRIMARY_DB_IDENTIFIER}-restored \\
        --db-snapshot-identifier $COPY_SNAPSHOT_ID \\
        --db-subnet-group-name $(terraform -chdir="$PRIMARY_DIR" output -raw database_identifier >/dev/null 2>&1 && echo "${PROJECT_NAME}-db-subnet-group" || echo "<db-subnet-group>") \\
        --multi-az \\
        --no-publicly-accessible \\
        --region $PRIMARY_REGION

  Step 5. Point the Mumbai fleet at the restored database.

    Update the credentials secret so its host is the restored
    endpoint, then refresh the fleet:

      aws secretsmanager update-secret --secret-id ${PROJECT_NAME}/database/credentials \\
        --secret-string '<same JSON, host replaced>' --region $PRIMARY_REGION

      aws autoscaling start-instance-refresh \\
        --auto-scaling-group-name $PRIMARY_ASG_NAME --region $PRIMARY_REGION

  Step 6. Re-create the Hyderabad replica, now following Mumbai.

    The old Hyderabad database is standalone and has served its
    purpose. Delete it and let Terraform build a fresh replica:

      aws rds delete-db-instance --db-instance-identifier $DR_DB_IDENTIFIER \\
        --skip-final-snapshot --region $DR_REGION

      bash scripts/deployment/deploy-dr.sh

  Step 7. Move traffic back and return Hyderabad to a pilot light.

      aws ssm put-parameter --name /${PROJECT_NAME}/active-region \\
        --value $PRIMARY_REGION --type String --overwrite --region $PRIMARY_REGION

      aws autoscaling update-auto-scaling-group \\
        --auto-scaling-group-name $DR_ASG_NAME \\
        --min-size 1 --desired-capacity 1 --region $DR_REGION

  Verify before declaring failback complete:

      bash scripts/disaster-recovery/health-check.sh
      bash scripts/testing/replication-test.sh

REMAINING

echo "========================================================"
echo " Failback preparation complete"
echo "========================================================"
echo " Snapshot in Mumbai: $COPY_SNAPSHOT_ID"
echo
echo " Hyderabad is scaled to zero, so nothing is serving right"
echo " now. Finish the steps above, or scale it back up if you"
echo " need to abandon the failback:"
echo "   aws autoscaling update-auto-scaling-group \\"
echo "     --auto-scaling-group-name $DR_ASG_NAME \\"
echo "     --min-size 1 --desired-capacity 2 --region $DR_REGION"
