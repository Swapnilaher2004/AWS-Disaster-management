
#!/bin/bash
set -euo pipefail

# Required environment variables:
# DR_REGION
# DR_DB_IDENTIFIER
# DR_ASG_NAME
# DR_ALB_DNS

: "${DR_REGION:?Set DR_REGION}"
: "${DR_DB_IDENTIFIER:?Set DR_DB_IDENTIFIER}"
: "${DR_ASG_NAME:?Set DR_ASG_NAME}"
: "${DR_ALB_DNS:?Set DR_ALB_DNS}"

echo "========================================"
echo " ShopEase Disaster Recovery Failover"
echo "========================================"

read -r -p "Confirm that you want to promote the DR database and activate DR? (yes/no): " CONFIRM

if [[ "$CONFIRM" != "yes" ]]; then
  echo "Failover cancelled."
  exit 0
fi

echo "[1/3] Promoting DR RDS read replica..."

aws rds promote-read-replica \
  --db-instance-identifier "$DR_DB_IDENTIFIER" \
  --region "$DR_REGION" \
  --no-cli-pager

echo "Waiting for DR database to become available..."

aws rds wait db-instance-available \
  --db-instance-identifier "$DR_DB_IDENTIFIER" \
  --region "$DR_REGION"

echo "[2/3] Increasing DR application capacity..."

aws autoscaling update-auto-scaling-group \
  --auto-scaling-group-name "$DR_ASG_NAME" \
  --min-size 1 \
  --max-size 2 \
  --desired-capacity 2 \
  --region "$DR_REGION" \
  --no-cli-pager

echo "[3/3] DR activation request completed."

echo
echo "DR application endpoint:"
echo "http://$DR_ALB_DNS"

echo
echo "IMPORTANT:"
echo "- Confirm DR targets are healthy before directing users to this endpoint."
echo "- Update application configuration to use the promoted DR database."
echo "- Confirm the replicated EFS data is available and writable before relying on it."
echo "- Public DNS has not been changed automatically."
echo
echo "ShopEase DR failover steps completed."
