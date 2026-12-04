# --------------------------------------------------
# ShopEase Route 53
#
# Two things live here, and they are independent:
#
#   1. Health checks. These need no domain at all. Route 53
#      probes both ALB endpoints from several AWS regions and
#      publishes a HealthCheckStatus metric, which is what
#      actually detects a regional outage and starts the clock
#      on the RTO measurement.
#
#   2. DNS failover records. These need a domain you own, so
#      they are created only when domain_name is set. Without a
#      domain the failover script switches the published
#      endpoint instead, and the health checks above still
#      prove that detection works.
# --------------------------------------------------

locals {
  common_tags = merge(
    var.common_tags,
    {
      Project   = var.project_name
      ManagedBy = "Terraform"
      Component = "DNS"
    }
  )

  dns_failover_enabled = var.domain_name != null
  has_dr_endpoint      = var.dr_alb_dns_name != null

  zone_id = (
    local.dns_failover_enabled
    ? (var.create_hosted_zone ? aws_route53_zone.main[0].zone_id : var.existing_hosted_zone_id)
    : null
  )

  record_fqdn = (
    local.dns_failover_enabled
    ? (var.record_name == "" ? var.domain_name : "${var.record_name}.${var.domain_name}")
    : null
  )

  # How long Route 53 takes to notice an outage, before any DNS
  # cache expiry. Reported so the failover report can show where
  # the RTO actually goes.
  detection_seconds = var.health_check_interval * var.health_check_failure_threshold
}

# --------------------------------------------------
# Health checks
# --------------------------------------------------

resource "aws_route53_health_check" "primary" {
  type              = var.health_check_protocol
  fqdn              = var.primary_alb_dns_name
  port              = var.health_check_port
  resource_path     = var.health_check_protocol == "TCP" ? null : var.health_check_path
  request_interval  = var.health_check_interval
  failure_threshold = var.health_check_failure_threshold
  regions           = var.health_check_regions
  measure_latency   = true

  tags = merge(local.common_tags, {
    Name   = "${var.project_name}-primary-health-check"
    Region = "Primary"
  })
}

resource "aws_route53_health_check" "dr" {
  count = local.has_dr_endpoint ? 1 : 0

  type              = var.health_check_protocol
  fqdn              = var.dr_alb_dns_name
  port              = var.health_check_port
  resource_path     = var.health_check_protocol == "TCP" ? null : var.health_check_path
  request_interval  = var.health_check_interval
  failure_threshold = var.health_check_failure_threshold
  regions           = var.health_check_regions
  measure_latency   = true

  tags = merge(local.common_tags, {
    Name   = "${var.project_name}-dr-health-check"
    Region = "DR"
  })
}

# --------------------------------------------------
# Health check alarms
#
# Created in us-east-1 because that is the only region where
# Route 53 publishes AWS/Route53 metrics. An alarm built in
# ap-south-1 would sit in INSUFFICIENT_DATA forever and quietly
# never fire, which is the sort of thing you only discover
# during a real outage.
# --------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "primary_region_down" {
  provider = aws.us_east_1

  alarm_name        = "${var.project_name}-primary-region-unhealthy"
  alarm_description = "The Mumbai endpoint failed its Route 53 health check. Detection takes about ${local.detection_seconds} seconds. Start the failover runbook."

  namespace           = "AWS/Route53"
  metric_name         = "HealthCheckStatus"
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 2
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"

  dimensions = {
    HealthCheckId = aws_route53_health_check.primary.id
  }

  alarm_actions = compact([var.sns_topic_arn])
  ok_actions    = compact([var.sns_topic_arn])

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-primary-region-unhealthy"
  })
}

resource "aws_cloudwatch_metric_alarm" "dr_region_down" {
  count    = local.has_dr_endpoint ? 1 : 0
  provider = aws.us_east_1

  alarm_name        = "${var.project_name}-dr-region-unhealthy"
  alarm_description = "The Hyderabad standby failed its Route 53 health check, so a failover would not succeed right now."

  namespace           = "AWS/Route53"
  metric_name         = "HealthCheckStatus"
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 2
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"

  dimensions = {
    HealthCheckId = aws_route53_health_check.dr[0].id
  }

  alarm_actions = compact([var.sns_topic_arn])

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-dr-region-unhealthy"
  })
}

# --------------------------------------------------
# Hosted zone
# --------------------------------------------------

resource "aws_route53_zone" "main" {
  count = local.dns_failover_enabled && var.create_hosted_zone ? 1 : 0

  name          = var.domain_name
  comment       = "ShopEase public zone with cross-region failover"
  force_destroy = true

  tags = merge(local.common_tags, {
    Name = var.domain_name
  })
}

# --------------------------------------------------
# Failover records
#
# PRIMARY answers while the Mumbai health check passes. The
# moment it fails, Route 53 serves SECONDARY instead and
# traffic moves to Hyderabad with no human in the loop.
# --------------------------------------------------

resource "aws_route53_record" "primary" {
  count = local.dns_failover_enabled ? 1 : 0

  zone_id = local.zone_id
  name    = local.record_fqdn
  type    = "A"

  set_identifier  = "primary-mumbai"
  health_check_id = aws_route53_health_check.primary.id

  failover_routing_policy {
    type = "PRIMARY"
  }

  alias {
    name                   = var.primary_alb_dns_name
    zone_id                = var.primary_alb_zone_id
    evaluate_target_health = true
  }
}

resource "aws_route53_record" "secondary" {
  count = local.dns_failover_enabled && local.has_dr_endpoint ? 1 : 0

  zone_id = local.zone_id
  name    = local.record_fqdn
  type    = "A"

  set_identifier  = "secondary-hyderabad"
  health_check_id = aws_route53_health_check.dr[0].id

  failover_routing_policy {
    type = "SECONDARY"
  }

  alias {
    name                   = var.dr_alb_dns_name
    zone_id                = var.dr_alb_zone_id
    evaluate_target_health = true
  }
}

# A plain CNAME to the current primary, handy for operators and
# for the failover script to repoint without touching the
# failover pair above.
resource "aws_route53_record" "active" {
  count = local.dns_failover_enabled ? 1 : 0

  zone_id = local.zone_id
  name    = "active.${var.domain_name}"
  type    = "CNAME"
  ttl     = var.record_ttl
  records = [var.primary_alb_dns_name]

  lifecycle {
    # The failover script rewrites this record with the AWS CLI,
    # so Terraform must not pull it back to Mumbai on the next
    # apply while DR is still serving.
    ignore_changes = [records]
  }
}
