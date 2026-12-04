# --------------------------------------------------
# ShopEase block storage and snapshots
#
# A dedicated encrypted data volume, plus an Amazon Data
# Lifecycle Manager policy that snapshots every volume tagged
# Backup=Daily and copies those snapshots to the DR region.
#
# The tag is the whole interface: the Auto Scaling launch
# template tags its root volumes Backup=Daily, so instances
# created months from now are covered without touching this
# module.
# --------------------------------------------------

locals {
  common_tags = merge(
    var.common_tags,
    {
      Project   = var.project_name
      ManagedBy = "Terraform"
      Component = "BlockStorage"
    }
  )

  create_attachment = var.create_data_volume && var.attach_instance_id != null
}

# --------------------------------------------------
# Data volume
# --------------------------------------------------

resource "aws_ebs_volume" "data" {
  count = var.create_data_volume ? 1 : 0

  availability_zone = var.availability_zone
  size              = var.data_volume_size
  type              = var.data_volume_type
  iops              = var.data_volume_type == "gp3" ? var.data_volume_iops : null

  encrypted  = true
  kms_key_id = var.kms_key_arn

  tags = merge(local.common_tags, {
    Name                 = "${var.project_name}-data-volume"
    (var.backup_tag_key) = var.backup_tag_value
    MountPoint           = "/data"
  })

  lifecycle {
    # Replacing the volume would destroy its contents, and the
    # Availability Zone is only known after the bastion exists.
    prevent_destroy = false
  }
}

resource "aws_volume_attachment" "data" {
  count = local.create_attachment ? 1 : 0

  device_name = var.data_volume_device_name
  volume_id   = aws_ebs_volume.data[0].id
  instance_id = var.attach_instance_id

  # Let terraform destroy detach the volume even if the
  # instance is still running.
  force_detach = true
}

# --------------------------------------------------
# Snapshot lifecycle role
# --------------------------------------------------

data "aws_iam_policy_document" "dlm_assume_role" {
  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["dlm.amazonaws.com"]
    }

    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "dlm" {
  name               = "${var.project_name}-dlm-role"
  assume_role_policy = data.aws_iam_policy_document.dlm_assume_role.json

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "dlm" {
  role       = aws_iam_role.dlm.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

# Permission to use the customer managed key. Without this the
# policy runs but every snapshot of an encrypted volume fails.
data "aws_iam_policy_document" "dlm_kms" {
  count = var.kms_key_arn == null ? 0 : 1

  statement {
    effect = "Allow"

    actions = [
      "kms:CreateGrant",
      "kms:Decrypt",
      "kms:DescribeKey",
      "kms:GenerateDataKeyWithoutPlaintext",
      "kms:ReEncryptFrom",
      "kms:ReEncryptTo"
    ]

    resources = compact([var.kms_key_arn, var.dr_kms_key_arn])
  }
}

resource "aws_iam_role_policy" "dlm_kms" {
  count = var.kms_key_arn == null ? 0 : 1

  name   = "${var.project_name}-dlm-kms-policy"
  role   = aws_iam_role.dlm.id
  policy = data.aws_iam_policy_document.dlm_kms[0].json
}

# --------------------------------------------------
# Daily snapshot policy
# --------------------------------------------------

resource "aws_dlm_lifecycle_policy" "daily" {
  description        = "Daily encrypted EBS snapshots for ShopEase, copied to ${var.dr_region}"
  execution_role_arn = aws_iam_role.dlm.arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]

    target_tags = {
      (var.backup_tag_key) = var.backup_tag_value
    }

    schedule {
      name      = "ShopEase daily snapshots"
      copy_tags = true

      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = [var.snapshot_time_utc]
      }

      retain_rule {
        count = var.snapshot_retention_count
      }

      dynamic "cross_region_copy_rule" {
        for_each = var.copy_snapshots_to_dr ? [1] : []

        content {
          target    = var.dr_region
          encrypted = true
          cmk_arn   = var.dr_kms_key_arn

          copy_tags = true

          retain_rule {
            interval      = var.dr_snapshot_retention_count
            interval_unit = "DAYS"
          }
        }
      }

      tags_to_add = {
        Name           = "${var.project_name}-daily-snapshot"
        Project        = var.project_name
        BackupType     = "Daily"
        SnapshotPolicy = "DLM"
      }
    }
  }

  tags = local.common_tags

  depends_on = [
    aws_iam_role_policy_attachment.dlm,
    aws_iam_role_policy.dlm_kms
  ]
}
