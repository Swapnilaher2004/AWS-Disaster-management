output "dashboard_name" {
  description = "CloudWatch dashboard name"
  value       = aws_cloudwatch_dashboard.main.dashboard_name
}

output "dashboard_arn" {
  description = "CloudWatch dashboard ARN"
  value       = aws_cloudwatch_dashboard.main.dashboard_arn
}

output "dashboard_url" {
  description = "Direct link to the dashboard"
  value       = "https://${var.aws_region}.console.aws.amazon.com/cloudwatch/home?region=${var.aws_region}#dashboards:name=${aws_cloudwatch_dashboard.main.dashboard_name}"
}

output "sns_topic_arn" {
  description = "SNS topic alarms publish to"
  value       = aws_sns_topic.alerts.arn
}

output "sns_topic_name" {
  description = "SNS topic name"
  value       = aws_sns_topic.alerts.name
}

output "email_subscription_pending" {
  description = "An email subscription was created. Nothing is delivered until the confirmation link in your inbox is clicked."
  value       = var.notification_email != null
}

output "app_log_group_name" {
  description = "Log group receiving application logs"
  value       = aws_cloudwatch_log_group.application.name
}

output "nginx_log_group_name" {
  description = "Log group receiving nginx logs"
  value       = aws_cloudwatch_log_group.nginx.name
}

output "cloudwatch_agent_parameter_name" {
  description = "Parameter Store entry holding the CloudWatch agent configuration"
  value       = aws_ssm_parameter.cloudwatch_agent_config.name
}

output "custom_metric_names" {
  description = "Custom metrics extracted from the application log"
  value = {
    namespace = var.metric_namespace

    metrics = [
      aws_cloudwatch_log_metric_filter.orders_created.metric_transformation[0].name,
      aws_cloudwatch_log_metric_filter.active_sessions.metric_transformation[0].name,
      aws_cloudwatch_log_metric_filter.database_errors.metric_transformation[0].name
    ]
  }
}

output "alarm_names" {
  description = "Every CloudWatch alarm this module creates"
  value = [
    aws_cloudwatch_metric_alarm.alb_5xx.alarm_name,
    aws_cloudwatch_metric_alarm.unhealthy_targets.alarm_name,
    aws_cloudwatch_metric_alarm.no_healthy_targets.alarm_name,
    aws_cloudwatch_metric_alarm.target_response_time.alarm_name,
    aws_cloudwatch_metric_alarm.ec2_cpu.alarm_name,
    aws_cloudwatch_metric_alarm.disk_used.alarm_name,
    aws_cloudwatch_metric_alarm.memory_used.alarm_name,
    aws_cloudwatch_metric_alarm.rds_cpu.alarm_name,
    aws_cloudwatch_metric_alarm.rds_free_storage.alarm_name,
    aws_cloudwatch_metric_alarm.rds_connections.alarm_name,
    aws_cloudwatch_metric_alarm.application_database_errors.alarm_name
  ]
}
