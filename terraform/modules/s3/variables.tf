variable "project_name" {
  description = "Name of the project"
  type        = string
  default     = "shopease"
}

variable "primary_region" {
  description = "Primary AWS region"
  type        = string
  default     = "ap-south-1"
}

variable "replica_region" {
  description = "Disaster recovery AWS region"
  type        = string
  default     = "ap-south-2"
}

variable "common_tags" {
  description = "Common tags for S3 resources"
  type        = map(string)
  default     = {}
}

variable "enable_replication" {
  description = "Enable cross-region replication"
  type        = bool
  default     = true
}

variable "kms_key_arn" {
  description = "Multi-region KMS key ARN used to encrypt the assets and uploads buckets in the primary region"
  type        = string
  default     = null
  nullable    = true
}

variable "replica_kms_key_arn" {
  description = "DR replica KMS key ARN used to re-encrypt replicated objects in the DR region"
  type        = string
  default     = null
  nullable    = true
}

variable "noncurrent_version_retention_days" {
  description = "Number of days to retain noncurrent object versions"
  type        = number
  default     = 90
}

variable "log_retention_days" {
  description = "Number of days before log objects are deleted"
  type        = number
  default     = 90
}

variable "log_transition_days" {
  description = "Number of days before log objects move to Standard-IA"
  type        = number
  default     = 30
}

variable "force_destroy" {
  description = "Allow terraform destroy to remove buckets that still contain objects. Keep true for this case-study environment, and set it to false for anything you cannot afford to lose."
  type        = bool
  default     = true
}

variable "enable_alb_access_logs" {
  description = "Grant the Elastic Load Balancing log delivery principal write access to the logs bucket"
  type        = bool
  default     = true
}

variable "alb_access_logs_prefix" {
  description = "Key prefix the ALB writes its access logs under"
  type        = string
  default     = "alb-access-logs"
}

variable "app_source_dir" {
  description = "Path to the Node.js application source. When set, Terraform uploads the application to the assets bucket so the golden AMI build can install it. Leave null to skip."
  type        = string
  default     = null
  nullable    = true
}

variable "app_artifact_prefix" {
  description = "Key prefix the application source is uploaded under"
  type        = string
  default     = "application"
}
