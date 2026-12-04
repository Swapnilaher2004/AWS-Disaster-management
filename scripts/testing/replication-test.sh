
#!/bin/bash
set -euo pipefail

# Required:
# PRIMARY_REGION=ap-south-1
# DR_REGION=ap-south-2
# PRIMARY_S3_BUCKET=your-primary-bucket
# PRIMARY_EFS_ID=fs-xxxxxxxx
# DR_DB_IDENTIFIER=shopease-dr-mysql

: "${PRIMARY_REGION:?Set PRIMARY_REGION}"
: "${DR_REGION:?Set DR_REGION}"
: "${PRIMARY_S3_BUCKET:?Set PRIMARY_S3_BUCKET}"
: "${PRIMARY_EFS_ID:?Set PRIMARY_EFS_ID}"
: "${DR_DB_IDENTIFIER:?Set DR_DB_IDENTIFIER}"

echo "======================================"
echo " ShopEase Replication Test"
echo "======================================"

echo
echo "[1/3] Checking S3 replication configuration..."

aws s3api get-bucket-replication \
  --bucket "$PRIMARY_S3_BUCKET" \
  --region "$PRIMARY_REGION" \
  --query 'ReplicationConfiguration.Rules[*].[ID,Status,Destination.Bucket]' \
  --output table

echo
echo "[2/3] Checking EFS replication configuration..."

aws efs describe-replication-configurations \
  --file-system-id "$PRIMARY_EFS_ID" \
  --region "$PRIMARY_REGION" \
  --query 'Replications[*].[SourceFileSystemId,Destinations[0].Region,Destinations[0].Status,Destinations[0].FileSystemId]' \
  --output table

echo
echo "[3/3] Checking DR RDS replica..."

aws rds describe-db-instances \
  --db-instance-identifier "$DR_DB_IDENTIFIER" \
  --region "$DR_REGION" \
  --query 'DBInstances[0].[DBInstanceIdentifier,DBInstanceStatus,ReadReplicaSourceDBInstanceIdentifier,ReadReplicaDBInstanceIdentifiers]' \
  --output table

echo
echo "Replication configuration checks completed."
echo "Review the displayed statuses and replication lag separately."
