#!/usr/bin/env bash
# --------------------------------------------------
# ShopEase failover: Mumbai to Hyderabad.
#
#   bash scripts/disaster-recovery/failover.sh
#   bash scripts/disaster-recovery/failover.sh --dry-run
#
# Reads the topology from SSM Parameter Store, which the
# disaster-recovery Terraform module publishes, so nothing has
# to be passed in by hand.
#
# Times every phase and writes a report to
# docs/disaster-recovery/, which is where the measured RTO and
# RPO numbers for the README come from.
#
# IRREVERSIBLE: promoting a read replica cannot be undone. The
# promoted instance becomes a standalone database and can never
# go back to following the old primary. Failback means
# replicating in the opposite direction, which is what
# failback.sh sets up.
# --------------------------------------------------

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REPORT_DIR="$REPO_ROOT/docs/disaster-recovery"

PROJECT_NAME="${PROJECT_NAME:-shopease}"
PRIMARY_REGION="${PRIMARY_REGION:-ap-south-1}"
DR_REGION="${DR_REGION:-ap-south-2}"

DRY_RUN=false
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=true ;;
    -h|--help) sed -n '3,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown argument: $arg" >&2; exit 1 ;;
  esac
done

command -v aws >/dev/null 2>&1 || { echo "aws CLI not found." >&2; exit 1; }

# --------------------------------------------------
# Timing helpers
# --------------------------------------------------

T0=0
declare -a PHASE_NAMES=()
declare -a PHASE_SECONDS=()

now() { date -u +%s; }
stamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }

mark_phase() {
  local name="$1" start="$2"
  local elapsed=$(( $(now) - start ))
  PHASE_NAMES+=("$name")
  PHASE_SECONDS+=("$elapsed")
  printf '      took %dm %02ds\n' $(( elapsed / 60 )) $(( elapsed % 60 ))
}

step() { printf '\n[%s] %s\n' "$(stamp)" "$1"; }

# --------------------------------------------------
# Read the published topology
# --------------------------------------------------

get_parameter() {
  aws ssm get-parameter --name "/$PROJECT_NAME/$1" --region "$PRIMARY_REGION" \
    --query 'Parameter.Value' --output text 2>/dev/null || echo ""
}

echo "========================================================"
echo " ShopEase disaster recovery failover"
echo "========================================================"
echo
echo "Reading the topology from SSM Parameter Store in $PRIMARY_REGION."

DR_DB_IDENTIFIER="${DR_DB_IDENTIFIER:-$(get_parameter dr/db-identifier)}"
DR_ASG_NAME="${DR_ASG_NAME:-$(get_parameter dr/asg-name)}"
DR_ALB_DNS="${DR_ALB_DNS:-$(get_parameter dr/alb-dns-name)}"
DR_EFS_ID="${DR_EFS_ID:-$(get_parameter dr/efs-id)}"
PRIMARY_ALB_DNS="${PRIMARY_ALB_DNS:-$(get_parameter primary/alb-dns-name)}"
PRIMARY_EFS_ID="${PRIMARY_EFS_ID:-$(get_parameter primary/efs-id)}"
PRIMARY_ASG_NAME="${PRIMARY_ASG_NAME:-$(get_parameter primary/asg-name)}"
RTO_TARGET="${RTO_TARGET:-$(get_parameter targets/rto-minutes)}"
RPO_TARGET="${RPO_TARGET:-$(get_parameter targets/rpo-seconds)}"

# Fall back to the DR Terraform outputs if SSM is unreachable,
# which it will be if the whole primary region is down. That is
# the realistic case, so the fallback matters.
if [ -z "$DR_DB_IDENTIFIER" ] || [ "$DR_DB_IDENTIFIER" = "pending" ]; then
  echo "  SSM did not return the DR topology. Falling back to the DR Terraform outputs."
  DR_DIR="$REPO_ROOT/terraform/environments/dr"
  DR_DB_IDENTIFIER="$(terraform -chdir="$DR_DIR" output -raw dr_database_identifier 2>/dev/null || echo "")"
  DR_ASG_NAME="$(terraform -chdir="$DR_DIR" output -raw dr_autoscaling_group_name 2>/dev/null || echo "")"
  DR_ALB_DNS="$(terraform -chdir="$DR_DIR" output -raw dr_alb_dns_name 2>/dev/null || echo "")"
fi

