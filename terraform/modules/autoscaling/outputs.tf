
output "autoscaling_group_name" {
  description = "Application Auto Scaling Group name"
  value       = aws_autoscaling_group.app.name
}

output "launch_template_id" {
  description = "Application launch template ID"
  value       = aws_launch_template.app.id
}

output "scale_out_policy_arn" {
  description = "Scale out policy ARN"
  value       = aws_autoscaling_policy.scale_out.arn
}

output "scale_in_policy_arn" {
  description = "Scale in policy ARN"
  value       = aws_autoscaling_policy.scale_in.arn
}
