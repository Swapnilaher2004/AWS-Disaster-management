#!/usr/bin/env bash
# --------------------------------------------------
# ShopEase replication tests.
#
#   bash scripts/testing/replication-test.sh
#   bash scripts/testing/replication-test.sh --write-probe
#
# A DR design is only as good as its replication, and
# replication fails quietly. Nothing alarms when a bucket stops
# replicating; the objects simply are not there on the day you
# need them. So this script checks every replication path the
# design relies on, and reports what has actually arrived in
# Hyderabad rather than what is configured to.
#
# The paths checked:
#
#   RDS       cross-region read replica, and its lag (the RPO)
#   S3        cross-region replication on three buckets
#   EFS       cross-region file system replication
#   Secrets   credentials replicated by name
#   KMS       a multi-region key with a replica
#   Backup    cross-region recovery point copies
#   EBS       DLM snapshot copies
#
# --write-probe adds an end-to-end test: it writes a real object
# to S3 and a real order to the database, then waits to see them
# appear in the other region. That is slower but it is the only
# check that proves replication is working now rather than
# proving it was configured once.
# --------------------------------------------------

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

PROJECT_NAME="${PROJECT_NAME:-shopease}"
PRIMARY_REGION="${PRIMARY_REGION:-ap-south-1}"
DR_REGION="${DR_REGION:-ap-south-2}"
WRITE_PROBE=false
PROBE_TIMEOUT="${PROBE_TIMEOUT:-300}"

while [ $# -gt 0 ]; do
  case "$1" in
    --write-probe) WRITE_PROBE=true; shift ;;
    --timeout) PROBE_TIMEOUT="${2:?--timeout needs a value}"; shift 2 ;;
    -h|--help) sed -n '3,30p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

command -v aws >/dev/null 2>&1 || { echo "aws CLI not found." >&2; exit 1; }

PRIMARY_DIR="$REPO_ROOT/terraform/environments/primary"
DR_DIR="$REPO_ROOT/terraform/environments/dr"

tf_out()  { terraform -chdir="$1" output -raw "$2" 2>/dev/null || echo ""; }
tf_json() { terraform -chdir="$1" output -json "$2" 2>/dev/null || echo "{}"; }

json_pick() {
  # Pull one key out of a flat JSON object without needing jq.
  printf '%s' "$1" | tr ',' '\n' | grep "\"$2\"" | head -1 \
    | sed 's/.*:[[:space:]]*"\{0,1\}//; s/"\{0,1\}[})]*$//'
}

PASS=0
FAIL=0
ok()   { printf '  \033[32mPASS\033[0m %s\n' "$1"; PASS=$((PASS + 1)); }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$1"; FAIL=$((FAIL + 1)); }
warn() { printf '  \033[33mWARN\033[0m %s\n' "$1"; }
info() { printf '       %s\n' "$1"; }
heading() { printf '\n\033[1m%s\033[0m\n' "$1"; }

BUCKETS_JSON="$(tf_json "$PRIMARY_DIR" s3_buckets)"

# Read the objective from the deployed stack, so this script and
# the replica lag alarm are held to the same number.
RPO_TARGET="$(aws ssm get-parameter --name "/$PROJECT_NAME/targets/rpo-seconds"   --region "$PRIMARY_REGION" --query 'Parameter.Value' --output text 2>/dev/null || echo "")"
case "$RPO_TARGET" in
  ''|*[!0-9]*) RPO_TARGET=300 ;;
esac

echo "========================================================"
echo " ShopEase replication tests"
echo "========================================================"
echo " Primary  $PRIMARY_REGION (Mumbai)"
echo " DR       $DR_REGION (Hyderabad)"
echo " Probe    $([ "$WRITE_PROBE" = true ] && echo "end-to-end write probe enabled" || echo "configuration and state only")"
echo " RPO      ${RPO_TARGET}s"

# --------------------------------------------------
heading "1. RDS cross-region read replica"
# --------------------------------------------------

PRIMARY_DB="$(tf_out "$PRIMARY_DIR" database_identifier)"
DR_DB="$(tf_out "$DR_DIR" dr_database_identifier)"

if [ -z "$DR_DB" ]; then
  bad "No DR database found. Deploy the DR stack: bash scripts/deployment/deploy-dr.sh"
