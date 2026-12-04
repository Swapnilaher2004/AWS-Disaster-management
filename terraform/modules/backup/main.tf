# --------------------------------------------------
# ShopEase AWS Backup
#
# RDS automated backups and EBS snapshots each protect one
# service. AWS Backup adds the policy layer on top: one plan,
# one vault per region, one audit trail, and a copy of every
# recovery point in Hyderabad.
#
# This is what answers "the EFS share has no backup strategy",
# since EFS is not covered by RDS backups or EBS snapshots.
# --------------------------------------------------

locals {
  vault_name    = "${var.project_name}-backup-vault"
  dr_vault_name = "${var.project_name}-backup-vault-dr"

  common_tags = merge(
    var.common_tags,
    {
      Project   = var.project_name
      ManagedBy = "Terraform"
      Component = "Backup"
    }
  )

  has_resources = length(var.backup_resource_arns) > 0
}

# --------------------------------------------------
# Vaults
# --------------------------------------------------

resource "aws_backup_vault" "primary" {
  name        = local.vault_name
  kms_key_arn = var.kms_key_arn

  # Allows this case-study environment to be torn down. Set it
  # to false, or enable the vault lock, for anything real.
  force_destroy = true

  tags = merge(local.common_tags, {
    Name        = local.vault_name
    Environment = "Primary"
  })
}

resource "aws_backup_vault" "dr" {
  count    = var.enable_cross_region_copy ? 1 : 0
  provider = aws.replica

  name          = local.dr_vault_name
  kms_key_arn   = var.dr_kms_key_arn
  force_destroy = true

  tags = merge(local.common_tags, {
    Name        = local.dr_vault_name
    Environment = "DR"
  })
}

# --------------------------------------------------
# Optional vault lock
#
# Compliance mode makes recovery points immutable, which is the
# real defence against ransomware and against an administrator
# with a bad day. Irreversible once the cooling-off period
# expires, so it stays opt-in.
# --------------------------------------------------

resource "aws_backup_vault_lock_configuration" "primary" {
  count = var.enable_vault_lock ? 1 : 0

  backup_vault_name   = aws_backup_vault.primary.name
  min_retention_days  = var.vault_lock_min_retention_days
  changeable_for_days = var.vault_lock_changeable_days
}

# --------------------------------------------------
# Service role
# --------------------------------------------------

data "aws_iam_policy_document" "backup_assume_role" {
  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["backup.amazonaws.com"]
    }

    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "backup" {
  name               = "${var.project_name}-backup-role"
  assume_role_policy = data.aws_iam_policy_document.backup_assume_role.json

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "backup" {
  role       = aws_iam_role.backup.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForBackup"
}

# Restores need their own permissions. Attaching this now means
# a real recovery is not blocked by an IAM change made under
# pressure.
resource "aws_iam_role_policy_attachment" "restore" {
  role       = aws_iam_role.backup.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForRestores"
}

resource "aws_iam_role_policy_attachment" "s3_backup" {
  role       = aws_iam_role.backup.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForS3Backup"
}

# --------------------------------------------------
# Backup plan
# --------------------------------------------------

resource "aws_backup_plan" "main" {
  name = "${var.project_name}-backup-plan"

  rule {
    rule_name         = "daily-with-dr-copy"
    target_vault_name = aws_backup_vault.primary.name
    schedule          = var.daily_schedule

    start_window      = var.backup_window_start_minutes
    completion_window = var.backup_completion_timeout_minutes

    # Continuous backup gives point-in-time restore for the
    # services that support it.
    enable_continuous_backup = false

    lifecycle {
      delete_after = var.daily_retention_days
    }

    dynamic "copy_action" {
      for_each = var.enable_cross_region_copy ? [1] : []

      content {
        destination_vault_arn = aws_backup_vault.dr[0].arn

        lifecycle {
          delete_after = var.dr_copy_retention_days
        }
      }
    }

    recovery_point_tags = merge(local.common_tags, {
      BackupRule = "daily"
    })
  }

  rule {
    rule_name         = "weekly-long-retention"
    target_vault_name = aws_backup_vault.primary.name
    schedule          = var.weekly_schedule

    start_window      = var.backup_window_start_minutes
    completion_window = var.backup_completion_timeout_minutes

    lifecycle {
      cold_storage_after = var.cold_storage_after_days
      delete_after       = var.weekly_retention_days
    }

    dynamic "copy_action" {
      for_each = var.enable_cross_region_copy ? [1] : []

      content {
        destination_vault_arn = aws_backup_vault.dr[0].arn

        lifecycle {
          delete_after = var.dr_copy_retention_days
        }
      }
    }

    recovery_point_tags = merge(local.common_tags, {
      BackupRule = "weekly"
    })
  }

  tags = local.common_tags
}

# --------------------------------------------------
# Selections
#
# Two of them. The explicit ARN list covers the resources this
# project knows about today. The tag selection covers anything
# tagged Backup=Daily later, including resources created
# outside Terraform.
# --------------------------------------------------

resource "aws_backup_selection" "resources" {
  count = local.has_resources ? 1 : 0

  name         = "${var.project_name}-protected-resources"
  iam_role_arn = aws_iam_role.backup.arn
  plan_id      = aws_backup_plan.main.id

  resources = var.backup_resource_arns

  depends_on = [aws_iam_role_policy_attachment.backup]
}

resource "aws_backup_selection" "tagged" {
  name         = "${var.project_name}-tagged-resources"
  iam_role_arn = aws_iam_role.backup.arn
  plan_id      = aws_backup_plan.main.id

  # Everything AWS Backup supports, narrowed by the tag below.
  resources = ["*"]

  selection_tag {
    type  = "STRINGEQUALS"
    key   = var.backup_selection_tag_key
    value = var.backup_selection_tag_value
  }

  depends_on = [aws_iam_role_policy_attachment.backup]
}

# --------------------------------------------------
# Failure notifications
#
# A backup plan nobody watches is not a backup strategy.
# --------------------------------------------------

resource "aws_backup_vault_notifications" "primary" {
  count = var.sns_topic_arn == null ? 0 : 1

  backup_vault_name   = aws_backup_vault.primary.name
  sns_topic_arn       = var.sns_topic_arn
  backup_vault_events = ["BACKUP_JOB_FAILED", "COPY_JOB_FAILED", "RESTORE_JOB_FAILED"]
}
