# ==================================================
# ShopEase DR region - Hyderabad (ap-south-2)
#
# A pilot light, not a second production environment. What runs
# continuously is only what cannot be created quickly during an
# outage:
#
#   the network             - minutes to build, needed first
#   the AMI copy            - a cross-region copy takes time
#   the read replica        - carries the data, must already
#                             have it when the outage starts
#   the EFS mount targets   - the replicated share is useless
#                             without them
#   a minimal fleet         - proves the region actually works
#
# Everything else is a scale-out away. The failover script
# promotes the replica and raises the fleet; the capacity that
# matters is bought at the moment of failover, not rented all
# year.
#
# Apply the primary stack first. deploy-dr.sh fills in the
# values this stack needs from the primary outputs.
# ==================================================

data "aws_caller_identity" "current" {}

locals {
  name_prefix = "${var.project_name}-dr"

  # The primary stack normally supplies the DR replica of the
  # multi-region key. If it was not passed, fall back to a key
  # created here so this stack still stands up on its own.
  create_own_kms_key = var.replica_kms_key_arn == ""
  kms_key_arn        = local.create_own_kms_key ? aws_kms_key.dr[0].arn : var.replica_kms_key_arn

  mount_replicated_efs = var.replicated_efs_id != ""
}

# --------------------------------------------------
# Fallback encryption key
# --------------------------------------------------

resource "aws_kms_key" "dr" {
  count = local.create_own_kms_key ? 1 : 0

  description             = "ShopEase DR key, created because no multi-region replica key was supplied"
  deletion_window_in_days = 7
  enable_key_rotation     = true

  tags = merge(var.common_tags, {
    Name = "${local.name_prefix}-key"
  })
}

resource "aws_kms_alias" "dr" {
  count = local.create_own_kms_key ? 1 : 0

  name          = "alias/${local.name_prefix}-fallback"
  target_key_id = aws_kms_key.dr[0].key_id
}

# --------------------------------------------------
# Network
# --------------------------------------------------

module "networking" {
  source = "../../modules/networking"

  project_name = local.name_prefix

  vpc_cidr                = var.vpc_cidr
  availability_zone_count = var.availability_zone_count

  public_subnet_cidrs   = var.public_subnet_cidrs
  app_subnet_cidrs      = var.app_subnet_cidrs
  database_subnet_cidrs = var.database_subnet_cidrs

  enable_nat_gateways = var.enable_nat_gateways
  single_nat_gateway  = var.single_nat_gateway

  enable_flow_logs    = var.enable_flow_logs
  enable_network_acls = var.enable_network_acls

  common_tags = var.common_tags
}

# --------------------------------------------------
# Security groups
# --------------------------------------------------

module "security" {
  source = "../../modules/security"

  project_name = local.name_prefix

  vpc_id   = module.networking.vpc_id
  vpc_cidr = module.networking.vpc_cidr

  admin_cidr       = var.admin_cidr
  application_port = var.web_port

  common_tags = var.common_tags
}

# --------------------------------------------------
# AMI copy
#
# An AMI cannot be launched outside the region it lives in, so
# the Mumbai golden image is copied here. Doing it now, rather
# than during an outage, is the whole point of a pilot light:
# the copy takes several minutes that an RTO cannot afford.
#
# Re-encrypted with the DR key so the copy does not depend on a
# key in a region that may be unavailable.
# --------------------------------------------------

resource "aws_ami_copy" "application" {
  name        = "${local.name_prefix}-application-ami"
  description = "DR copy of the ShopEase golden AMI"

  source_ami_id     = var.primary_golden_ami_id
  source_ami_region = var.primary_region

  encrypted  = true
  kms_key_id = local.kms_key_arn

  tags = merge(var.common_tags, {
    Name       = "${local.name_prefix}-application-ami"
    Component  = "DR-AMI"
    SourceAMI  = var.primary_golden_ami_id
    AppVersion = var.app_version
  })
}

# --------------------------------------------------
# Load balancer
#
# Running already, and holding its own DNS name. A load
# balancer takes a few minutes to provision and its DNS name
# takes longer to propagate, so creating one during an outage
# would add directly to the RTO.
# --------------------------------------------------

module "load_balancer" {
  source = "../../modules/load-balancer"

