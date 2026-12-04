#!/usr/bin/env bash
# --------------------------------------------------
# ShopEase teardown.
#
#   bash scripts/cleanup/cleanup.sh --plan     # show what would go
#   bash scripts/cleanup/cleanup.sh            # tear it all down
#   bash scripts/cleanup/cleanup.sh --sweep    # orphan sweep only
#
# "terraform destroy" on its own is not enough here, for three
# reasons that each cost real money if missed.
#
# 1. Order. The DR read replica must go before its source
#    database. Destroying the primary stack first leaves
#    Terraform waiting on a dependency it cannot see, because
#    the replica lives in a different state file.
#
# 2. Resources AWS owns, not Terraform. EFS cross-region
#    replication creates the destination file system itself.
#    Terraform never knew its id, so destroy does not remove
#    it. It stays, and it keeps billing.
#
# 3. Resources created on a schedule. Snapshots from the
#    lifecycle policy, AMIs and their snapshots, recovery
#    points copied into the DR vault: none of these are in any
#    state file, because they did not exist when apply ran.
#
# So this script destroys in the right order and then sweeps up
# everything the destroy could not reach.
#
# It asks before each destructive phase. --force skips the
# prompts, which is for CI, not for a Friday afternoon.
# --------------------------------------------------

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

PROJECT_NAME="${PROJECT_NAME:-shopease}"
PRIMARY_REGION="${PRIMARY_REGION:-ap-south-1}"
DR_REGION="${DR_REGION:-ap-south-2}"

MODE=full
FORCE=false
KEEP_SNAPSHOTS=false

while [ $# -gt 0 ]; do
  case "$1" in
    --plan|--dry-run) MODE=plan; shift ;;
    --sweep) MODE=sweep; shift ;;
    --dr-only) MODE=dr; shift ;;
    --force|--yes) FORCE=true; shift ;;
    --keep-snapshots) KEEP_SNAPSHOTS=true; shift ;;
    -h|--help) sed -n '3,30p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

command -v aws >/dev/null 2>&1 || { echo "aws CLI not found." >&2; exit 1; }
command -v terraform >/dev/null 2>&1 || { echo "terraform not found." >&2; exit 1; }

PRIMARY_DIR="$REPO_ROOT/terraform/environments/primary"
DR_DIR="$REPO_ROOT/terraform/environments/dr"
LOG_DIR="$REPO_ROOT/docs/implementation"
mkdir -p "$LOG_DIR"
LOG="$LOG_DIR/cleanup-$(date -u +%Y%m%d-%H%M%S).log"

stamp() { date -u +%H:%M:%S; }
say()  { printf '[%s] %s\n' "$(stamp)" "$1" | tee -a "$LOG"; }
step() { printf '\n[%s] \033[1m%s\033[0m\n' "$(stamp)" "$1" | tee -a "$LOG"; }
note() { printf '       %s\n' "$1" | tee -a "$LOG"; }
done_() { printf '  \033[32mdone\033[0m  %s\n' "$1" | tee -a "$LOG"; }
skip() { printf '  \033[33mskip\033[0m  %s\n' "$1" | tee -a "$LOG"; }
oops() { printf '  \033[31mfail\033[0m  %s\n' "$1" | tee -a "$LOG"; }

tf_out() { terraform -chdir="$1" output -raw "$2" 2>/dev/null || echo ""; }

confirm() {
  [ "$FORCE" = true ] && return 0
  printf '\n%s\n' "$1"
  printf "Type 'yes' to continue, anything else to stop: "
  read -r reply
  [ "$reply" = "yes" ]
}

# --------------------------------------------------
# What exists right now
# --------------------------------------------------

