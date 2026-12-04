variable "project_name" {
  description = "Project name"
  type        = string
  default     = "shopease"
}

variable "db_name" {
  description = "Initial database name"
  type        = string
  default     = "shopease"
}

variable "master_username" {
  description = "RDS master username"
  type        = string
  default     = "shopeaseadmin"

  validation {
    condition     = !contains(["admin", "root", "mysql"], lower(var.master_username))
    error_message = "MySQL reserves admin, root and mysql. Choose another master username."
  }
}

variable "engine_version" {
  description = "MySQL major version. A major version lets AWS select a supported minor release, so a retired minor version never fails the apply."
  type        = string
  default     = "8.0"
}

variable "instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.t3.micro"
}

variable "allocated_storage" {
  description = "Initial allocated storage in GB"
  type        = number
  default     = 20

  validation {
    condition     = var.allocated_storage >= 20
    error_message = "gp3 storage for MySQL starts at 20 GB."
  }
}

variable "max_allocated_storage" {
  description = "Upper limit for storage autoscaling in GB. Set it to 0 to disable autoscaling."
  type        = number
  default     = 100
}

variable "db_subnet_ids" {
  description = "Isolated database subnet IDs, one per Availability Zone"
  type        = list(string)

  validation {
    condition     = length(var.db_subnet_ids) >= 2
    error_message = "A Multi-AZ RDS subnet group needs subnets in at least two Availability Zones."
  }
}

variable "database_security_group_id" {
  description = "Security group for the database"
  type        = string
}

variable "multi_az" {
  description = "Run a synchronous standby in a second Availability Zone"
  type        = bool
  default     = true
}

variable "backup_retention_period" {
  description = "Days of automated backups, which is also the point-in-time restore window. Must be above zero for cross-region read replicas to be possible."
  type        = number
  default     = 7

  validation {
    condition     = var.backup_retention_period >= 1 && var.backup_retention_period <= 35
    error_message = "Retention must be between 1 and 35 days. A cross-region read replica requires at least 1."
  }
}

variable "backup_window" {
  description = "Daily backup window in UTC"
  type        = string
  default     = "18:00-19:00"
}

variable "maintenance_window" {
  description = "Weekly maintenance window in UTC, which must not overlap the backup window"
  type        = string
  default     = "sun:19:30-sun:20:30"
}

variable "kms_key_arn" {
  description = "Customer managed KMS key ARN. Required for cross-region read replicas: the AWS managed aws/rds key cannot be used across regions."
  type        = string
  default     = null
  nullable    = true
}

variable "replica_kms_key_arn" {
  description = "DR region KMS key ARN used to encrypt the replicated copy of the credentials secret"
  type        = string
  default     = null
  nullable    = true
}

variable "secret_replica_region" {
  description = "Region the credentials secret is replicated to. Leave null to skip replication."
  type        = string
  default     = null
  nullable    = true
}

variable "deletion_protection" {
  description = "Block terraform destroy and console deletion of the database"
  type        = bool
  default     = false
}

variable "skip_final_snapshot" {
  description = "Skip the final snapshot on delete. True keeps this case-study environment cheap to tear down."
  type        = bool
  default     = true
}

variable "enabled_cloudwatch_logs_exports" {
  description = "MySQL log types published to CloudWatch Logs"
  type        = list(string)
  default     = ["error", "slowquery"]
}

variable "performance_insights_enabled" {
  description = "Enable Performance Insights. Not every instance class supports it, so it is off by default."
  type        = bool
  default     = false
}

variable "monitoring_interval" {
  description = "Enhanced monitoring granularity in seconds. 0 disables it."
  type        = number
  default     = 0

  validation {
    condition     = contains([0, 1, 5, 10, 15, 30, 60], var.monitoring_interval)
    error_message = "monitoring_interval must be 0, 1, 5, 10, 15, 30 or 60."
  }
}

variable "apply_immediately" {
  description = "Apply modifications at once instead of waiting for the maintenance window"
  type        = bool
  default     = true
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
