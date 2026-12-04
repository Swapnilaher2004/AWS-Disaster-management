# --------------------------------------------------
# Regions and naming
# --------------------------------------------------

variable "aws_region" {
  description = "Primary AWS region. Mumbai, closest to the Pune customer base."
  type        = string
  default     = "ap-south-1"
}

variable "dr_region" {
  description = "Disaster recovery region. Hyderabad, far enough to survive a regional event and close enough to keep replication latency low."
  type        = string
  default     = "ap-south-2"
}

variable "project_name" {
  description = "Project name, used as the prefix for every resource name"
  type        = string
  default     = "shopease"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,18}$", var.project_name))
    error_message = "Use 2 to 19 lowercase letters, digits and hyphens, starting with a letter. Longer names overflow the 32 character load balancer name limit."
  }
}

# --------------------------------------------------
# Network
# --------------------------------------------------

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
    error_message = "Use 2 or 3 Availability Zones. One is not highly available."
  }
}

variable "public_subnet_cidrs" {
  description = "Public subnet CIDRs. ALB, NAT Gateways and the bastion."
  type        = list(string)
  default     = ["10.10.1.0/24", "10.10.2.0/24"]

  validation {
    condition     = length(var.public_subnet_cidrs) == var.availability_zone_count
    error_message = "Provide one public subnet CIDR per Availability Zone."
  }
}

variable "app_subnet_cidrs" {
  description = "Private application subnet CIDRs. No inbound internet route."
  type        = list(string)
  default     = ["10.10.11.0/24", "10.10.12.0/24"]

  validation {
    condition     = length(var.app_subnet_cidrs) == var.availability_zone_count
    error_message = "Provide one application subnet CIDR per Availability Zone."
  }
}

variable "database_subnet_cidrs" {
  description = "Isolated database subnet CIDRs. No route to the internet in either direction."
  type        = list(string)
  default     = ["10.10.21.0/24", "10.10.22.0/24"]

  validation {
    condition     = length(var.database_subnet_cidrs) == var.availability_zone_count
    error_message = "Provide one database subnet CIDR per Availability Zone."
  }
}

variable "enable_nat_gateways" {
  description = "Create NAT Gateways so private instances can reach S3, Secrets Manager and the package repositories. The application cannot be installed without outbound access."
  type        = bool
  default     = true
}

variable "single_nat_gateway" {
  description = "Share one NAT Gateway across all Availability Zones. Saves about 35 USD a month per zone removed, at the cost of a single point of failure in the outbound path."
  type        = bool
  default     = false
}

variable "enable_flow_logs" {
  description = "Send VPC Flow Logs to CloudWatch Logs"
  type        = bool
  default     = true
}

variable "enable_network_acls" {
  description = "Create tiered network ACLs as a second, stateless layer behind the security groups"
  type        = bool
  default     = true
}

# --------------------------------------------------
# Access
# --------------------------------------------------

variable "admin_cidr" {
  description = "Your public IPv4 address as a /32, which opens SSH to the bastion. Leave null and reach the bastion through Session Manager instead, which needs no open port at all."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition = var.admin_cidr == null ? true : (
      can(cidrnetmask(var.admin_cidr)) && can(regex("/32$", var.admin_cidr))
    )
    error_message = "Provide a valid IPv4 /32 CIDR, for example 203.0.113.10/32, or leave it null."
  }
}

variable "key_name" {
  description = "Existing EC2 key pair name. Optional, since Session Manager does not need one."
  type        = string
  default     = null
  nullable    = true
}

variable "iam_users" {
  description = "Named IAM users to create, mapped to their group. Set it to {} to skip user creation."
  type        = map(string)

  default = {
    "shopease-admin"   = "administrators"
    "shopease-dev"     = "developers"
    "shopease-auditor" = "read-only"
  }
}

variable "enable_iam_password_policy" {
  description = "Set the account-wide IAM password policy. Turn it off if another stack already owns it."
  type        = bool
  default     = true
}

# --------------------------------------------------
# Application
# --------------------------------------------------

variable "application_port" {
  description = "Port the Node.js process listens on, local to each instance"
  type        = number
  default     = 3000

  validation {
    condition     = var.application_port > 1024 && var.application_port <= 65535
    error_message = "Use an unprivileged port above 1024, because the application does not run as root."
  }
}

variable "web_port" {
  description = "Port nginx listens on. This is what the load balancer targets."
  type        = number
  default     = 80
}

variable "app_source_dir" {
  description = "Path to the Node.js application, relative to this directory. Terraform uploads it to S3 and the golden AMI build installs it from there."
  type        = string
  default     = "../../../application/app"
}

variable "instance_type" {
  description = "Instance type for the application fleet"
  type        = string
  default     = "t3.small"
}

variable "bastion_instance_type" {
  description = "Instance type for the bastion host"
  type        = string
  default     = "t3.micro"
}

variable "create_bastion" {
  description = "Create the bastion host"
  type        = bool
  default     = true
}

