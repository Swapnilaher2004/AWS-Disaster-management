# ==================================================
# Primary region outputs
#
# The values marked "feed into the DR stack" are exactly what
# scripts/deployment/deploy-dr.sh reads to build the DR
# terraform.tfvars, so the two states stay in step without
# anything being copied by hand.
# ==================================================

# --------------------------------------------------
# Start here
# --------------------------------------------------

output "application_url" {
  description = "Open this. The public entry point to ShopEase."
  value       = module.load_balancer.alb_url
}

output "next_steps" {
  description = "What to do once the apply finishes"
  value = join("\n", compact([
    "1. Open ${module.load_balancer.alb_url} to confirm the platform is serving.",
    "2. Check target health: aws elbv2 describe-target-health --target-group-arn ${module.load_balancer.target_group_arn} --region ${var.aws_region}",
    var.notification_email == null ? "3. Set notification_email in terraform.tfvars to receive alarms." : "3. Confirm the SNS subscription email sent to ${var.notification_email}, or no alarm will ever reach you.",
    "4. Deploy the DR region: bash scripts/deployment/deploy-dr.sh",
    "5. Run the failover drill: bash scripts/disaster-recovery/failover.sh",
    module.dns.dns_failover_enabled ? "6. Point your registrar at these name servers: ${join(", ", module.dns.hosted_zone_name_servers)}" : "6. Running without a domain, which is expected. The ALB DNS name above is the endpoint."
  ]))
}

# --------------------------------------------------
# Network
# --------------------------------------------------

output "vpc_id" {
  description = "Primary VPC ID"
  value       = module.networking.vpc_id
}

output "vpc_cidr" {
  description = "Primary VPC CIDR"
  value       = module.networking.vpc_cidr
}

output "availability_zones" {
  description = "Availability Zones in use"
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
  description = "Isolated database subnet IDs"
  value       = module.networking.database_subnet_ids
}

output "nat_gateway_public_ips" {
  description = "NAT Gateway public IPs, the source addresses of all outbound traffic"
  value       = module.networking.nat_gateway_public_ips
}

output "vpc_flow_log_group" {
  description = "CloudWatch log group receiving VPC Flow Logs"
  value       = module.networking.flow_log_group_name
}

output "network_acl_ids" {
  description = "Network ACL IDs by tier"
  value       = module.networking.network_acl_ids
}

# --------------------------------------------------
# Security
# --------------------------------------------------

output "security_group_ids" {
  description = "Security group IDs by tier"
  value = {
    alb      = module.security.alb_security_group_id
    app      = module.security.app_security_group_id
    database = module.security.database_security_group_id
    bastion  = module.security.bastion_security_group_id
    efs      = module.efs.primary_efs_security_group_id
  }
}

output "kms_key_arn" {
  description = "Multi-region KMS key protecting RDS, EFS, EBS, S3 and Secrets Manager"
  value       = module.kms.key_arn
}

output "kms_replica_key_arn" {
  description = "DR replica of the KMS key. Feed into the DR stack."
  value       = module.kms.replica_key_arn
}

# --------------------------------------------------
# Identity
# --------------------------------------------------

output "iam_groups" {
  description = "IAM groups replacing the shared root credentials"
  value = {
    administrators = module.iam.administrator_group_name
    developers     = module.iam.developer_group_name
    read_only      = module.iam.read_only_group_name
  }
}

output "iam_users" {
  description = "Named IAM users. Issue console passwords with the AWS CLI; Terraform deliberately does not, because that would store them in state."
  value       = module.iam.iam_user_names
}

output "iam_guardrail_policies" {
  description = "Policies enforcing MFA and blocking destructive database operations"
  value = {
    enforce_mfa              = module.iam.mfa_policy_arn
    deny_production_database = module.iam.deny_production_database_policy_arn
  }
}

output "ec2_instance_profile" {
  description = "EC2 instance profile. Feed into the DR stack."
  value       = module.iam.ec2_instance_profile_name
}

output "ec2_role_arn" {
  description = "EC2 IAM role ARN"
  value       = module.iam.ec2_role_arn
}

# --------------------------------------------------
# Storage
# --------------------------------------------------

output "s3_buckets" {
  description = "S3 buckets in both regions"
  value = {
    primary_assets  = module.s3.primary_assets_bucket_name
    primary_uploads = module.s3.primary_uploads_bucket_name
    primary_logs    = module.s3.primary_logs_bucket_name
    dr_assets       = module.s3.replica_assets_bucket_name
    dr_uploads      = module.s3.replica_uploads_bucket_name
    dr_logs         = module.s3.replica_logs_bucket_name
  }
}

