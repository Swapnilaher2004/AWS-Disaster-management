output "primary_efs_id" {
  description = "Primary EFS file system ID"
  value       = aws_efs_file_system.primary.id
}

output "primary_efs_arn" {
  description = "Primary EFS ARN, used as an AWS Backup selection target"
  value       = aws_efs_file_system.primary.arn
}

output "primary_efs_dns_name" {
  description = "Primary EFS DNS name"
  value       = aws_efs_file_system.primary.dns_name
}

output "primary_efs_security_group_id" {
  description = "Security group attached to the EFS mount targets"
  value       = aws_security_group.efs.id
}

output "primary_mount_target_ids" {
  description = "Primary EFS mount target IDs, one per Availability Zone"
  value       = aws_efs_mount_target.primary[*].id
}

output "uploads_access_point_id" {
  description = "Access point ID scoping clients to the uploads directory"
  value       = aws_efs_access_point.uploads.id
}

output "uploads_access_point_arn" {
  description = "Access point ARN"
  value       = aws_efs_access_point.uploads.arn
}

output "replica_efs_id" {
  description = "DR file system ID created by EFS replication. Feed this into the DR environment so it can build mount targets for it."
  value       = try(aws_efs_replication_configuration.primary_to_dr[0].destination[0].file_system_id, null)
}

output "replica_region" {
  description = "Region holding the replicated file system"
  value       = var.enable_replication ? var.replica_region : null
}

output "efs_replication_enabled" {
  description = "Whether cross-region replication is configured"
  value       = var.enable_replication
}
