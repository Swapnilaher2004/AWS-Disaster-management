# ==================================================
# ShopEase primary region - Mumbai (ap-south-1)
#
# Replaces the single on-premises server with a three-tier,
# two-Availability-Zone platform, and lays the foundations the
# Hyderabad DR stack builds on.
#
# Module order matters here, and Terraform works it out from
# the references rather than from the order in this file:
#
#   kms        first, because RDS cannot create a cross-region
#              read replica without a customer managed key
#   networking VPC, subnets, NAT, NACLs, flow logs
#   security   security groups
#   iam        roles, groups, named users, MFA, guardrails
#   s3         buckets, replication, and the application upload
#   database   RDS and the replicated credentials secret
#   efs        shared uploads and their replication
#   compute    golden AMI and bastion
#   load_bal.  public entry point
#   autoscaling the fleet itself
#   ebs        data volume and snapshot policy
#   monitoring alarms, logs, dashboard
#   backup     AWS Backup plan and cross-region copy
#   dns        Route 53 health checks
#   dr         DR topology published for the scripts
# ==================================================

data "aws_caller_identity" "current" {}

locals {
  # Instances resolve the database secret by NAME, not ARN, so
  # the identical golden AMI finds the replicated secret when it
  # boots in Hyderabad.
  db_secret_name = "${var.project_name}/database/credentials"
}

# The disaster-recovery module stores its topology in SSM, which
# rejects an empty parameter value, so it takes "" rather than
# null for a value that is not known yet. Note that coalesce()
# cannot be used to produce "": it skips empty strings as well
# as nulls and errors when every argument is skipped.

# --------------------------------------------------
# Encryption keys
# --------------------------------------------------

module "kms" {
  source = "../../modules/kms"

  providers = {
    aws         = aws
    aws.replica = aws.dr
  }

  project_name   = var.project_name
  replica_region = var.dr_region
  create_replica = true

  common_tags = var.common_tags
}

# --------------------------------------------------
# Network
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
  single_nat_gateway  = var.single_nat_gateway

  enable_flow_logs    = var.enable_flow_logs
  enable_network_acls = var.enable_network_acls

  # Flow logs are not encrypted with the project key, because a
  # CloudWatch Logs KMS key needs a key policy that names the
  # logs service principal for this exact log group ARN, and
  # getting that wrong silently breaks log delivery.
  kms_key_arn = null

  common_tags = var.common_tags
}

# --------------------------------------------------
# Security groups
# --------------------------------------------------

module "security" {
  source = "../../modules/security"

  project_name = var.project_name
  vpc_id       = module.networking.vpc_id
  vpc_cidr     = module.networking.vpc_cidr

  admin_cidr       = var.admin_cidr
  application_port = var.web_port

  common_tags = var.common_tags
}

# --------------------------------------------------
# Identity
# --------------------------------------------------

module "iam" {
  source = "../../modules/iam"

  project_name = var.project_name
  dr_region    = var.dr_region

  iam_users                  = var.iam_users
  enforce_mfa                = true
  enable_iam_password_policy = var.enable_iam_password_policy
  create_terraform_role      = false

  common_tags = var.common_tags
}

# --------------------------------------------------
# Object storage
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

  enable_replication = var.enable_s3_replication
  force_destroy      = var.force_destroy_buckets

  kms_key_arn         = module.kms.key_arn
  replica_kms_key_arn = module.kms.replica_key_arn

  noncurrent_version_retention_days = 90
  log_retention_days                = var.log_retention_days
  log_transition_days               = 30

  enable_alb_access_logs = true

  # Terraform uploads the application so the golden AMI build
  # can install it, instead of pasting the source into user data.
  app_source_dir = var.app_source_dir

  common_tags = var.common_tags
}

# --------------------------------------------------
# Database
# --------------------------------------------------

module "database" {
  source = "../../modules/database"

  project_name = var.project_name

  db_name         = var.db_name
  master_username = var.db_master_username

  instance_class        = var.db_instance_class
  allocated_storage     = var.db_allocated_storage
  max_allocated_storage = var.db_max_allocated_storage

  multi_az                = var.db_multi_az
  backup_retention_period = var.db_backup_retention_period
  deletion_protection     = var.db_deletion_protection

  db_subnet_ids              = module.networking.database_subnet_ids
  database_security_group_id = module.security.database_security_group_id

  # Customer managed key, without which a cross-region read
  # replica is impossible.
  kms_key_arn         = module.kms.key_arn
  replica_kms_key_arn = module.kms.replica_key_arn

  # The credentials follow the data to Hyderabad.
  secret_replica_region = var.dr_region

