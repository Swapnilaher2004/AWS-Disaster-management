
variable "project_name" {
  description = "Project name"
  type        = string
  default     = "shopease"
}

variable "ami_id" {
  description = "Amazon Machine Image ID for EC2"
  type        = string
  default     = null
  nullable    = true
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.small"
}

variable "subnet_id" {
  description = "Subnet ID for the EC2 instance"
  type        = string
}

variable "security_group_ids" {
  description = "Security groups attached to EC2"
  type        = list(string)
}

variable "instance_profile_name" {
  description = "IAM instance profile name"
  type        = string
}

variable "key_name" {
  description = "Optional EC2 SSH key pair"
  type        = string
  default     = null
  nullable    = true
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
