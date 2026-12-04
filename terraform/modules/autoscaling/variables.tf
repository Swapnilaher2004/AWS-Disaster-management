variable "project_name" {
  description = "Project name"
  type        = string
  default     = "shopease"
}

variable "aws_region" {
  description = "Region this Auto Scaling Group runs in"
  type        = string
}

variable "ami_id" {
  description = "Golden AMI ID"
  type        = string
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.small"
}

variable "app_subnet_ids" {
  description = "Private application subnet IDs, one per Availability Zone"
  type        = list(string)
}

variable "app_security_group_id" {
  description = "Application EC2 security group ID"
  type        = string
}

variable "instance_profile_name" {
  description = "EC2 IAM instance profile name"
  type        = string
}

variable "target_group_arns" {
  description = "ALB target group ARNs"
  type        = list(string)
}

variable "key_name" {
  description = "Optional EC2 key pair"
  type        = string
  default     = null
  nullable    = true
}

variable "root_volume_size" {
  description = "Root volume size in GB"
  type        = number
  default     = 12
}

# --------------------------------------------------
# Capacity
# --------------------------------------------------

variable "min_size" {
  description = "Minimum number of instances"
  type        = number
  default     = 1
}

variable "max_size" {
  description = "Maximum number of instances"
  type        = number
  default     = 4
}

variable "desired_capacity" {
  description = "Instances to run at steady state. Set it to 0 for a true pilot-light DR region."
  type        = number
  default     = 2
}

variable "health_check_grace_period" {
  description = "Seconds to wait before the first ELB health check counts against a new instance"
  type        = number
  default     = 300
}

variable "wait_for_capacity_timeout" {
  description = "How long terraform apply waits for instances to pass the ELB health check. Set it to 0 to stop waiting altogether."
  type        = string
  default     = "15m"
}

variable "min_healthy_percentage" {
  description = "Percentage of capacity kept in service during an instance refresh"
  type        = number
  default     = 50
}

# --------------------------------------------------
# Scaling thresholds
# --------------------------------------------------

variable "scale_out_cpu_threshold" {
  description = "Average CPU percentage that triggers a scale out"
  type        = number
  default     = 60
}

variable "scale_in_cpu_threshold" {
  description = "Average CPU percentage that triggers a scale in"
  type        = number
  default     = 30
}

variable "scaling_cooldown" {
  description = "Seconds to wait after a scaling activity before the next one"
  type        = number
  default     = 300
}

variable "scaling_alarm_period" {
  description = "Seconds per CPU alarm evaluation period"
  type        = number
  default     = 60
}

variable "scaling_evaluation_periods" {
  description = "Consecutive periods the CPU alarm must breach before scaling"
  type        = number
  default     = 2
}

variable "sns_topic_arn" {
  description = "Optional SNS topic notified about scaling activity"
  type        = string
  default     = null
  nullable    = true
}

# --------------------------------------------------
# Application runtime configuration
# --------------------------------------------------

variable "application_port" {
  description = "Port the Node.js process listens on"
  type        = number
  default     = 3000
}

variable "web_port" {
  description = "Port nginx listens on, which is the target group port"
  type        = number
  default     = 80
}

variable "artifact_bucket" {
  description = "S3 bucket holding the application source, used to repair an incomplete AMI"
  type        = string
}

variable "artifact_prefix" {
  description = "S3 key prefix holding the application source"
  type        = string
  default     = "application"
}

variable "artifact_region" {
  description = "Region of the artifact bucket. The DR fleet reads the same bucket in the primary region."
  type        = string
}

variable "app_version" {
  description = "Application version hash. Changing it replaces the launch template."
  type        = string
  default     = "initial"
}

variable "db_secret_id" {
  description = "Secrets Manager secret NAME holding the database credentials. A name rather than an ARN, so the same AMI resolves the replicated secret in the DR region."
  type        = string
}

variable "db_host_override" {
  description = "Database host that overrides the host stored in the secret. The DR fleet points at the local replica."
  type        = string
  default     = ""
}

variable "db_name" {
  description = "Database name"
  type        = string
  default     = "shopease"
}

variable "db_pool_size" {
  description = "Maximum MySQL connections per instance"
  type        = number
  default     = 10
}

variable "db_read_only" {
  description = "Tell the application that its database is a read replica, so it does not try to create tables"
  type        = bool
  default     = false
}

variable "assets_bucket" {
  description = "S3 bucket holding static assets"
  type        = string
  default     = ""
}

variable "uploads_bucket" {
  description = "S3 bucket holding customer uploads"
  type        = string
  default     = ""
}

variable "efs_file_system_id" {
  description = "EFS file system mounted at /mnt/efs for shared uploads"
  type        = string
  default     = ""
}

variable "deployment_region_role" {
  description = "Label shown by the application so you can see which region answered a request"
  type        = string
  default     = "primary"

  validation {
    condition     = contains(["primary", "dr"], var.deployment_region_role)
    error_message = "deployment_region_role must be primary or dr."
  }
}

variable "metric_namespace" {
  description = "CloudWatch namespace for the application's custom metrics"
  type        = string
  default     = "ShopEase/Application"
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
