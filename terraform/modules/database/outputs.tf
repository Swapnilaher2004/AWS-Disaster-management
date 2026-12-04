
output "db_instance_identifier" {
  description = "RDS database identifier"
  value       = aws_db_instance.mysql.identifier
}

output "db_endpoint" {
  description = "RDS database connection endpoint"
  value       = aws_db_instance.mysql.endpoint
}

output "db_address" {
  description = "RDS database hostname"
  value       = aws_db_instance.mysql.address
}

output "db_port" {
  description = "RDS database port"
  value       = aws_db_instance.mysql.port
}

output "db_name" {
  description = "Database name"
  value       = aws_db_instance.mysql.db_name
}

output "db_arn" {
  description = "RDS database ARN"
  value       = aws_db_instance.mysql.arn
}

output "master_user_secret_arn" {
  description = "Secrets Manager ARN containing the RDS master credentials"
  value       = aws_db_instance.mysql.master_user_secret[0].secret_arn
}
