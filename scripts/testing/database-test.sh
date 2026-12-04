
#!/bin/bash
set -euo pipefail

# Required:
# AWS_REGION=ap-south-1
# DB_IDENTIFIER=shopease-mysql-primary

: "${AWS_REGION:?Set AWS_REGION}"
: "${DB_IDENTIFIER:?Set DB_IDENTIFIER}"

echo "======================================"
echo " ShopEase RDS Database Test"
echo "======================================"

DB_STATUS=$(aws rds describe-db-instances \
  --db-instance-identifier "$DB_IDENTIFIER" \
  --region "$AWS_REGION" \
  --query 'DBInstances[0].DBInstanceStatus' \
  --output text)

DB_ENDPOINT=$(aws rds describe-db-instances \
  --db-instance-identifier "$DB_IDENTIFIER" \
  --region "$AWS_REGION" \
  --query 'DBInstances[0].Endpoint.Address' \
  --output text)

MULTI_AZ=$(aws rds describe-db-instances \
  --db-instance-identifier "$DB_IDENTIFIER" \
  --region "$AWS_REGION" \
  --query 'DBInstances[0].MultiAZ' \
  --output text)

echo "Database: $DB_IDENTIFIER"
echo "Status: $DB_STATUS"
echo "Endpoint: $DB_ENDPOINT"
echo "Multi-AZ: $MULTI_AZ"

if [[ "$DB_STATUS" != "available" ]]; then
  echo "Database is not available."
  exit 1
fi

if [[ "$MULTI_AZ" != "True" && "$MULTI_AZ" != "true" ]]; then
  echo "Warning: database is not configured as Multi-AZ."
fi

echo
echo "Database status check completed."
