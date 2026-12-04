# --------------------------------------------------
# ShopEase compute
#
# Two long-lived instances:
#   image_builder - bakes the golden AMI that Auto Scaling and
#                   the DR region both launch from
#   bastion       - operator jump box in a public subnet
# --------------------------------------------------

locals {
  common_tags = merge(var.common_tags, {
    Project   = var.project_name
    ManagedBy = "Terraform"
  })
}

# --------------------------------------------------
# Base image
#
# Pinned to the Amazon Linux 2023 x86_64 family and filtered to
# released images, so a half-published AMI is never selected.
# --------------------------------------------------

data "aws_ami" "amazon_linux" {
  count = var.ami_id == null ? 1 : 0

  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-kernel-6.1-x86_64"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }

  filter {
    name   = "root-device-type"
    values = ["ebs"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  filter {
    name   = "state"
    values = ["available"]
  }
}

locals {
  base_ami_id = var.ami_id != null ? var.ami_id : data.aws_ami.amazon_linux[0].id

  build_script = templatefile("${path.module}/templates/golden_ami_build.sh.tftpl", {
    aws_region       = var.aws_region
    artifact_bucket  = var.artifact_bucket
    artifact_prefix  = var.artifact_prefix
    app_version      = var.app_version
    application_port = var.application_port
    web_port         = var.web_port
    app_log_group    = var.app_log_group
    nginx_log_group  = var.nginx_log_group
  })

  bastion_script = templatefile("${path.module}/templates/bastion.sh.tftpl", {
    aws_region       = var.aws_region
    project_name     = var.project_name
    db_secret_id     = var.db_secret_id
    data_device_name = var.data_volume_device_name
  })
}

# --------------------------------------------------
# Golden AMI builder
# --------------------------------------------------

resource "aws_instance" "image_builder" {
  ami                         = local.base_ami_id
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_id
  vpc_security_group_ids      = var.security_group_ids
  iam_instance_profile        = var.instance_profile_name
  associate_public_ip_address = false
  key_name                    = var.key_name

  user_data_replace_on_change = true
  user_data                   = local.build_script

  root_block_device {
    volume_size           = var.root_volume_size
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
    instance_metadata_tags      = "enabled"
  }

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-image-builder"
    Role = "AMI-Builder"
  })

  volume_tags = merge(local.common_tags, {
    Name = "${var.project_name}-image-builder-root"
  })
}

# --------------------------------------------------
# Wait for the build to finish
#
# Terraform considers an instance created as soon as it is
# running, which is long before user data has installed nginx,
# Node.js and the application. Snapshotting at that moment
# produces a golden AMI with nothing in it, so the snapshot is
# gated behind an explicit wait.
#
# The build is also idempotent at boot: the launch template
# repairs anything missing, so an under-baked AMI degrades into
# a slower first boot rather than a failed deployment.
# --------------------------------------------------

resource "time_sleep" "image_build" {
  depends_on = [aws_instance.image_builder]

  create_duration = var.build_wait_duration

  triggers = {
    instance_id = aws_instance.image_builder.id
    app_version = var.app_version
  }
}

resource "aws_ami_from_instance" "golden" {
  name               = "${var.project_name}-golden-ami-${substr(md5(var.app_version), 0, 8)}"
  source_instance_id = aws_instance.image_builder.id

  # Reboot the instance so the snapshot is filesystem consistent.
  snapshot_without_reboot = false

  depends_on = [time_sleep.image_build]

  tags = merge(local.common_tags, {
    Name       = "${var.project_name}-golden-ami"
    Role       = "Golden-AMI"
    AppVersion = var.app_version
  })

  lifecycle {
    create_before_destroy = true
  }
}

# --------------------------------------------------
# Bastion host
#
# Lives in a public subnet. With admin_cidr unset its security
# group has no inbound rules and the only way in is Session
# Manager, which needs no key and no open port.
# --------------------------------------------------

resource "aws_instance" "bastion" {
  count = var.create_bastion ? 1 : 0

  ami                         = local.base_ami_id
  instance_type               = var.bastion_instance_type
  subnet_id                   = var.bastion_subnet_id
  vpc_security_group_ids      = var.bastion_security_group_ids
  iam_instance_profile        = var.instance_profile_name
  associate_public_ip_address = true
  key_name                    = var.key_name

  user_data_replace_on_change = false
  user_data                   = local.bastion_script

  root_block_device {
    volume_size           = var.root_volume_size
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
    instance_metadata_tags      = "enabled"
  }

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-bastion"
    Role = "Bastion"
  })

  volume_tags = merge(local.common_tags, {
    Name = "${var.project_name}-bastion-root"
  })
}
