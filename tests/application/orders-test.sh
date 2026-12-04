
#!/bin/bash
set -euo pipefail

# Required:
# APP_URL=http://your-alb-dns-name

: "${APP_URL:?Set APP_URL}"

echo "======================================"
echo " ShopEase Orders API Test"
echo "======================================"

echo
echo "[1/3] Checking health endpoint..."

curl --fail --silent --show-error \
  "$APP_URL/health"

echo
echo
echo "[2/3] Checking orders endpoint..."

curl --fail --silent --show-error \
  "$APP_URL/api/orders"

echo
echo
echo "[3/3] Creating a sample order..."

curl --fail --silent --show-error \
  --request POST \
  --header "Content-Type: application/json" \
  --data '{
    "customerName": "ShopEase Test Customer",
    "product": "Test Product",
    "quantity": 1
  }' \
  "$APP_URL/api/orders"

echo
echo
echo "Orders API test requests completed."
