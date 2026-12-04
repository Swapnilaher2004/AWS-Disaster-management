variable "project_name" {
  description = "Project name used to build key aliases"
  type        = string
  default     = "shopease"
}

variable "replica_region" {
  description = "Region that receives the multi-region replica key"
  type        = string
  default     = "ap-south-2"
}

variable "create_replica" {
  description = "Whether to replicate the multi-region key into the DR region"
  type        = bool
  default     = true
}

variable "deletion_window_in_days" {
  description = "Waiting period before a scheduled key deletion completes"
  type        = number
  default     = 7

  validation {
    condition     = var.deletion_window_in_days >= 7 && var.deletion_window_in_days <= 30
    error_message = "KMS deletion window must be between 7 and 30 days."
  }
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
