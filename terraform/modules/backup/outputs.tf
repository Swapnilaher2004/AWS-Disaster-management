output "vault_name" {
  description = "Primary backup vault name"
  value       = aws_backup_vault.primary.name
}

output "vault_arn" {
  description = "Primary backup vault ARN"
  value       = aws_backup_vault.primary.arn
}

output "dr_vault_name" {
  description = "DR backup vault name"
  value       = try(aws_backup_vault.dr[0].name, null)
}

output "dr_vault_arn" {
  description = "DR backup vault ARN"
  value       = try(aws_backup_vault.dr[0].arn, null)
}

output "plan_id" {
  description = "Backup plan ID"
  value       = aws_backup_plan.main.id
}

output "plan_arn" {
  description = "Backup plan ARN"
  value       = aws_backup_plan.main.arn
}

output "plan_version" {
  description = "Backup plan version"
  value       = aws_backup_plan.main.version
}

output "backup_role_arn" {
  description = "IAM role AWS Backup assumes"
  value       = aws_iam_role.backup.arn
}

output "protected_resource_arns" {
  description = "Resources selected by ARN"
  value       = var.backup_resource_arns
}

output "selection_tag" {
  description = "Tag that adds a resource to the backup plan"
  value       = "${var.backup_selection_tag_key}=${var.backup_selection_tag_value}"
}

output "on_demand_backup_command" {
  description = "AWS CLI command for an on-demand backup of a protected resource"
  value       = "aws backup start-backup-job --backup-vault-name ${aws_backup_vault.primary.name} --resource-arn <RESOURCE_ARN> --iam-role-arn ${aws_iam_role.backup.arn}"
}

output "vault_lock_enabled" {
  description = "Whether a compliance-mode vault lock is applied"
  value       = var.enable_vault_lock
}
