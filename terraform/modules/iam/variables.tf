
variable "project_name" {
  description = "Name of the project"
  type        = string
  default     = "shopease"
}

variable "common_tags" {
  description = "Common tags for IAM resources"
  type        = map(string)
  default     = {}
}

variable "create_terraform_role" {
  description = "Whether to create an IAM role for Terraform automation"
  type        = bool
  default     = true
}

variable "terraform_trusted_principal_arn" {
  description = "AWS principal ARN allowed to assume the Terraform role"
  type        = string
  default     = null
  nullable    = true
}

variable "enable_iam_password_policy" {
  description = "Whether to configure the account IAM password policy"
  type        = bool
  default     = true
}

variable "application_s3_bucket_arn" {
  description = "Optional S3 bucket ARN for application access"
  type        = string
  default     = null
  nullable    = true
}
