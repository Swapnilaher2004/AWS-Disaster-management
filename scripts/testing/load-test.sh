#!/usr/bin/env bash
# --------------------------------------------------
# ShopEase Auto Scaling demonstration.
#
#   bash scripts/testing/load-test.sh                 # full cycle
#   bash scripts/testing/load-test.sh --duration 900
#   bash scripts/testing/load-test.sh --http-only
#   bash scripts/testing/load-test.sh --observe-only
#
# This script exists to fill in one number in the project
# report: "2 instances scaled to [N] under load". Getting that
# number honestly means actually pushing the fleet past 60%
# average CPU and watching what the Auto Scaling group does.
#
# Two ways to create load, and the script does both:
#
#   HTTP traffic
#     Concurrent curl loops against the load balancer. This
#     exercises the real request path, moves the ALB request
#     metrics and increments the custom session metric, so the
#     dashboard shows something recognisable.
#
#     On its own it is usually NOT enough. Each request is a
#     small JSON response, so the instances stay well under
#     60% CPU while the bottleneck sits in the round trip from
#     wherever this script is running.
#
#   CPU load placed on the instances
#     Sent through Systems Manager Run Command, so it needs no
#     SSH and no bastion hop. This is what reliably crosses the
#     threshold within one alarm period.
#
# The scale-in half of the cycle comes free: new instances
# launch without a CPU burner, so the fleet average falls, and
# once the burners stop the group drains back to its minimum.
# That is the second half of the requirement, and it takes
# longer than scale-out because of the cooldown.
# --------------------------------------------------

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

PROJECT_NAME="${PROJECT_NAME:-shopease}"
REGION="${AWS_REGION:-ap-south-1}"
DURATION=600
HTTP_CONCURRENCY="${HTTP_CONCURRENCY:-20}"
MODE=full

while [ $# -gt 0 ]; do
  case "$1" in
    --duration) DURATION="${2:?--duration needs a value in seconds}"; shift 2 ;;
    --concurrency) HTTP_CONCURRENCY="${2:?--concurrency needs a value}"; shift 2 ;;
    --region) REGION="${2:?--region needs a value}"; shift 2 ;;
    --http-only) MODE=http; shift ;;
    --cpu-only) MODE=cpu; shift ;;
    --observe-only) MODE=observe; shift ;;
    -h|--help) sed -n '3,36p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

command -v aws >/dev/null 2>&1 || { echo "aws CLI not found." >&2; exit 1; }
command -v curl >/dev/null 2>&1 || { echo "curl not found." >&2; exit 1; }

PRIMARY_DIR="$REPO_ROOT/terraform/environments/primary"

tf_out() { terraform -chdir="$PRIMARY_DIR" output -raw "$1" 2>/dev/null || echo ""; }

ALB_DNS="${ALB_DNS:-$(tf_out alb_dns_name)}"
ASG_NAME="${ASG_NAME:-$(tf_out autoscaling_group_name)}"

if [ -z "$ALB_DNS" ] || [ -z "$ASG_NAME" ]; then
  echo "ERROR: could not resolve the load balancer or Auto Scaling group." >&2
  echo "       Run this from a machine where the primary Terraform state is" >&2
  echo "       readable, or set ALB_DNS and ASG_NAME yourself." >&2
  exit 1
fi

BASE_URL="http://$ALB_DNS"

now() { date -u +%s; }
stamp() { date -u +%H:%M:%S; }
step() { printf '\n[%s] %s\n' "$(stamp)" "$1"; }

TMPDIR_RUN="$(mktemp -d 2>/dev/null || echo "${TMPDIR:-/tmp}/shopease-load-$$")"
mkdir -p "$TMPDIR_RUN"
TIMELINE="$TMPDIR_RUN/timeline.tsv"
: >"$TIMELINE"

CURL_PIDS=()
COMMAND_IDS=()
INSTANCE_IDS=""