  common_tags = var.common_tags
}

# --------------------------------------------------
# Shared uploads
# --------------------------------------------------

module "efs" {
  source = "../../modules/efs"

  project_name   = var.project_name
  replica_region = var.dr_region

  vpc_id         = module.networking.vpc_id
  app_subnet_ids = module.networking.app_subnet_ids

  app_security_group_id = module.security.app_security_group_id

  additional_client_security_group_ids = [
    module.security.bastion_security_group_id
  ]

  enable_replication = var.enable_efs_replication
  kms_key_arn        = module.kms.key_arn

  common_tags = var.common_tags
}

# --------------------------------------------------
# Golden AMI and bastion
# --------------------------------------------------

module "compute" {
  source = "../../modules/compute"

  project_name = var.project_name
  aws_region   = var.aws_region

  instance_type = var.instance_type
  subnet_id     = module.networking.app_subnet_ids[0]

  security_group_ids = [
    module.security.app_security_group_id
  ]

  instance_profile_name = module.iam.ec2_instance_profile_name
  key_name              = var.key_name

  # The build pulls the application from the bucket Terraform
  # just uploaded it to.
  artifact_bucket = module.s3.app_artifact_bucket
  artifact_prefix = module.s3.app_artifact_prefix
  app_version     = module.s3.app_artifact_version

  application_port = var.application_port
  web_port         = var.web_port

  app_log_group   = "/${var.project_name}/application"
  nginx_log_group = "/${var.project_name}/nginx"

  build_wait_duration = var.build_wait_duration

  create_bastion        = var.create_bastion
  bastion_instance_type = var.bastion_instance_type
  bastion_subnet_id     = module.networking.public_subnet_ids[0]

  bastion_security_group_ids = [
    module.security.bastion_security_group_id
  ]

  db_secret_id = local.db_secret_name

  common_tags = var.common_tags

  # The application must be in S3 before the build starts.
  depends_on = [module.s3]
}

# --------------------------------------------------
# Public entry point
# --------------------------------------------------

module "load_balancer" {
  source = "../../modules/load-balancer"

  project_name = var.project_name

  vpc_id                = module.networking.vpc_id
  public_subnet_ids     = module.networking.public_subnet_ids
  alb_security_group_id = module.security.alb_security_group_id

  web_port          = var.web_port
  health_check_path = "/health"

  access_logs_bucket = module.s3.primary_logs_bucket_name
  access_logs_prefix = module.s3.alb_access_logs_prefix

  common_tags = var.common_tags

  # The bucket policy must allow log delivery before the load
  # balancer tries to write its first access log, or creation
  # fails with an access denied error.
  depends_on = [module.s3]
}

# --------------------------------------------------
# Application fleet
# --------------------------------------------------

module "autoscaling" {
  source = "../../modules/autoscaling"

  project_name = var.project_name
  aws_region   = var.aws_region

  ami_id        = module.compute.golden_ami_id
  instance_type = var.instance_type
  key_name      = var.key_name

  app_subnet_ids        = module.networking.app_subnet_ids
  app_security_group_id = module.security.app_security_group_id
  instance_profile_name = module.iam.ec2_instance_profile_name

  target_group_arns = [
    module.load_balancer.target_group_arn
  ]

  min_size         = var.min_size
  max_size         = var.max_size
  desired_capacity = var.desired_capacity

  scale_out_cpu_threshold = var.scale_out_cpu_threshold
  scale_in_cpu_threshold  = var.scale_in_cpu_threshold

  application_port = var.application_port
  web_port         = var.web_port

  artifact_bucket = module.s3.app_artifact_bucket
  artifact_prefix = module.s3.app_artifact_prefix
  artifact_region = var.aws_region
  app_version     = module.s3.app_artifact_version

  db_secret_id = module.database.secret_name
  db_name      = module.database.db_name

  # Empty: the primary fleet uses the host stored in the secret.
  db_host_override = ""
  db_read_only     = false

  assets_bucket      = module.s3.primary_assets_bucket_name
  uploads_bucket     = module.s3.primary_uploads_bucket_name
  efs_file_system_id = module.efs.primary_efs_id

  deployment_region_role = "primary"
  sns_topic_arn          = module.monitoring.sns_topic_arn

  common_tags = var.common_tags

  # Mount targets must exist before an instance tries to mount
  # the share, and the database must be reachable before the
  # application starts.
  depends_on = [
    module.efs,
    module.database
  ]
}

# --------------------------------------------------
# Block storage and snapshots
# --------------------------------------------------

module "ebs" {
  source = "../../modules/ebs"

  project_name = var.project_name

