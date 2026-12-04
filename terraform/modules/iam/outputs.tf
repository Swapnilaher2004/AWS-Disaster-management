output "administrator_group_name" {
  description = "IAM administrator group name"
  value       = aws_iam_group.administrators.name
}

output "developer_group_name" {
  description = "IAM developer group name"
  value       = aws_iam_group.developers.name
}

output "read_only_group_name" {
  description = "IAM read-only group name"
  value       = aws_iam_group.read_only.name
}

output "iam_user_names" {
  description = "Named IAM users created for the platform"
  value       = [for user in aws_iam_user.users : user.name]
}

output "mfa_policy_arn" {
  description = "ARN of the MFA enforcement policy"
  value       = try(aws_iam_policy.enforce_mfa[0].arn, null)
}

output "deny_production_database_policy_arn" {
  description = "ARN of the policy that blocks destructive database operations"
  value       = aws_iam_policy.deny_production_database_deletion.arn
}

output "ec2_role_arn" {
  description = "EC2 IAM role ARN"
  value       = aws_iam_role.ec2.arn
}

output "ec2_role_name" {
  description = "EC2 IAM role name"
  value       = aws_iam_role.ec2.name
}

output "ec2_instance_profile_name" {
  description = "EC2 instance profile name"
  value       = aws_iam_instance_profile.ec2.name
}

output "ec2_instance_profile_arn" {
  description = "EC2 instance profile ARN"
  value       = aws_iam_instance_profile.ec2.arn
}

output "terraform_role_arn" {
  description = "Optional Terraform automation role ARN"
  value       = try(aws_iam_role.terraform[0].arn, null)
}