inventory() {
  local region="$1" label="$2"

  printf '\n  %s (%s)\n' "$label" "$region"

  local n

  n="$(aws ec2 describe-instances --region "$region" \
    --filters "Name=tag:Project,Values=$PROJECT_NAME" "Name=instance-state-name,Values=running,stopped,pending" \
    --query 'length(Reservations[].Instances[])' --output text 2>/dev/null || echo 0)"
  printf '    EC2 instances           %s\n' "${n:-0}"

  n="$(aws rds describe-db-instances --region "$region" \
    --query "length(DBInstances[?starts_with(DBInstanceIdentifier,'$PROJECT_NAME')])" \
    --output text 2>/dev/null || echo 0)"
  printf '    RDS instances           %s\n' "${n:-0}"

  n="$(aws elbv2 describe-load-balancers --region "$region" \
    --query "length(LoadBalancers[?starts_with(LoadBalancerName,'$PROJECT_NAME')])" \
    --output text 2>/dev/null || echo 0)"
  printf '    Load balancers          %s\n' "${n:-0}"

  n="$(aws ec2 describe-nat-gateways --region "$region" \
    --filter "Name=tag:Project,Values=$PROJECT_NAME" "Name=state,Values=available,pending" \
    --query 'length(NatGateways)' --output text 2>/dev/null || echo 0)"
  printf '    NAT gateways            %s   <- the main hourly cost\n' "${n:-0}"

  n="$(aws ec2 describe-addresses --region "$region" \
    --query 'length(Addresses)' --output text 2>/dev/null || echo 0)"
  printf '    Elastic IPs             %s\n' "${n:-0}"

  n="$(aws efs describe-file-systems --region "$region" \
    --query 'length(FileSystems)' --output text 2>/dev/null || echo 0)"
  printf '    EFS file systems        %s\n' "${n:-0}"

  n="$(aws ec2 describe-snapshots --owner-ids self --region "$region" \
    --query 'length(Snapshots)' --output text 2>/dev/null || echo 0)"
  printf '    EBS snapshots           %s\n' "${n:-0}"

  n="$(aws ec2 describe-images --owners self --region "$region" \
    --query 'length(Images)' --output text 2>/dev/null || echo 0)"
  printf '    AMIs                    %s\n' "${n:-0}"

  n="$(aws ec2 describe-volumes --region "$region" \
    --filters "Name=status,Values=available,in-use" \
    --query 'length(Volumes)' --output text 2>/dev/null || echo 0)"
  printf '    EBS volumes             %s\n' "${n:-0}"
}

show_inventory() {
  step "What exists right now"
  inventory "$PRIMARY_REGION" "Primary, Mumbai"
  inventory "$DR_REGION" "DR, Hyderabad"

  printf '\n  Global\n'
  local n
  n="$(aws route53 list-health-checks --query 'length(HealthChecks)' --output text 2>/dev/null || echo 0)"
  printf '    Route 53 health checks  %s\n' "${n:-0}"
  n="$(aws s3api list-buckets --query "length(Buckets[?contains(Name,'$PROJECT_NAME')])" --output text 2>/dev/null || echo 0)"
  printf '    S3 buckets              %s\n' "${n:-0}"
}

# --------------------------------------------------
# Scale fleets to zero first.
#
# Not strictly required, but it stops the Auto Scaling group
# launching a replacement for every instance the destroy
# terminates, which otherwise turns a five minute teardown into
# a race.
# --------------------------------------------------

quiesce_fleet() {
  local asg="$1" region="$2" label="$3"

  [ -z "$asg" ] && { skip "$label has no Auto Scaling group to quiesce"; return; }

  if aws autoscaling update-auto-scaling-group \
       --auto-scaling-group-name "$asg" \
       --min-size 0 --max-size 0 --desired-capacity 0 \
       --region "$region" --no-cli-pager 2>/dev/null; then
    done_ "$label fleet set to zero ($asg)"
  else
    skip "$label fleet $asg could not be scaled (it may already be gone)"
  fi
}

# --------------------------------------------------
# Remove the guardrails that exist precisely to stop this.
# --------------------------------------------------