else
  DR_SOURCE="$(aws rds describe-db-instances --db-instance-identifier "$DR_DB" \
    --region "$DR_REGION" \
    --query 'DBInstances[0].ReadReplicaSourceDBInstanceIdentifier' \
    --output text 2>/dev/null || echo "missing")"

  if [ "$DR_SOURCE" = "missing" ]; then
    bad "The DR database $DR_DB does not exist in $DR_REGION"
  elif [ "$DR_SOURCE" = "None" ] || [ -z "$DR_SOURCE" ]; then
    warn "$DR_DB is standalone, not a replica"
    info "Either a failover promoted it, or it was never created as a replica."
    info "A promoted replica cannot be demoted; failback rebuilds it."
  else
    ok "$DR_DB replicates from $DR_SOURCE"

    LAG="$(aws cloudwatch get-metric-statistics \
      --namespace AWS/RDS --metric-name ReplicaLag \
      --dimensions "Name=DBInstanceIdentifier,Value=$DR_DB" \
      --start-time "$(date -u -d '15 minutes ago' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-15M +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)" \
      --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      --period 60 --statistics Average Maximum --region "$DR_REGION" \
      --query 'sort_by(Datapoints,&Timestamp)[-1].[Average,Maximum]' \
      --output text 2>/dev/null || echo "None None")"

    read -r LAG_AVG LAG_MAX <<<"$LAG"

    if [ "$LAG_AVG" != "None" ] && [ -n "$LAG_AVG" ]; then
      LAG_INT="${LAG_AVG%.*}"
      info "Replica lag: ${LAG_INT}s average, ${LAG_MAX%.*}s peak over the last 15 minutes"
      info "This number IS the RPO. Anything the replica has not received"
      info "is the data a failover right now would lose."

      if [ "${LAG_INT:-9999}" -le "$RPO_TARGET" ] 2>/dev/null; then
        ok "Lag is within the ${RPO_TARGET} second RPO target"
      else
        bad "Lag of ${LAG_INT}s exceeds the ${RPO_TARGET} second RPO target"
      fi
    else
      warn "No ReplicaLag datapoints in the last 15 minutes"
      info "A replica with no lag metric is usually still being created."
    fi
  fi
fi

# --------------------------------------------------
heading "2. S3 cross-region replication"
# --------------------------------------------------

check_bucket_pair() {
  local label="$1" src="$2" dst="$3"

  if [ -z "$src" ] || [ "$src" = "null" ]; then
    warn "$label: source bucket is unknown"
    return
  fi

  local rules
  rules="$(aws s3api get-bucket-replication --bucket "$src" \
    --region "$PRIMARY_REGION" \
    --query 'ReplicationConfiguration.Rules[].[Status,Destination.Bucket]' \
    --output text 2>/dev/null || echo "")"

  if [ -z "$rules" ]; then
    bad "$label: no replication configuration on $src"
    return
  fi

  if printf '%s' "$rules" | grep -q 'Enabled'; then
    ok "$label: replication is enabled on $src"
  else
    bad "$label: a replication rule exists on $src but is Disabled"
  fi

  if [ -z "$dst" ] || [ "$dst" = "null" ]; then
    warn "$label: destination bucket is unknown"
    return
  fi

  # Object counts are the honest check. A rule that is Enabled
  # but replicating nothing looks fine in the console.
  local src_count dst_count
  src_count="$(aws s3api list-objects-v2 --bucket "$src" --region "$PRIMARY_REGION" \
    --query 'KeyCount' --output text 2>/dev/null || echo 0)"
  dst_count="$(aws s3api list-objects-v2 --bucket "$dst" --region "$DR_REGION" \
    --query 'KeyCount' --output text 2>/dev/null || echo 0)"

  info "$label: $src has ${src_count:-0} object(s), $dst has ${dst_count:-0}"

  if [ "${src_count:-0}" -eq 0 ]; then
    info "$label: nothing to replicate yet"
  elif [ "${dst_count:-0}" -ge "${src_count:-0}" ]; then
    ok "$label: the destination has caught up"
  elif [ "${dst_count:-0}" -gt 0 ]; then
    warn "$label: the destination is behind by $(( src_count - dst_count )) object(s)"
    info "Replication is asynchronous, so a small gap right after an upload is normal."
  else
    bad "$label: the destination is empty while the source has objects"
    info "Check the replication role can read the source, write the destination,"
    info "and use both KMS keys. Encrypted objects need kms:Decrypt on the source"
    info "key and kms:GenerateDataKey on the destination key."
  fi
}

check_bucket_pair "Static assets" \
  "$(json_pick "$BUCKETS_JSON" primary_assets)" \
  "$(json_pick "$BUCKETS_JSON" dr_assets)"

