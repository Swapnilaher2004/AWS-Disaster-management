
variable "project_name" {
  description = "Project name"
  type        = string
  default     = "shopease"
}

variable "snapshot_retention_count" {
  description = "Number of daily EBS snapshots to retain"
  type        = number
  default     = 7
}

variable "snapshot_time_utc" {
  description = "Daily snapshot creation time in UTC (HH:MM)"
  type        = string
  default     = "03:00"
}

variable "backup_tag_key" {
  description = "Tag key used to identify EBS volumes for backup"
  type        = string
  default     = "Backup"
}

variable "backup_tag_value" {
  description = "Tag value used to identify EBS volumes for backup"
  type        = string
  default     = "Daily"
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
