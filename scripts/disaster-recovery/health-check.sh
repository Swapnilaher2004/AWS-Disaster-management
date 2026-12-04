#!/usr/bin/env bash
# --------------------------------------------------
# ShopEase health check across both regions.
#
#   bash scripts/disaster-recovery/health-check.sh
#   bash scripts/disaster-recovery/health-check.sh --watch
#   bash scripts/disaster-recovery/health-check.sh --primary-only
#
# This is the script to run before a drill, during a drill and
# after a failback. It checks every layer that the DR design
# depends on, in both regions, and reports what is actually
# true rather than what Terraform last applied.
#
# It only reads. Nothing here changes any resource, so it is
# safe to run at any time, including mid-incident.
# --------------------------------------------------

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

PROJECT_NAME="${PROJECT_NAME:-shopease}"
PRIMARY_REGION="${PRIMARY_REGION:-ap-south-1}"
DR_REGION="${DR_REGION:-ap-south-2}"
WEB_PORT="${WEB_PORT:-80}"

WATCH=false
SCOPE=both

for arg in "$@"; do
  case "$arg" in
    --watch) WATCH=true ;;
    --primary-only) SCOPE=primary ;;
    --dr-only) SCOPE=dr ;;
    -h|--help) sed -n '3,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown argument: $arg" >&2; exit 1 ;;
  esac
done

command -v aws >/dev/null 2>&1 || { echo "aws CLI not found." >&2; exit 1; }

PRIMARY_DIR="$REPO_ROOT/terraform/environments/primary"
DR_DIR="$REPO_ROOT/terraform/environments/dr"

PASS_COUNT=0
FAIL_COUNT=0
WARN_COUNT=0

ok()   { printf '  \033[32mOK  \033[0m %s\n' "$1"; PASS_COUNT=$((PASS_COUNT + 1)); }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$1"; FAIL_COUNT=$((FAIL_COUNT + 1)); }
warn() { printf '  \033[33mWARN\033[0m %s\n' "$1"; WARN_COUNT=$((WARN_COUNT + 1)); }
info() { printf '       %s\n' "$1"; }
heading() { printf '\n\033[1m%s\033[0m\n' "$1"; }

tf_out() {
  terraform -chdir="$1" output -raw "$2" 2>/dev/null || echo ""
}

ssm_get() {
  aws ssm get-parameter --name "/$PROJECT_NAME/$1" --region "$2" \
    --query 'Parameter.Value' --output text 2>/dev/null || echo ""
}

http_code() {
  curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$1" 2>/dev/null || echo "000"
}

http_body() {
  curl -s --max-time 10 "$1" 2>/dev/null || echo ""
}

json_field() {
  printf '%s' "$1" | grep -o "\"$2\":[^,}]*" | head -1 | cut -d: -f2- | tr -d '"' | tr -d ' '
}

# --------------------------------------------------
# Resolve the topology
# --------------------------------------------------

# The objective is read from the stack rather than hardcoded, so
# that changing rpo_target_seconds in terraform.tfvars changes
# what this script holds the replica to as well as what the
# alarm fires on. Two numbers that are supposed to be the same
# and are typed in two places eventually disagree.
RPO_TARGET="$(aws ssm get-parameter --name "/$PROJECT_NAME/targets/rpo-seconds"   --region "$PRIMARY_REGION" --query 'Parameter.Value' --output text 2>/dev/null || echo "")"
case "$RPO_TARGET" in
  ''|*[!0-9]*) RPO_TARGET=300 ;;
esac

ACTIVE_REGION="$(ssm_get active-region "$PRIMARY_REGION")"
[ -z "$ACTIVE_REGION" ] && ACTIVE_REGION="$(ssm_get active-region "$DR_REGION")"
[ -z "$ACTIVE_REGION" ] && ACTIVE_REGION="unknown"

PRIMARY_ALB="$(tf_out "$PRIMARY_DIR" alb_dns_name)"
[ -z "$PRIMARY_ALB" ] && PRIMARY_ALB="$(ssm_get primary/alb-dns-name "$PRIMARY_REGION")"

