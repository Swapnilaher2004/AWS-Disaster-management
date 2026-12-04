
# --------------------------------------------------
# DR NETWORKING
# --------------------------------------------------

module "networking" {
  source = "../../modules/networking"

  project_name = "${var.project_name}-dr"

  vpc_cidr                = var.vpc_cidr
  availability_zone_count = var.availability_zone_count

  public_subnet_cidrs   = var.public_subnet_cidrs
  app_subnet_cidrs      = var.app_subnet_cidrs
  database_subnet_cidrs = var.database_subnet_cidrs

  enable_nat_gateways = var.enable_nat_gateways

  common_tags = var.common_tags
}

# --------------------------------------------------
# DR SECURITY
# --------------------------------------------------

module "security" {
  source = "../../modules/security"

  project_name = "${var.project_name}-dr"

  vpc_id           = module.networking.vpc_id
  admin_cidr       = null
  application_port = var.application_port

  common_tags = var.common_tags
}

# --------------------------------------------------
# COPY PRIMARY AMI INTO DR REGION
# --------------------------------------------------

resource "aws_kms_key" "dr_ami" {
  description             = "KMS key for ShopEase DR AMI copies"
  deletion_window_in_days = 7
  enable_key_rotation     = true

  tags = var.common_tags
}

resource "aws_kms_alias" "dr_ami" {
  name          = "alias/shopease-dr-ami"
  target_key_id = aws_kms_key.dr_ami.key_id
}

resource "aws_ami_copy" "application" {
  name              = "${var.project_name}-dr-application-ami"
  description       = "DR copy of the ShopEase primary golden AMI"
  source_ami_id     = var.primary_golden_ami_id
  source_ami_region = var.primary_region

  encrypted  = true
  kms_key_id = aws_kms_key.dr_ami.arn

  tags = merge(
    var.common_tags,
    {
      Name      = "${var.project_name}-dr-application-ami"
      Backup    = "Daily"
      Component = "DR-AMI"
    }
  )
}

# --------------------------------------------------
# DR LOAD BALANCER
# --------------------------------------------------

module "load_balancer" {
  source = "../../modules/load-balancer"

  project_name = "${var.project_name}-dr"

  vpc_id               = module.networking.vpc_id
  public_subnet_ids    = module.networking.public_subnet_ids
  alb_security_group_id = module.security.alb_security_group_id

  application_port = var.application_port
  health_check_path = "/health"

  common_tags = var.common_tags
}

# --------------------------------------------------
# DR AUTO SCALING GROUP
# --------------------------------------------------

module "autoscaling" {
  source = "../../modules/autoscaling"

  project_name = "${var.project_name}-dr"

  ami_id        = aws_ami_copy.application.id
  instance_type = var.instance_type

  app_subnet_ids        = module.networking.app_subnet_ids
  app_security_group_id = module.security.app_security_group_id

  instance_profile_name = var.primary_instance_profile_name

  target_group_arns = [
    module.load_balancer.target_group_arn
  ]

  min_size         = 1
  max_size         = 2
  desired_capacity = 1

  common_tags = var.common_tags
}

# --------------------------------------------------
# DR DATABASE SUBNET GROUP
# --------------------------------------------------

resource "aws_db_subnet_group" "dr" {
  name        = "${var.project_name}-dr-db-subnet-group"
  description = "Private database subnets for ShopEase DR"

  subnet_ids = module.networking.database_subnet_ids

  tags = var.common_tags
}

# --------------------------------------------------
# DR DATABASE KMS KEY
# --------------------------------------------------

resource "aws_kms_key" "dr_database" {
  description             = "KMS key for ShopEase DR RDS replica"
  deletion_window_in_days = 7
  enable_key_rotation     = true

  tags = var.common_tags
}

resource "aws_kms_alias" "dr_database" {
  name          = "alias/shopease-dr-database"
  target_key_id = aws_kms_key.dr_database.key_id
}

# --------------------------------------------------
# CROSS-REGION RDS READ REPLICA
# --------------------------------------------------

resource "aws_db_instance" "dr_replica" {
  identifier = "${var.project_name}-dr-mysql"

  replicate_source_db = var.primary_db_instance_arn

  instance_class = "db.t3.micro"

  db_subnet_group_name   = aws_db_subnet_group.dr.name
  vpc_security_group_ids = [
    module.security.database_security_group_id
  ]

  kms_key_id       = aws_kms_key.dr_database.arn
  storage_encrypted = true

  publicly_accessible = false

  auto_minor_version_upgrade = true
  copy_tags_to_snapshot     = true

  # The replica remains a read replica until promoted during failover.
  skip_final_snapshot = true

  tags = merge(
    var.common_tags,
    {
      Name      = "${var.project_name}-dr-mysql"
      Component = "DR-Database"
    }
  )

  depends_on = [
    aws_db_subnet_group.dr,
    aws_kms_key.dr_database
  ]
}

# --------------------------------------------------
# DR EFS SECURITY GROUP
# --------------------------------------------------

resource "aws_security_group" "efs" {
  name        = "${var.project_name}-dr-efs-sg"
  description = "Allow NFS access from ShopEase DR application instances"
  vpc_id      = module.networking.vpc_id

  ingress {
    description     = "NFS from DR application instances"
    from_port       = 2049
    to_port         = 2049
    protocol        = "tcp"
    security_groups = [module.security.app_security_group_id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = var.common_tags
}

# --------------------------------------------------
# DR EFS MOUNT TARGETS
# --------------------------------------------------

resource "aws_efs_mount_target" "dr" {
  count = length(module.networking.app_subnet_ids)

  file_system_id  = var.replicated_efs_id
  subnet_id       = module.networking.app_subnet_ids[count.index]
  security_groups = [aws_security_group.efs.id]
}
