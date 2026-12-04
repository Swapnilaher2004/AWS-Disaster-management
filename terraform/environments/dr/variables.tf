
variable "project_name" {
  type    = string
  default = "shopease"
}

variable "dr_region" {
  type    = string
  default = "ap-south-2"
}

variable "primary_region" {
  type    = string
  default = "ap-south-1"
}

variable "vpc_cidr" {
  type    = string
  default = "10.20.0.0/16"
}

variable "availability_zone_count" {
  type    = number
  default = 2
}

variable "public_subnet_cidrs" {
  type    = list(string)
  default = ["10.20.1.0/24", "10.20.2.0/24"]
}

variable "app_subnet_cidrs" {
  type    = list(string)
  default = ["10.20.11.0/24", "10.20.12.0/24"]
}

variable "database_subnet_cidrs" {
  type    = list(string)
  default = ["10.20.21.0/24", "10.20.22.0/24"]
}

variable "enable_nat_gateways" {
  type    = bool
  default = true
}

variable "application_port" {
  type    = number
  default = 3000
}

variable "primary_golden_ami_id" {
  description = "Golden AMI ID created in the Mumbai primary region"
  type        = string
}

variable "primary_db_instance_arn" {
  description = "ARN of the primary RDS MySQL instance in Mumbai"
  type        = string
}

variable "primary_instance_profile_name" {
  description = "EC2 instance profile created in the primary environment"
  type        = string
}

variable "instance_type" {
  type    = string
  default = "t3.small"
}

variable "notification_email" {
  description = "Optional email for DR notifications"
  type        = string
  default     = null
  nullable    = true
}

variable "common_tags" {
  type = map(string)

  default = {
    Project     = "ShopEase"
    Environment = "DR"
    ManagedBy   = "Terraform"
  }
}

variable "replicated_efs_id" {
  description = "EFS destination file system ID created by cross-region replication"
  type        = string
}
