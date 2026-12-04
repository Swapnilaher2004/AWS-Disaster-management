#!/usr/bin/env bash
# --------------------------------------------------
# ShopEase database tests.
#
#   bash scripts/testing/database-test.sh
#   bash scripts/testing/database-test.sh --region ap-south-2
#   bash scripts/testing/database-test.sh --clean-load-test
#
# The database sits in private subnets with no public route, so
# these tests reach it the way the application does: through the
# load balancer. That is deliberate. A test that connects to
# MySQL directly from a laptop proves the database is up but
# proves nothing about the path the application actually uses,
# which is where failures usually live.
#
# Configuration facts that cannot be seen through the API
# (Multi-AZ, encryption, backup retention) are checked with the
# AWS CLI instead.
# --------------------------------------------------

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

PROJECT_NAME="${PROJECT_NAME:-shopease}"
REGION="${AWS_REGION:-ap-south-1}"
TARGET=primary
CLEAN_ONLY=false

while [ $# -gt 0 ]; do
  case "$1" in
    --region) REGION="${2:?--region needs a value}"; TARGET=custom; shift 2 ;;
    --dr) TARGET=dr; REGION=ap-south-2; shift ;;
    --clean-load-test) CLEAN_ONLY=true; shift ;;
    -h|--help) sed -n '3,19p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

command -v aws >/dev/null 2>&1 || { echo "aws CLI not found." >&2; exit 1; }
command -v curl >/dev/null 2>&1 || { echo "curl not found." >&2; exit 1; }

PRIMARY_DIR="$REPO_ROOT/terraform/environments/primary"
DR_DIR="$REPO_ROOT/terraform/environments/dr"

tf_out() { terraform -chdir="$1" output -raw "$2" 2>/dev/null || echo ""; }

if [ "$TARGET" = dr ]; then
  ALB_DNS="${ALB_DNS:-$(tf_out "$DR_DIR" dr_alb_dns_name)}"
  DB_ID="${DB_ID:-$(tf_out "$DR_DIR" dr_database_identifier)}"
  LABEL="DR (Hyderabad)"
else
  ALB_DNS="${ALB_DNS:-$(tf_out "$PRIMARY_DIR" alb_dns_name)}"
  DB_ID="${DB_ID:-$(tf_out "$PRIMARY_DIR" database_identifier)}"
  LABEL="primary (Mumbai)"
fi

if [ -z "$ALB_DNS" ]; then
  echo "ERROR: could not resolve the load balancer DNS name for the $LABEL stack." >&2
  echo "       Set ALB_DNS yourself, or deploy the stack first." >&2
  exit 1
fi

BASE_URL="http://$ALB_DNS"

PASS=0
FAIL=0
ok()   { printf '  \033[32mPASS\033[0m %s\n' "$1"; PASS=$((PASS + 1)); }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$1"; FAIL=$((FAIL + 1)); }
warn() { printf '  \033[33mWARN\033[0m %s\n' "$1"; }
info() { printf '       %s\n' "$1"; }
heading() { printf '\n\033[1m%s\033[0m\n' "$1"; }

json_field() {
  printf '%s' "$1" | grep -o "\"$2\":[[:space:]]*\"\{0,1\}[^,}\"]*" | head -1 \
    | sed 's/.*:[[:space:]]*"\{0,1\}//'
}

# --------------------------------------------------
# Removing the rows a load test left behind
# --------------------------------------------------
clean_load_test_rows() {
  heading "Removing load-test orders"

  local removed=0 pass=0

  while [ "$pass" -lt 50 ]; do
    pass=$((pass + 1))

    local body ids
    body="$(curl -s --max-time 15 "$BASE_URL/api/orders?limit=200" 2>/dev/null || echo "")"

    # Pull out the id of every order whose customer name marks it
    # as load-test traffic. The JSON is flat enough that this does
    # not need a parser.
    ids="$(printf '%s' "$body" \
      | tr '{' '\n' \
      | grep 'load-test-' \
      | grep -o '"id":[0-9]*' \
      | cut -d: -f2)"

    [ -z "$ids" ] && break

    for id in $ids; do
      local code
      code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
        -X DELETE "$BASE_URL/api/orders/$id" 2>/dev/null || echo 000)"
      if [ "$code" = "200" ] || [ "$code" = "204" ]; then
        removed=$((removed + 1))
      else
        warn "Could not delete order $id (HTTP $code)"
      fi
    done
  done

  if [ "$removed" -gt 0 ]; then
    ok "Removed $removed load-test order(s)"
  else
    ok "No load-test orders were left to remove"
  fi
}

if [ "$CLEAN_ONLY" = true ]; then
  echo "ShopEase: cleaning load-test rows from the $LABEL database"
  clean_load_test_rows
  exit 0
fi

echo "========================================================"
echo " ShopEase database tests: $LABEL"
echo "========================================================"
echo " Endpoint   $BASE_URL"
echo " Database   ${DB_ID:-unknown}"
echo " Region     $REGION"

