
output "vpc_id" {
  description = "Primary VPC ID"
  value       = module.networking.vpc_id
}

output "vpc_cidr" {
  description = "Primary VPC CIDR"
  value       = module.networking.vpc_cidr
}

output "availability_zones" {
  description = "Availability Zones used"
  value       = module.networking.availability_zones
}

output "public_subnet_ids" {
  description = "Public subnet IDs"
  value       = module.networking.public_subnet_ids
}

output "app_subnet_ids" {
  description = "Private application subnet IDs"
  value       = module.networking.app_subnet_ids
}

output "database_subnet_ids" {
  description = "Private database subnet IDs"
  value       = module.networking.database_subnet_ids
}

output "internet_gateway_id" {
  description = "Internet Gateway ID"
  value       = module.networking.internet_gateway_id
}

output "nat_gateway_ids" {
  description = "NAT Gateway IDs"
  value       = module.networking.nat_gateway_ids
}

output "alb_security_group_id" {
  description = "ALB Security Group ID"
  value       = module.security.alb_security_group_id
}

output "app_security_group_id" {
  description = "Application Security Group ID"
  value       = module.security.app_security_group_id
}

output "database_security_group_id" {
  description = "Database Security Group ID"
  value       = module.security.database_security_group_id
}

output "bastion_security_group_id" {
  description = "Bastion Security Group ID"
  value       = module.security.bastion_security_group_id
}

output "iam_administrator_group" {
  description = "ShopEase administrator group"
  value       = module.iam.administrator_group_name
}

output "iam_developer_group" {
  description = "ShopEase developer group"
  value       = module.iam.developer_group_name
}

output "iam_read_only_group" {
  description = "ShopEase auditor group"
  value       = module.iam.read_only_group_name
}

output "ec2_iam_role_arn" {
  description = "IAM role ARN for EC2 instances"
  value       = module.iam.ec2_role_arn
}

output "ec2_instance_profile" {
  description = "Instance profile for EC2"
  value       = module.iam.ec2_instance_profile_name
}

# --------------------------------------------------
# S3 Primary Region Outputs
# --------------------------------------------------

output "s3_primary_assets_bucket" {
  description = "Primary assets bucket"
  value       = module.s3.primary_assets_bucket_name
}

output "s3_primary_uploads_bucket" {
  description = "Primary uploads bucket"
  value       = module.s3.primary_uploads_bucket_name
}

output "s3_primary_logs_bucket" {
  description = "Primary logs bucket"
  value       = module.s3.primary_logs_bucket_name
}

# --------------------------------------------------
# S3 DR Region Outputs
# --------------------------------------------------

output "s3_dr_assets_bucket" {
  description = "DR assets bucket"
  value       = module.s3.replica_assets_bucket_name
}

output "s3_dr_uploads_bucket" {
  description = "DR uploads bucket"
  value       = module.s3.replica_uploads_bucket_name
}

output "s3_dr_logs_bucket" {
  description = "DR logs bucket"
  value       = module.s3.replica_logs_bucket_name
}

output "s3_replication_role_arn" {
  description = "S3 cross-region replication IAM role"
  value       = module.s3.replication_role_arn
}

# --------------------------------------------------
# Compute Outputs
# --------------------------------------------------

output "golden_ami_id" {
  description = "ShopEase Golden AMI ID"
  value       = module.compute.golden_ami_id
}

# --------------------------------------------------
# Load Balancer Outputs
# --------------------------------------------------

output "alb_dns_name" {
  description = "ShopEase ALB DNS name"
  value       = module.load_balancer.alb_dns_name
}

output "alb_arn" {
  description = "ShopEase ALB ARN"
  value       = module.load_balancer.alb_arn
}

# --------------------------------------------------
# Auto Scaling Outputs
# --------------------------------------------------

output "autoscaling_group_name" {
  description = "ShopEase application Auto Scaling Group"
  value       = module.autoscaling.autoscaling_group_name
}

output "launch_template_id" {
  description = "ShopEase application Launch Template"
  value       = module.autoscaling.launch_template_id
}

output "database_identifier" {
  description = "Primary RDS database identifier"
  value       = module.database.db_instance_identifier
}

output "database_endpoint" {
  description = "Primary RDS connection endpoint"
  value       = module.database.db_endpoint
}

output "database_name" {
  description = "ShopEase database name"
  value       = module.database.db_name
}

output "database_port" {
  description = "RDS MySQL port"
  value       = module.database.db_port
}

output "database_secret_arn" {
  description = "Secrets Manager ARN for database credentials"
  value       = module.database.master_user_secret_arn
}

output "primary_efs_id" {
  description = "Primary EFS filesystem ID"
  value       = module.efs.primary_efs_id
}

output "primary_efs_dns_name" {
  description = "Primary EFS DNS name"
  value       = module.efs.primary_efs_dns_name
}

output "primary_efs_security_group_id" {
  description = "EFS security group ID"
  value       = module.efs.primary_efs_security_group_id
}

output "primary_efs_mount_target_ids" {
  description = "Primary EFS mount target IDs"
  value       = module.efs.primary_mount_target_ids
}

output "dr_efs_id" {
  description = "Disaster recovery EFS filesystem ID"
  value       = module.efs.replica_efs_id
}

output "efs_replication_enabled" {
  description = "EFS replication status configured in Terraform"
  value       = module.efs.efs_replication_enabled
}

output "ebs_dlm_role_arn" {
  description = "IAM role used by EBS snapshot lifecycle manager"
  value       = module.ebs.dlm_role_arn
}

output "ebs_snapshot_policy_id" {
  description = "Daily EBS snapshot lifecycle policy ID"
  value       = module.ebs.dlm_policy_id
}

output "ebs_snapshot_policy_state" {
  description = "Daily EBS snapshot lifecycle policy state"
  value       = module.ebs.dlm_policy_state
}

output "cloudwatch_dashboard_name" {
  description = "ShopEase CloudWatch dashboard name"
  value       = module.monitoring.dashboard_name
}

output "cloudwatch_dashboard_arn" {
  description = "ShopEase CloudWatch dashboard ARN"
  value       = module.monitoring.dashboard_arn
}

output "cloudwatch_sns_topic_arn" {
  description = "SNS topic used for monitoring alerts"
  value       = module.monitoring.sns_topic_arn
}

output "cloudwatch_alarm_names" {
  description = "ShopEase CloudWatch alarm names"
  value       = module.monitoring.alarm_names
}

output "database_arn" {
  description = "Primary RDS database ARN for cross-region replication"
  value       = module.database.db_arn
}
