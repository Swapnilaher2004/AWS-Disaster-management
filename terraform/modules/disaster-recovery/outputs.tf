output "parameter_prefix" {
  description = "SSM Parameter Store prefix holding the DR topology"
  value       = local.prefix
}

output "active_region_parameter" {
  description = "Parameter the failover script flips to record which region is serving traffic"
  value       = aws_ssm_parameter.topology["active-region"].name
}

output "runbook_parameter" {
  description = "Parameter holding the failover runbook"
  value       = aws_ssm_parameter.runbook.name
}

output "topology_parameter_names" {
  description = "Every DR topology parameter published for the scripts"
  value       = sort([for parameter in aws_ssm_parameter.topology : parameter.name])
}

output "sns_topic_arn" {
  description = "SNS topic carrying disaster recovery notifications"
  value       = local.topic_arn
}

output "replication_lag_alarm_name" {
  description = "Alarm watching replica lag against the RPO target"
  value       = try(aws_cloudwatch_metric_alarm.replication_lag[0].alarm_name, null)
}

output "rto_target_minutes" {
  description = "Recovery Time Objective the design is held to"
  value       = var.rto_target_minutes
}

output "rpo_target_seconds" {
  description = "Recovery Point Objective the design is held to"
  value       = var.rpo_target_seconds
}

output "read_topology_command" {
  description = "AWS CLI command that dumps the published DR topology"
  value       = "aws ssm get-parameters-by-path --path ${local.prefix} --recursive --region ${var.primary_region} --query 'Parameters[].[Name,Value]' --output table"
}
