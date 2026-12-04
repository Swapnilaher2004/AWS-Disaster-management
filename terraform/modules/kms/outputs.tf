output "key_id" {
  description = "Key ID of the primary multi-region key"
  value       = aws_kms_key.main.key_id
}

output "key_arn" {
  description = "ARN of the primary multi-region key"
  value       = aws_kms_key.main.arn
}

output "key_alias" {
  description = "Alias of the primary multi-region key"
  value       = aws_kms_alias.main.name
}

output "replica_key_arn" {
  description = "ARN of the DR replica key, or null when replication is disabled"
  value       = try(aws_kms_replica_key.dr[0].arn, null)
}

output "replica_key_id" {
  description = "Key ID of the DR replica key, or null when replication is disabled"
  value       = try(aws_kms_replica_key.dr[0].key_id, null)
}
