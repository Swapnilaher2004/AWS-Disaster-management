
data "aws_region" "current" {}

locals {
  common_tags = merge(var.common_tags, {
    Project   = var.project_name
    ManagedBy = "Terraform"
  })
}

# --------------------------------------------------
# Amazon Linux 2023 AMI
# --------------------------------------------------

data "aws_ami" "amazon_linux" {
  count       = var.ami_id == null ? 1 : 0
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-*-x86_64"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

locals {
  selected_ami_id = var.ami_id != null ? var.ami_id : data.aws_ami.amazon_linux[0].id
}

# --------------------------------------------------
# Golden AMI Builder Instance
# --------------------------------------------------

resource "aws_instance" "image_builder" {
  ami                         = local.selected_ami_id
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_id
  vpc_security_group_ids      = var.security_group_ids
  iam_instance_profile        = var.instance_profile_name
  associate_public_ip_address = false
  key_name                    = var.key_name

  user_data = file("${path.module}/user_data.sh")

  root_block_device {
    volume_size           = 12
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-image-builder"
    Role = "AMI-Builder"
  })

volume_tags = merge(
  local.common_tags,
  {
    Backup = "Daily"
  }
)

}

# --------------------------------------------------
# Golden AMI
# --------------------------------------------------

resource "aws_ami_from_instance" "golden" {
  name               = "${var.project_name}-golden-ami"
  source_instance_id = aws_instance.image_builder.id

  snapshot_without_reboot = false

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-golden-ami"
    Role = "Golden-AMI"
  })
}
