
variable "project_name" {
  description = "Project name"
  type        = string
  default     = "shopease"
}

variable "aws_region" {
  description = "Primary AWS region"
  type        = string
  default     = "ap-south-1"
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
  description = "ShopEase Auto Scaling Group name"
  type        = string
}

variable "db_instance_identifier" {
  description = "ShopEase RDS instance identifier"
  type        = string
}

variable "notification_email" {
  description = "Optional email address for alarm notifications"
  type        = string
  default     = null
  nullable    = true
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