  create_data_volume = var.create_bastion
  availability_zone  = module.compute.bastion_availability_zone
  attach_instance_id = module.compute.bastion_instance_id

  kms_key_arn    = module.kms.key_arn
  dr_kms_key_arn = module.kms.replica_key_arn

  snapshot_retention_count = var.ebs_snapshot_retention_count
  snapshot_time_utc        = "03:00"

  copy_snapshots_to_dr = true
  dr_region            = var.dr_region

  backup_tag_key   = "Backup"
  backup_tag_value = "Daily"

  common_tags = var.common_tags
}

# --------------------------------------------------
# Monitoring
# --------------------------------------------------

module "monitoring" {
  source = "../../modules/monitoring"

  project_name = var.project_name
  aws_region   = var.aws_region
  environment  = "Primary"

  alb_arn_suffix          = module.load_balancer.alb_arn_suffix
  target_group_arn_suffix = module.load_balancer.target_group_arn_suffix
  autoscaling_group_name  = module.autoscaling.autoscaling_group_name
  db_instance_identifier  = module.database.db_instance_identifier
  efs_file_system_id      = module.efs.primary_efs_id

  app_log_group_name   = "/${var.project_name}/application"
  nginx_log_group_name = "/${var.project_name}/nginx"
  log_retention_days   = var.cloudwatch_log_retention_days

  notification_email = var.notification_email

  # The alert topic is not encrypted with the project key: a
  # KMS encrypted SNS topic needs key policy statements for
  # every publishing service, and a missing one turns into a
  # silently dropped alarm.
  kms_key_arn = null

  common_tags = var.common_tags
}

# --------------------------------------------------
# AWS Backup
#
# The EFS share is the one thing neither RDS automated backups
# nor EBS snapshots protect, which is why this exists.
# --------------------------------------------------

module "backup" {
  source = "../../modules/backup"
  count  = var.enable_aws_backup ? 1 : 0

  providers = {
    aws         = aws
    aws.replica = aws.dr
  }

  project_name = var.project_name
  dr_region    = var.dr_region

  backup_resource_arns = compact([
    module.efs.primary_efs_arn,
    module.ebs.data_volume_arn
  ])

  enable_cross_region_copy = true

  kms_key_arn    = module.kms.key_arn
  dr_kms_key_arn = module.kms.replica_key_arn

  sns_topic_arn = module.monitoring.sns_topic_arn

  common_tags = var.common_tags
}

# --------------------------------------------------
# Route 53
#
# Health checks need no domain, so they are always created. The
# failover records appear only once domain_name is set.
# --------------------------------------------------

module "dns" {
  source = "../../modules/dns"

  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  project_name = var.project_name

  primary_alb_dns_name = module.load_balancer.alb_dns_name
  primary_alb_zone_id  = module.load_balancer.alb_zone_id

  dr_alb_dns_name = var.dr_alb_dns_name
  dr_alb_zone_id  = var.dr_alb_zone_id

  health_check_path = "/health"
  health_check_port = var.web_port

  domain_name = var.domain_name

  common_tags = var.common_tags
}

# --------------------------------------------------
# Disaster recovery control plane
#
# Publishes the topology into Parameter Store so the failover
# and failback scripts need no hardcoded identifiers.
# --------------------------------------------------

module "disaster_recovery" {
  source = "../../modules/disaster-recovery"

  project_name   = var.project_name
  primary_region = var.aws_region
  dr_region      = var.dr_region

  rto_target_minutes = var.rto_target_minutes
  rpo_target_seconds = var.rpo_target_seconds

  primary_alb_dns_name  = module.load_balancer.alb_dns_name
  primary_db_identifier = module.database.db_instance_identifier
  primary_db_arn        = module.database.db_arn
  primary_asg_name      = module.autoscaling.autoscaling_group_name
  primary_efs_id        = module.efs.primary_efs_id

  golden_ami_id         = module.compute.golden_ami_id
  instance_profile_name = module.iam.ec2_instance_profile_name
  db_secret_name        = module.database.secret_name
  replica_kms_key_arn   = module.kms.replica_key_arn
  replicated_efs_id     = module.efs.replica_efs_id == null ? "" : module.efs.replica_efs_id

  # Filled in from the DR outputs on a second apply.
  dr_alb_dns_name  = var.dr_alb_dns_name == null ? "" : var.dr_alb_dns_name
  dr_db_identifier = var.dr_db_identifier
  dr_asg_name      = var.dr_asg_name

  notification_email                = var.notification_email
  replication_lag_threshold_seconds = var.rpo_target_seconds

  common_tags = var.common_tags
}
