
variable "project_name" {
  description = "Project name"
  type        = string
  default     = "shopease"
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
  description = "Private application subnet IDs"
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
  description = "Desired number of instances"
  type        = number
  default     = 2
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
