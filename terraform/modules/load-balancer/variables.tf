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
  description = "Public subnet IDs, one per Availability Zone"
  type        = list(string)

  validation {
    condition     = length(var.public_subnet_ids) >= 2
    error_message = "An Application Load Balancer needs subnets in at least two Availability Zones."
  }
}

variable "alb_security_group_id" {
  description = "ALB security group ID"
  type        = string
}

variable "web_port" {
  description = "Port the targets listen on. nginx on the instances, not the Node.js process."
  type        = number
  default     = 80
}

variable "health_check_path" {
  description = "Application health check path"
  type        = string
  default     = "/health"
}

variable "health_check_interval" {
  description = "Seconds between health checks"
  type        = number
  default     = 15
}

variable "health_check_timeout" {
  description = "Seconds before a health check is considered failed"
  type        = number
  default     = 5
}

variable "healthy_threshold" {
  description = "Consecutive successes before a target is marked healthy"
  type        = number
  default     = 2
}

variable "unhealthy_threshold" {
  description = "Consecutive failures before a target is marked unhealthy"
  type        = number
  default     = 3
}

variable "deregistration_delay" {
  description = "Seconds the ALB waits for in-flight requests before removing a target"
  type        = number
  default     = 30
}

variable "idle_timeout" {
  description = "Seconds an idle connection is held open"
  type        = number
  default     = 60
}

variable "enable_deletion_protection" {
  description = "Block accidental deletion of the load balancer"
  type        = bool
  default     = false
}

variable "enable_http2" {
  description = "Enable HTTP/2 on the listener"
  type        = bool
  default     = true
}

variable "enable_stickiness" {
  description = "Pin a browser session to one instance with a load balancer cookie"
  type        = bool
  default     = false
}

variable "access_logs_bucket" {
  description = "S3 bucket for ALB access logs. Leave null to disable access logging."
  type        = string
  default     = null
  nullable    = true
}

variable "access_logs_prefix" {
  description = "Key prefix for ALB access logs"
  type        = string
  default     = "alb-access-logs"
}

variable "certificate_arn" {
  description = "ACM certificate ARN. Supply one to add an HTTPS listener and redirect HTTP to HTTPS. Left null because this build runs without a custom domain."
  type        = string
  default     = null
  nullable    = true
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