if [ -z "$DR_DB_IDENTIFIER" ] || [ -z "$DR_ASG_NAME" ] || [ -z "$DR_ALB_DNS" ]; then
  echo >&2
  echo "ERROR: the DR topology could not be determined." >&2
  echo "       dr/db-identifier = '${DR_DB_IDENTIFIER:-empty}'" >&2
  echo "       dr/asg-name      = '${DR_ASG_NAME:-empty}'" >&2
  echo "       dr/alb-dns-name  = '${DR_ALB_DNS:-empty}'" >&2
  echo >&2
  echo "Deploy the DR region first: bash scripts/deployment/deploy-dr.sh" >&2
  exit 1
fi

echo
echo "  DR database   $DR_DB_IDENTIFIER"
echo "  DR fleet      $DR_ASG_NAME"
echo "  DR endpoint   http://$DR_ALB_DNS"
echo "  DR shared FS  ${DR_EFS_ID:-not configured}"
echo "  Targets       RTO ${RTO_TARGET:-30} minutes, RPO ${RPO_TARGET:-300} seconds"

# --------------------------------------------------
# Capture the pre-failover state, for the RPO measurement
# --------------------------------------------------

step "Capturing the pre-failover state"

PRIMARY_LAST_ORDER="unknown"
PRIMARY_REACHABLE="no"

if [ -n "$PRIMARY_ALB_DNS" ] && [ "$PRIMARY_ALB_DNS" != "pending" ]; then
  PRIMARY_STATS="$(curl -s --max-time 10 "http://$PRIMARY_ALB_DNS/api/orders/stats" 2>/dev/null || echo "")"

  if [ -n "$PRIMARY_STATS" ]; then
    PRIMARY_REACHABLE="yes"
    if command -v jq >/dev/null 2>&1; then
      PRIMARY_LAST_ORDER="$(printf '%s' "$PRIMARY_STATS" | jq -r '.highestOrderId // "unknown"')"
    else
      PRIMARY_LAST_ORDER="$(printf '%s' "$PRIMARY_STATS" | grep -o '"highestOrderId":[0-9]*' | cut -d: -f2)"
    fi
    echo "      The primary is still reachable. Highest order ID: $PRIMARY_LAST_ORDER"
    echo "      In a real outage it would not answer, which is the point of the comparison below."
  else
    echo "      The primary is not answering, which is consistent with a real outage."
  fi
fi