  project_name = local.name_prefix

  vpc_id                = module.networking.vpc_id
  public_subnet_ids     = module.networking.public_subnet_ids
  alb_security_group_id = module.security.alb_security_group_id

  web_port          = var.web_port
  health_check_path = "/health"

  common_tags = var.common_tags
}

# --------------------------------------------------
# Database subnet group
# --------------------------------------------------

resource "aws_db_subnet_group" "dr" {
  name        = "${local.name_prefix}-db-subnet-group"
  description = "Isolated database subnets for ShopEase DR"

  subnet_ids = module.networking.database_subnet_ids

  tags = merge(var.common_tags, {
    Name = "${local.name_prefix}-db-subnet-group"
  })
}

# --------------------------------------------------
# Cross-region read replica
#
# This is the component that actually carries the data, and the
# one that sets the RPO: whatever has not reached this replica
# when Mumbai disappears is lost.
#
# Replication is asynchronous, so the RPO is the replica lag,
# which is measured rather than assumed. The disaster-recovery
# module alarms on it in the primary region.
#
# Promotion is a one-way operation. Once promoted, this instance
# is a standalone database and cannot be turned back into a
# replica of the old primary, which is why failback means
# replicating in the opposite direction.
# --------------------------------------------------

resource "aws_db_instance" "dr_replica" {
  identifier = "${local.name_prefix}-mysql"

  replicate_source_db = var.primary_db_instance_arn
  instance_class      = var.db_instance_class

  db_subnet_group_name = aws_db_subnet_group.dr.name

  vpc_security_group_ids = [
    module.security.database_security_group_id
  ]

  storage_encrypted = true
  kms_key_id        = local.kms_key_arn

  publicly_accessible = false

  # Above zero so the promoted database has point-in-time
  # restore from the moment it takes over.
  backup_retention_period = var.db_backup_retention_period

  auto_minor_version_upgrade = true
  copy_tags_to_snapshot      = true
  apply_immediately          = true

  skip_final_snapshot = true
  deletion_protection = false

  tags = merge(var.common_tags, {
    Name      = "${local.name_prefix}-mysql"
    Component = "DR-Database"
    Role      = "ReadReplica"
  })

  depends_on = [
    aws_db_subnet_group.dr
  ]
}

# --------------------------------------------------
# Mount targets for the replicated EFS
#
# AWS EFS replication creates the destination file system but
# no mount targets, so the replicated uploads are unreachable
# until these exist. Building them now removes another few
# minutes from the RTO.
#
# The destination is read-only while replication is running.
# Deleting the replication configuration is what makes it
# writable, and that is a failover step, not a Terraform one.
# --------------------------------------------------

resource "aws_security_group" "efs" {
  count = local.mount_replicated_efs ? 1 : 0

  name        = "${local.name_prefix}-efs-sg"
  description = "Allow NFS from the ShopEase DR application fleet"
  vpc_id      = module.networking.vpc_id

  ingress {
    description     = "NFS from the DR application instances"
    from_port       = 2049
    to_port         = 2049
    protocol        = "tcp"
    security_groups = [module.security.app_security_group_id]
  }

  ingress {
    description     = "NFS from the DR bastion"
    from_port       = 2049
    to_port         = 2049
    protocol        = "tcp"
    security_groups = [module.security.bastion_security_group_id]
  }

  egress {
    description = "Allow outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(var.common_tags, {
    Name = "${local.name_prefix}-efs-sg"
  })
}

resource "aws_efs_mount_target" "dr" {
  count = local.mount_replicated_efs ? length(module.networking.app_subnet_ids) : 0

  file_system_id  = var.replicated_efs_id
  subnet_id       = module.networking.app_subnet_ids[count.index]
  security_groups = [aws_security_group.efs[0].id]
}

# --------------------------------------------------
# Standby fleet
#
# Points at the local read replica rather than the secret's
# stored host, and is told its database is read-only so the
# application does not try to create tables on a replica.
# --------------------------------------------------

module "autoscaling" {
  source = "../../modules/autoscaling"

  project_name = local.name_prefix
  aws_region   = var.dr_region

  ami_id        = aws_ami_copy.application.id
  instance_type = var.instance_type