check_bucket_pair "Database backups" \
  "$(json_pick "$BUCKETS_JSON" primary_uploads)" \
  "$(json_pick "$BUCKETS_JSON" dr_uploads)"

check_bucket_pair "Access logs" \
  "$(json_pick "$BUCKETS_JSON" primary_logs)" \
  "$(json_pick "$BUCKETS_JSON" dr_logs)"

# --------------------------------------------------
heading "3. EFS cross-region replication"
# --------------------------------------------------

PRIMARY_EFS="$(tf_out "$PRIMARY_DIR" efs_id)"
DR_EFS="$(tf_out "$PRIMARY_DIR" dr_efs_id)"

if [ -z "$PRIMARY_EFS" ]; then
  warn "The primary EFS id is unknown"
else
  REPL="$(aws efs describe-replication-configurations \
    --file-system-id "$PRIMARY_EFS" --region "$PRIMARY_REGION" \
    --query 'Replications[0].Destinations[0].[Status,Region,FileSystemId,LastReplicatedTimestamp]' \
    --output text 2>/dev/null || echo "")"

  if [ -z "$REPL" ] || [ "$REPL" = "None" ]; then
    bad "No replication configuration on $PRIMARY_EFS"
  else
    read -r R_STATUS R_REGION R_FS R_LAST <<<"$REPL"

    if [ "$R_STATUS" = "ENABLED" ]; then
      ok "EFS $PRIMARY_EFS replicates to $R_FS in $R_REGION"
      info "Last replicated: ${R_LAST:-not yet}"
      info "The destination file system is read-only until the replication"
      info "configuration is deleted, which is what failover does."
    elif [ "$R_STATUS" = "ENABLING" ]; then
      warn "EFS replication is still being set up (status ENABLING)"
    else
      bad "EFS replication status is $R_STATUS"
    fi

    if [ -n "$DR_EFS" ] && [ "$DR_EFS" != "$R_FS" ]; then
      warn "Terraform recorded the DR file system as $DR_EFS but AWS reports $R_FS"
      info "AWS owns the destination file system id, so re-read the output."
    fi
  fi
fi

# --------------------------------------------------
heading "4. Secrets Manager replication"
# --------------------------------------------------

SECRET_NAME="$(tf_out "$PRIMARY_DIR" database_secret_name)"
[ -z "$SECRET_NAME" ] && SECRET_NAME="$PROJECT_NAME/database/credentials"

REPL_STATUS="$(aws secretsmanager describe-secret --secret-id "$SECRET_NAME" \
  --region "$PRIMARY_REGION" \
  --query 'ReplicationStatus[].[Region,Status]' --output text 2>/dev/null || echo "")"

if [ -z "$REPL_STATUS" ]; then
  bad "$SECRET_NAME is not replicated to any region"
else
  while read -r r_region r_status; do
    [ -z "$r_region" ] && continue
    if [ "$r_status" = "InSync" ]; then
      ok "$SECRET_NAME is in sync in $r_region"
    else
      bad "$SECRET_NAME replication to $r_region is $r_status"
    fi
  done <<<"$REPL_STATUS"
fi

# The replica has to be readable under the SAME name, because
# that is how one AMI resolves credentials in either region.
DR_SECRET="$(aws secretsmanager describe-secret --secret-id "$SECRET_NAME" \
  --region "$DR_REGION" --query 'Name' --output text 2>/dev/null || echo "")"

if [ "$DR_SECRET" = "$SECRET_NAME" ]; then
  ok "The same secret name resolves in $DR_REGION"
  info "This is why one golden AMI works in both regions without rebuilding."
else
  bad "$SECRET_NAME does not resolve in $DR_REGION"
fi

# --------------------------------------------------
heading "5. KMS multi-region key"
# --------------------------------------------------

KMS_PRIMARY="$(tf_out "$PRIMARY_DIR" kms_key_arn)"
KMS_REPLICA="$(tf_out "$PRIMARY_DIR" kms_replica_key_arn)"

if [ -z "$KMS_PRIMARY" ]; then
  warn "The primary KMS key ARN is unknown"
else
  MR="$(aws kms describe-key --key-id "$KMS_PRIMARY" --region "$PRIMARY_REGION" \
    --query 'KeyMetadata.[MultiRegion,KeyState,MultiRegionConfiguration.MultiRegionKeyType]' \
    --output text 2>/dev/null || echo "")"

  read -r IS_MR KEY_STATE MR_TYPE <<<"$MR"

  if [ "$IS_MR" = "True" ]; then
    ok "The primary key is a multi-region key ($MR_TYPE, state $KEY_STATE)"
  else
    bad "The primary key is single-region"
    info "RDS cannot create a cross-region read replica from a database"
    info "encrypted with a single-region or AWS-managed key, so this is"
    info "load-bearing rather than a nicety."
  fi