# --------------------------------------------------
heading "1. Connectivity"
# --------------------------------------------------

READY_CODE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "$BASE_URL/health/ready" 2>/dev/null || echo 000)"

if [ "$READY_CODE" = "200" ]; then
  ok "The application can reach the database (/health/ready returned 200)"
else
  bad "/health/ready returned HTTP $READY_CODE"
  info "The application is running but cannot reach MySQL. Check, in order:"
  info "  - the database security group allows 3306 from the app security group"
  info "  - the credentials secret exists in $REGION under the expected name"
  info "  - the instance role allows secretsmanager:GetSecretValue"
  echo
  echo "Stopping: the remaining tests all need a working database."
  exit 1
fi

INFO="$(curl -s --max-time 15 "$BASE_URL/api/info" 2>/dev/null || echo "")"
REPORTED_REGION="$(json_field "$INFO" region)"
ACCEPTS_WRITES="$(json_field "$INFO" acceptsWrites)"

info "The application reports region=${REPORTED_REGION:-unknown}, acceptsWrites=${ACCEPTS_WRITES:-unknown}"

# --------------------------------------------------
heading "2. Schema"
# --------------------------------------------------

LIST="$(curl -s --max-time 15 "$BASE_URL/api/orders?limit=5" 2>/dev/null || echo "")"

if printf '%s' "$LIST" | grep -q '"orders"'; then
  ok "The orders table is queryable"
else
  bad "Could not read from the orders table"
  info "Response: $(printf '%s' "$LIST" | head -c 300)"
fi

STATS="$(curl -s --max-time 15 "$BASE_URL/api/orders/stats" 2>/dev/null || echo "")"
TOTAL_ORDERS="$(json_field "$STATS" totalOrders)"
HIGHEST_ID="$(json_field "$STATS" highestOrderId)"

if [ -n "$TOTAL_ORDERS" ]; then
  ok "Order statistics are available"
  info "Orders in this region: ${TOTAL_ORDERS:-0}, highest id: ${HIGHEST_ID:-0}"
  info "The highest id is the number to compare across regions when measuring RPO."
else
  bad "/api/orders/stats did not return statistics"
fi

# --------------------------------------------------
heading "3. Write and read back"
# --------------------------------------------------

if [ "$ACCEPTS_WRITES" = "false" ]; then
  warn "This region is read-only, so the write tests are skipped"
  info "That is correct for a standby replica. Writes become possible"
  info "after a failover promotes it."
else
  MARKER="db-test-$(date -u +%Y%m%d%H%M%S)-$$"

  CREATE="$(curl -s --max-time 15 -X POST \
    -H 'Content-Type: application/json' \
    --data "{\"customerName\":\"$MARKER\",\"product\":\"database-test-item\",\"quantity\":3}" \
    "$BASE_URL/api/orders" 2>/dev/null || echo "")"

  NEW_ID="$(json_field "$CREATE" id)"

  if [ -n "$NEW_ID" ] && [ "$NEW_ID" != "null" ]; then
    ok "Insert succeeded (order id $NEW_ID)"
  else
    bad "Insert failed"
    info "Response: $(printf '%s' "$CREATE" | head -c 300)"
  fi

  if [ -n "$NEW_ID" ]; then
    FETCH="$(curl -s --max-time 15 "$BASE_URL/api/orders/$NEW_ID" 2>/dev/null || echo "")"

    if printf '%s' "$FETCH" | grep -q "$MARKER"; then
      ok "Read-back returned the same row"
    else
      bad "Read-back did not return the row that was just written"
      info "Response: $(printf '%s' "$FETCH" | head -c 300)"
    fi

    FETCHED_QTY="$(json_field "$FETCH" quantity)"
    if [ "$FETCHED_QTY" = "3" ]; then
      ok "The stored quantity matches what was sent"
    else
      bad "Quantity came back as '${FETCHED_QTY:-empty}' instead of 3"
    fi

    # Validation matters as much as the happy path. A database
    # layer that accepts nonsense will store nonsense.
    BAD_CODE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 -X POST \
      -H 'Content-Type: application/json' \
      --data '{"customerName":"","product":"","quantity":-5}' \
      "$BASE_URL/api/orders" 2>/dev/null || echo 000)"

    if [ "$BAD_CODE" = "400" ]; then
      ok "An invalid order is rejected with HTTP 400"
    else
      bad "An invalid order returned HTTP $BAD_CODE instead of 400"
    fi

    DEL_CODE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 \
      -X DELETE "$BASE_URL/api/orders/$NEW_ID" 2>/dev/null || echo 000)"

    if [ "$DEL_CODE" = "200" ] || [ "$DEL_CODE" = "204" ]; then
      ok "The test row was deleted, so the database is left as it was found"
    else
      warn "Could not delete test order $NEW_ID (HTTP $DEL_CODE). Remove it by hand."
    fi
  fi
fi

# --------------------------------------------------
heading "4. RDS configuration"
# --------------------------------------------------

