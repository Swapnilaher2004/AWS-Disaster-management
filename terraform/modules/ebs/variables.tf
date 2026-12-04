variable "project_name" {
  description = "Project name"
  type        = string
  default     = "shopease"
}

variable "create_data_volume" {
  description = "Create a dedicated encrypted EBS data volume and attach it to the bastion"
  type        = bool
  default     = true
}

variable "data_volume_size" {
  description = "Size of the data volume in GB"
  type        = number
  default     = 10
}

variable "data_volume_type" {
  description = "EBS volume type"
  type        = string
  default     = "gp3"
}

variable "data_volume_iops" {
  description = "Provisioned IOPS for the data volume"
  type        = number
  default     = 3000
}

variable "data_volume_device_name" {
  description = "Device name used for the attachment"
  type        = string
  default     = "/dev/sdf"
}

variable "availability_zone" {
  description = "Availability Zone for the data volume. Must match the instance it attaches to, because an EBS volume cannot cross Availability Zones."
  type        = string
  default     = null
  nullable    = true
}

variable "attach_instance_id" {
  description = "Instance the data volume attaches to. Leave null to create the volume unattached."
  type        = string
  default     = null
  nullable    = true
}

variable "kms_key_arn" {
  description = "Customer managed KMS key used to encrypt the data volume and its snapshots"
  type        = string
  default     = null
  nullable    = true
}

variable "snapshot_retention_count" {
  description = "Number of daily snapshots to retain"
  type        = number
  default     = 7

  validation {
    condition     = var.snapshot_retention_count >= 1 && var.snapshot_retention_count <= 1000
    error_message = "Retain between 1 and 1000 snapshots."
  }
}

variable "snapshot_time_utc" {
  description = "Daily snapshot start time in UTC, as HH:MM"
  type        = string
  default     = "03:00"

  validation {
    condition     = can(regex("^([01][0-9]|2[0-3]):[0-5][0-9]$", var.snapshot_time_utc))
    error_message = "snapshot_time_utc must be a 24-hour HH:MM value."
  }
}

variable "backup_tag_key" {
  description = "Tag key that marks a volume for daily snapshots"
  type        = string
  default     = "Backup"
}

variable "backup_tag_value" {
  description = "Tag value that marks a volume for daily snapshots"
  type        = string
  default     = "Daily"
}

variable "copy_snapshots_to_dr" {
  description = "Copy each daily snapshot to the DR region"
  type        = bool
  default     = true
}

variable "dr_region" {
  description = "Region that receives the cross-region snapshot copies"
  type        = string
  default     = "ap-south-2"
}

variable "dr_snapshot_retention_count" {
  description = "Number of copied snapshots to retain in the DR region"
  type        = number
  default     = 3
}

variable "dr_kms_key_arn" {
  description = "KMS key in the DR region used to re-encrypt copied snapshots"
  type        = string
  default     = null
  nullable    = true
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