PRIMARY_ASG="$(tf_out "$PRIMARY_DIR" autoscaling_group_name)"
[ -z "$PRIMARY_ASG" ] && PRIMARY_ASG="$(ssm_get primary/asg-name "$PRIMARY_REGION")"

PRIMARY_DB="$(tf_out "$PRIMARY_DIR" database_identifier)"
[ -z "$PRIMARY_DB" ] && PRIMARY_DB="$(ssm_get primary/db-identifier "$PRIMARY_REGION")"

PRIMARY_EFS="$(tf_out "$PRIMARY_DIR" efs_id)"
PRIMARY_TG="$(tf_out "$PRIMARY_DIR" target_group_arn)"

DR_ALB="$(tf_out "$DR_DIR" dr_alb_dns_name)"
[ -z "$DR_ALB" ] && DR_ALB="$(ssm_get dr/alb-dns-name "$PRIMARY_REGION")"

DR_ASG="$(tf_out "$DR_DIR" dr_autoscaling_group_name)"
[ -z "$DR_ASG" ] && DR_ASG="$(ssm_get dr/asg-name "$PRIMARY_REGION")"

DR_DB="$(tf_out "$DR_DIR" dr_database_identifier)"
[ -z "$DR_DB" ] && DR_DB="$(ssm_get dr/db-identifier "$PRIMARY_REGION")"

DR_TG="$(tf_out "$DR_DIR" dr_target_group_arn)"

# --------------------------------------------------
check_endpoint() {
  local label="$1" dns="$2"

  if [ -z "$dns" ]; then
    warn "$label endpoint is not known yet (stack not deployed?)"
    return
  fi

  local base="http://$dns"
  [ "$WEB_PORT" != "80" ] && base="http://$dns:$WEB_PORT"

  local live ready
  live="$(http_code "$base/health")"

  if [ "$live" = "200" ]; then
    ok "$label load balancer answers /health"
  else
    bad "$label load balancer /health returned HTTP $live"
    info "$base/health"
    return
  fi

  # Liveness only proves nginx and Node are up. Readiness is the
  # one that proves the database is reachable, which is the
  # check that actually matters after a failover.
  ready="$(http_code "$base/health/ready")"
  if [ "$ready" = "200" ]; then
    ok "$label reports ready (database reachable)"
  else
    bad "$label is live but NOT ready (HTTP $ready) - the database is unreachable"
  fi

  local body region writes orders
  body="$(http_body "$base/api/info")"

  if [ -n "$body" ]; then
    region="$(json_field "$body" region)"
    writes="$(json_field "$body" acceptsWrites)"
    info "$label reports region=${region:-unknown} acceptsWrites=${writes:-unknown}"

    if [ "$writes" = "true" ]; then
      ok "$label can accept writes"
    else
      info "$label is read-only (expected for a standby replica)"
    fi
  fi

  orders="$(http_body "$base/api/orders/stats")"
  if [ -n "$orders" ]; then
    local highest
    highest="$(json_field "$orders" highestOrderId)"
    [ -n "$highest" ] && info "$label highest order ID: $highest"
  fi
}

check_fleet() {
  local label="$1" asg="$2" region="$3"

  if [ -z "$asg" ]; then
    warn "$label Auto Scaling group is not known yet"
    return
  fi

  local json
  json="$(aws autoscaling describe-auto-scaling-groups \
    --auto-scaling-group-names "$asg" --region "$region" \
    --query 'AutoScalingGroups[0].[MinSize,MaxSize,DesiredCapacity,length(Instances),length(Instances[?HealthStatus==`Healthy`&&LifecycleState==`InService`])]' \
    --output text 2>/dev/null || echo "")"

  if [ -z "$json" ] || [ "$json" = "None" ]; then
    bad "$label Auto Scaling group $asg not found in $region"
    return
  fi

  local min max desired total healthy
  read -r min max desired total healthy <<<"$json"

  info "$label fleet: min=$min max=$max desired=$desired instances=$total healthy=$healthy"

  if [ "${healthy:-0}" -ge 1 ]; then
    ok "$label has $healthy healthy instance(s) in service"
  elif [ "${desired:-0}" -eq 0 ]; then
    warn "$label is intentionally scaled to zero"
  else
    bad "$label wants $desired instance(s) but none are healthy"
  fi
}

