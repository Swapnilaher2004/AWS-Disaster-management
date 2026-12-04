
locals {
  common_tags = merge(
    var.common_tags,
    {
      Project   = var.project_name
      ManagedBy = "Terraform"
    }
  )
}

# --------------------------------------------------
# ALB Security Group
# Allows public HTTP and HTTPS traffic
# --------------------------------------------------

resource "aws_security_group" "alb" {
  name        = "${var.project_name}-alb-sg"
  description = "Allow HTTP and HTTPS traffic to the ShopEase ALB"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTP from internet"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "HTTPS from internet"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Allow outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-alb-sg"
    Tier = "Public"
  })
}

# --------------------------------------------------
# Application Security Group
# Only ALB can access the application port
# --------------------------------------------------

resource "aws_security_group" "app" {
  name        = "${var.project_name}-app-sg"
  description = "Allow application traffic from the ALB and SSH from the bastion"
  vpc_id      = var.vpc_id

  ingress {
    description     = "Application traffic from ALB, including health checks"
    from_port       = var.application_port
    to_port         = var.application_port
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  ingress {
    description     = "SSH from the bastion host only"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.bastion.id]
  }

  egress {
    description = "Allow outbound traffic for package installs, S3, Secrets Manager and CloudWatch"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-app-sg"
    Tier = "Application"
  })
}

# --------------------------------------------------
# Database Security Group
# Only application instances can access MySQL
# --------------------------------------------------

resource "aws_security_group" "database" {
  name        = "${var.project_name}-database-sg"
  description = "Allow MySQL only from application instances"
  vpc_id      = var.vpc_id

  ingress {
    description     = "MySQL from application instances"
    from_port       = var.database_port
    to_port         = var.database_port
    protocol        = "tcp"
    security_groups = [aws_security_group.app.id]
  }

  ingress {
    description     = "MySQL from the bastion host for operational checks"
    from_port       = var.database_port
    to_port         = var.database_port
    protocol        = "tcp"
    security_groups = [aws_security_group.bastion.id]
  }

  egress {
    description = "Allow outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-database-sg"
    Tier = "Database"
  })
}

# --------------------------------------------------
# Bastion Security Group
#
# Inbound SSH exists only when admin_cidr is set. With
# admin_cidr left null the bastion has NO inbound rules at all
# and is reached through Systems Manager Session Manager, which
# dials out from the instance. That is the preferred path: there
# is no open port and no shared SSH key anywhere.
# --------------------------------------------------

resource "aws_security_group" "bastion" {
  name        = "${var.project_name}-bastion-sg"
  description = "Optional restricted SSH access to bastion"
  vpc_id      = var.vpc_id

  dynamic "ingress" {
    for_each = var.admin_cidr == null ? [] : [var.admin_cidr]

    content {
      description = "SSH from administrator IP only"
      from_port   = 22
      to_port     = 22
      protocol    = "tcp"
      cidr_blocks = [ingress.value]
    }
  }

  egress {
    description = "Allow outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-bastion-sg"
    Tier = "Management"
  })
}
