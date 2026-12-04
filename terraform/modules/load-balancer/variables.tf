
variable "project_name" {
  description = "Project name"
  type        = string
  default     = "shopease"
}

variable "vpc_id" {
  description = "VPC ID"
  type        = string
}

variable "public_subnet_ids" {
  description = "Public subnet IDs for ALB"
  type        = list(string)
}

variable "alb_security_group_id" {
  description = "ALB security group ID"
  type        = string
}

variable "application_port" {
  description = "Application port"
  type        = number
  default     = 3000
}

variable "health_check_path" {
  description = "Application health check path"
  type        = string
  default     = "/health"
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
