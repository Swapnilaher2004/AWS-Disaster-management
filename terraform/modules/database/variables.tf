
variable "project_name" {
  description = "Project name"
  type        = string
  default     = "shopease"
}

variable "db_name" {
  description = "Initial database name"
  type        = string
  default     = "shopease"
}

variable "master_username" {
  description = "RDS master username"
  type        = string
  default     = "shopeaseadmin"
}

variable "instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.t3.micro"
}

variable "allocated_storage" {
  description = "Initial allocated storage in GB"
  type        = number
  default     = 20
}

variable "max_allocated_storage" {
  description = "Maximum autoscaled storage in GB"
  type        = number
  default     = 100
}

variable "db_subnet_ids" {
  description = "Private database subnet IDs"
  type        = list(string)
}

variable "database_security_group_id" {
  description = "Security group for the database"
  type        = string
}

variable "multi_az" {
  description = "Enable Multi-AZ deployment"
  type        = bool
  default     = true
}

variable "backup_retention_period" {
  description = "Automated backup retention in days"
  type        = number
  default     = 7
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