# Replica lag at the moment of failover IS the RPO. Anything the
# replica had not received is the data this failover loses.
REPLICA_LAG="$(aws cloudwatch get-metric-statistics \
  --namespace AWS/RDS \
  --metric-name ReplicaLag \
  --dimensions "Name=DBInstanceIdentifier,Value=$DR_DB_IDENTIFIER" \
  --start-time "$(date -u -d '-10 minutes' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-10M +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(stamp)" \
  --period 60 --statistics Maximum \
  --region "$DR_REGION" \
  --query 'sort_by(Datapoints,&Timestamp)[-1].Maximum' \
  --output text 2>/dev/null || echo "None")"

[ "$REPLICA_LAG" = "None" ] && REPLICA_LAG="unknown"
echo "      Replica lag before promotion: ${REPLICA_LAG} seconds (this is the RPO)"

DR_LAST_ORDER_BEFORE="unknown"
DR_STATS="$(curl -s --max-time 10 "http://$DR_ALB_DNS/api/orders/stats" 2>/dev/null || echo "")"
if [ -n "$DR_STATS" ]; then
  if command -v jq >/dev/null 2>&1; then
    DR_LAST_ORDER_BEFORE="$(printf '%s' "$DR_STATS" | jq -r '.highestOrderId // "unknown"')"
  else
    DR_LAST_ORDER_BEFORE="$(printf '%s' "$DR_STATS" | grep -o '"highestOrderId":[0-9]*' | cut -d: -f2)"
  fi
  echo "      Highest order ID already in the DR region: $DR_LAST_ORDER_BEFORE"
fi

# --------------------------------------------------
# Confirm
# --------------------------------------------------

if [ "$DRY_RUN" = true ]; then
  echo
  echo "--- DRY RUN: stopping here. Nothing was changed. ---"
  echo
  echo "A real run would:"
  echo "  1. promote $DR_DB_IDENTIFIER to a standalone database"
  echo "  2. make the replicated EFS share writable"
  echo "  3. scale $DR_ASG_NAME out and point it at the promoted database"
  echo "  4. wait for the DR targets to pass their health check"
  echo "  5. record the active region in SSM"
  exit 0
fi

echo
echo "--------------------------------------------------------"
echo " This promotes the DR database and cannot be undone."
echo " A promoted replica can never follow the old primary again."
echo "--------------------------------------------------------"
printf "Type 'failover' to proceed: "
read -r CONFIRM

if [ "$CONFIRM" != "failover" ]; then
  echo "Cancelled. Nothing was changed."
  exit 0
fi

T0="$(now)"
FAILOVER_START_STAMP="$(stamp)"

echo
echo "========================================================"
echo " Failover started at $FAILOVER_START_STAMP"
echo " T0 for the RTO measurement"
echo "========================================================"

# --------------------------------------------------
step "Phase 1 of 5: promoting the read replica"
# --------------------------------------------------

PHASE_START="$(now)"

if aws rds promote-read-replica \
  --db-instance-identifier "$DR_DB_IDENTIFIER" \
  --backup-retention-period 7 \
  --region "$DR_REGION" --no-cli-pager >/dev/null 2>&1; then
  echo "      Promotion requested."
else
  # Already standalone is not a failure: a retried failover
  # should still complete the remaining phases.
  REPLICA_SOURCE="$(aws rds describe-db-instances \
    --db-instance-identifier "$DR_DB_IDENTIFIER" --region "$DR_REGION" \
    --query 'DBInstances[0].ReadReplicaSourceDBInstanceIdentifier' --output text 2>/dev/null || echo "None")"

  if [ "$REPLICA_SOURCE" = "None" ] || [ -z "$REPLICA_SOURCE" ]; then
    echo "      Already a standalone database. Continuing."
  else
    echo "ERROR: promotion failed and the instance is still a replica." >&2
    exit 1
  fi
fi

echo "      Waiting for the database to come back as available."
aws rds wait db-instance-available \
  --db-instance-identifier "$DR_DB_IDENTIFIER" \
  --region "$DR_REGION" 2>/dev/null || echo "      WARN: the wait timed out; checking state directly."

DB_STATUS="$(aws rds describe-db-instances \
  --db-instance-identifier "$DR_DB_IDENTIFIER" --region "$DR_REGION" \
  --query 'DBInstances[0].DBInstanceStatus' --output text 2>/dev/null || echo "unknown")"
echo "      Database status: $DB_STATUS"

PROMOTED_ENDPOINT="$(aws rds describe-db-instances \
  --db-instance-identifier "$DR_DB_IDENTIFIER" --region "$DR_REGION" \
  --query 'DBInstances[0].Endpoint.Address' --output text 2>/dev/null || echo "")"
echo "      Writable endpoint: $PROMOTED_ENDPOINT"

mark_phase "Promote the read replica" "$PHASE_START"

# --------------------------------------------------
step "Phase 2 of 5: making shared storage writable"
# --------------------------------------------------

PHASE_START="$(now)"

if [ -n "$DR_EFS_ID" ] && [ "$DR_EFS_ID" != "pending" ] && [ -n "$PRIMARY_EFS_ID" ] && [ "$PRIMARY_EFS_ID" != "pending" ]; then
  # The replication destination is read-only while replication
  # exists. Deleting the configuration is what releases it, and
  # it also stops any further data flowing from Mumbai.
  if aws efs delete-replication-configuration \
    --source-file-system-id "$PRIMARY_EFS_ID" \
    --region "$PRIMARY_REGION" >/dev/null 2>&1; then
    echo "      Replication configuration deleted. The DR share is now writable."
  else
    echo "      Could not delete the replication configuration from $PRIMARY_REGION."
    echo "      That is expected if the primary region is unreachable."
    echo "      Delete it from the destination side instead:"
    echo "        aws efs delete-replication-configuration --source-file-system-id $PRIMARY_EFS_ID --region $PRIMARY_REGION"
    echo "      The share stays readable meanwhile, so the application still serves."
  fi
else
  echo "      No EFS replication configured, so nothing to release."
fi

mark_phase "Release shared storage" "$PHASE_START"

# --------------------------------------------------
step "Phase 3 of 5: pointing the DR fleet at the promoted database"
# --------------------------------------------------

PHASE_START="$(now)"

# The DR launch template already sets DB_HOST to this endpoint,
# because the replica endpoint does not change on promotion.
# Writes simply start succeeding. Recording it in SSM gives the
# application and the operator one authoritative answer about
# which database is live.
if [ -n "$PROMOTED_ENDPOINT" ]; then
  aws ssm put-parameter \
    --name "/$PROJECT_NAME/active-database-endpoint" \
    --value "$PROMOTED_ENDPOINT" \
    --type String --overwrite \
    --region "$DR_REGION" >/dev/null 2>&1 \
    && echo "      Recorded the active database endpoint in SSM ($DR_REGION)." \
    || echo "      Could not write the endpoint to SSM. Not fatal."
fi

echo "      The DR launch template already targets $PROMOTED_ENDPOINT,"
echo "      so the fleet starts accepting writes as soon as promotion finishes."

mark_phase "Repoint the application" "$PHASE_START"

# --------------------------------------------------
step "Phase 4 of 5: scaling the DR fleet out"
# --------------------------------------------------

PHASE_START="$(now)"

CURRENT_MAX="$(aws autoscaling describe-auto-scaling-groups \
  --auto-scaling-group-names "$DR_ASG_NAME" --region "$DR_REGION" \
  --query 'AutoScalingGroups[0].MaxSize' --output text 2>/dev/null || echo "4")"

TARGET_CAPACITY="${TARGET_CAPACITY:-2}"
[ "${CURRENT_MAX:-4}" -lt "$TARGET_CAPACITY" ] 2>/dev/null && TARGET_CAPACITY="$CURRENT_MAX"

aws autoscaling update-auto-scaling-group \
  --auto-scaling-group-name "$DR_ASG_NAME" \
  --min-size 2 \
  --desired-capacity "$TARGET_CAPACITY" \
  --region "$DR_REGION" --no-cli-pager \
  && echo "      Requested $TARGET_CAPACITY instances (minimum raised to 2)." \
  || echo "      WARN: could not update the Auto Scaling Group."

# Replacing the running instances makes them re-read their
# configuration against the now-writable database.
aws autoscaling start-instance-refresh \
  --auto-scaling-group-name "$DR_ASG_NAME" \
  --preferences '{"MinHealthyPercentage":50,"InstanceWarmup":120}' \
  --region "$DR_REGION" --no-cli-pager >/dev/null 2>&1 \
  && echo "      Started a rolling instance refresh." \
  || echo "      Instance refresh not started. The existing instances keep serving."

mark_phase "Scale out the DR fleet" "$PHASE_START"

# --------------------------------------------------
step "Phase 5 of 5: waiting for the DR region to serve"
# --------------------------------------------------

PHASE_START="$(now)"

SERVING=false
WRITABLE=false

for attempt in $(seq 1 60); do
  CODE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://$DR_ALB_DNS/health" 2>/dev/null || echo "000")"

  if [ "$CODE" = "200" ]; then
    if [ "$SERVING" = false ]; then
      SERVING=true
      echo "      The DR endpoint is answering (HTTP 200)."
    fi

    # Serving is not the same as recovered: the application must
    # also be able to write, which is what promotion was for.
    INFO="$(curl -s --max-time 5 "http://$DR_ALB_DNS/api/info" 2>/dev/null || echo "")"

    if printf '%s' "$INFO" | grep -q '"acceptsWrites":true'; then
      WRITABLE=true
      echo "      The DR region is accepting writes. Recovery is complete."
      break
    fi

    [ $(( attempt % 4 )) -eq 0 ] && echo "      Serving, waiting for writes to be accepted (attempt $attempt)."
  else
    [ $(( attempt % 4 )) -eq 0 ] && echo "      Waiting for the DR endpoint (status $CODE, attempt $attempt)."
  fi

  sleep 5
done

mark_phase "Wait for the DR region to serve writes" "$PHASE_START"

RTO_SECONDS=$(( $(now) - T0 ))
FAILOVER_END_STAMP="$(stamp)"

# --------------------------------------------------
# Record the active region
# --------------------------------------------------

aws ssm put-parameter \
  --name "/$PROJECT_NAME/active-region" \
  --value "$DR_REGION" \
  --type String --overwrite \
  --region "$PRIMARY_REGION" >/dev/null 2>&1 \
  && echo "      Active region recorded as $DR_REGION." \
  || echo "      Could not update the active-region parameter, which is expected if Mumbai is down."

# --------------------------------------------------
# Measure the real RPO
# --------------------------------------------------

step "Measuring the data loss window"

DR_LAST_ORDER_AFTER="unknown"
DR_STATS_AFTER="$(curl -s --max-time 10 "http://$DR_ALB_DNS/api/orders/stats" 2>/dev/null || echo "")"

if [ -n "$DR_STATS_AFTER" ]; then
  if command -v jq >/dev/null 2>&1; then
    DR_LAST_ORDER_AFTER="$(printf '%s' "$DR_STATS_AFTER" | jq -r '.highestOrderId // "unknown"')"
  else
    DR_LAST_ORDER_AFTER="$(printf '%s' "$DR_STATS_AFTER" | grep -o '"highestOrderId":[0-9]*' | cut -d: -f2)"
  fi
fi

ORDERS_LOST="not measurable"
if [ "$PRIMARY_LAST_ORDER" != "unknown" ] && [ "$DR_LAST_ORDER_AFTER" != "unknown" ]; then
  ORDERS_LOST=$(( PRIMARY_LAST_ORDER - DR_LAST_ORDER_AFTER ))
  [ "$ORDERS_LOST" -lt 0 ] && ORDERS_LOST=0
fi

echo "      Highest order ID in the primary before failover: $PRIMARY_LAST_ORDER"
echo "      Highest order ID in DR after failover:           $DR_LAST_ORDER_AFTER"
echo "      Orders lost:                                     $ORDERS_LOST"

# --------------------------------------------------
# Report
# --------------------------------------------------

mkdir -p "$REPORT_DIR"
REPORT_FILE="$REPORT_DIR/failover-run-$(date -u +%Y%m%d-%H%M%S).md"

{
  echo "# ShopEase failover drill"
  echo
  echo "Generated by \`scripts/disaster-recovery/failover.sh\`."
  echo
  echo "## Result"
  echo
  echo "| Measure | Value |"
  echo "|---|---|"
  printf '| Failover time (RTO) | **%dm %02ds** (%d seconds) |\n' $(( RTO_SECONDS / 60 )) $(( RTO_SECONDS % 60 )) "$RTO_SECONDS"
  echo "| RTO target | ${RTO_TARGET:-30} minutes |"
  echo "| Replica lag at promotion (RPO) | **${REPLICA_LAG} seconds** |"
  echo "| RPO target | ${RPO_TARGET:-300} seconds |"
  echo "| Orders lost | ${ORDERS_LOST} |"
  echo "| DR serving traffic | $([ "$SERVING" = true ] && echo yes || echo 'no, investigate') |"
  echo "| DR accepting writes | $([ "$WRITABLE" = true ] && echo yes || echo 'no, investigate') |"
  echo
  echo "## Timeline"
  echo
  echo "| Event | Time (UTC) |"
  echo "|---|---|"
  echo "| Failover started (T0) | $FAILOVER_START_STAMP |"
  echo "| DR serving writes | $FAILOVER_END_STAMP |"
  echo
  echo "## Where the time went"
  echo
  echo "| Phase | Duration |"
  echo "|---|---|"
  for index in "${!PHASE_NAMES[@]}"; do
    printf '| %s | %dm %02ds |\n' "${PHASE_NAMES[$index]}" \
      $(( PHASE_SECONDS[index] / 60 )) $(( PHASE_SECONDS[index] % 60 ))
  done
  echo
  echo "## Environment"
  echo
  echo "| Item | Value |"
  echo "|---|---|"
  echo "| Primary region | $PRIMARY_REGION |"
  echo "| DR region | $DR_REGION |"
  echo "| Primary reachable at T0 | $PRIMARY_REACHABLE |"
  echo "| DR database | $DR_DB_IDENTIFIER |"
  echo "| Promoted endpoint | ${PROMOTED_ENDPOINT:-unknown} |"
  echo "| DR endpoint | http://$DR_ALB_DNS |"
  echo "| DR fleet | $DR_ASG_NAME |"
  echo "| Highest order ID, primary before | $PRIMARY_LAST_ORDER |"
  echo "| Highest order ID, DR before | $DR_LAST_ORDER_BEFORE |"
  echo "| Highest order ID, DR after | $DR_LAST_ORDER_AFTER |"
  echo
  echo "## Notes"
  echo
  echo "- The replica was promoted, so it is now a standalone database."
  echo "  It cannot be converted back into a replica of the old primary."
  echo "- Failback requires replicating from this database back to Mumbai."
  echo "  See \`scripts/disaster-recovery/failback.sh\`."
  echo "- Running without a custom domain, so traffic is moved by publishing"
  echo "  the DR endpoint. With \`domain_name\` set, the Route 53 failover"
  echo "  record moves traffic automatically once the primary health check fails."
} > "$REPORT_FILE"

echo
echo "========================================================"
echo " Failover complete"
echo "========================================================"
printf ' RTO measured:  %dm %02ds\n' $(( RTO_SECONDS / 60 )) $(( RTO_SECONDS % 60 ))
printf ' RPO measured:  %s seconds of replica lag\n' "$REPLICA_LAG"
printf ' Orders lost:   %s\n' "$ORDERS_LOST"
echo
echo " DR endpoint:   http://$DR_ALB_DNS"
echo " Report:        $REPORT_FILE"
echo
echo "Copy the RTO and RPO numbers into README.md and"
echo "docs/disaster-recovery/rto-rpo-results.md."

if [ "$WRITABLE" != true ]; then
  echo
  echo "WARNING: the DR region is not confirmed as accepting writes."
  echo "Check: curl http://$DR_ALB_DNS/api/info"
  exit 1
fi
