
#!/bin/bash
set -euo pipefail

# Required:
# APP_URL=http://your-alb-dns-name
# AWS_REGION=ap-south-1
# TARGET_GROUP_ARN=target-group-arn

: "${APP_URL:?Set APP_URL}"
: "${AWS_REGION:?Set AWS_REGION}"
: "${TARGET_GROUP_ARN:?Set TARGET_GROUP_ARN}"

echo "======================================"
echo " ShopEase Application Health Check"
echo "======================================"

echo
echo "[1/2] Checking application HTTP endpoint..."

HTTP_CODE=$(curl -sS -o /dev/null \
  -w "%{http_code}" \
  --connect-timeout 10 \
  --max-time 20 \
  "$APP_URL/health" || true)

echo "HTTP response: $HTTP_CODE"

if [[ "$HTTP_CODE" != "200" ]]; then
  echo "Application endpoint is unhealthy."
  exit 1
fi

echo
echo "[2/2] Checking ALB target health..."

aws elbv2 describe-target-health \
  --target-group-arn "$TARGET_GROUP_ARN" \
  --region "$AWS_REGION" \
  --query 'TargetHealthDescriptions[*].[Target.Id,TargetHealth.State,TargetHealth.Reason]' \
  --output table

UNHEALTHY_COUNT=$(aws elbv2 describe-target-health \
  --target-group-arn "$TARGET_GROUP_ARN" \
  --region "$AWS_REGION" \
  --query 'length(TargetHealthDescriptions[?TargetHealth.State!=`healthy`])' \
  --output text)

if [[ "$UNHEALTHY_COUNT" != "0" ]]; then
  echo "One or more targets are not healthy."
  exit 1
fi

echo
echo "ShopEase health check passed."
