
variable "project_name" {
  description = "Project name"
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

variable "vpc_id" {
  description = "Primary VPC ID"
  type        = string
}

variable "app_subnet_ids" {
  description = "Primary private application subnet IDs"
  type        = list(string)
}

variable "app_security_group_id" {
  description = "Application security group ID"
  type        = string
}

variable "enable_replication" {
  description = "Enable cross-region EFS replication"
  type        = bool
  default     = true
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