drop_protections() {
  local region="$1" label="$2"

  local lbs
  lbs="$(aws elbv2 describe-load-balancers --region "$region" \
    --query "LoadBalancers[?starts_with(LoadBalancerName,'$PROJECT_NAME')].LoadBalancerArn" \
    --output text 2>/dev/null || echo "")"

  for arn in $lbs; do
    aws elbv2 modify-load-balancer-attributes --load-balancer-arn "$arn" \
      --attributes Key=deletion_protection.enabled,Value=false \
      --region "$region" --no-cli-pager >/dev/null 2>&1 \
      && done_ "$label load balancer deletion protection cleared" \
      || skip "$label load balancer protection unchanged"
  done

  local dbs
  dbs="$(aws rds describe-db-instances --region "$region" \
    --query "DBInstances[?starts_with(DBInstanceIdentifier,'$PROJECT_NAME')].[DBInstanceIdentifier,DeletionProtection]" \
    --output text 2>/dev/null || echo "")"

  while read -r db prot; do
    [ -z "$db" ] && continue
    [ "$prot" != "True" ] && continue
    aws rds modify-db-instance --db-instance-identifier "$db" \
      --no-deletion-protection --apply-immediately \
      --region "$region" --no-cli-pager >/dev/null 2>&1 \
      && done_ "$label database $db deletion protection cleared" \
      || oops "$label database $db protection could not be cleared"
  done <<<"$dbs"
}

# --------------------------------------------------
# EFS replication. This is the one that gets forgotten.
#
# The destination file system was created by AWS when
# replication was configured. Terraform has no record of it, so
# destroying the primary stack removes the replication
# configuration and leaves the file system behind, still
# billing, in a region nobody is looking at.
# --------------------------------------------------

release_efs_replication() {
  local src
  src="$(tf_out "$PRIMARY_DIR" efs_id)"

  if [ -z "$src" ]; then
    skip "No primary EFS id in state, so nothing to unlink"
    return
  fi

  local dest
  dest="$(aws efs describe-replication-configurations \
    --file-system-id "$src" --region "$PRIMARY_REGION" \
    --query 'Replications[0].Destinations[0].FileSystemId' \
    --output text 2>/dev/null || echo "")"

  if [ -z "$dest" ] || [ "$dest" = "None" ]; then
    skip "No EFS replication configuration found"
  else
    say "The replicated file system in $DR_REGION is $dest"
    note "Recording it now, because after the destroy there is no way"
    note "to work out which file system it was."
    echo "$dest" >"$LOG_DIR/.efs-replica-id"

    if aws efs delete-replication-configuration \
         --source-file-system-id "$src" --region "$PRIMARY_REGION" >/dev/null 2>&1; then
      done_ "Replication configuration deleted"
      note "The destination file system is now writable and standalone."
    else
      skip "Replication configuration could not be deleted (already gone?)"
    fi
  fi
}

delete_orphan_efs() {
  local ids=""

  [ -f "$LOG_DIR/.efs-replica-id" ] && ids="$(cat "$LOG_DIR/.efs-replica-id")"

  # Also look for anything left in the DR region, since the
  # recorded id only helps if this script ran the destroy.
  #
  # Scoped by tag rather than taking every file system in
  # the region. A replicated file system inherits the
  # source's tags, so the project tag is there; anything
  # else in the account belongs to somebody else and is
  # not this script's business.
  local found
  found="$(aws efs describe-file-systems --region "$DR_REGION" \
    --query "FileSystems[?Tags[?Key=='Project' && Value=='$PROJECT_NAME']].FileSystemId" \
    --output text 2>/dev/null || echo "")"

  local all
  all="$(printf '%s %s\n' "$ids" "$found" | tr ' ' '\n' | sort -u | grep -v '^$' || true)"

  [ -z "$all" ] && { skip "No EFS file systems left in $DR_REGION"; return; }

  for fs in $all; do
    aws efs describe-file-systems --file-system-id "$fs" --region "$DR_REGION" >/dev/null 2>&1 || continue

    # Mount targets hold a file system hostage. Remove them and
    # wait, because deletion is not synchronous.
    local mts
    mts="$(aws efs describe-mount-targets --file-system-id "$fs" --region "$DR_REGION" \
      --query 'MountTargets[].MountTargetId' --output text 2>/dev/null || echo "")"

    for mt in $mts; do
      aws efs delete-mount-target --mount-target-id "$mt" --region "$DR_REGION" >/dev/null 2>&1 \
        && note "Deleted mount target $mt"
    done

    if [ -n "$mts" ]; then
      note "Waiting up to 2 minutes for mount targets to clear"
      local waited=0
      while [ "$waited" -lt 120 ]; do
        local left
        left="$(aws efs describe-mount-targets --file-system-id "$fs" --region "$DR_REGION" \
          --query 'length(MountTargets)' --output text 2>/dev/null || echo 0)"
        [ "${left:-0}" -eq 0 ] && break
        sleep 10
        waited=$((waited + 10))
      done
    fi

    if aws efs delete-file-system --file-system-id "$fs" --region "$DR_REGION" >/dev/null 2>&1; then
      done_ "Deleted orphaned EFS $fs in $DR_REGION"
    else
      oops "Could not delete EFS $fs. Delete it by hand:"
      note "aws efs delete-file-system --file-system-id $fs --region $DR_REGION"
    fi
  done

  rm -f "$LOG_DIR/.efs-replica-id"
}

