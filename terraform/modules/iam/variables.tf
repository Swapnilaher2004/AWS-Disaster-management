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
  description = "Whether to configure the account IAM password policy. This is an account-wide setting, so leave it false if something else already manages it."
  type        = bool
  default     = true
}

variable "enforce_mfa" {
  description = "Attach a policy that denies everything except self-service credential management until the user signs in with MFA"
  type        = bool
  default     = true
}

variable "iam_users" {
  description = "Named IAM users to create, mapped to the group they belong to. Replaces the shared root credentials the on-premises server used."
  type        = map(string)

  default = {
    "shopease-admin"   = "administrators"
    "shopease-dev"     = "developers"
    "shopease-auditor" = "read-only"
  }

  validation {
    condition = alltrue([
      for group in values(var.iam_users) :
      contains(["administrators", "developers", "read-only"], group)
    ])
    error_message = "Each IAM user must map to administrators, developers or read-only."
  }
}

variable "dr_region" {
  description = "Disaster recovery region, so the EC2 role can read the replicated secret"
  type        = string
  default     = "ap-south-2"
}

variable "protected_environment_tag" {
  description = "Value of the Environment tag that developers are blocked from destroying"
  type        = string
  default     = "Primary"
}