  app_subnet_ids        = module.networking.app_subnet_ids
  app_security_group_id = module.security.app_security_group_id

  # IAM is global, so the role the primary stack created works
  # here unchanged.
  instance_profile_name = var.primary_instance_profile_name

  target_group_arns = [
    module.load_balancer.target_group_arn
  ]

  min_size         = var.dr_min_size
  max_size         = var.dr_max_size
  desired_capacity = var.dr_desired_capacity

  application_port = var.application_port
  web_port         = var.web_port

  # Read from the primary region's bucket, which is where the
  # application artifact lives.
  artifact_bucket = var.artifact_bucket
  artifact_prefix = var.artifact_prefix
  artifact_region = var.primary_region
  app_version     = var.app_version

  db_secret_id = var.db_secret_name
  db_name      = var.db_name

  # The replicated secret still records the Mumbai host, so the
  # DR fleet overrides it with the local replica endpoint.
  db_host_override = aws_db_instance.dr_replica.address
  db_read_only     = true

  assets_bucket      = var.assets_bucket
  uploads_bucket     = var.uploads_bucket
  efs_file_system_id = var.replicated_efs_id

  deployment_region_role = "dr"

  sns_topic_arn = var.enable_dr_monitoring ? module.monitoring[0].sns_topic_arn : null

  common_tags = var.common_tags

  depends_on = [
    aws_db_instance.dr_replica,
    aws_efs_mount_target.dr
  ]
}

# --------------------------------------------------
# DR monitoring
#
# A standby nobody watches is a standby that has quietly
# stopped working by the time it is needed.
#
# This module and the Auto Scaling Group reference each other:
# the alarms need the group name, and the group publishes
# scaling events to this module's topic. That is not a cycle,
# because Terraform tracks each module input and output as its
# own graph node and the topic does not depend on the group.
# --------------------------------------------------

module "monitoring" {
  source = "../../modules/monitoring"
  count  = var.enable_dr_monitoring ? 1 : 0

  project_name = local.name_prefix
  aws_region   = var.dr_region
  environment  = "DR"

  alb_arn_suffix          = module.load_balancer.alb_arn_suffix
  target_group_arn_suffix = module.load_balancer.target_group_arn_suffix
  autoscaling_group_name  = module.autoscaling.autoscaling_group_name
  db_instance_identifier  = aws_db_instance.dr_replica.identifier
  efs_file_system_id      = local.mount_replicated_efs ? var.replicated_efs_id : null

  app_log_group_name   = "/${local.name_prefix}/application"
  nginx_log_group_name = "/${local.name_prefix}/nginx"
  log_retention_days   = var.cloudwatch_log_retention_days

  notification_email = var.notification_email
  metric_namespace   = "ShopEase/Application"

  # The standby fleet is intentionally small, so the primary
  # region's thresholds would be noisy here.
  rds_connection_threshold = 20

  common_tags = var.common_tags
}

# --------------------------------------------------
# Replica lag: the alarm that watches the RPO itself
#
# Every other alarm here is about whether the DR region is
# healthy. This one is about whether it is USEFUL. A standby
# that is perfectly healthy but four hours behind cannot meet
# the recovery point objective, and nothing else in the stack
# would say so.
#
# treat_missing_data is "breaching" on purpose. A replica that
# has stopped reporting lag is not a replica with no lag; it is
# a replica whose state is unknown, which for this metric is the
# bad case.
# --------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "replica_lag" {
  count = var.enable_dr_monitoring ? 1 : 0

  alarm_name        = "${local.name_prefix}-replica-lag-high"
  alarm_description = "The read replica is more than ${var.rpo_target_seconds} seconds behind Mumbai, so a failover right now would lose more than the ${var.rpo_target_seconds}s recovery point objective allows."

  namespace           = "AWS/RDS"
  metric_name         = "ReplicaLag"
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.rpo_target_seconds
  treat_missing_data  = "breaching"

  dimensions = {
    DBInstanceIdentifier = aws_db_instance.dr_replica.identifier
  }

  alarm_actions = compact([one(module.monitoring[*].sns_topic_arn)])
  ok_actions    = compact([one(module.monitoring[*].sns_topic_arn)])

  tags = var.common_tags
}