check_targets() {
  local label="$1" tg="$2" region="$3"

  [ -z "$tg" ] && return

  local states
  states="$(aws elbv2 describe-target-health \
    --target-group-arn "$tg" --region "$region" \
    --query 'TargetHealthDescriptions[].TargetHealth.State' \
    --output text 2>/dev/null || echo "")"

  if [ -z "$states" ]; then
    warn "$label target group has no registered targets"
    return
  fi

  local healthy total
  healthy="$(printf '%s\n' $states | grep -c '^healthy$' || true)"
  total="$(printf '%s\n' $states | wc -w | tr -d ' ')"

  if [ "${healthy:-0}" -eq "${total:-0}" ] && [ "${healthy:-0}" -gt 0 ]; then
    ok "$label target group: $healthy of $total targets healthy"
  else
    bad "$label target group: only $healthy of $total targets healthy"
    info "states: $(printf '%s ' $states)"
  fi
}

check_database() {
  local label="$1" db="$2" region="$3"

  if [ -z "$db" ]; then
    warn "$label database is not known yet"
    return
  fi

  local json
  json="$(aws rds describe-db-instances \
    --db-instance-identifier "$db" --region "$region" \
    --query 'DBInstances[0].[DBInstanceStatus,MultiAZ,StorageEncrypted,BackupRetentionPeriod,ReadReplicaSourceDBInstanceIdentifier]' \
    --output text 2>/dev/null || echo "")"

  if [ -z "$json" ] || [ "$json" = "None" ]; then
    bad "$label database $db not found in $region"
    return
  fi

  local status multiaz encrypted retention source
  read -r status multiaz encrypted retention source <<<"$json"

  if [ "$status" = "available" ]; then
    ok "$label database is available"
  else
    bad "$label database status is $status"
  fi

  [ "$multiaz" = "True" ] && ok "$label database is Multi-AZ" \
    || info "$label database is single-AZ (expected for a read replica)"

  [ "$encrypted" = "True" ] && ok "$label database storage is encrypted" \
    || bad "$label database storage is NOT encrypted (cross-region replication needs a CMK)"

  if [ "${retention:-0}" -ge 1 ] 2>/dev/null; then
    ok "$label automated backups retained for $retention day(s)"
  else
    warn "$label has no automated backups"
  fi

  if [ "$source" = "None" ] || [ -z "$source" ]; then
    info "$label database is standalone (a writer)"
  else
    info "$label database replicates from $source"

    local lag
    lag="$(aws cloudwatch get-metric-statistics \
      --namespace AWS/RDS --metric-name ReplicaLag \
      --dimensions "Name=DBInstanceIdentifier,Value=$db" \
      --start-time "$(date -u -d '10 minutes ago' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo "")" \
      --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      --period 60 --statistics Average --region "$region" \
      --query 'sort_by(Datapoints,&Timestamp)[-1].Average' \
      --output text 2>/dev/null || echo "None")"

    if [ "$lag" != "None" ] && [ -n "$lag" ]; then
      local lag_int="${lag%.*}"
      info "$label replica lag: ${lag_int}s - this is the current RPO"
      if [ "${lag_int:-9999}" -le "$RPO_TARGET" ] 2>/dev/null; then
        ok "$label replica lag is within the ${RPO_TARGET}s RPO target"
      else
        warn "$label replica lag of ${lag_int}s exceeds the ${RPO_TARGET}s RPO target"
      fi
    else
      warn "$label replica lag has no recent datapoints"
    fi
  fi
}