if [ -z "$DB_ID" ]; then
  warn "The database identifier is unknown, so configuration checks are skipped"
else
  DB_JSON="$(aws rds describe-db-instances \
    --db-instance-identifier "$DB_ID" --region "$REGION" \
    --query 'DBInstances[0].[DBInstanceStatus,MultiAZ,StorageEncrypted,BackupRetentionPeriod,PubliclyAccessible,Engine,EngineVersion,DeletionProtection,ReadReplicaSourceDBInstanceIdentifier,PreferredBackupWindow]' \
    --output text 2>/dev/null || echo "")"

  if [ -z "$DB_JSON" ] || [ "$DB_JSON" = "None" ]; then
    bad "Could not describe $DB_ID in $REGION"
  else
    read -r STATUS MULTIAZ ENCRYPTED RETENTION PUBLIC ENGINE VERSION DELPROT SOURCE WINDOW <<<"$DB_JSON"

    [ "$STATUS" = "available" ] && ok "Status is available" || bad "Status is $STATUS"

    info "Engine: $ENGINE $VERSION"

    if [ "$PUBLIC" = "False" ]; then
      ok "The database is not publicly accessible"
    else
      bad "The database IS publicly accessible, which the design forbids"
    fi

    if [ "$ENCRYPTED" = "True" ]; then
      ok "Storage is encrypted"
    else
      bad "Storage is not encrypted"
      info "Without a customer-managed key there can be no cross-region read replica,"
      info "so the whole DR design depends on this being true."
    fi

    if [ "$SOURCE" = "None" ] || [ -z "$SOURCE" ]; then
      info "This instance is a writer"
      if [ "$MULTIAZ" = "True" ]; then
        ok "Multi-AZ is enabled, so an AZ failure is handled without a DR failover"
      else
        bad "Multi-AZ is not enabled on the writer"
      fi
    else
      info "This instance replicates from $SOURCE"
      ok "Cross-region replication is in place"
    fi

    if [ "${RETENTION:-0}" -ge 7 ] 2>/dev/null; then
      ok "Automated backups retained for $RETENTION days (window $WINDOW)"
    elif [ "${RETENTION:-0}" -ge 1 ] 2>/dev/null; then
      warn "Backups are retained for only $RETENTION day(s)"
    else
      bad "Automated backups are disabled"
    fi

    [ "$DELPROT" = "True" ] && ok "Deletion protection is on" \
      || warn "Deletion protection is off (convenient for a lab, risky in production)"
  fi

  # Snapshots are the thing people assume exists and then find
  # does not, so count them rather than trusting the setting.
  SNAP_COUNT="$(aws rds describe-db-snapshots \
    --db-instance-identifier "$DB_ID" --region "$REGION" \
    --query 'length(DBSnapshots)' --output text 2>/dev/null || echo 0)"

  AUTO_COUNT="$(aws rds describe-db-snapshots \
    --db-instance-identifier "$DB_ID" --snapshot-type automated --region "$REGION" \
    --query 'length(DBSnapshots)' --output text 2>/dev/null || echo 0)"

  if [ "${AUTO_COUNT:-0}" -gt 0 ]; then
    ok "${AUTO_COUNT} automated snapshot(s) exist (${SNAP_COUNT:-0} in total)"
  else
    warn "No automated snapshots yet. The first one lands after the next backup window ($WINDOW)."
  fi
fi

# --------------------------------------------------
heading "5. Credentials"
# --------------------------------------------------

SECRET_NAME="${SECRET_NAME:-$(tf_out "$PRIMARY_DIR" database_secret_name)}"
[ -z "$SECRET_NAME" ] && SECRET_NAME="$PROJECT_NAME/database/credentials"

SECRET_META="$(aws secretsmanager describe-secret --secret-id "$SECRET_NAME" \
  --region "$REGION" --query '[Name,join(`,`,ReplicationStatus[].Region)]' \
  --output text 2>/dev/null || echo "")"

if [ -z "$SECRET_META" ]; then
  bad "Secret $SECRET_NAME was not found in $REGION"
  info "The application resolves credentials by secret NAME, so the same"
  info "name must exist in both regions for one AMI to work in either."
else
  read -r S_NAME S_REPLICAS <<<"$SECRET_META"
  ok "Secret $S_NAME exists in $REGION"
  if [ -n "$S_REPLICAS" ] && [ "$S_REPLICAS" != "None" ]; then
    ok "Replicated to: $S_REPLICAS"
  else
    [ "$TARGET" = dr ] && info "This is the replica copy" \
      || warn "The secret is not replicated to any other region"
  fi
fi

# --------------------------------------------------
echo
echo "--------------------------------------------------------"
printf ' %s passed   %s failed\n' "$PASS" "$FAIL"
echo "--------------------------------------------------------"

if [ "$FAIL" -eq 0 ]; then
  echo " The database layer behaves the way the design describes."
  exit 0
else
  echo " Work through the FAIL lines above."
  exit 1
fi
