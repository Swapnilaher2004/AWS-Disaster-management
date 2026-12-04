variable "project_name" {
  description = "Name of the project"
  type        = string
  default     = "shopease"
}

variable "vpc_cidr" {
  description = "CIDR range for the VPC"
  type        = string
  default     = "10.10.0.0/16"
}

variable "availability_zone_count" {
  description = "Number of Availability Zones to use"
  type        = number
  default     = 2

  validation {
    condition     = var.availability_zone_count >= 2 && var.availability_zone_count <= 3
    error_message = "Use 2 or 3 Availability Zones."
  }
}

variable "public_subnet_cidrs" {
  description = "CIDR ranges for public subnets"
  type        = list(string)
  default     = ["10.10.1.0/24", "10.10.2.0/24"]
}

variable "app_subnet_cidrs" {
  description = "CIDR ranges for private application subnets"
  type        = list(string)
  default     = ["10.10.11.0/24", "10.10.12.0/24"]
}

variable "database_subnet_cidrs" {
  description = "CIDR ranges for private database subnets"
  type        = list(string)
  default     = ["10.10.21.0/24", "10.10.22.0/24"]
}

variable "enable_nat_gateways" {
  description = "Whether to create NAT Gateways so private subnets can reach the internet"
  type        = bool
  default     = true
}

variable "single_nat_gateway" {
  description = "Share one NAT Gateway across all Availability Zones. Cheaper, but the NAT becomes a single point of failure. Set to false for a production-shaped highly available network."
  type        = bool
  default     = false
}

variable "enable_flow_logs" {
  description = "Send VPC Flow Logs to CloudWatch Logs"
  type        = bool
  default     = true
}

variable "flow_log_retention_days" {
  description = "Retention in days for the VPC Flow Logs log group"
  type        = number
  default     = 30
}

variable "flow_log_traffic_type" {
  description = "Traffic captured by VPC Flow Logs"
  type        = string
  default     = "ALL"

  validation {
    condition     = contains(["ACCEPT", "REJECT", "ALL"], var.flow_log_traffic_type)
    error_message = "flow_log_traffic_type must be ACCEPT, REJECT or ALL."
  }
}

variable "kms_key_arn" {
  description = "Optional KMS key ARN used to encrypt the Flow Logs log group"
  type        = string
  default     = null
  nullable    = true
}

variable "enable_network_acls" {
  description = "Create tiered network ACLs in front of the subnet route tables"
  type        = bool
  default     = true
}

variable "common_tags" {
  description = "Tags applied to networking resources"
  type        = map(string)
  default     = {}
}
