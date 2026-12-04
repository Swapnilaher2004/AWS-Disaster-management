# --------------------------------------------------
# ShopEase multi-region customer managed KMS key
#
# A customer managed key is not optional for this project:
# RDS can only create a CROSS-REGION read replica when the
# source database is encrypted with a customer managed key.
# The AWS managed "aws/rds" key cannot be shared across regions.
#
# The key is created as a multi-region key in Mumbai and
# replicated into Hyderabad, so the same key material protects
# the primary data and its disaster recovery copies.
# --------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition

  common_tags = merge(
    var.common_tags,
    {
      Project   = var.project_name
      ManagedBy = "Terraform"
      Component = "Encryption"
    }
  )

  # AWS services that are allowed to use the key through their
  # own service principals (needed by AWS Backup, DLM and
  # cross-region replication, which act outside a user session).
  service_principals = [
    "rds.amazonaws.com",
    "elasticfilesystem.amazonaws.com",
    "s3.amazonaws.com",
    "secretsmanager.amazonaws.com",
    "backup.amazonaws.com",
    "dlm.amazonaws.com",
    "logs.${data.aws_region.current.name}.amazonaws.com"
  ]
}

data "aws_region" "current" {}

# --------------------------------------------------
# Key policy
#
# Statement 1 keeps the account root in control so the key can
# never be orphaned, and delegates day-to-day authorisation to
# IAM policies. Statements 2 and 3 let AWS services encrypt and
# decrypt on behalf of the account.
# --------------------------------------------------

data "aws_iam_policy_document" "main" {
  statement {
    sid    = "EnableIAMPoliciesAndRootAccess"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:${local.partition}:iam::${local.account_id}:root"]
    }

    actions   = ["kms:*"]
    resources = ["*"]
  }

  statement {
    sid    = "AllowAWSServicesToUseTheKey"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = local.service_principals
    }

    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:CreateGrant",
      "kms:DescribeKey"
    ]

    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [local.account_id]
    }
  }

  statement {
    sid    = "AllowAttachmentOfPersistentResources"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:${local.partition}:iam::${local.account_id}:root"]
    }

    actions = [
      "kms:CreateGrant",
      "kms:ListGrants",
      "kms:RevokeGrant"
    ]

    resources = ["*"]

    condition {
      test     = "Bool"
      variable = "kms:GrantIsForAWSResource"
      values   = ["true"]
    }
  }
}

# --------------------------------------------------
# Primary multi-region key - Mumbai
# --------------------------------------------------

resource "aws_kms_key" "main" {
  description = "ShopEase multi-region key for RDS, EFS, EBS, S3 and Secrets Manager"

  multi_region             = true
  enable_key_rotation      = true
  deletion_window_in_days  = var.deletion_window_in_days
  key_usage                = "ENCRYPT_DECRYPT"
  customer_master_key_spec = "SYMMETRIC_DEFAULT"

  policy = data.aws_iam_policy_document.main.json

  tags = merge(local.common_tags, {
    Name        = "${var.project_name}-main-key"
    Environment = "Primary"
  })
}

resource "aws_kms_alias" "main" {
  name          = "alias/${var.project_name}-main"
  target_key_id = aws_kms_key.main.key_id
}

# --------------------------------------------------
# Replica key - Hyderabad
#
# Same key material, usable by DR resources without a
# cross-region call back to Mumbai.
# --------------------------------------------------

resource "aws_kms_replica_key" "dr" {
  count    = var.create_replica ? 1 : 0
  provider = aws.replica

  description             = "ShopEase DR replica of the multi-region key"
  primary_key_arn         = aws_kms_key.main.arn
  deletion_window_in_days = var.deletion_window_in_days
  policy                  = data.aws_iam_policy_document.main.json

  tags = merge(local.common_tags, {
    Name        = "${var.project_name}-main-key-dr"
    Environment = "DR"
  })
}

resource "aws_kms_alias" "dr" {
  count    = var.create_replica ? 1 : 0
  provider = aws.replica

  name          = "alias/${var.project_name}-main"
  target_key_id = aws_kms_replica_key.dr[0].key_id
}
