
output "primary_assets_bucket_name" {
  description = "Primary static assets bucket"
  value       = aws_s3_bucket.primary["assets"].id
}

output "primary_uploads_bucket_name" {
  description = "Primary customer uploads bucket"
  value       = aws_s3_bucket.primary["uploads"].id
}

output "primary_logs_bucket_name" {
  description = "Primary operational logs bucket"
  value       = aws_s3_bucket.primary["logs"].id
}

output "replica_assets_bucket_name" {
  description = "DR static assets bucket"
  value       = aws_s3_bucket.replica["assets"].id
}

output "replica_uploads_bucket_name" {
  description = "DR customer uploads bucket"
  value       = aws_s3_bucket.replica["uploads"].id
}

output "replica_logs_bucket_name" {
  description = "DR operational logs bucket"
  value       = aws_s3_bucket.replica["logs"].id
}

output "primary_bucket_arns" {
  description = "ARNs of all primary S3 buckets"
  value = {
    for key, bucket in aws_s3_bucket.primary :
    key => bucket.arn
  }
}

output "replica_bucket_arns" {
  description = "ARNs of all DR S3 buckets"
  value = {
    for key, bucket in aws_s3_bucket.replica :
    key => bucket.arn
  }
}

output "replication_role_arn" {
  description = "IAM role used by S3 replication"
  value       = aws_iam_role.replication.arn
}