output "s3_replication_role_arn" {
  description = "IAM role S3 cross-region replication assumes"
  value       = module.s3.replication_role_arn
}

output "alb_access_log_location" {
  description = "Where the load balancer writes its access logs"
  value       = "s3://${module.s3.primary_logs_bucket_name}/${module.s3.alb_access_logs_prefix}/"
}

output "application_artifact" {
  description = "Where the deployed application source lives, and the hash the fleet is running"
  value = {
    bucket  = module.s3.app_artifact_bucket
    prefix  = module.s3.app_artifact_prefix
    files   = module.s3.app_artifact_object_count
    version = module.s3.app_artifact_version
  }
}

output "efs_id" {
  description = "Primary EFS file system ID"
  value       = module.efs.primary_efs_id
}

output "efs_dns_name" {
  description = "Primary EFS DNS name"
  value       = module.efs.primary_efs_dns_name
}

output "dr_efs_id" {
  description = "EFS file system created in the DR region by replication. Feed into the DR stack."
  value       = module.efs.replica_efs_id
}

output "ebs_data_volume_id" {
  description = "Encrypted EBS data volume attached to the bastion at /data"
  value       = module.ebs.data_volume_id
}

output "ebs_snapshot_schedule" {
  description = "Daily EBS snapshot policy, including the cross-region copy"
  value       = module.ebs.snapshot_schedule
}

# --------------------------------------------------
# Database
# --------------------------------------------------

output "database_endpoint" {
  description = "RDS endpoint, reachable only from inside the VPC"
  value       = module.database.db_endpoint
}

output "database_identifier" {
  description = "RDS instance identifier"
  value       = module.database.db_instance_identifier
}

output "database_arn" {
  description = "RDS ARN, the source for the cross-region read replica. Feed into the DR stack."
  value       = module.database.db_arn
}

output "database_multi_az" {
  description = "Whether a synchronous standby is running in a second Availability Zone"
  value       = module.database.db_multi_az
}

output "database_backup_window_days" {
  description = "Point-in-time restore window in days"
  value       = module.database.backup_retention_period
}

output "database_secret_name" {
  description = "Secrets Manager secret NAME holding the credentials. Looked up by name so the same AMI resolves it in either region."
  value       = module.database.secret_name
}

output "database_secret_arn" {
  description = "Secrets Manager secret ARN in the primary region"
  value       = module.database.secret_arn
}

output "database_secret_replica_regions" {
  description = "Regions the credentials secret is replicated to"
  value       = module.database.secret_replica_regions
}

output "read_database_credentials_command" {
  description = "How to read the credentials. They are never written to a file or printed by Terraform."
  value       = "aws secretsmanager get-secret-value --secret-id ${module.database.secret_name} --region ${var.aws_region} --query SecretString --output text"
}

# --------------------------------------------------
# Compute
# --------------------------------------------------

output "golden_ami_id" {
  description = "Golden AMI the fleet launches from. Feed into the DR stack."
  value       = module.compute.golden_ami_id
}

output "autoscaling_group_name" {
  description = "Application Auto Scaling Group"
  value       = module.autoscaling.autoscaling_group_name
}

output "autoscaling_capacity" {
  description = "Configured fleet capacity"
  value       = module.autoscaling.capacity
}

output "launch_template_id" {
  description = "Application launch template"
  value       = module.autoscaling.launch_template_id
}

output "scaling_policy_arns" {
  description = "Scale out and scale in policy ARNs, used by the load test"
  value = {
    scale_out = module.autoscaling.scale_out_policy_arn
    scale_in  = module.autoscaling.scale_in_policy_arn
  }
}

output "bastion_instance_id" {
  description = "Bastion instance ID"
  value       = module.compute.bastion_instance_id
}

output "bastion_public_ip" {
  description = "Bastion public IP"
  value       = module.compute.bastion_public_ip
}

output "bastion_access_command" {
  description = "Open a shell on the bastion with no SSH key and no open port"
  value       = module.compute.session_manager_command
}

# --------------------------------------------------
# Load balancer
# --------------------------------------------------

output "alb_dns_name" {
  description = "Load balancer DNS name"
  value       = module.load_balancer.alb_dns_name
}

output "alb_zone_id" {
  description = "Load balancer hosted zone ID, for Route 53 alias records"
  value       = module.load_balancer.alb_zone_id
}

output "alb_arn" {
  description = "Load balancer ARN"
  value       = module.load_balancer.alb_arn
}

output "target_group_arn" {
  description = "Application target group ARN"
  value       = module.load_balancer.target_group_arn
}

# --------------------------------------------------
# Monitoring
# --------------------------------------------------