check_efs() {
  local label="$1" fs="$2" region="$3"

  [ -z "$fs" ] && { warn "$label EFS id is not known yet"; return; }

  local state mounts
  state="$(aws efs describe-file-systems --file-system-id "$fs" --region "$region" \
    --query 'FileSystems[0].LifeCycleState' --output text 2>/dev/null || echo "missing")"

  if [ "$state" = "available" ]; then
    ok "$label EFS $fs is available"
  else
    bad "$label EFS $fs state is $state"
    return
  fi

  mounts="$(aws efs describe-mount-targets --file-system-id "$fs" --region "$region" \
    --query 'length(MountTargets[?LifeCycleState==`available`])' --output text 2>/dev/null || echo 0)"

  if [ "${mounts:-0}" -ge 2 ]; then
    ok "$label EFS has $mounts mount targets (one per AZ)"
  else
    warn "$label EFS has only ${mounts:-0} available mount target(s)"
  fi
}

check_alarms() {
  local label="$1" region="$2"

  local in_alarm
  in_alarm="$(aws cloudwatch describe-alarms \
    --alarm-name-prefix "$PROJECT_NAME" --state-value ALARM \
    --region "$region" --query 'MetricAlarms[].AlarmName' \
    --output text 2>/dev/null || echo "")"

  local total
  total="$(aws cloudwatch describe-alarms \
    --alarm-name-prefix "$PROJECT_NAME" --region "$region" \
    --query 'length(MetricAlarms)' --output text 2>/dev/null || echo 0)"

  if [ -z "$in_alarm" ]; then
    ok "$label: none of the ${total:-0} alarms are firing"
  else
    bad "$label has alarms firing:"
    for a in $in_alarm; do info "- $a"; done
  fi

  # INSUFFICIENT_DATA is worth calling out separately. An alarm
  # with no data is not a passing alarm, it is an alarm that
  # cannot tell you anything.
  local insufficient
  insufficient="$(aws cloudwatch describe-alarms \
    --alarm-name-prefix "$PROJECT_NAME" --state-value INSUFFICIENT_DATA \
    --region "$region" --query 'length(MetricAlarms)' \
    --output text 2>/dev/null || echo 0)"

  [ "${insufficient:-0}" -gt 0 ] && \
    warn "$label has ${insufficient} alarm(s) with insufficient data"
}

check_backups() {
  heading "Backup coverage"

  local vaults
  vaults="$(aws backup list-backup-vaults --region "$PRIMARY_REGION" \
    --query "BackupVaultList[?contains(BackupVaultName,'$PROJECT_NAME')].[BackupVaultName,NumberOfRecoveryPoints]" \
    --output text 2>/dev/null || echo "")"

  if [ -z "$vaults" ]; then
    warn "No AWS Backup vault found in $PRIMARY_REGION"
  else
    while read -r name count; do
      [ -z "$name" ] && continue
      if [ "${count:-0}" -gt 0 ]; then
        ok "Vault $name holds $count recovery point(s)"
      else
        warn "Vault $name is empty - the first scheduled backup has not run yet"
      fi
    done <<<"$vaults"
  fi

  local dr_vaults
  dr_vaults="$(aws backup list-backup-vaults --region "$DR_REGION" \
    --query "BackupVaultList[?contains(BackupVaultName,'$PROJECT_NAME')].[BackupVaultName,NumberOfRecoveryPoints]" \
    --output text 2>/dev/null || echo "")"

  if [ -n "$dr_vaults" ]; then
    while read -r name count; do
      [ -z "$name" ] && continue
      if [ "${count:-0}" -gt 0 ]; then
        ok "DR vault $name holds $count copied recovery point(s)"
      else
        warn "DR vault $name is empty - cross-region copies land after the first backup"
      fi
    done <<<"$dr_vaults"
  fi

  local snapshots
  snapshots="$(aws ec2 describe-snapshots --owner-ids self --region "$PRIMARY_REGION" \
    --filters "Name=tag:Project,Values=$PROJECT_NAME" \
    --query 'length(Snapshots)' --output text 2>/dev/null || echo 0)"
  info "EBS snapshots tagged for this project: ${snapshots:-0}"
}

