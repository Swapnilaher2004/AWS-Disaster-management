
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

output "terraform_role_arn" {
  description = "Optional Terraform automation role ARN"
  value       = try(aws_iam_role.terraform[0].arn, null)
}
