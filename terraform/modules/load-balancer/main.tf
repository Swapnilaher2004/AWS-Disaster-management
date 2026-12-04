# --------------------------------------------------
# ShopEase Application Load Balancer
#
# The single public entry point. Spreads traffic across every
# Availability Zone and stops sending it to an instance the
# moment that instance fails its health check.
# --------------------------------------------------

locals {
  common_tags = merge(var.common_tags, {
    Project   = var.project_name
    ManagedBy = "Terraform"
  })

  # ALB names are limited to 32 characters and may not end in a
  # hyphen, which "shopease-dr" plus a suffix can exceed once a
  # longer project name is used.
  alb_name          = substr("${var.project_name}-alb", 0, 32)
  target_group_name = substr("${var.project_name}-app-tg", 0, 32)
}

resource "aws_lb" "main" {
  name               = local.alb_name
  internal           = false
  load_balancer_type = "application"
  ip_address_type    = "ipv4"

  security_groups = [var.alb_security_group_id]
  subnets         = var.public_subnet_ids

  enable_deletion_protection = var.enable_deletion_protection
  enable_http2               = var.enable_http2
  idle_timeout               = var.idle_timeout

  drop_invalid_header_fields = true

  dynamic "access_logs" {
    for_each = var.access_logs_bucket == null ? [] : [1]

    content {
      bucket  = var.access_logs_bucket
      prefix  = var.access_logs_prefix
      enabled = true
    }
  }

  tags = merge(local.common_tags, {
    Name = local.alb_name
  })
}

# --------------------------------------------------
# Target group
#
# Points at nginx on the instances. The health check path is
# proxied through to Node.js, so a target is only healthy when
# both processes are serving.
# --------------------------------------------------

resource "aws_lb_target_group" "app" {
  name        = local.target_group_name
  port        = var.web_port
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "instance"

  deregistration_delay = var.deregistration_delay

  health_check {
    enabled             = true
    protocol            = "HTTP"
    port                = "traffic-port"
    path                = var.health_check_path
    healthy_threshold   = var.healthy_threshold
    unhealthy_threshold = var.unhealthy_threshold
    interval            = var.health_check_interval
    timeout             = var.health_check_timeout
    matcher             = "200"
  }

  dynamic "stickiness" {
    for_each = var.enable_stickiness ? [1] : []

    content {
      type            = "lb_cookie"
      cookie_duration = 3600
      enabled         = true
    }
  }

  tags = merge(local.common_tags, {
    Name = local.target_group_name
  })

  lifecycle {
    create_before_destroy = true
  }
}

# --------------------------------------------------
# Listeners
#
# With no custom domain there is no ACM certificate to attach,
# so HTTP forwards straight to the targets. Supply
# certificate_arn and HTTP becomes a redirect to HTTPS instead,
# with no other change needed.
# --------------------------------------------------

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  dynamic "default_action" {
    for_each = var.certificate_arn == null ? [1] : []

    content {
      type             = "forward"
      target_group_arn = aws_lb_target_group.app.arn
    }
  }

  dynamic "default_action" {
    for_each = var.certificate_arn == null ? [] : [1]

    content {
      type = "redirect"

      redirect {
        port        = "443"
        protocol    = "HTTPS"
        status_code = "HTTP_301"
      }
    }
  }

  tags = local.common_tags
}

resource "aws_lb_listener" "https" {
  count = var.certificate_arn == null ? 0 : 1

  load_balancer_arn = aws_lb.main.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }

  tags = local.common_tags
}
