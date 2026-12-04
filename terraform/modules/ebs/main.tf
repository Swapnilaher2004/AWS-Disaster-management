
locals {
  backup_policy_name = "${var.project_name}-ebs-daily-backup"

  common_tags = merge(
    var.common_tags,
    {
      Project     = var.project_name
      Component   = "EBSBackup"
      Environment = "Primary"
    }
  )
}

# IAM role assumed by Amazon Data Lifecycle Manager
resource "aws_iam_role" "dlm" {
  name = "${var.project_name}-dlm-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"

    Statement = [
      {
        Effect = "Allow"

        Principal = {
          Service = "dlm.amazonaws.com"
        }

        Action = "sts:AssumeRole"
      }
    ]
  })

  tags = local.common_tags
}

# AWS-managed permissions for DLM snapshot management
resource "aws_iam_role_policy_attachment" "dlm" {
  role = aws_iam_role.dlm.name

  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

# Daily EBS snapshot lifecycle policy
resource "aws_dlm_lifecycle_policy" "daily" {
  description        = "Daily encrypted EBS snapshots for ShopEase"
  execution_role_arn = aws_iam_role.dlm.arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]

    target_tags = {
      (var.backup_tag_key) = var.backup_tag_value
    }

    schedule {
      name = "Daily EBS snapshots"

      copy_tags = true

      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = [var.snapshot_time_utc]
      }

      retain_rule {
        count = var.snapshot_retention_count
      }

      tags_to_add = {
        Name        = "${var.project_name}-daily-snapshot"
        Project     = var.project_name
        BackupType  = "Daily"
        Environment = "Primary"
      }
    }
  }

  tags = local.common_tags

  depends_on = [
    aws_iam_role_policy_attachment.dlm
  ]
}