# --------------------------------------------------
# Cleanup has to be reliable. If this script is interrupted
# halfway through, the CPU burners must still stop, or the
# fleet will sit at maximum capacity costing money until
# somebody notices.
# --------------------------------------------------
cleanup() {
  local code=$?
  trap - EXIT INT TERM

  if [ "${#CURL_PIDS[@]}" -gt 0 ]; then
    printf '\nStopping HTTP load generators.\n'
    for pid in "${CURL_PIDS[@]}"; do
      kill "$pid" 2>/dev/null || true
    done
    wait 2>/dev/null || true
  fi

  if [ -n "$INSTANCE_IDS" ]; then
    printf 'Stopping CPU load on the instances.\n'
    aws ssm send-command \
      --document-name "AWS-RunShellScript" \
      --instance-ids $INSTANCE_IDS \
      --comment "shopease load test: stop burners" \
      --parameters 'commands=["pkill -f shopease-burn || true","rm -f /tmp/shopease-burn.sh || true"]' \
      --region "$REGION" --no-cli-pager >/dev/null 2>&1 || \
      printf '  WARN: could not send the stop command. Check for stray processes:\n    pkill -f shopease-burn\n'
  fi

  exit "$code"
}
trap cleanup EXIT INT TERM

# --------------------------------------------------
describe_fleet() {
  aws autoscaling describe-auto-scaling-groups \
    --auto-scaling-group-names "$ASG_NAME" --region "$REGION" \
    --query 'AutoScalingGroups[0].[DesiredCapacity,MinSize,MaxSize,length(Instances[?LifecycleState==`InService`])]' \
    --output text 2>/dev/null || echo "0 0 0 0"
}

running_instance_ids() {
  aws autoscaling describe-auto-scaling-groups \
    --auto-scaling-group-names "$ASG_NAME" --region "$REGION" \
    --query 'AutoScalingGroups[0].Instances[?LifecycleState==`InService`].InstanceId' \
    --output text 2>/dev/null || echo ""
}

fleet_cpu() {
  # The alarm reads the ASG-wide average, so that is what this
  # reads too. A per-instance number would not predict the
  # scaling decision.
  aws cloudwatch get-metric-statistics \
    --namespace AWS/EC2 --metric-name CPUUtilization \
    --dimensions "Name=AutoScalingGroupName,Value=$ASG_NAME" \
    --start-time "$(date -u -d '10 minutes ago' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-10M +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)" \
    --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --period 60 --statistics Average --region "$REGION" \
    --query 'sort_by(Datapoints,&Timestamp)[-1].Average' \
    --output text 2>/dev/null || echo "None"
}

alarm_state() {
  aws cloudwatch describe-alarms --alarm-names "$1" --region "$REGION" \
    --query 'MetricAlarms[0].StateValue' --output text 2>/dev/null || echo "UNKNOWN"
}

healthy_targets() {
  local tg
  tg="$(tf_out target_group_arn)"
  [ -z "$tg" ] && { echo "?"; return; }
  aws elbv2 describe-target-health --target-group-arn "$tg" --region "$REGION" \
    --query 'length(TargetHealthDescriptions[?TargetHealth.State==`healthy`])' \
    --output text 2>/dev/null || echo "?"
}

sample() {
  local phase="$1"
  local desired min max inservice cpu high low healthy elapsed

  read -r desired min max inservice <<<"$(describe_fleet)"
  cpu="$(fleet_cpu)"
  high="$(alarm_state "${PROJECT_NAME}-asg-cpu-high")"
  low="$(alarm_state "${PROJECT_NAME}-asg-cpu-low")"
  healthy="$(healthy_targets)"
  elapsed=$(( $(now) - T0 ))

  local cpu_display="$cpu"
  [ "$cpu" = "None" ] && cpu_display="no data"
  [ "$cpu" != "None" ] && cpu_display="$(printf '%.1f%%' "$cpu" 2>/dev/null || echo "$cpu")"

  printf '  %4ds  %-8s  desired=%-2s in-service=%-2s healthy=%-2s cpu=%-9s high=%-16s low=%s\n' \
    "$elapsed" "$phase" "$desired" "$inservice" "$healthy" "$cpu_display" "$high" "$low"

  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$elapsed" "$(stamp)" "$phase" "$desired" "$inservice" "$healthy" "$cpu" "$high" >>"$TIMELINE"

  LAST_DESIRED="$desired"
  LAST_MIN="$min"
  LAST_MAX="$max"
  [ "${desired:-0}" -gt "${PEAK_DESIRED:-0}" ] 2>/dev/null && PEAK_DESIRED="$desired"
  if [ "$cpu" != "None" ]; then
    local cpu_int="${cpu%.*}"
    [ "${cpu_int:-0}" -gt "${PEAK_CPU:-0}" ] 2>/dev/null && PEAK_CPU="$cpu_int"
  fi
}

# --------------------------------------------------
echo "========================================================"
echo " ShopEase Auto Scaling demonstration"
echo "========================================================"
echo " Region            $REGION"
echo " Load balancer     $BASE_URL"
echo " Scaling group     $ASG_NAME"
echo " Mode              $MODE"
echo " Load duration     ${DURATION}s"

