
locals {
  db_identifier = "${var.project_name}-mysql-primary"

  common_tags = merge(
    var.common_tags,
    {
      Name        = local.db_identifier
      Project     = var.project_name
      Component   = "Database"
      Environment = "Primary"
    }
  )
}

# Private subnet group for RDS
resource "aws_db_subnet_group" "main" {
  name        = "${var.project_name}-db-subnet-group"
  description = "Private database subnet group for ShopEase"

  subnet_ids = var.db_subnet_ids

  tags = local.common_tags
}

# RDS MySQL Multi-AZ database
resource "aws_db_instance" "mysql" {
  identifier = local.db_identifier

  engine         = "mysql"
  instance_class = var.instance_class

  db_name  = var.db_name
  username = var.master_username

  # AWS manages the master password in Secrets Manager.
  manage_master_user_password = true

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true

  multi_az = var.multi_az

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [var.database_security_group_id]

  publicly_accessible = false
  port                = 3306

  backup_retention_period = var.backup_retention_period
  backup_window           = "18:00-19:00"
  maintenance_window      = "sun:19:00-sun:20:00"

  auto_minor_version_upgrade = true
  copy_tags_to_snapshot     = true

  # Lab-friendly cleanup settings.
  deletion_protection = false
  skip_final_snapshot = true

  tags = local.common_tags
}