variable "build_wait_duration" {
  description = "How long Terraform waits for the golden AMI build to finish before snapshotting. Raise it on a slow link."
  type        = string
  default     = "8m"
}

# --------------------------------------------------
# Capacity
# --------------------------------------------------

variable "min_size" {
  description = "Minimum instances in the fleet"
  type        = number
  default     = 1
}

variable "max_size" {
  description = "Maximum instances in the fleet. The flash sale ceiling."
  type        = number
  default     = 4
}

variable "desired_capacity" {
  description = "Instances at steady state"
  type        = number
  default     = 2
}

variable "scale_out_cpu_threshold" {
  description = "Average CPU percentage that adds an instance"
  type        = number
  default     = 60
}

variable "scale_in_cpu_threshold" {
  description = "Average CPU percentage that removes an instance"
  type        = number
  default     = 30
}

# --------------------------------------------------
# Database
# --------------------------------------------------

variable "db_name" {
  description = "Initial database name"
  type        = string
  default     = "shopease"
}

variable "db_master_username" {
  description = "RDS master username"
  type        = string
  default     = "shopeaseadmin"
}

variable "db_instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.t3.micro"
}

variable "db_allocated_storage" {
  description = "Initial RDS storage in GB"
  type        = number
  default     = 20
}

variable "db_max_allocated_storage" {
  description = "Storage autoscaling ceiling in GB"
  type        = number
  default     = 100
}

variable "db_multi_az" {
  description = "Run a synchronous standby in a second Availability Zone. This is what makes an Availability Zone failure survivable with no data loss. Roughly doubles the database cost."
  type        = bool
  default     = true
}

variable "db_backup_retention_period" {
  description = "Days of automated backups, which is also the point-in-time restore window. Must be at least 1 for the cross-region read replica to be possible."
  type        = number
  default     = 7
}

variable "db_deletion_protection" {
  description = "Block deletion of the database"
  type        = bool
  default     = false
}

# --------------------------------------------------
# Storage
# --------------------------------------------------

variable "enable_s3_replication" {
  description = "Replicate the S3 buckets to the DR region"
  type        = bool
  default     = true
}

variable "enable_efs_replication" {
  description = "Replicate the EFS file system to the DR region"
  type        = bool
  default     = true
}

variable "force_destroy_buckets" {
  description = "Let terraform destroy remove buckets that still hold objects. True keeps this case-study environment easy to tear down."
  type        = bool
  default     = true
}

variable "log_retention_days" {
  description = "Days before log objects in S3 are deleted"
  type        = number
  default     = 90
}

variable "ebs_snapshot_retention_count" {
  description = "Daily EBS snapshots to retain"
  type        = number
  default     = 7
}

variable "enable_aws_backup" {
  description = "Create the AWS Backup vault, plan and cross-region copy. This is the only backup covering the EFS share."
  type        = bool
  default     = true
}

# --------------------------------------------------
# Monitoring and DNS
# --------------------------------------------------

variable "notification_email" {
  description = "Email address for CloudWatch alarms and disaster recovery notifications. Confirm the subscription from your inbox or nothing is ever delivered."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition = var.notification_email == null ? true : can(
      regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.notification_email)
    )
    error_message = "Provide a valid email address or leave it null."
  }
}

variable "cloudwatch_log_retention_days" {
  description = "Retention for the application and nginx log groups"
  type        = number
  default     = 30
}

variable "domain_name" {
  description = "Domain you own, which turns on Route 53 failover records. Leave null to run without a domain: the health checks still work and the ALB DNS name is the endpoint."
  type        = string
  default     = null
  nullable    = true
}

variable "dr_alb_dns_name" {
  description = "DR load balancer DNS name. Fill this in from the DR outputs after the DR stack exists, then re-apply, and the DR health check and failover records appear."
  type        = string
  default     = null
  nullable    = true
}

variable "dr_alb_zone_id" {
  description = "DR load balancer hosted zone ID, needed only with a domain"
  type        = string
  default     = null
  nullable    = true
}

variable "dr_db_identifier" {
  description = "DR read replica identifier. Fill this in from the DR outputs to turn on the replication lag alarm."
  type        = string
  default     = ""
}

variable "dr_asg_name" {
  description = "DR Auto Scaling Group name, published for the failover script"
  type        = string
  default     = ""
}

variable "rto_target_minutes" {
  description = "Recovery Time Objective the design is held to"
  type        = number
  default     = 30
}

variable "rpo_target_seconds" {
  description = "Recovery Point Objective the design is held to"
  type        = number
  default     = 300
}

# --------------------------------------------------
# Tags
# --------------------------------------------------

variable "common_tags" {
  description = "Tags applied to every resource in the primary region"
  type        = map(string)

  default = {
    Project     = "ShopEase"
    Environment = "Primary"
    ManagedBy   = "Terraform"
    Owner       = "DevOps-Portfolio"
  }
}