read -r START_DESIRED START_MIN START_MAX START_INSERVICE <<<"$(describe_fleet)"

echo
echo " Starting capacity: desired=$START_DESIRED (min=$START_MIN max=$START_MAX in-service=$START_INSERVICE)"

if [ "${START_MAX:-0}" -le "${START_DESIRED:-0}" ] 2>/dev/null; then
  echo
  echo " NOTE: desired already equals max, so there is no headroom"
  echo "       to scale into. Nothing will appear to happen."
fi

CODE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$BASE_URL/health" || echo 000)"
if [ "$CODE" != "200" ]; then
  echo
  echo "ERROR: $BASE_URL/health returned HTTP $CODE. The fleet is not serving." >&2
  echo "       Fix that before testing how it scales." >&2
  exit 1
fi
echo " Endpoint check:    HTTP 200"

T0="$(now)"
PEAK_DESIRED="$START_DESIRED"
PEAK_CPU=0
LAST_DESIRED="$START_DESIRED"
LAST_MIN="$START_MIN"
LAST_MAX="$START_MAX"

# --------------------------------------------------
if [ "$MODE" != observe ]; then
  step "Baseline before applying load"
  sample baseline
fi

# --------------------------------------------------
# HTTP load
# --------------------------------------------------
if [ "$MODE" = full ] || [ "$MODE" = http ]; then
  step "Starting $HTTP_CONCURRENCY concurrent HTTP workers"

  END_AT=$(( $(now) + DURATION ))

  worker() {
    local id="$1"
    local n=0
    while [ "$(date -u +%s)" -lt "$END_AT" ]; do
      curl -s -o /dev/null --max-time 5 "$BASE_URL/api/orders?limit=25" || true
      curl -s -o /dev/null --max-time 5 "$BASE_URL/api/info" || true
      curl -s -o /dev/null --max-time 5 "$BASE_URL/" || true

      # One write every tenth pass. Writes are what produce the
      # log lines behind the custom order metric, and they prove
      # the database path stays healthy while the fleet changes
      # shape underneath it.
      if [ $(( n % 10 )) -eq 0 ]; then
        curl -s -o /dev/null --max-time 5 \
          -X POST -H 'Content-Type: application/json' \
          --data "{\"customerName\":\"load-test-$id\",\"product\":\"load-test-item\",\"quantity\":1}" \
          "$BASE_URL/api/orders" || true
      fi
      n=$(( n + 1 ))
    done
  }

  for i in $(seq 1 "$HTTP_CONCURRENCY"); do
    worker "$i" &
    CURL_PIDS+=("$!")
  done

  echo "  ${#CURL_PIDS[@]} workers running against $BASE_URL"
fi

# --------------------------------------------------
# CPU load through Systems Manager
#
# The burner is a single shell line containing no double quotes,
# so it drops into a JSON document without escaping gymnastics.
# The literal ": shopease-burn" is a no-op that exists purely so
# the process can be found later with "pkill -f shopease-burn".
#
# Each burner carries its own deadline. If this script is killed
# before its cleanup trap runs, the load still stops on its own
# instead of leaving the fleet pinned at maximum capacity.
# --------------------------------------------------
if [ "$MODE" = full ] || [ "$MODE" = cpu ]; then
  step "Placing CPU load on the in-service instances"

  INSTANCE_IDS="$(running_instance_ids)"

  if [ -z "$INSTANCE_IDS" ]; then
    echo "  WARN: no in-service instances found, skipping CPU load."
  else
    echo "  Targets: $INSTANCE_IDS"

    BURN_SECONDS=$(( DURATION + 120 ))

    IDS_JSON=""
    for id in $INSTANCE_IDS; do
      IDS_JSON="${IDS_JSON}${IDS_JSON:+, }\"$id\""
    done

    cat >"$TMPDIR_RUN/send.json" <<JSON
{
  "DocumentName": "AWS-RunShellScript",
  "InstanceIds": [$IDS_JSON],
  "Comment": "shopease load test: start CPU burners",
  "TimeoutSeconds": 120,
  "Parameters": {
    "commands": [
      "C=\$(nproc 2>/dev/null || echo 1); i=0; while [ \$i -lt \$C ]; do setsid nohup sh -c ': shopease-burn; E=\$((\$(date +%s)+${BURN_SECONDS})); while [ \$(date +%s) -lt \$E ]; do :; done' >/dev/null 2>&1 & i=\$((i+1)); done; sleep 1; echo started \$C burners for ${BURN_SECONDS}s"
    ]
  }
}
JSON

    CMD_ID="$(aws ssm send-command \
      --cli-input-json "file://$TMPDIR_RUN/send.json" \
      --region "$REGION" --no-cli-pager \
      --query 'Command.CommandId' --output text 2>"$TMPDIR_RUN/ssm.err" || echo "")"

    if [ -z "$CMD_ID" ] || [ "$CMD_ID" = "None" ]; then
      echo "  WARN: Run Command was rejected:"
      head -5 "$TMPDIR_RUN/ssm.err" 2>/dev/null | sed 's/^/        /'
      echo "        The usual cause is that the SSM agent has not registered."
      echo "        Check with:"
      echo "          aws ssm describe-instance-information --region $REGION \\"
      echo "            --query 'InstanceInformationList[].InstanceId'"
      echo "        Continuing with HTTP load only."
      INSTANCE_IDS=""
    else
      COMMAND_IDS+=("$CMD_ID")
      echo "  Run Command sent: $CMD_ID"
      echo "  Burners self-terminate after ${BURN_SECONDS}s even if this script dies."

      sleep 10
      STATUS="$(aws ssm list-command-invocations --command-id "$CMD_ID" \
        --region "$REGION" --query 'CommandInvocations[].Status' \
        --output text 2>/dev/null || echo "")"
      echo "  Invocation status: ${STATUS:-pending}"
    fi
  fi