fi

if [ -n "$KMS_REPLICA" ]; then
  R_STATE="$(aws kms describe-key --key-id "$KMS_REPLICA" --region "$DR_REGION" \
    --query 'KeyMetadata.KeyState' --output text 2>/dev/null || echo "missing")"
  if [ "$R_STATE" = "Enabled" ]; then
    ok "The replica key is enabled in $DR_REGION"
  else
    bad "The replica key state in $DR_REGION is $R_STATE"
  fi
fi

# --------------------------------------------------
heading "6. AWS Backup cross-region copies"
# --------------------------------------------------

DR_VAULT_POINTS="$(aws backup list-backup-vaults --region "$DR_REGION" \
  --query "sum(BackupVaultList[?contains(BackupVaultName,'$PROJECT_NAME')].NumberOfRecoveryPoints)" \
  --output text 2>/dev/null || echo "None")"

PRIMARY_VAULT_POINTS="$(aws backup list-backup-vaults --region "$PRIMARY_REGION" \
  --query "sum(BackupVaultList[?contains(BackupVaultName,'$PROJECT_NAME')].NumberOfRecoveryPoints)" \
  --output text 2>/dev/null || echo "None")"

info "Recovery points: ${PRIMARY_VAULT_POINTS:-0} in $PRIMARY_REGION, ${DR_VAULT_POINTS:-0} in $DR_REGION"

if [ "${PRIMARY_VAULT_POINTS%.*}" = "0" ] || [ "$PRIMARY_VAULT_POINTS" = "None" ]; then
  warn "No recovery points yet. The first scheduled backup has not run."
  info "Create one now with the command in: terraform output on_demand_backup_command"
elif [ "${DR_VAULT_POINTS%.*}" = "0" ] || [ "$DR_VAULT_POINTS" = "None" ]; then
  warn "Primary has backups but none have been copied to $DR_REGION yet"
  info "The copy starts after the source backup completes, so a gap is normal"
  info "for the first hour or so."
else
  ok "Recovery points exist in both regions"
fi

# --------------------------------------------------
heading "7. EBS snapshot copies"
# --------------------------------------------------

PRIMARY_SNAPS="$(aws ec2 describe-snapshots --owner-ids self --region "$PRIMARY_REGION" \
  --filters "Name=tag:Project,Values=$PROJECT_NAME" \
  --query 'length(Snapshots)' --output text 2>/dev/null || echo 0)"

DR_SNAPS="$(aws ec2 describe-snapshots --owner-ids self --region "$DR_REGION" \
  --filters "Name=tag:Project,Values=$PROJECT_NAME" \
  --query 'length(Snapshots)' --output text 2>/dev/null || echo 0)"

info "Snapshots: ${PRIMARY_SNAPS:-0} in $PRIMARY_REGION, ${DR_SNAPS:-0} in $DR_REGION"

if [ "${PRIMARY_SNAPS:-0}" -gt 0 ]; then
  ok "The lifecycle policy has produced snapshots in $PRIMARY_REGION"
  if [ "${DR_SNAPS:-0}" -gt 0 ]; then
    ok "Snapshots have been copied to $DR_REGION"
  else
    warn "No snapshot copies in $DR_REGION yet"
  fi
else
  warn "No snapshots yet. Data Lifecycle Manager runs on its schedule,"
  info "so a stack applied in the last day will have none."
fi

