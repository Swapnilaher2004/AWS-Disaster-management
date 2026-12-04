output "data_volume_id" {
  description = "EBS data volume ID"
  value       = try(aws_ebs_volume.data[0].id, null)
}

output "data_volume_arn" {
  description = "EBS data volume ARN, used as an AWS Backup selection target"
  value       = try(aws_ebs_volume.data[0].arn, null)
}

output "data_volume_device_name" {
  description = "Device name the volume is attached as"
  value       = var.data_volume_device_name
}

output "data_volume_attached_instance" {
  description = "Instance the data volume is attached to"
  value       = try(aws_volume_attachment.data[0].instance_id, null)
}

output "dlm_role_arn" {
  description = "IAM role used by Amazon Data Lifecycle Manager"
  value       = aws_iam_role.dlm.arn
}

output "dlm_policy_id" {
  description = "Daily snapshot lifecycle policy ID"
  value       = aws_dlm_lifecycle_policy.daily.id
}

output "dlm_policy_arn" {
  description = "Daily snapshot lifecycle policy ARN"
  value       = aws_dlm_lifecycle_policy.daily.arn
}

output "dlm_policy_state" {
  description = "Daily snapshot lifecycle policy state"
  value       = aws_dlm_lifecycle_policy.daily.state
}

output "snapshot_schedule" {
  description = "When daily snapshots run and how long they are kept"
  value = {
    time_utc            = var.snapshot_time_utc
    retain_count        = var.snapshot_retention_count
    target_tag          = "${var.backup_tag_key}=${var.backup_tag_value}"
    cross_region_copy   = var.copy_snapshots_to_dr
    cross_region_target = var.copy_snapshots_to_dr ? var.dr_region : null
    cross_region_retain = var.copy_snapshots_to_dr ? var.dr_snapshot_retention_count : null
  }
}
