variable "project_name" {
  description = "Project name"
  type        = string
  default     = "shopease"
}

variable "aws_region" {
  description = "Region the dashboard and alarms belong to"
  type        = string
  default     = "ap-south-1"
}

variable "environment" {
  description = "Label shown on the dashboard"
  type        = string
  default     = "Primary"
}

variable "alb_arn_suffix" {
  description = "ALB ARN suffix for CloudWatch dimensions"
  type        = string
}

variable "target_group_arn_suffix" {
  description = "Target group ARN suffix for CloudWatch dimensions"
  type        = string
}

variable "autoscaling_group_name" {
  description = "Auto Scaling Group name"
  type        = string
}

variable "db_instance_identifier" {
  description = "RDS instance identifier"
  type        = string
}

variable "efs_file_system_id" {
  description = "EFS file system ID, for the shared storage widgets"
  type        = string
  default     = null
  nullable    = true
}

# --------------------------------------------------
# Notifications
# --------------------------------------------------

variable "notification_email" {
  description = "Email address subscribed to the alert topic. Confirm the subscription from your inbox or no alert is ever delivered."
  type        = string
  default     = null
  nullable    = true
}

variable "kms_key_arn" {
  description = "Customer managed key used to encrypt the log groups and the SNS topic"
  type        = string
  default     = null
  nullable    = true
}

# --------------------------------------------------
# Log groups
# --------------------------------------------------

variable "app_log_group_name" {
  description = "Log group receiving application logs from the CloudWatch agent"
  type        = string
  default     = null
  nullable    = true
}

variable "nginx_log_group_name" {
  description = "Log group receiving nginx access and error logs"
  type        = string
  default     = null
  nullable    = true
}

variable "log_retention_days" {
  description = "Retention in days for the application log groups"
  type        = number
  default     = 30

  validation {
    condition = contains(
      [1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653],
      var.log_retention_days
    )
    error_message = "CloudWatch Logs only accepts specific retention values. 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365 and higher."
  }
}

variable "metric_namespace" {
  description = "Namespace for the custom application metrics derived from the logs"
  type        = string
  default     = "ShopEase/Application"
}

variable "system_metric_namespace" {
  description = "Namespace the CloudWatch agent publishes disk and memory metrics under"
  type        = string
  default     = "ShopEase/System"
}

# --------------------------------------------------
# Alarm thresholds
# --------------------------------------------------

variable "alb_5xx_threshold" {
  description = "Load balancer 5XX responses in five minutes that trigger an alarm"
  type        = number
  default     = 10
}

variable "target_response_time_threshold" {
  description = "Average target response time in seconds that triggers an alarm"
  type        = number
  default     = 2
}

variable "ec2_cpu_threshold" {
  description = "Average EC2 CPU percentage that triggers an alarm"
  type        = number
  default     = 80
}

variable "rds_cpu_threshold" {
  description = "Average RDS CPU percentage that triggers an alarm"
  type        = number
  default     = 80
}

variable "rds_free_storage_threshold_bytes" {
  description = "Free RDS storage in bytes below which an alarm fires"
  type        = number
  default     = 4294967296
}

variable "rds_connection_threshold" {
  description = "Open database connections that trigger an alarm"
  type        = number
  default     = 40
}

variable "disk_used_threshold" {
  description = "Root filesystem usage percentage that triggers an alarm. Needs the CloudWatch agent, since EC2 does not report disk usage on its own."
  type        = number
  default     = 85
}

variable "memory_used_threshold" {
  description = "Memory usage percentage that triggers an alarm"
  type        = number
  default     = 85
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
