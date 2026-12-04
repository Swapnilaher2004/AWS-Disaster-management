output "db_instance_identifier" {
  description = "RDS database identifier"
  value       = aws_db_instance.mysql.identifier
}

output "db_endpoint" {
  description = "RDS connection endpoint, host and port"
  value       = aws_db_instance.mysql.endpoint
}

output "db_address" {
  description = "RDS hostname"
  value       = aws_db_instance.mysql.address
}

output "db_port" {
  description = "RDS port"
  value       = aws_db_instance.mysql.port
}

output "db_name" {
  description = "Database name"
  value       = aws_db_instance.mysql.db_name
}

output "db_arn" {
  description = "RDS ARN, used as the source for the cross-region read replica"
  value       = aws_db_instance.mysql.arn
}

output "db_availability_zone" {
  description = "Availability Zone currently hosting the writer"
  value       = aws_db_instance.mysql.availability_zone
}

output "db_multi_az" {
  description = "Whether a synchronous standby is running"
  value       = aws_db_instance.mysql.multi_az
}

output "db_subnet_group_name" {
  description = "Database subnet group name"
  value       = aws_db_subnet_group.main.name
}

output "backup_retention_period" {
  description = "Point-in-time restore window in days"
  value       = aws_db_instance.mysql.backup_retention_period
}

output "secret_name" {
  description = "Secrets Manager secret NAME holding the credentials. Instances look the secret up by name so the same AMI works in both regions."
  value       = aws_secretsmanager_secret.database.name
}

output "secret_arn" {
  description = "Secrets Manager secret ARN in the primary region"
  value       = aws_secretsmanager_secret.database.arn
}

output "secret_replica_regions" {
  description = "Regions the credentials secret is replicated to"
  value       = [for replica in aws_secretsmanager_secret.database.replica : replica.region]
}

output "master_username" {
  description = "Master username"
  value       = var.master_username
}
