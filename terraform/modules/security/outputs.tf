
output "alb_security_group_id" {
  description = "Security Group ID for the Application Load Balancer"
  value       = aws_security_group.alb.id
}

output "app_security_group_id" {
  description = "Security Group ID for application instances"
  value       = aws_security_group.app.id
}

output "database_security_group_id" {
  description = "Security Group ID for the RDS database"
  value       = aws_security_group.database.id
}

output "bastion_security_group_id" {
  description = "Security Group ID for the optional bastion host"
  value       = aws_security_group.bastion.id
}