# --------------------------------------------------
terraform_destroy() {
  local dir="$1" label="$2"

  if [ ! -f "$dir/terraform.tfvars" ] && [ ! -d "$dir/.terraform" ]; then
    skip "$label was never initialised, so there is nothing to destroy"
    return 0
  fi

  local state_count
  state_count="$(terraform -chdir="$dir" state list 2>/dev/null | wc -l | tr -d ' ')"

  if [ "${state_count:-0}" -eq 0 ]; then
    skip "$label state is empty"
    return 0
  fi

  say "$label holds ${state_count} resources in state"

  if terraform -chdir="$dir" destroy -auto-approve 2>&1 | tee -a "$LOG" | tail -5; then
    done_ "$label destroyed"
    return 0
  fi

  # A first destroy commonly fails on one stubborn resource. A
  # second pass usually clears it, because the thing that was
  # holding it is now gone.
  oops "$label destroy reported errors. Retrying once."
  if terraform -chdir="$dir" destroy -auto-approve 2>&1 | tee -a "$LOG" | tail -20; then
    done_ "$label destroyed on the second pass"
    return 0
  fi

  oops "$label still has resources. What is left:"
  terraform -chdir="$dir" state list 2>/dev/null | sed 's/^/       /' | tee -a "$LOG"
  return 1
}

# --------------------------------------------------
sweep_snapshots() {
  if [ "$KEEP_SNAPSHOTS" = true ]; then
    skip "Keeping snapshots and AMIs (--keep-snapshots)"
    return
  fi

  for region in "$PRIMARY_REGION" "$DR_REGION"; do
    # AMIs first. An AMI holds a reference to its snapshot, so
    # deleting the snapshot first fails.
    local images
    images="$(aws ec2 describe-images --owners self --region "$region" \
      --query "Images[?starts_with(Name,'$PROJECT_NAME')].ImageId" \
      --output text 2>/dev/null || echo "")"

    for ami in $images; do
      aws ec2 deregister-image --image-id "$ami" --region "$region" >/dev/null 2>&1 \
        && done_ "Deregistered AMI $ami in $region" \
        || skip "AMI $ami in $region could not be deregistered"
    done

    local snaps
    snaps="$(aws ec2 describe-snapshots --owner-ids self --region "$region" \
      --query 'Snapshots[].SnapshotId' --output text 2>/dev/null || echo "")"

    local count=0
    for snap in $snaps; do
      if aws ec2 delete-snapshot --snapshot-id "$snap" --region "$region" >/dev/null 2>&1; then
        count=$((count + 1))
      fi
    done
    [ "$count" -gt 0 ] && done_ "Deleted $count snapshot(s) in $region"

    # RDS snapshots are separate from EBS ones and are easy to
    # miss, including the automatic final snapshot a destroy may
    # have just taken.
    local dbsnaps
    dbsnaps="$(aws rds describe-db-snapshots --snapshot-type manual --region "$region" \
      --query "DBSnapshots[?starts_with(DBSnapshotIdentifier,'$PROJECT_NAME')].DBSnapshotIdentifier" \
      --output text 2>/dev/null || echo "")"

    for s in $dbsnaps; do
      aws rds delete-db-snapshot --db-snapshot-identifier "$s" --region "$region" \
        --no-cli-pager >/dev/null 2>&1 \
        && done_ "Deleted RDS snapshot $s in $region"
    done
  done
}

