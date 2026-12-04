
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

output "primary_logs_bucket_arn" {
  description = "ARN of the primary logs bucket, used as the ALB access log target"
  value       = aws_s3_bucket.primary["logs"].arn
}

output "primary_assets_bucket_arn" {
  description = "ARN of the primary assets bucket"
  value       = aws_s3_bucket.primary["assets"].arn
}

output "alb_access_logs_prefix" {
  description = "Key prefix reserved for ALB access logs"
  value       = var.alb_access_logs_prefix
}

output "alb_access_logs_ready" {
  description = "True when the logs bucket policy allows ALB log delivery"
  value       = var.enable_alb_access_logs
}

output "app_artifact_bucket" {
  description = "Bucket holding the uploaded application source"
  value       = aws_s3_bucket.primary["assets"].id
}

output "app_artifact_prefix" {
  description = "Key prefix holding the uploaded application source"
  value       = var.app_artifact_prefix
}

output "app_artifact_object_count" {
  description = "Number of application files uploaded to S3"
  value       = length(local.app_files)
}

output "app_artifact_version" {
  description = "Hash of the uploaded application source, so instances can tell when the deployed version changed"
  value       = var.app_source_dir == null ? "none" : md5(join(",", [for file in sort(tolist(local.app_files)) : filemd5("${var.app_source_dir}/${file}")]))
}