fi

# --------------------------------------------------
# Watch
# --------------------------------------------------
step "Watching the fleet. Samples every 30 seconds."
echo
echo "  The scale-out alarm needs the average to stay above 60% for"
echo "  2 consecutive periods, so expect the first new instance"
echo "  roughly 3 to 5 minutes after the load starts."
echo

WATCH_UNTIL=$(( T0 + DURATION ))
FIRST_SCALE_OUT_AT=""

while [ "$(now)" -lt "$WATCH_UNTIL" ]; do
  sample load
  if [ -z "$FIRST_SCALE_OUT_AT" ] && [ "${LAST_DESIRED:-0}" -gt "${START_DESIRED:-0}" ] 2>/dev/null; then
    FIRST_SCALE_OUT_AT=$(( $(now) - T0 ))
    printf '\n  >>> Scale-out observed at %ss: desired went from %s to %s\n\n' \
      "$FIRST_SCALE_OUT_AT" "$START_DESIRED" "$LAST_DESIRED"
  fi
  sleep 30
done

# --------------------------------------------------
step "Load period over. Stopping load and watching scale-in."
# --------------------------------------------------

if [ "${#CURL_PIDS[@]}" -gt 0 ]; then
  for pid in "${CURL_PIDS[@]}"; do kill "$pid" 2>/dev/null || true; done
  wait 2>/dev/null || true
  CURL_PIDS=()
fi

if [ -n "$INSTANCE_IDS" ]; then
  aws ssm send-command \
    --document-name "AWS-RunShellScript" \
    --instance-ids $INSTANCE_IDS \
    --comment "shopease load test: stop burners" \
    --parameters 'commands=["pkill -f shopease-burn || true","rm -f /tmp/shopease-burn.sh || true"]' \
    --region "$REGION" --no-cli-pager >/dev/null 2>&1 || true
  INSTANCE_IDS=""
fi

echo
echo "  Scale-in is deliberately slower than scale-out. The alarm"
echo "  needs the average below 30% for 2 periods, and the cooldown"
echo "  then blocks the next decision. Giving capacity back slowly"
echo "  is the correct behaviour: a fleet that shrinks eagerly"
echo "  ends up thrashing."
echo

COOLDOWN_WATCH=900
COOLDOWN_UNTIL=$(( $(now) + COOLDOWN_WATCH ))
FIRST_SCALE_IN_AT=""

while [ "$(now)" -lt "$COOLDOWN_UNTIL" ]; do
  sample recover

  if [ -z "$FIRST_SCALE_IN_AT" ] && [ "${LAST_DESIRED:-0}" -lt "${PEAK_DESIRED:-0}" ] 2>/dev/null; then
    FIRST_SCALE_IN_AT=$(( $(now) - T0 ))
    printf '\n  >>> Scale-in observed at %ss: desired went from %s to %s\n\n' \
      "$FIRST_SCALE_IN_AT" "$PEAK_DESIRED" "$LAST_DESIRED"
  fi

  if [ "${LAST_DESIRED:-0}" -le "${START_DESIRED:-0}" ] 2>/dev/null && [ -n "$FIRST_SCALE_IN_AT" ]; then
    echo "  The fleet is back to its starting capacity."
    break
  fi

  sleep 30
