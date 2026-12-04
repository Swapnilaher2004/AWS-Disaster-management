
#!/bin/bash
set -euo pipefail

# Required:
# APP_URL=http://your-alb-dns-name
#
# Optional:
# REQUEST_COUNT=100

: "${APP_URL:?Set APP_URL}"

REQUEST_COUNT="${REQUEST_COUNT:-100}"

if ! [[ "$REQUEST_COUNT" =~ ^[1-9][0-9]*$ ]]; then
  echo "REQUEST_COUNT must be a positive integer."
  exit 1
fi

SUCCESS=0
FAILED=0
TOTAL_TIME=0

echo "======================================"
echo " ShopEase Basic Load Test"
echo "======================================"

echo "Endpoint: $APP_URL"
echo "Requests: $REQUEST_COUNT"

for ((i=1; i<=REQUEST_COUNT; i++)); do
  RESULT=$(curl -sS -o /dev/null \
    -w "%{http_code} %{time_total}" \
    --connect-timeout 10 \
    --max-time 30 \
    "$APP_URL/health" || echo "000 0")

  STATUS=$(awk '{print $1}' <<< "$RESULT")
  TIME=$(awk '{print $2}' <<< "$RESULT")

  if [[ "$STATUS" == "200" ]]; then
    ((SUCCESS+=1))
  else
    ((FAILED+=1))
  fi

  TOTAL_TIME=$(awk -v a="$TOTAL_TIME" -v b="$TIME" \
    'BEGIN { printf "%.6f", a+b }')

  if (( i % 10 == 0 )); then
    echo "Completed $i / $REQUEST_COUNT requests"
  fi
done

AVERAGE_TIME=$(awk -v total="$TOTAL_TIME" -v count="$REQUEST_COUNT" \
  'BEGIN { printf "%.3f", total/count }')

echo
echo "========== RESULTS =========="
echo "Successful requests : $SUCCESS"
echo "Failed requests     : $FAILED"
echo "Average response    : ${AVERAGE_TIME}s"
echo "Total requests      : $REQUEST_COUNT"
echo "=============================="

if (( FAILED > 0 )); then
  echo "Some requests failed. Review the application and ALB."
  exit 1
fi

echo "All requests completed successfully."
