
output "primary_efs_id" {
  description = "Primary EFS filesystem ID"
  value       = aws_efs_file_system.primary.id
}

output "primary_efs_arn" {
  description = "Primary EFS ARN"
  value       = aws_efs_file_system.primary.arn
}

output "primary_efs_dns_name" {
  description = "Primary EFS DNS name"
  value       = aws_efs_file_system.primary.dns_name
}

output "primary_efs_security_group_id" {
  description = "Primary EFS security group ID"
  value       = aws_security_group.efs_primary.id
}

output "primary_mount_target_ids" {
  description = "Primary EFS mount target IDs"
  value = [
    for target in aws_efs_mount_target.primary :
    target.id
  ]
}

output "replica_efs_id" {
  description = "DR EFS filesystem ID"
  value       = aws_efs_file_system.replica.id
}

output "replica_efs_arn" {
  description = "DR EFS ARN"
  value       = aws_efs_file_system.replica.arn
}

output "efs_replication_enabled" {
  description = "Whether EFS replication is configured"
  value       = var.enable_replication
}