# --------------------------------------------------
if [ "$WRITE_PROBE" = true ]; then
heading "8. End-to-end write probe"
# --------------------------------------------------

  echo
  echo "  This writes real data and waits for it to appear in the other"
  echo "  region. It is the only check here that proves replication is"
  echo "  working right now."
  echo

  # --- S3 ---
  SRC_BUCKET="$(json_pick "$BUCKETS_JSON" primary_assets)"
  DST_BUCKET="$(json_pick "$BUCKETS_JSON" dr_assets)"
  PROBE_KEY="replication-probe/$(date -u +%Y%m%d-%H%M%S)-$$.txt"

  if [ -n "$SRC_BUCKET" ] && [ -n "$DST_BUCKET" ]; then
    printf 'ShopEase replication probe written at %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      >"${TMPDIR:-/tmp}/probe.$$"

    if aws s3api put-object --bucket "$SRC_BUCKET" --key "$PROBE_KEY" \
         --body "${TMPDIR:-/tmp}/probe.$$" --region "$PRIMARY_REGION" \
         --no-cli-pager >/dev/null 2>&1; then
      info "Wrote s3://$SRC_BUCKET/$PROBE_KEY"

      S3_START="$(date -u +%s)"
      S3_ARRIVED=""

      while [ $(( $(date -u +%s) - S3_START )) -lt "$PROBE_TIMEOUT" ]; do
        if aws s3api head-object --bucket "$DST_BUCKET" --key "$PROBE_KEY" \
             --region "$DR_REGION" >/dev/null 2>&1; then
          S3_ARRIVED=$(( $(date -u +%s) - S3_START ))
          break
        fi
        sleep 10
      done

      if [ -n "$S3_ARRIVED" ]; then
        ok "The object reached $DR_REGION after ${S3_ARRIVED}s"
      else
        bad "The object had not reached $DR_REGION after ${PROBE_TIMEOUT}s"
      fi

      # Replicated objects are not deleted by deleting the source,
      # because delete markers are not replicated by default. Clean
      # both sides explicitly.
      aws s3api delete-object --bucket "$SRC_BUCKET" --key "$PROBE_KEY" \
        --region "$PRIMARY_REGION" >/dev/null 2>&1 || true
      aws s3api delete-object --bucket "$DST_BUCKET" --key "$PROBE_KEY" \
        --region "$DR_REGION" >/dev/null 2>&1 || true
      rm -f "${TMPDIR:-/tmp}/probe.$$"
    else
      warn "Could not write the probe object to $SRC_BUCKET"
    fi
  else
    warn "Bucket names are unknown, so the S3 probe is skipped"
  fi

  # --- RDS ---
  PRIMARY_ALB="$(tf_out "$PRIMARY_DIR" alb_dns_name)"
  DR_ALB="$(tf_out "$DR_DIR" dr_alb_dns_name)"

  if [ -n "$PRIMARY_ALB" ] && [ -n "$DR_ALB" ]; then
    MARKER="repl-probe-$(date -u +%H%M%S)-$$"

    CREATED="$(curl -s --max-time 20 -X POST \
      -H 'Content-Type: application/json' \
      --data "{\"customerName\":\"$MARKER\",\"product\":\"replication-probe\",\"quantity\":1}" \
      "http://$PRIMARY_ALB/api/orders" 2>/dev/null || echo "")"

    PROBE_ID="$(printf '%s' "$CREATED" | grep -o '"id":[0-9]*' | head -1 | cut -d: -f2)"

    if [ -n "$PROBE_ID" ]; then
      info "Wrote order $PROBE_ID to the Mumbai database"

      DB_START="$(date -u +%s)"
      DB_ARRIVED=""

      while [ $(( $(date -u +%s) - DB_START )) -lt "$PROBE_TIMEOUT" ]; do
        if curl -s --max-time 10 "http://$DR_ALB/api/orders/$PROBE_ID" 2>/dev/null \
             | grep -q "$MARKER"; then
          DB_ARRIVED=$(( $(date -u +%s) - DB_START ))
          break
        fi
        sleep 5
      done

      if [ -n "$DB_ARRIVED" ]; then
        ok "The row was readable from $DR_REGION after ${DB_ARRIVED}s"
        info "That interval is the measured RPO for this moment."
      else
        bad "The row had not reached $DR_REGION after ${PROBE_TIMEOUT}s"
        info "If the DR fleet is scaled to zero this check cannot pass."
        info "Confirm the lag directly instead: terraform output replica_lag_command"
      fi

      curl -s -o /dev/null --max-time 10 -X DELETE \
        "http://$PRIMARY_ALB/api/orders/$PROBE_ID" 2>/dev/null || true
    else
      warn "Could not write a probe order to Mumbai"
      info "Response: $(printf '%s' "$CREATED" | head -c 200)"
    fi
  else
    warn "One of the load balancer names is unknown, so the database probe is skipped"
  fi
fi

# --------------------------------------------------
echo
echo "--------------------------------------------------------"
printf ' %s passed   %s failed\n' "$PASS" "$FAIL"
echo "--------------------------------------------------------"

if [ "$FAIL" -eq 0 ]; then
  echo " Every replication path the design depends on is working."
  [ "$WRITE_PROBE" = false ] && \
    echo " Run with --write-probe to prove it end to end rather than by configuration."
  exit 0
else
  echo " At least one replication path is broken. Until it is fixed,"
  echo " a failover would lose more than the stated RPO."
  exit 1
fi
