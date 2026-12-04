
variable "aws_region" {
  description = "AWS primary region"
  type        = string
  default     = "ap-south-1"
}

variable "project_name" {
  description = "Project name"
  type        = string
  default     = "shopease"
}

variable "vpc_cidr" {
  description = "Primary VPC CIDR range"
  type        = string
  default     = "10.10.0.0/16"
}

variable "availability_zone_count" {
  description = "Number of Availability Zones"
  type        = number
  default     = 2

  validation {
    condition     = var.availability_zone_count >= 2 && var.availability_zone_count <= 3
    error_message = "Use 2 or 3 Availability Zones."
  }
}

variable "public_subnet_cidrs" {
  description = "Public subnet CIDRs"
  type        = list(string)
  default     = ["10.10.1.0/24", "10.10.2.0/24"]

  validation {
    condition     = length(var.public_subnet_cidrs) == var.availability_zone_count
    error_message = "Provide one public subnet CIDR per Availability Zone."
  }
}

variable "app_subnet_cidrs" {
  description = "Private application subnet CIDRs"
  type        = list(string)
  default     = ["10.10.11.0/24", "10.10.12.0/24"]

  validation {
    condition     = length(var.app_subnet_cidrs) == var.availability_zone_count
    error_message = "Provide one application subnet CIDR per Availability Zone."
  }
}

variable "database_subnet_cidrs" {
  description = "Private database subnet CIDRs"
  type        = list(string)
  default     = ["10.10.21.0/24", "10.10.22.0/24"]

  validation {
    condition     = length(var.database_subnet_cidrs) == var.availability_zone_count
    error_message = "Provide one database subnet CIDR per Availability Zone."
  }
}

variable "enable_nat_gateways" {
  description = "Enable one NAT Gateway per Availability Zone"
  type        = bool
  default     = true
}

variable "admin_cidr" {
  description = "Optional administrator public IPv4 address in /32 format"
  type        = string
  default     = null
  nullable    = true

  validation {
    condition = var.admin_cidr == null ? true : (
      can(cidrnetmask(var.admin_cidr)) &&
      can(regex("/32$", var.admin_cidr))
    )
    error_message = "Provide a valid IPv4 /32 CIDR or leave null."
  }
}

variable "application_port" {
  description = "Port used by the ShopEase application"
  type        = number
  default     = 3000

  validation {
    condition     = var.application_port >= 1 && var.application_port <= 65535
    error_message = "Application port must be between 1 and 65535."
  }
}

variable "common_tags" {
  description = "Common tags for all primary region resources"
  type        = map(string)

  default = {
    Project     = "ShopEase"
    Environment = "Primary"
    ManagedBy   = "Terraform"
  }
}

variable "dr_region" {
  description = "Disaster recovery AWS region"
  type        = string
  default     = "ap-south-2"
}

variable "notification_email" {
  description = "Email address for ShopEase CloudWatch alarm notifications"
  type        = string
  default     = null
  nullable    = true
}
