output "autoscaling_group_name" {
  description = "Application Auto Scaling Group name"
  value       = aws_autoscaling_group.app.name
}

output "autoscaling_group_arn" {
  description = "Application Auto Scaling Group ARN"
  value       = aws_autoscaling_group.app.arn
}

output "launch_template_id" {
  description = "Application launch template ID"
  value       = aws_launch_template.app.id
}

output "launch_template_latest_version" {
  description = "Latest launch template version"
  value       = aws_launch_template.app.latest_version
}

output "scale_out_policy_arn" {
  description = "Scale out policy ARN"
  value       = aws_autoscaling_policy.scale_out.arn
}

output "scale_in_policy_arn" {
  description = "Scale in policy ARN"
  value       = aws_autoscaling_policy.scale_in.arn
}

output "cpu_alarm_names" {
  description = "CPU alarm names driving the scaling policies"
  value = [
    aws_cloudwatch_metric_alarm.cpu_high.alarm_name,
    aws_cloudwatch_metric_alarm.cpu_low.alarm_name
  ]
}

output "capacity" {
  description = "Configured Auto Scaling capacity"
  value = {
    min     = aws_autoscaling_group.app.min_size
    max     = aws_autoscaling_group.app.max_size
    desired = var.desired_capacity
  }
}
