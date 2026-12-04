
#!/bin/bash
set -euo pipefail

# Required environment variables:
# PRIMARY_REGION
# PRIMARY_ASG_NAME
# DR_REGION
# DR_ASG_NAME
# PRIMARY_DB_READY=true

: "${PRIMARY_REGION:?Set PRIMARY_REGION}"
: "${PRIMARY_ASG_NAME:?Set PRIMARY_ASG_NAME}"
: "${DR_REGION:?Set DR_REGION}"
: "${DR_ASG_NAME:?Set DR_ASG_NAME}"

if [[ "${PRIMARY_DB_READY:-false}" != "true" ]]; then
  echo "Failback blocked."
  echo "Restore or synchronize the primary database from DR first."
  echo "Then set PRIMARY_DB_READY=true."
  exit 1
fi

echo "========================================"
echo " ShopEase Disaster Recovery Failback"
echo "========================================"

read -r -p "Confirm that the primary database is ready and tested? (yes/no): " CONFIRM

if [[ "$CONFIRM" != "yes" ]]; then
  echo "Failback cancelled."
  exit 0
fi

echo "[1/3] Scaling up primary application capacity..."

aws autoscaling update-auto-scaling-group \
  --auto-scaling-group-name "$PRIMARY_ASG_NAME" \
  --min-size 1 \
  --max-size 4 \
  --desired-capacity 2 \
  --region "$PRIMARY_REGION" \
  --no-cli-pager

echo "[2/3] Wait for primary application health and database connectivity."

echo "Do not continue until the primary application is confirmed healthy."
read -r -p "Is the primary application healthy? (yes/no): " HEALTHY

if [[ "$HEALTHY" != "yes" ]]; then
  echo "DR remains active. Failback stopped."
  exit 1
fi

echo "[3/3] Scaling down DR application capacity..."

aws autoscaling update-auto-scaling-group \
  --auto-scaling-group-name "$DR_ASG_NAME" \
  --min-size 0 \
  --max-size 2 \
  --desired-capacity 0 \
  --region "$DR_REGION" \
  --no-cli-pager

echo
echo "ShopEase failback capacity changes completed."
echo "Verify application traffic and database consistency."
echo "The DR database and EFS replication configuration need separate recovery planning."