check_route53() {
  heading "Route 53 health checks"

  # Route 53 is global, so health checks live outside any region,
  # but their CloudWatch metrics are published only in us-east-1.
  local checks
  checks="$(aws route53 list-health-checks \
    --query "HealthChecks[?contains(to_string(HealthCheckConfig.FullyQualifiedDomainName||HealthCheckConfig.IPAddress||''),'')].[Id,HealthCheckConfig.FullyQualifiedDomainName]" \
    --output text 2>/dev/null || echo "")"

  if [ -z "$checks" ]; then
    warn "No Route 53 health checks found"
    return
  fi

  while read -r id fqdn; do
    [ -z "$id" ] && continue

    local status
    status="$(aws route53 get-health-check-status --health-check-id "$id" \
      --query 'HealthCheckObservations[].StatusReport.Status' \
      --output text 2>/dev/null || echo "")"

    local up down
    up="$(printf '%s\n' "$status" | grep -c 'Success' || true)"
    down="$(printf '%s\n' "$status" | grep -ci 'failure\|timed out' || true)"

    if [ "${up:-0}" -gt 0 ] && [ "${down:-0}" -eq 0 ]; then
      ok "Health check $id (${fqdn:-no fqdn}): healthy from all checkers"
    elif [ "${up:-0}" -gt 0 ]; then
      warn "Health check $id (${fqdn:-no fqdn}): healthy from some checkers, failing from others"
    else
      bad "Health check $id (${fqdn:-no fqdn}): failing"
    fi
  done <<<"$checks"
}

run_once() {
  PASS_COUNT=0; FAIL_COUNT=0; WARN_COUNT=0

  echo "========================================================"
  echo " ShopEase health check   $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "========================================================"
  printf ' Active region according to Parameter Store: %s\n' "$ACTIVE_REGION"

  if [ "$ACTIVE_REGION" = "$DR_REGION" ]; then
    printf '\n \033[33mA failover is in effect. Hyderabad is serving traffic.\033[0m\n'
  fi

  if [ "$SCOPE" != dr ]; then
    heading "Primary region ($PRIMARY_REGION, Mumbai)"
    check_endpoint "Mumbai" "$PRIMARY_ALB"
    check_fleet    "Mumbai" "$PRIMARY_ASG" "$PRIMARY_REGION"
    check_targets  "Mumbai" "$PRIMARY_TG"  "$PRIMARY_REGION"
    check_database "Mumbai" "$PRIMARY_DB"  "$PRIMARY_REGION"
    check_efs      "Mumbai" "$PRIMARY_EFS" "$PRIMARY_REGION"
    check_alarms   "Mumbai" "$PRIMARY_REGION"
  fi

  if [ "$SCOPE" != primary ]; then
    heading "DR region ($DR_REGION, Hyderabad)"
    if [ -z "$DR_ALB$DR_ASG$DR_DB" ]; then
      warn "The DR stack does not appear to be deployed yet"
      info "Deploy it with: bash scripts/deployment/deploy-dr.sh"
    else
      check_endpoint "Hyderabad" "$DR_ALB"
      check_fleet    "Hyderabad" "$DR_ASG" "$DR_REGION"
      check_targets  "Hyderabad" "$DR_TG"  "$DR_REGION"
      check_database "Hyderabad" "$DR_DB"  "$DR_REGION"
      check_alarms   "Hyderabad" "$DR_REGION"
    fi
  fi

  if [ "$SCOPE" = both ]; then
    check_backups
    check_route53
  fi

  echo
  echo "--------------------------------------------------------"
  printf ' %s passed   %s warnings   %s failed\n' "$PASS_COUNT" "$WARN_COUNT" "$FAIL_COUNT"
  echo "--------------------------------------------------------"

  if [ "$FAIL_COUNT" -eq 0 ]; then
    echo " Both regions look the way the design says they should."
  else
    echo " Something is wrong. Work through the FAIL lines above."
    echo " If the primary region is genuinely down, the next step is:"
    echo "   bash scripts/disaster-recovery/failover.sh"
  fi
}

if [ "$WATCH" = true ]; then
  # --watch is for use during a drill, where the interesting
  # thing is the transition rather than any single snapshot.
  echo "Watching every 30 seconds. Press Ctrl-C to stop."
  while true; do
    clear 2>/dev/null || true
    run_once
    sleep 30
  done
else
  run_once
  [ "$FAIL_COUNT" -eq 0 ] && exit 0 || exit 1
fi
