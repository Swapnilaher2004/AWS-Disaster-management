# ==================================================
# DR region outputs
# ==================================================

output "dr_application_url" {
  description = "The DR endpoint. This is where traffic goes after a failover."
  value       = module.load_balancer.alb_url
}

output "dr_status" {
  description = "What is running in Hyderabad right now"
  value = join("\n", [
    "Region:            ${var.dr_region}",
    "Mode:              pilot light",
    "Fleet:             ${var.dr_desired_capacity} running, up to ${var.dr_max_size} after failover",
    "Database:          ${aws_db_instance.dr_replica.identifier} (read replica of the Mumbai primary)",
    "Shared uploads:    ${local.mount_replicated_efs ? "${var.replicated_efs_id}, read-only until failover" : "not wired in; set replicated_efs_id"}",
    "Application AMI:   ${aws_ami_copy.application.id}",
    "Endpoint:          ${module.load_balancer.alb_url}"
  ])
}

# --------------------------------------------------
# Network
# --------------------------------------------------

output "dr_vpc_id" {
  description = "DR VPC ID"
  value       = module.networking.vpc_id
}

output "dr_vpc_cidr" {
  description = "DR VPC CIDR"
  value       = module.networking.vpc_cidr
}

output "dr_availability_zones" {
  description = "DR Availability Zones"
  value       = module.networking.availability_zones
}

output "dr_subnet_ids" {
  description = "DR subnet IDs by tier"
  value = {
    public   = module.networking.public_subnet_ids
    app      = module.networking.app_subnet_ids
    database = module.networking.database_subnet_ids
  }
}

output "dr_security_group_ids" {
  description = "DR security group IDs by tier"
  value = {
    alb      = module.security.alb_security_group_id
    app      = module.security.app_security_group_id
    database = module.security.database_security_group_id
    bastion  = module.security.bastion_security_group_id
    efs      = try(aws_security_group.efs[0].id, null)
  }
}

output "dr_flow_log_group" {
  description = "CloudWatch log group receiving DR VPC Flow Logs"
  value       = module.networking.flow_log_group_name
}

# --------------------------------------------------
# Compute
# --------------------------------------------------

output "dr_ami_id" {
  description = "Application AMI copied into Hyderabad"
  value       = aws_ami_copy.application.id
}

output "dr_alb_dns_name" {
  description = "DR load balancer DNS name. Feed this back into the primary stack as dr_alb_dns_name to turn on the DR health check and the Route 53 failover record."
  value       = module.load_balancer.alb_dns_name
}

output "dr_alb_zone_id" {
  description = "DR load balancer hosted zone ID. Needed by the primary stack only when a domain is configured."
  value       = module.load_balancer.alb_zone_id
}

output "dr_alb_arn" {
  description = "DR load balancer ARN"
  value       = module.load_balancer.alb_arn
}

output "dr_target_group_arn" {
  description = "DR target group ARN, used to check standby health before a failover"
  value       = module.load_balancer.target_group_arn
}

output "dr_autoscaling_group_name" {
  description = "DR Auto Scaling Group. Feed this back into the primary stack as dr_asg_name."
  value       = module.autoscaling.autoscaling_group_name
}

output "dr_launch_template_id" {
  description = "DR launch template"
  value       = module.autoscaling.launch_template_id
}

output "dr_capacity" {
  description = "DR fleet capacity"
  value       = module.autoscaling.capacity
}

# --------------------------------------------------
# Database
# --------------------------------------------------

output "dr_database_identifier" {
  description = "DR read replica identifier. Feed this back into the primary stack as dr_db_identifier to turn on the replication lag alarm."
  value       = aws_db_instance.dr_replica.identifier
}

output "dr_database_endpoint" {
  description = "DR replica endpoint. Read-only until the replica is promoted."
  value       = aws_db_instance.dr_replica.endpoint
}

output "dr_database_address" {
  description = "DR replica hostname"
  value       = aws_db_instance.dr_replica.address
}

output "dr_database_arn" {
  description = "DR replica ARN"
  value       = aws_db_instance.dr_replica.arn
}

output "dr_replication_source" {
  description = "The database this replica follows"
  value       = var.primary_db_instance_arn
}

