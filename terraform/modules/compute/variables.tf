variable "project_name" {
  description = "Project name"
  type        = string
  default     = "shopease"
}

variable "aws_region" {
  description = "Region the image is built in"
  type        = string
}

variable "ami_id" {
  description = "Base AMI to build from. Leave null to use the latest Amazon Linux 2023 image."
  type        = string
  default     = null
  nullable    = true
}

variable "instance_type" {
  description = "Instance type used for the image builder"
  type        = string
  default     = "t3.small"
}

variable "subnet_id" {
  description = "Private application subnet the image builder runs in"
  type        = string
}

variable "security_group_ids" {
  description = "Security groups attached to the image builder"
  type        = list(string)
}

variable "instance_profile_name" {
  description = "IAM instance profile granting S3, Secrets Manager and SSM access"
  type        = string
}

variable "key_name" {
  description = "Optional EC2 key pair. Not needed when using Session Manager."
  type        = string
  default     = null
  nullable    = true
}

variable "root_volume_size" {
  description = "Root volume size in GB for the image builder and bastion"
  type        = number
  default     = 12
}

# --------------------------------------------------
# Application build inputs
# --------------------------------------------------

variable "artifact_bucket" {
  description = "S3 bucket holding the uploaded application source"
  type        = string
}

variable "artifact_prefix" {
  description = "S3 key prefix holding the uploaded application source"
  type        = string
  default     = "application"
}

variable "app_version" {
  description = "Hash of the application source. Changing it rebuilds the golden AMI."
  type        = string
  default     = "initial"
}

variable "application_port" {
  description = "Port the Node.js process listens on, local to the instance"
  type        = number
  default     = 3000
}

variable "web_port" {
  description = "Port nginx listens on, which is what the load balancer targets"
  type        = number
  default     = 80
}

variable "app_log_group" {
  description = "CloudWatch log group for application logs"
  type        = string
  default     = "/shopease/application"
}

variable "nginx_log_group" {
  description = "CloudWatch log group for nginx logs"
  type        = string
  default     = "/shopease/nginx"
}

variable "build_wait_duration" {
  description = "How long Terraform waits for the image build to finish before taking the AMI snapshot. Raise it if the build log shows the install was still running."
  type        = string
  default     = "8m"
}

# --------------------------------------------------
# Bastion inputs
# --------------------------------------------------

variable "create_bastion" {
  description = "Create the bastion host"
  type        = bool
  default     = true
}

variable "bastion_instance_type" {
  description = "Instance type for the bastion host"
  type        = string
  default     = "t3.micro"
}

variable "bastion_subnet_id" {
  description = "Public subnet the bastion runs in. Required when create_bastion is true."
  type        = string
  default     = null
  nullable    = true
}

variable "bastion_security_group_ids" {
  description = "Security groups attached to the bastion host"
  type        = list(string)
  default     = []
}

variable "db_secret_id" {
  description = "Secrets Manager secret name or ARN holding the database credentials, used by the bastion helper script"
  type        = string
  default     = ""
}

variable "data_volume_device_name" {
  description = "Device name requested for the EBS data volume attached to the bastion"
  type        = string
  default     = "/dev/sdf"
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