done

# --------------------------------------------------
# Report
# --------------------------------------------------
TOTAL=$(( $(now) - T0 ))
REPORT_DIR="$REPO_ROOT/docs/implementation"
mkdir -p "$REPORT_DIR"
REPORT="$REPORT_DIR/load-test-$(date -u +%Y%m%d-%H%M%S).md"

{
  echo "# ShopEase Auto Scaling test"
  echo
  echo "Run at $(date -u +%Y-%m-%dT%H:%M:%SZ) against a simulated e-commerce workload."
  echo
  echo "## Result"
  echo
  echo "| Measure | Value |"
  echo "| --- | --- |"
  echo "| Starting capacity | $START_DESIRED instance(s) |"
  echo "| Peak capacity | ${PEAK_DESIRED:-$START_DESIRED} instance(s) |"
  echo "| Configured maximum | ${LAST_MAX:-unknown} instance(s) |"
  echo "| Peak fleet-average CPU | ${PEAK_CPU:-0}% |"
  echo "| Time to first scale-out | ${FIRST_SCALE_OUT_AT:-not observed}${FIRST_SCALE_OUT_AT:+s} |"
  echo "| Time to first scale-in | ${FIRST_SCALE_IN_AT:-not observed}${FIRST_SCALE_IN_AT:+s} |"
  echo "| Load applied for | ${DURATION}s |"
  echo "| Total observation | ${TOTAL}s |"
  echo
  echo "Sentence for the project report:"
  echo
  echo "> Under load the Auto Scaling group went from $START_DESIRED instance(s)"
  echo "> to ${PEAK_DESIRED:-$START_DESIRED}, then returned to ${LAST_DESIRED:-$START_DESIRED} once the load stopped."
  echo
  echo "## Configuration under test"
  echo
  echo "- Scale out when fleet-average CPU is above 60%"
  echo "- Scale in when fleet-average CPU is below 30%"
  echo "- Capacity bounds: min ${LAST_MIN:-?}, max ${LAST_MAX:-?}"
  echo "- Load balancer: \`$ALB_DNS\`"
  echo "- Auto Scaling group: \`$ASG_NAME\`"
  echo
  echo "## Timeline"
  echo
  echo "| Elapsed | Clock (UTC) | Phase | Desired | In service | Healthy targets | Fleet CPU | CPU-high alarm |"
  echo "| --- | --- | --- | --- | --- | --- | --- | --- |"
  while IFS=$'\t' read -r elapsed clock phase desired inservice healthy cpu high; do
    cpu_fmt="$cpu"
    [ "$cpu" = "None" ] && cpu_fmt="no data"
    echo "| ${elapsed}s | $clock | $phase | $desired | $inservice | $healthy | $cpu_fmt | $high |"
  done <"$TIMELINE"
  echo
  echo "## Reading this"
  echo
  echo "Scale-out is not instant and is not supposed to be. The alarm"
  echo "requires two consecutive breaching periods before it fires, so"
  echo "a brief spike is ignored. Add instance boot time and health-check"
  echo "registration, and a few minutes from load to serving capacity is"
  echo "the expected shape rather than a fault."
  echo
  echo "If no scale-out appeared, the usual causes are: the load never"
  echo "pushed the fleet average past 60%, desired capacity was already"
  echo "at the maximum, or Run Command could not reach the instances so"
  echo "only HTTP load was applied."
} >"$REPORT"

echo
echo "========================================================"
echo " Auto Scaling test complete"
echo "========================================================"
echo " Starting capacity   $START_DESIRED"
echo " Peak capacity       ${PEAK_DESIRED:-$START_DESIRED}"
echo " Peak fleet CPU      ${PEAK_CPU:-0}%"
echo " First scale-out at  ${FIRST_SCALE_OUT_AT:-not observed}"
echo " First scale-in at   ${FIRST_SCALE_IN_AT:-not observed}"
echo
echo " Report: $REPORT"
echo
echo " Test orders created by this run are tagged with customer"
echo " names starting 'load-test-'. Remove them with:"
echo "   bash scripts/testing/database-test.sh --clean-load-test"
