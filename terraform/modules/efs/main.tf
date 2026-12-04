
locals {
  primary_efs_name = "${var.project_name}-primary-efs"
  replica_efs_name = "${var.project_name}-dr-efs"

  common_tags = merge(
    var.common_tags,
    {
      Project   = var.project_name
      Component = "SharedStorage"
    }
  )
}

# --------------------------------------------------
# Primary EFS - Mumbai
# --------------------------------------------------

resource "aws_efs_file_system" "primary" {
  creation_token = local.primary_efs_name

  encrypted        = true
  performance_mode = "generalPurpose"
  throughput_mode  = "bursting"

  lifecycle_policy {
    transition_to_ia = "AFTER_30_DAYS"
  }

  tags = merge(
    local.common_tags,
    {
      Name        = local.primary_efs_name
      Environment = "Primary"
    }
  )
}

# --------------------------------------------------
# EFS Security Group - Mumbai
# --------------------------------------------------

resource "aws_security_group" "efs_primary" {
  name        = "${var.project_name}-efs-sg"
  description = "Allow NFS access from ShopEase application instances"
  vpc_id      = var.vpc_id

  ingress {
    description     = "NFS access from application instances"
    from_port       = 2049
    to_port         = 2049
    protocol        = "tcp"
    security_groups = [var.app_security_group_id]
  }

  egress {
    description = "Allow outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(
    local.common_tags,
    {
      Name = "${var.project_name}-efs-sg"
    }
  )
}

# --------------------------------------------------
# EFS Mount Targets - Mumbai
# One mount target per application subnet
# --------------------------------------------------

resource "aws_efs_mount_target" "primary" {
  for_each = toset(var.app_subnet_ids)

  file_system_id  = aws_efs_file_system.primary.id
  subnet_id       = each.value
  security_groups = [aws_security_group.efs_primary.id]
}

# --------------------------------------------------
# EFS Automatic Backups - Mumbai
# --------------------------------------------------

resource "aws_efs_backup_policy" "primary" {
  file_system_id = aws_efs_file_system.primary.id

  backup_policy {
    status = "ENABLED"
  }
}

# --------------------------------------------------
# DR EFS - Hyderabad
# This filesystem is the replication destination.
# --------------------------------------------------

resource "aws_efs_file_system" "replica" {
  provider = aws.replica

  creation_token = local.replica_efs_name

  encrypted        = true
  performance_mode = "generalPurpose"
  throughput_mode  = "bursting"

  tags = merge(
    local.common_tags,
    {
      Name        = local.replica_efs_name
      Environment = "DR"
    }
  )
}

# --------------------------------------------------
# Cross-Region EFS Replication
# Mumbai -> Hyderabad
# --------------------------------------------------

resource "aws_efs_replication_configuration" "primary_to_dr" {
  count = var.enable_replication ? 1 : 0

  source_file_system_id = aws_efs_file_system.primary.id

  destination {
    file_system_id = aws_efs_file_system.replica.id
  }

  depends_on = [
    aws_efs_file_system.primary,
    aws_efs_file_system.replica
  ]
}

# --------------------------------------------------
# DR EFS Automatic Backups
# --------------------------------------------------

resource "aws_efs_backup_policy" "replica" {
  provider = aws.replica

  file_system_id = aws_efs_file_system.replica.id

  backup_policy {
    status = "ENABLED"
  }
}
