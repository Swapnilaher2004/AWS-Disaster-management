
output "dr_vpc_id" {
  description = "DR VPC ID"
  value       = module.networking.vpc_id
}

output "dr_alb_dns_name" {
  description = "DR Application Load Balancer DNS name"
  value       = module.load_balancer.alb_dns_name
}

output "dr_alb_arn" {
  description = "DR Application Load Balancer ARN"
  value       = module.load_balancer.alb_arn
}

output "dr_autoscaling_group_name" {
  description = "DR Auto Scaling Group name"
  value       = module.autoscaling.autoscaling_group_name
}

output "dr_ami_id" {
  description = "Copied application AMI ID in Hyderabad"
  value       = aws_ami_copy.application.id
}

output "dr_database_identifier" {
  description = "DR RDS read replica identifier"
  value       = aws_db_instance.dr_replica.identifier
}

output "dr_database_endpoint" {
  description = "DR RDS read replica endpoint"
  value       = aws_db_instance.dr_replica.endpoint
}

output "dr_database_arn" {
  description = "DR RDS read replica ARN"
  value       = aws_db_instance.dr_replica.arn
}

output "dr_efs_id" {
  description = "Replicated EFS ID mounted in the DR VPC"
  value       = var.replicated_efs_id
}

output "dr_efs_mount_target_ids" {
  description = "DR EFS mount target IDs"
  value       = aws_efs_mount_target.dr[*].id
}
