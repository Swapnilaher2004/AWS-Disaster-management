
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

variable "noncurrent_version_retention_days" {
  description = "Number of days to retain noncurrent object versions"
  type        = number
  default     = 90
}

variable "log_retention_days" {
  description = "Number of days to retain current operational log objects"
  type        = number
  default     = 365
}
