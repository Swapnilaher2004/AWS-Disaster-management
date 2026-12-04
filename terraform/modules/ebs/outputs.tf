
output "dlm_role_arn" {
  description = "IAM role ARN used by Data Lifecycle Manager"
  value       = aws_iam_role.dlm.arn
}

output "dlm_policy_id" {
  description = "EBS snapshot lifecycle policy ID"
  value       = aws_dlm_lifecycle_policy.daily.id
}

output "dlm_policy_state" {
  description = "EBS snapshot lifecycle policy state"
  value       = aws_dlm_lifecycle_policy.daily.state
}
