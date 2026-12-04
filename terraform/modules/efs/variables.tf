variable "project_name" {
  description = "Project name"
  type        = string
  default     = "shopease"
}

variable "replica_region" {
  description = "Region the file system is replicated to"
  type        = string
  default     = "ap-south-2"
}

variable "vpc_id" {
  description = "VPC the mount targets live in"
  type        = string
}

variable "app_subnet_ids" {
  description = "Private application subnet IDs. One mount target is created per subnet so every Availability Zone has a local endpoint."
  type        = list(string)
}

variable "app_security_group_id" {
  description = "Application security group allowed to mount the file system"
  type        = string
}

variable "additional_client_security_group_ids" {
  description = "Extra security groups allowed to mount the file system, for example the bastion"
  type        = list(string)
  default     = []
}

variable "enable_replication" {
  description = "Replicate the file system to the DR region. AWS creates and manages the destination file system."
  type        = bool
  default     = true
}

variable "enable_automatic_backups" {
  description = "Turn on the built-in EFS automatic backup policy, which is separate from the AWS Backup plan"
  type        = bool
  default     = true
}

variable "kms_key_arn" {
  description = "Customer managed KMS key used to encrypt the file system at rest"
  type        = string
  default     = null
  nullable    = true
}

variable "transition_to_ia" {
  description = "When to move files that have not been read to Infrequent Access"
  type        = string
  default     = "AFTER_30_DAYS"
}

variable "throughput_mode" {
  description = "EFS throughput mode"
  type        = string
  default     = "bursting"

  validation {
    condition     = contains(["bursting", "elastic", "provisioned"], var.throughput_mode)
    error_message = "throughput_mode must be bursting, elastic or provisioned."
  }
}

variable "uploads_path" {
  description = "Access point path for shared customer uploads"
  type        = string
  default     = "/uploads"
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