sweep_backup_vaults() {
  for region in "$PRIMARY_REGION" "$DR_REGION"; do
    local vaults
    vaults="$(aws backup list-backup-vaults --region "$region" \
      --query "BackupVaultList[?contains(BackupVaultName,'$PROJECT_NAME')].BackupVaultName" \
      --output text 2>/dev/null || echo "")"

    for vault in $vaults; do
      local points
      points="$(aws backup list-recovery-points-by-backup-vault \
        --backup-vault-name "$vault" --region "$region" \
        --query 'RecoveryPoints[].RecoveryPointArn' --output text 2>/dev/null || echo "")"

      local n=0
      for arn in $points; do
        aws backup delete-recovery-point --backup-vault-name "$vault" \
          --recovery-point-arn "$arn" --region "$region" >/dev/null 2>&1 && n=$((n + 1))
      done
      [ "$n" -gt 0 ] && done_ "Deleted $n recovery point(s) from $vault in $region"

      aws backup delete-backup-vault --backup-vault-name "$vault" --region "$region" \
        >/dev/null 2>&1 && done_ "Deleted vault $vault in $region"
    done
  done
}

sweep_log_groups() {
  for region in "$PRIMARY_REGION" "$DR_REGION"; do
    local groups
    groups="$(aws logs describe-log-groups --region "$region" \
      --log-group-name-prefix "/aws/$PROJECT_NAME" \
      --query 'logGroups[].logGroupName' --output text 2>/dev/null || echo "")"

    local extra
    extra="$(aws logs describe-log-groups --region "$region" \
      --log-group-name-prefix "/$PROJECT_NAME" \
      --query 'logGroups[].logGroupName' --output text 2>/dev/null || echo "")"

    local n=0
    for g in $groups $extra; do
      aws logs delete-log-group --log-group-name "$g" --region "$region" >/dev/null 2>&1 && n=$((n + 1))
    done
    [ "$n" -gt 0 ] && done_ "Deleted $n log group(s) in $region"
  done
}

sweep_parameters() {
  for region in "$PRIMARY_REGION" "$DR_REGION"; do
    local params
    params="$(aws ssm describe-parameters --region "$region" \
      --parameter-filters "Key=Name,Option=BeginsWith,Values=/$PROJECT_NAME" \
      --query 'Parameters[].Name' --output text 2>/dev/null || echo "")"

    local n=0
    for p in $params; do
      aws ssm delete-parameter --name "$p" --region "$region" >/dev/null 2>&1 && n=$((n + 1))
    done
    [ "$n" -gt 0 ] && done_ "Deleted $n SSM parameter(s) in $region"
  done
}

sweep_health_checks() {
  local checks
  checks="$(aws route53 list-health-checks \
    --query 'HealthChecks[].[Id,CallerReference]' --output text 2>/dev/null || echo "")"

  while read -r id ref; do
    [ -z "$id" ] && continue
    case "$ref" in
      *"$PROJECT_NAME"*)
        aws route53 delete-health-check --health-check-id "$id" >/dev/null 2>&1 \
          && done_ "Deleted health check $id" \
          || skip "Health check $id could not be deleted (still referenced by a record?)"
        ;;
    esac
  done <<<"$checks"
}

report_kms() {
  for region in "$PRIMARY_REGION" "$DR_REGION"; do
    local keys
    keys="$(aws kms list-keys --region "$region" --query 'Keys[].KeyId' --output text 2>/dev/null || echo "")"

    for k in $keys; do
      local meta
      meta="$(aws kms describe-key --key-id "$k" --region "$region" \
        --query 'KeyMetadata.[KeyState,DeletionDate,Description]' --output text 2>/dev/null || echo "")"
      case "$meta" in
        PendingDeletion*"$PROJECT_NAME"*|*"$PROJECT_NAME"*PendingDeletion*)
          note "KMS $k in $region is pending deletion: $(printf '%s' "$meta" | awk '{print $2}')"
          ;;
      esac
    done
  done

  note "KMS keys cannot be deleted immediately. The minimum waiting period"
  note "is 7 days, and a key in PendingDeletion costs nothing, so there is"
  note "nothing further to do about them."
}