output "cloudwatch_dashboard_url" {
  description = "Link to the CloudWatch dashboard"
  value       = module.monitoring.dashboard_url
}

output "cloudwatch_dashboard_name" {
  description = "CloudWatch dashboard name"
  value       = module.monitoring.dashboard_name
}

output "sns_topic_arn" {
  description = "SNS topic carrying CloudWatch alarms"
  value       = module.monitoring.sns_topic_arn
}

output "cloudwatch_alarm_names" {
  description = "Every alarm watching the primary region"
  value = concat(
    module.monitoring.alarm_names,
    module.autoscaling.cpu_alarm_names,
    module.dns.health_check_alarm_names,
    compact([module.disaster_recovery.replication_lag_alarm_name])
  )
}

output "log_groups" {
  description = "CloudWatch log groups"
  value = {
    application = module.monitoring.app_log_group_name
    nginx       = module.monitoring.nginx_log_group_name
    vpc_flow    = module.networking.flow_log_group_name
  }
}

output "custom_metrics" {
  description = "Business metrics extracted from the application log by metric filters"
  value       = module.monitoring.custom_metric_names
}

# --------------------------------------------------
# Backup
# --------------------------------------------------

output "backup_vaults" {
  description = "AWS Backup vaults in both regions"
  value = {
    primary = try(module.backup[0].vault_name, null)
    dr      = try(module.backup[0].dr_vault_name, null)
  }
}

output "backup_plan_id" {
  description = "AWS Backup plan ID"
  value       = try(module.backup[0].plan_id, null)
}

output "on_demand_backup_command" {
  description = "Start an on-demand backup of a protected resource"
  value       = try(module.backup[0].on_demand_backup_command, null)
}

output "backup_coverage" {
  description = "What protects what, so no layer is assumed to cover something it does not"
  value = {
    database       = "RDS automated backups, ${module.database.backup_retention_period} day point-in-time restore, plus the cross-region read replica"
    block_storage  = "EBS snapshots daily at 03:00 UTC through Data Lifecycle Manager, copied to ${var.dr_region}"
    shared_uploads = "AWS Backup daily and weekly, copied to ${var.dr_region}, plus continuous EFS replication"
    object_storage = "S3 versioning plus cross-region replication to ${var.dr_region}"
    configuration  = "This Terraform code. The whole platform can be rebuilt from it."
  }
}

# --------------------------------------------------
# Disaster recovery
# --------------------------------------------------

output "route53_health_checks" {
  description = "Route 53 health checks. These work without a domain and are what detect a regional outage."
  value = {
    primary           = module.dns.primary_health_check_id
    dr                = module.dns.dr_health_check_id
    detection_seconds = module.dns.detection_seconds
  }
}

output "dns_status" {
  description = "How the application is reached, given the current DNS configuration"
  value       = module.dns.endpoint_note
}

output "dr_topology_parameters" {
  description = "Parameter Store prefix holding the DR topology the failover scripts read"
  value       = module.disaster_recovery.parameter_prefix
}

output "dr_read_topology_command" {
  description = "Dump the published DR topology"
  value       = module.disaster_recovery.read_topology_command
}

output "dr_targets" {
  description = "The recovery objectives this design is held to"
  value = {
    rto_minutes = module.disaster_recovery.rto_target_minutes
    rpo_seconds = module.disaster_recovery.rpo_target_seconds
  }
}

# --------------------------------------------------
# Values the DR stack needs
# --------------------------------------------------

output "dr_stack_inputs" {
  description = "Every value the DR environment needs. deploy-dr.sh reads this to write the DR terraform.tfvars."
  value = {
    primary_region                = var.aws_region
    primary_golden_ami_id         = module.compute.golden_ami_id
    primary_db_instance_arn       = module.database.db_arn
    primary_instance_profile_name = module.iam.ec2_instance_profile_name
    primary_alb_dns_name          = module.load_balancer.alb_dns_name
    replicated_efs_id             = module.efs.replica_efs_id
    replica_kms_key_arn           = module.kms.replica_key_arn
    db_secret_name                = module.database.secret_name
    db_name                       = module.database.db_name
    artifact_bucket               = module.s3.app_artifact_bucket
    artifact_prefix               = module.s3.app_artifact_prefix
    app_version                   = module.s3.app_artifact_version
    assets_bucket                 = module.s3.replica_assets_bucket_name
    uploads_bucket                = module.s3.replica_uploads_bucket_name
    sns_topic_arn                 = module.monitoring.sns_topic_arn
  }
}

output "aws_account_id" {
  description = "AWS account this stack is deployed in"
  value       = data.aws_caller_identity.current.account_id
}
