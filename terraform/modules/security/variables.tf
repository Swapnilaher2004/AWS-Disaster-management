
variable "project_name" {
  description = "Name of the project"
  type        = string
  default     = "shopease"
}

variable "vpc_id" {
  description = "ID of the VPC where security groups will be created"
  type        = string
}

variable "admin_cidr" {
  description = "Your public IP in CIDR format for optional bastion SSH access, for example 203.0.113.10/32"
  type        = string
  default     = null
  nullable    = true

  validation {
    condition = var.admin_cidr == null ? true : (
      can(cidrnetmask(var.admin_cidr)) &&
      can(regex("/32$", var.admin_cidr))
    )
    error_message = "Provide a valid single IPv4 address in /32 format, or leave admin_cidr null."
  }
}

variable "application_port" {
  description = "Port on which the ShopEase application listens"
  type        = number
  default     = 3000

  validation {
    condition     = var.application_port >= 1 && var.application_port <= 65535
    error_message = "Application port must be between 1 and 65535."
  }
}

variable "common_tags" {
  description = "Common tags for security resources"
  type        = map(string)
  default     = {}
}

variable "vpc_cidr" {
  description = "VPC CIDR, used to allow the ALB health check and intra-VPC management traffic"
  type        = string
  default     = null
  nullable    = true
}

variable "database_port" {
  description = "Port the database listens on"
  type        = number
  default     = 3306
}