output "promote_replica_command" {
  description = "The single AWS CLI call that turns the standby into a real database. One way: a promoted replica cannot go back to following the old primary."
  value       = "aws rds promote-read-replica --db-instance-identifier ${aws_db_instance.dr_replica.identifier} --region ${var.dr_region}"
}

output "replica_lag_command" {
  description = "Current replica lag in seconds, which is the live measurement of the RPO"
  value       = "aws cloudwatch get-metric-statistics --namespace AWS/RDS --metric-name ReplicaLag --dimensions Name=DBInstanceIdentifier,Value=${aws_db_instance.dr_replica.identifier} --start-time $(date -u -d '-15 minutes' +%Y-%m-%dT%H:%M:%SZ) --end-time $(date -u +%Y-%m-%dT%H:%M:%SZ) --period 60 --statistics Average --region ${var.dr_region}"
}

# --------------------------------------------------
# Shared storage
# --------------------------------------------------

output "dr_efs_id" {
  description = "Replicated EFS file system mounted in the DR VPC"
  value       = local.mount_replicated_efs ? var.replicated_efs_id : null
}

output "dr_efs_mount_target_ids" {
  description = "DR EFS mount target IDs, one per Availability Zone"
  value       = aws_efs_mount_target.dr[*].id
}

output "dr_kms_key_arn" {
  description = "KMS key encrypting the DR replica and the copied AMI"
  value       = local.kms_key_arn
}

output "dr_kms_key_source" {
  description = "Whether the DR key is the multi-region replica from the primary stack or a standalone fallback key"
  value       = local.create_own_kms_key ? "standalone fallback key created in this stack" : "multi-region replica key from the primary stack"
}

# --------------------------------------------------
# Monitoring
# --------------------------------------------------

output "dr_dashboard_url" {
  description = "Link to the DR CloudWatch dashboard"
  value       = try(module.monitoring[0].dashboard_url, null)
}

output "dr_sns_topic_arn" {
  description = "SNS topic carrying DR alarms"
  value       = try(module.monitoring[0].sns_topic_arn, null)
}

output "dr_alarm_names" {
  description = "Alarms watching the DR region, including the replica lag alarm that watches the RPO"
  value = concat(
    try(module.monitoring[0].alarm_names, []),
    module.autoscaling.cpu_alarm_names,
    aws_cloudwatch_metric_alarm.replica_lag[*].alarm_name
  )
}

output "rpo_alarm" {
  description = "The alarm that fires when replica lag exceeds the recovery point objective"
  value = {
    name           = try(aws_cloudwatch_metric_alarm.replica_lag[0].alarm_name, "not created")
    threshold_secs = var.rpo_target_seconds
    describe = try(
      "aws cloudwatch describe-alarms --alarm-names ${aws_cloudwatch_metric_alarm.replica_lag[0].alarm_name} --region ${var.dr_region}",
      "DR monitoring is disabled"
    )
  }
}

# --------------------------------------------------
# Feed back into the primary stack
# --------------------------------------------------

output "primary_stack_inputs" {
  description = "Set these in the primary terraform.tfvars and re-apply, which turns on the DR health check, the Route 53 failover record and the replication lag alarm."
  value = {
    dr_alb_dns_name  = module.load_balancer.alb_dns_name
    dr_alb_zone_id   = module.load_balancer.alb_zone_id
    dr_db_identifier = aws_db_instance.dr_replica.identifier
    dr_asg_name      = module.autoscaling.autoscaling_group_name
  }
}

output "failover_environment" {
  description = "Environment variables for scripts/disaster-recovery/failover.sh"
  value = {
    PRIMARY_REGION   = var.primary_region
    DR_REGION        = var.dr_region
    DR_DB_IDENTIFIER = aws_db_instance.dr_replica.identifier
    DR_ASG_NAME      = module.autoscaling.autoscaling_group_name
    DR_ALB_DNS       = module.load_balancer.alb_dns_name
    DR_TARGET_GROUP  = module.load_balancer.target_group_arn
    DR_EFS_ID        = local.mount_replicated_efs ? var.replicated_efs_id : ""
    PROJECT_NAME     = var.project_name
  }
}