check_s3_empty() {
  local buckets
  buckets="$(aws s3api list-buckets \
    --query "Buckets[?contains(Name,'$PROJECT_NAME')].Name" --output text 2>/dev/null || echo "")"

  [ -z "$buckets" ] && { done_ "No S3 buckets left"; return; }

  for b in $buckets; do
    local versions
    versions="$(aws s3api list-object-versions --bucket "$b" \
      --query 'length(Versions[])' --output text 2>/dev/null || echo 0)"
    oops "Bucket $b still exists (${versions:-0} object version(s))"
    note "Versioned buckets need every version removed. Empty and delete it with:"
    note "aws s3 rb s3://$b --force"
  done
}

# --------------------------------------------------
# Main
# --------------------------------------------------

echo "========================================================" | tee "$LOG"
echo " ShopEase teardown   $(date -u +%Y-%m-%dT%H:%M:%SZ)" | tee -a "$LOG"
echo "========================================================" | tee -a "$LOG"
echo " Project   $PROJECT_NAME" | tee -a "$LOG"
echo " Primary   $PRIMARY_REGION" | tee -a "$LOG"
echo " DR        $DR_REGION" | tee -a "$LOG"
echo " Mode      $MODE" | tee -a "$LOG"
echo " Log       $LOG" | tee -a "$LOG"

if [ "$MODE" = plan ]; then
  show_inventory
  echo
  step "This was a plan. Nothing was changed."
  note "A real teardown would, in order:"
  note "  1. scale both Auto Scaling groups to zero"
  note "  2. clear load balancer and database deletion protection"
  note "  3. terraform destroy the DR stack, so the replica goes first"
  note "  4. delete the EFS replication configuration"
  note "  5. terraform destroy the primary stack"
  note "  6. sweep AMIs, snapshots, recovery points, log groups,"
  note "     SSM parameters, health checks and the orphaned DR file system"
  echo
  note "Run it for real with: bash scripts/cleanup/cleanup.sh"
  exit 0
fi

if [ "$MODE" = sweep ]; then
  step "Orphan sweep only. No Terraform state is touched."
  sweep_snapshots
  sweep_backup_vaults
  sweep_log_groups
  sweep_parameters
  sweep_health_checks
  delete_orphan_efs
  check_s3_empty
  report_kms
  echo
  done_ "Sweep complete. Log: $LOG"
  exit 0
fi

show_inventory

echo
echo "--------------------------------------------------------"
echo " This deletes the ShopEase infrastructure in BOTH regions."
echo " Everything goes: the database and its data, the uploads"
echo " file system, the buckets and their contents, the"
echo " snapshots and the backups."
echo
echo " There is no undo. The point of a case-study teardown is"
echo " to stop the bill, so nothing is kept back by default."
echo " Use --keep-snapshots if you want the snapshots and AMIs"
echo " to survive."
echo "--------------------------------------------------------"

if [ "$FORCE" != true ]; then
  printf "\nType the project name (%s) to proceed: " "$PROJECT_NAME"
  read -r typed
  if [ "$typed" != "$PROJECT_NAME" ]; then
    echo "Cancelled. Nothing was changed."
    exit 0
  fi
fi

T0="$(date -u +%s)"

# --------------------------------------------------
step "Phase 1: quiescing both fleets"
# --------------------------------------------------
quiesce_fleet "$(tf_out "$DR_DIR" dr_autoscaling_group_name)" "$DR_REGION" "DR"
quiesce_fleet "$(tf_out "$PRIMARY_DIR" autoscaling_group_name)" "$PRIMARY_REGION" "Primary"

# --------------------------------------------------
step "Phase 2: clearing deletion protection"
# --------------------------------------------------
drop_protections "$DR_REGION" "DR"
drop_protections "$PRIMARY_REGION" "Primary"

# --------------------------------------------------
step "Phase 3: destroying the DR stack"
# --------------------------------------------------
note "The DR read replica has to go before its source database."
note "Terraform cannot see that dependency, because the two live in"
note "separate state files, so the order is enforced here instead."
terraform_destroy "$DR_DIR" "DR stack"
DR_RESULT=$?

if [ "$MODE" = dr ]; then
  echo
  step "Stopping after the DR stack, as asked (--dr-only)"
  note "The primary region is untouched and still serving."
  note "Note that DR coverage is now gone: a regional failure in"
  note "$PRIMARY_REGION has nowhere to fail over to."
  exit "$DR_RESULT"
fi

