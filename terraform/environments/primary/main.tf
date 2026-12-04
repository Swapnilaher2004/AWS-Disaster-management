
# --------------------------------------------------
# ShopEase Primary Region - Networking
# --------------------------------------------------

module "networking" {
  source = "../../modules/networking"

  project_name            = var.project_name
  vpc_cidr                = var.vpc_cidr
  availability_zone_count = var.availability_zone_count

  public_subnet_cidrs   = var.public_subnet_cidrs
  app_subnet_cidrs      = var.app_subnet_cidrs
  database_subnet_cidrs = var.database_subnet_cidrs

  enable_nat_gateways = var.enable_nat_gateways
  common_tags         = var.common_tags
}

# --------------------------------------------------
# ShopEase Primary Region - Security
# --------------------------------------------------

module "security" {
  source = "../../modules/security"

  project_name = var.project_name
  vpc_id       = module.networking.vpc_id

  admin_cidr      = var.admin_cidr
  application_port = var.application_port

  common_tags = var.common_tags
}

# --------------------------------------------------
# ShopEase IAM
# --------------------------------------------------

module "iam" {
  source = "../../modules/iam"

  project_name = var.project_name
  common_tags  = var.common_tags

  create_terraform_role = false

  enable_iam_password_policy = true
}


# --------------------------------------------------
# ShopEase S3 Storage and Cross-Region Replication
# --------------------------------------------------

module "s3" {
  source = "../../modules/s3"

  providers = {
    aws         = aws
    aws.replica = aws.dr
  }

  project_name = var.project_name

  primary_region = var.aws_region
  replica_region = var.dr_region

  enable_replication = true

  noncurrent_version_retention_days = 90
  log_retention_days                = 365

  common_tags = var.common_tags
}

# --------------------------------------------------
# Golden AMI Builder
# --------------------------------------------------

module "compute" {
  source = "../../modules/compute"

  project_name = var.project_name

  instance_type = "t3.small"

  subnet_id = module.networking.app_subnet_ids[0]

  security_group_ids = [
    module.security.app_security_group_id
  ]

  instance_profile_name = module.iam.ec2_instance_profile_name

  common_tags = var.common_tags
}

# --------------------------------------------------
# Application Load Balancer
# --------------------------------------------------

module "load_balancer" {
  source = "../../modules/load-balancer"

  project_name = var.project_name

  vpc_id = module.networking.vpc_id

  public_subnet_ids = module.networking.public_subnet_ids

  alb_security_group_id = module.security.alb_security_group_id

  application_port = var.application_port

  health_check_path = "/health"

  common_tags = var.common_tags
}

# --------------------------------------------------
# Application Auto Scaling
# --------------------------------------------------

module "autoscaling" {
  source = "../../modules/autoscaling"

  project_name = var.project_name

  ami_id = module.compute.golden_ami_id

  instance_type = "t3.small"

  app_subnet_ids = module.networking.app_subnet_ids

  app_security_group_id = module.security.app_security_group_id

  instance_profile_name = module.iam.ec2_instance_profile_name

  target_group_arns = [
    module.load_balancer.target_group_arn
  ]

  min_size         = 1
  max_size         = 4
  desired_capacity = 2

  common_tags = var.common_tags
}

module "database" {
  source = "../../modules/database"

  project_name = var.project_name

  db_name         = "shopease"
  master_username = "shopeaseadmin"

  instance_class        = "db.t3.micro"
  allocated_storage     = 20
  max_allocated_storage = 100

  multi_az = true

  backup_retention_period = 7

  db_subnet_ids = module.networking.database_subnet_ids

  database_security_group_id = module.security.database_security_group_id

  common_tags = var.common_tags
}

module "efs" {
  source = "../../modules/efs"

  providers = {
    aws         = aws
    aws.replica = aws.dr
  }

  project_name = var.project_name

  primary_region = var.aws_region
  replica_region = var.dr_region

  vpc_id = module.networking.vpc_id

  app_subnet_ids = module.networking.app_subnet_ids

  app_security_group_id = module.security.app_security_group_id

  enable_replication = true

  common_tags = var.common_tags
}

module "ebs" {
  source = "../../modules/ebs"

  project_name = var.project_name

  snapshot_retention_count = 7
  snapshot_time_utc        = "03:00"

  backup_tag_key   = "Backup"
  backup_tag_value = "Daily"

  common_tags = var.common_tags
}

module "monitoring" {
  source = "../../modules/monitoring"

  project_name = var.project_name
  aws_region   = var.aws_region

  alb_arn_suffix         = module.load_balancer.alb_arn_suffix
  target_group_arn_suffix = module.load_balancer.target_group_arn_suffix

  autoscaling_group_name = module.autoscaling.autoscaling_group_name

  db_instance_identifier = module.database.db_instance_identifier

  notification_email = var.notification_email

  common_tags = var.common_tags
}

