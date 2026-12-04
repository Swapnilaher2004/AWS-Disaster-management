variable "project_name" {
  description = "Project name"
  type        = string
  default     = "shopease"
}

variable "primary_region" {
  description = "Primary region"
  type        = string
  default     = "ap-south-1"
}

variable "dr_region" {
  description = "Disaster recovery region"
  type        = string
  default     = "ap-south-2"
}

variable "rto_target_minutes" {
  description = "Recovery Time Objective the design is held to, in minutes"
  type        = number
  default     = 30
}

variable "rpo_target_seconds" {
  description = "Recovery Point Objective the design is held to, in seconds"
  type        = number
  default     = 300
}

# --------------------------------------------------
# Endpoints published for the scripts and the application
# --------------------------------------------------

variable "primary_alb_dns_name" {
  description = "Primary region application endpoint"
  type        = string
  default     = ""
}

variable "primary_db_identifier" {
  description = "Primary RDS instance identifier"
  type        = string
  default     = ""
}

variable "primary_db_arn" {
  description = "Primary RDS ARN, the replication source"
  type        = string
  default     = ""
}

variable "primary_asg_name" {
  description = "Primary Auto Scaling Group name"
  type        = string
  default     = ""
}

variable "primary_efs_id" {
  description = "Primary EFS file system ID"
  type        = string
  default     = ""
}

variable "golden_ami_id" {
  description = "Golden AMI the DR region copies"
  type        = string
  default     = ""
}

variable "instance_profile_name" {
  description = "EC2 instance profile the DR region reuses"
  type        = string
  default     = ""
}

variable "db_secret_name" {
  description = "Name of the replicated database credentials secret"
  type        = string
  default     = ""
}

variable "replica_kms_key_arn" {
  description = "DR region KMS key ARN"
  type        = string
  default     = ""
}

variable "replicated_efs_id" {
  description = "EFS file system ID created in the DR region by replication"
  type        = string
  default     = ""
}

variable "dr_alb_dns_name" {
  description = "DR region application endpoint, once the DR stack exists"
  type        = string
  default     = ""
}

variable "dr_db_identifier" {
  description = "DR RDS read replica identifier"
  type        = string
  default     = ""
}

variable "dr_asg_name" {
  description = "DR Auto Scaling Group name"
  type        = string
  default     = ""
}

variable "sns_topic_arn" {
  description = "SNS topic notified about disaster recovery events"
  type        = string
  default     = null
  nullable    = true
}

variable "notification_email" {
  description = "Email subscribed to the disaster recovery topic. Leave null to skip."
  type        = string
  default     = null
  nullable    = true
}

variable "create_dr_topic" {
  description = "Create a dedicated SNS topic for disaster recovery events instead of reusing the monitoring topic"
  type        = bool
  default     = true
}

variable "replication_lag_threshold_seconds" {
  description = "Replica lag that triggers an alarm, because lag above the RPO target means the RPO is no longer being met"
  type        = number
  default     = 300
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