# --------------------------------------------------
step "Phase 4: releasing EFS cross-region replication"
# --------------------------------------------------
release_efs_replication

# --------------------------------------------------
step "Phase 5: destroying the primary stack"
# --------------------------------------------------
note "This is the slow one. NAT gateways, the database and the load"
note "balancer each take several minutes to delete."
terraform_destroy "$PRIMARY_DIR" "Primary stack"

# --------------------------------------------------
step "Phase 6: sweeping what the destroy could not reach"
# --------------------------------------------------
delete_orphan_efs
sweep_snapshots
sweep_backup_vaults
sweep_log_groups
sweep_parameters
sweep_health_checks
check_s3_empty
report_kms

# --------------------------------------------------
step "Phase 7: confirming the bill will stop"
# --------------------------------------------------

REMAINING=0
for region in "$PRIMARY_REGION" "$DR_REGION"; do
  for pair in \
    "NAT gateways:$(aws ec2 describe-nat-gateways --region "$region" --filter "Name=state,Values=available,pending" --query 'length(NatGateways)' --output text 2>/dev/null || echo 0)" \
    "Elastic IPs:$(aws ec2 describe-addresses --region "$region" --query 'length(Addresses)' --output text 2>/dev/null || echo 0)" \
    "EC2 instances:$(aws ec2 describe-instances --region "$region" --filters "Name=instance-state-name,Values=running,pending,stopping,stopped" --query 'length(Reservations[].Instances[])' --output text 2>/dev/null || echo 0)" \
    "RDS instances:$(aws rds describe-db-instances --region "$region" --query 'length(DBInstances)' --output text 2>/dev/null || echo 0)" \
    "Load balancers:$(aws elbv2 describe-load-balancers --region "$region" --query 'length(LoadBalancers)' --output text 2>/dev/null || echo 0)" \
    "EFS file systems:$(aws efs describe-file-systems --region "$region" --query 'length(FileSystems)' --output text 2>/dev/null || echo 0)" \
    "EBS volumes:$(aws ec2 describe-volumes --region "$region" --query 'length(Volumes)' --output text 2>/dev/null || echo 0)"
  do
    label="${pair%%:*}"
    count="${pair##*:}"
    if [ "${count:-0}" -gt 0 ] 2>/dev/null; then
      oops "$region still has ${count} ${label}"
      REMAINING=$((REMAINING + count))
    fi
  done
done

ELAPSED=$(( $(date -u +%s) - T0 ))

echo | tee -a "$LOG"
echo "========================================================" | tee -a "$LOG"
if [ "$REMAINING" -eq 0 ]; then
  echo " Teardown complete. Nothing billable is left." | tee -a "$LOG"
else
  echo " Teardown finished with ${REMAINING} billable resource(s) left." | tee -a "$LOG"
  echo " Work through the 'fail' lines above. Those are the ones" | tee -a "$LOG"
  echo " that keep charging." | tee -a "$LOG"
fi
echo "========================================================" | tee -a "$LOG"
echo " Took ${ELAPSED}s" | tee -a "$LOG"
echo " Log  $LOG" | tee -a "$LOG"
echo | tee -a "$LOG"
echo " Worth knowing:" | tee -a "$LOG"
echo " - KMS keys sit in PendingDeletion for 7 days. They cost" | tee -a "$LOG"
echo "   nothing while they wait." | tee -a "$LOG"
echo " - Secrets Manager keeps deleted secrets for a recovery" | tee -a "$LOG"
echo "   window. A redeploy within that window fails on the name," | tee -a "$LOG"
echo "   so force it if you need to:" | tee -a "$LOG"
echo "     aws secretsmanager delete-secret --secret-id $PROJECT_NAME/database/credentials \\" | tee -a "$LOG"
echo "       --force-delete-without-recovery --region $PRIMARY_REGION" | tee -a "$LOG"
echo " - Check the bill in two days, not two minutes. Some charges" | tee -a "$LOG"
echo "   land late." | tee -a "$LOG"
echo " - If anything was missed, run the sweep again on its own:" | tee -a "$LOG"
echo "     bash scripts/cleanup/cleanup.sh --sweep" | tee -a "$LOG"

[ "$REMAINING" -eq 0 ] && exit 0 || exit 1
