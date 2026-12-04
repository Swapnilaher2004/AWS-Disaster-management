# ==================================================
# DR environment inputs
#
# The values marked "from the primary outputs" are written
# automatically by scripts/deployment/deploy-dr.sh, which reads
# the primary stack's dr_stack_inputs output. Running that
# script is the intended way to populate terraform.tfvars.
# ==================================================

variable "project_name" {
  description = "Project name. The DR suffix is added inside this stack."
  type        = string
  default     = "shopease"
}

variable "dr_region" {
  description = "Disaster recovery region. Hyderabad."
  type        = string
  default     = "ap-south-2"
}

variable "primary_region" {
  description = "Primary region. Mumbai."
  type        = string
  default     = "ap-south-1"
}

# --------------------------------------------------
# Network
#
# A different CIDR from the primary VPC on purpose. Overlapping
# ranges would block VPC peering during a failback, and make
# every network diagram ambiguous.
# --------------------------------------------------

variable "vpc_cidr" {
  description = "DR VPC CIDR. Must not overlap the primary VPC."
  type        = string
  default     = "10.20.0.0/16"
}

variable "availability_zone_count" {
  description = "Number of Availability Zones in the DR region"
  type        = number
  default     = 2

  validation {
    condition     = var.availability_zone_count >= 2 && var.availability_zone_count <= 3
    error_message = "Use 2 or 3 Availability Zones."
  }
}

variable "public_subnet_cidrs" {
  description = "DR public subnet CIDRs"
  type        = list(string)
  default     = ["10.20.1.0/24", "10.20.2.0/24"]
}

variable "app_subnet_cidrs" {
  description = "DR private application subnet CIDRs"
  type        = list(string)
  default     = ["10.20.11.0/24", "10.20.12.0/24"]
}

variable "database_subnet_cidrs" {
  description = "DR isolated database subnet CIDRs"
  type        = list(string)
  default     = ["10.20.21.0/24", "10.20.22.0/24"]
}

variable "enable_nat_gateways" {
  description = "Create NAT Gateways in the DR region. Needed for the standby fleet to reach S3, Secrets Manager and the package repositories."
  type        = bool
  default     = true
}

variable "single_nat_gateway" {
  description = "Share one NAT Gateway across the DR Availability Zones. Reasonable for a pilot light, since the DR region is not serving traffic yet."
  type        = bool
  default     = true
}

variable "enable_flow_logs" {
  description = "Send DR VPC Flow Logs to CloudWatch Logs"
  type        = bool
  default     = true
}

variable "enable_network_acls" {
  description = "Create tiered network ACLs in the DR VPC"
  type        = bool
  default     = true
}

variable "admin_cidr" {
  description = "Your public IPv4 /32 for SSH to the DR bastion. Null means Session Manager only."
  type        = string
  default     = null
  nullable    = true
}

# --------------------------------------------------
# Pilot light capacity
#
# The point of a pilot light is that the expensive parts stay
# small until they are needed. One instance proves the region
# works and keeps the standby warm; the failover script scales
# it out.
# --------------------------------------------------

variable "instance_type" {
  description = "Instance type for the DR fleet"
  type        = string
  default     = "t3.small"
}

variable "dr_min_size" {
  description = "Minimum instances in the DR fleet"
  type        = number
  default     = 1
}

variable "dr_max_size" {
  description = "Maximum instances in the DR fleet after a failover"
  type        = number
  default     = 4
}

variable "dr_desired_capacity" {
  description = "Instances running in the DR region at steady state. Set it to 0 for a cold pilot light that costs nothing to idle, at the price of a slower failover and a drill that cannot verify the fleet beforehand."
  type        = number
  default     = 1
}

variable "db_instance_class" {
  description = "Instance class for the DR read replica"
  type        = string
  default     = "db.t3.micro"
}

variable "db_backup_retention_period" {
  description = "Backup retention on the replica. Above zero so the promoted database has backups from the moment it becomes the primary."
  type        = number
  default     = 7
}

# --------------------------------------------------
# From the primary outputs
# --------------------------------------------------

