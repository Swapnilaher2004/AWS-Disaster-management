# --------------------------------------------------
# ShopEase shared storage
#
# Customer uploads must be visible from every web server, and
# Auto Scaling means any individual server can disappear at any
# moment. EFS gives all instances one POSIX file system, mounted
# at /mnt/efs, and replicates it to the DR region.
#
# The destination file system is created and owned by AWS EFS
# replication rather than by Terraform. Handing AWS an existing
# file system as a replication target requires it to be empty
# and to have replication overwrite protection disabled, which
# is a fragile handover; letting EFS create it removes that
# whole class of failure.
# --------------------------------------------------

locals {
  primary_efs_name = "${var.project_name}-primary-efs"

  common_tags = merge(
    var.common_tags,
    {
      Project   = var.project_name
      ManagedBy = "Terraform"
      Component = "SharedStorage"
    }
  )

  client_security_group_ids = concat(
    [var.app_security_group_id],
    var.additional_client_security_group_ids
  )
}

# --------------------------------------------------
# Primary file system
# --------------------------------------------------

resource "aws_efs_file_system" "primary" {
  creation_token = local.primary_efs_name

  encrypted  = true
  kms_key_id = var.kms_key_arn

  performance_mode = "generalPurpose"
  throughput_mode  = var.throughput_mode

  lifecycle_policy {
    transition_to_ia = var.transition_to_ia
  }

  lifecycle_policy {
    transition_to_primary_storage_class = "AFTER_1_ACCESS"
  }

  tags = merge(local.common_tags, {
    Name        = local.primary_efs_name
    Environment = "Primary"
  })
}

# --------------------------------------------------
# Mount target security group
# --------------------------------------------------

resource "aws_security_group" "efs" {
  name        = "${var.project_name}-efs-sg"
  description = "Allow NFS from ShopEase application instances"
  vpc_id      = var.vpc_id

  egress {
    description = "Allow outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-efs-sg"
  })

  lifecycle {
    create_before_destroy = true
  }
}

# A separate rule resource rather than an inline ingress block,
# so the list of allowed client security groups can grow without
# forcing the security group to be replaced.
resource "aws_security_group_rule" "efs_nfs_ingress" {
  count = length(local.client_security_group_ids)

  type                     = "ingress"
  description              = "NFS from an approved ShopEase client"
  from_port                = 2049
  to_port                  = 2049
  protocol                 = "tcp"
  security_group_id        = aws_security_group.efs.id
  source_security_group_id = local.client_security_group_ids[count.index]
}

# --------------------------------------------------
# Mount targets
#
# count, not for_each. Subnet IDs are only known after the
# subnets are created, and for_each needs its keys at plan time,
# so for_each over subnet IDs fails the plan outright.
# --------------------------------------------------

resource "aws_efs_mount_target" "primary" {
  count = length(var.app_subnet_ids)

  file_system_id  = aws_efs_file_system.primary.id
  subnet_id       = var.app_subnet_ids[count.index]
  security_groups = [aws_security_group.efs.id]
}

# --------------------------------------------------
# Access point
#
# Pins every client to /uploads as a fixed POSIX user, so no
# instance can wander outside the uploads directory or create
# files the next instance cannot read.
# --------------------------------------------------

resource "aws_efs_access_point" "uploads" {
  file_system_id = aws_efs_file_system.primary.id

  posix_user {
    uid = 1001
    gid = 1001
  }

  root_directory {
    path = var.uploads_path

    creation_info {
      owner_uid   = 1001
      owner_gid   = 1001
      permissions = "0755"
    }
  }

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-uploads-access-point"
  })
}

# --------------------------------------------------
# Automatic backups
# --------------------------------------------------

resource "aws_efs_backup_policy" "primary" {
  file_system_id = aws_efs_file_system.primary.id

  backup_policy {
    status = var.enable_automatic_backups ? "ENABLED" : "DISABLED"
  }
}

# --------------------------------------------------
# Cross-region replication
#
# Continuous, with an RPO AWS targets at 15 minutes. The DR
# copy is read-only until the replication configuration is
# deleted, which is the final step of a failover.
# --------------------------------------------------

resource "aws_efs_replication_configuration" "primary_to_dr" {
  count = var.enable_replication ? 1 : 0

  source_file_system_id = aws_efs_file_system.primary.id

  destination {
    region = var.replica_region
  }

  # Mount targets must exist before replication starts, and must
  # survive until after it is torn down.
  depends_on = [aws_efs_mount_target.primary]
}
