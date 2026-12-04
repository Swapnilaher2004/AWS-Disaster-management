variable "project_name" {
  description = "Project name"
  type        = string
  default     = "shopease"
}

variable "dr_region" {
  description = "Region that receives the cross-region backup copies"
  type        = string
  default     = "ap-south-2"
}

variable "backup_resource_arns" {
  description = "Resources protected by the backup plan, for example the EFS file system and the EBS data volume"
  type        = list(string)
  default     = []
}

variable "backup_selection_tag_key" {
  description = "Resources carrying this tag are also backed up, so future resources are covered without editing this module"
  type        = string
  default     = "Backup"
}

variable "backup_selection_tag_value" {
  description = "Tag value that marks a resource for backup"
  type        = string
  default     = "Daily"
}

variable "daily_schedule" {
  description = "Cron expression, in UTC, for the daily backup"
  type        = string
  default     = "cron(0 2 * * ? *)"
}

variable "weekly_schedule" {
  description = "Cron expression, in UTC, for the weekly backup"
  type        = string
  default     = "cron(0 3 ? * SUN *)"
}

variable "daily_retention_days" {
  description = "Days to keep a daily recovery point in the primary vault"
  type        = number
  default     = 14

  validation {
    condition     = var.daily_retention_days >= 1
    error_message = "Keep daily recovery points for at least one day."
  }
}

variable "weekly_retention_days" {
  description = "Days to keep a weekly recovery point in the primary vault"
  type        = number
  default     = 90
}

variable "dr_copy_retention_days" {
  description = "Days to keep the copy of a recovery point in the DR vault"
  type        = number
  default     = 30
}

variable "cold_storage_after_days" {
  description = "Days before a weekly recovery point moves to cold storage. AWS requires at least 90 days between this and the deletion date."
  type        = number
  default     = null
  nullable    = true
}

variable "backup_window_start_minutes" {
  description = "Minutes after the scheduled time that a backup may still start"
  type        = number
  default     = 60
}

variable "backup_completion_timeout_minutes" {
  description = "Minutes a backup job may run before it is cancelled"
  type        = number
  default     = 480
}

variable "enable_cross_region_copy" {
  description = "Copy every recovery point into the DR region vault"
  type        = bool
  default     = true
}

variable "enable_vault_lock" {
  description = "Apply a compliance-mode vault lock. Once the cooling-off period passes this CANNOT be undone and recovery points cannot be deleted early, so it is off by default."
  type        = bool
  default     = false
}

variable "vault_lock_min_retention_days" {
  description = "Minimum retention enforced by the vault lock"
  type        = number
  default     = 7
}

variable "vault_lock_changeable_days" {
  description = "Cooling-off days during which the vault lock can still be removed"
  type        = number
  default     = 3
}

variable "kms_key_arn" {
  description = "Customer managed key encrypting the primary backup vault"
  type        = string
  default     = null
  nullable    = true
}

variable "dr_kms_key_arn" {
  description = "Customer managed key encrypting the DR backup vault"
  type        = string
  default     = null
  nullable    = true
}

variable "sns_topic_arn" {
  description = "Optional SNS topic notified when a backup job fails"
  type        = string
  default     = null
  nullable    = true
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