variable "primary_golden_ami_id" {
  description = "Golden AMI in Mumbai, which this stack copies into Hyderabad. From the primary outputs."
  type        = string

  validation {
    condition     = can(regex("^ami-[0-9a-f]{8,20}$", var.primary_golden_ami_id))
    error_message = "primary_golden_ami_id must be an AMI ID such as ami-0123456789abcdef0. Run scripts/deployment/deploy-dr.sh to fill it in from the primary outputs."
  }
}

variable "primary_db_instance_arn" {
  description = "ARN of the Mumbai RDS instance, the replication source. From the primary outputs."
  type        = string

  validation {
    condition     = can(regex("^arn:aws[a-z-]*:rds:", var.primary_db_instance_arn))
    error_message = "primary_db_instance_arn must be an RDS ARN. Run scripts/deployment/deploy-dr.sh to fill it in from the primary outputs."
  }
}

variable "primary_instance_profile_name" {
  description = "EC2 instance profile created by the primary stack. IAM is global, so the DR fleet reuses it. From the primary outputs."
  type        = string
}

variable "primary_alb_dns_name" {
  description = "Primary load balancer DNS name, recorded for the failover report"
  type        = string
  default     = ""
}

variable "replicated_efs_id" {
  description = "EFS file system AWS created in Hyderabad as the replication destination. From the primary outputs. Leave empty to skip the DR mount targets."
  type        = string
  default     = ""
}

variable "replica_kms_key_arn" {
  description = "DR replica of the multi-region KMS key. From the primary outputs. Leave empty and this stack creates its own key instead."
  type        = string
  default     = ""
}

variable "db_secret_name" {
  description = "Name of the replicated database credentials secret. The same name resolves in both regions."
  type        = string
  default     = "shopease/database/credentials"
}

variable "db_name" {
  description = "Database name"
  type        = string
  default     = "shopease"
}

variable "artifact_bucket" {
  description = "Bucket in the primary region holding the application source, read when an instance has to repair itself"
  type        = string
  default     = ""
}

variable "artifact_prefix" {
  description = "Key prefix holding the application source"
  type        = string
  default     = "application"
}

variable "app_version" {
  description = "Application version hash, from the primary outputs"
  type        = string
  default     = "initial"
}

variable "assets_bucket" {
  description = "DR assets bucket name"
  type        = string
  default     = ""
}

variable "uploads_bucket" {
  description = "DR uploads bucket name"
  type        = string
  default     = ""
}

# --------------------------------------------------
# Application
# --------------------------------------------------

variable "application_port" {
  description = "Port the Node.js process listens on"
  type        = number
  default     = 3000
}

variable "web_port" {
  description = "Port nginx listens on, which is what the load balancer targets"
  type        = number
  default     = 80
}

# --------------------------------------------------
# Monitoring
# --------------------------------------------------

variable "notification_email" {
  description = "Email address for DR alarms"
  type        = string
  default     = null
  nullable    = true
}

variable "cloudwatch_log_retention_days" {
  description = "Retention for the DR log groups"
  type        = number
  default     = 30
}

variable "enable_dr_monitoring" {
  description = "Create the DR dashboard and alarms. Worth keeping on: a standby nobody monitors is a standby that silently rots."
  type        = bool
  default     = true
}

variable "common_tags" {
  description = "Tags applied to every DR resource"
  type        = map(string)

  default = {
    Project     = "ShopEase"
    Environment = "DR"
    ManagedBy   = "Terraform"
    Owner       = "DevOps-Portfolio"
  }
}

# --------------------------------------------------
# Recovery objectives
#
# Declared here as well as in the primary stack so the replica
# lag alarm can be held to the same number the runbook quotes.
# A target that lives in one place and is asserted in another is
# a target nobody notices drifting.
# --------------------------------------------------

variable "rpo_target_seconds" {
  description = "Recovery Point Objective in seconds. The replica lag alarm fires above this."
  type        = number
  default     = 300

  validation {
    condition     = var.rpo_target_seconds >= 30 && var.rpo_target_seconds <= 86400
    error_message = "Set an RPO between 30 seconds and 24 hours."
  }
}

variable "rto_target_minutes" {
  description = "Recovery Time Objective in minutes, recorded for the runbook and the drill report."
  type        = number
  default     = 30

  validation {
    condition     = var.rto_target_minutes >= 1 && var.rto_target_minutes <= 1440
    error_message = "Set an RTO between 1 minute and 24 hours."
  }
}
