# --------------------------------------------------
# ShopEase monitoring
#
# The old setup had no monitoring at all, so this module covers
# the whole chain rather than just CPU:
#
#   log groups      - application and nginx logs, shipped by the
#                     CloudWatch agent
#   custom metrics  - orders and sessions, extracted from the
#                     application log by metric filters
#   agent config    - disk and memory, which EC2 does not report
#   alarms          - load balancer, fleet, database, storage
#   dashboard       - one page covering all of it
#   SNS             - email alerts
# --------------------------------------------------

data "aws_caller_identity" "current" {}

locals {
  dashboard_name = "${var.project_name}-${lower(var.environment)}-dashboard"

  app_log_group   = coalesce(var.app_log_group_name, "/${var.project_name}/application")
  nginx_log_group = coalesce(var.nginx_log_group_name, "/${var.project_name}/nginx")

  common_tags = merge(
    var.common_tags,
    {
      Project   = var.project_name
      ManagedBy = "Terraform"
      Component = "Monitoring"
    }
  )
}

# --------------------------------------------------
# Alert topic
# --------------------------------------------------

resource "aws_sns_topic" "alerts" {
  name              = "${var.project_name}-cloudwatch-alerts"
  kms_master_key_id = var.kms_key_arn

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-cloudwatch-alerts"
  })
}

data "aws_iam_policy_document" "sns_topic" {
  statement {
    sid    = "AllowCloudWatchAlarmsToPublish"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }

    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.alerts.arn]

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }

  statement {
    sid    = "AllowServiceEventsToPublish"
    effect = "Allow"

    principals {
      type = "Service"

      identifiers = [
        "events.amazonaws.com",
        "backup.amazonaws.com"
      ]
    }

    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.alerts.arn]

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }

  statement {
    sid    = "AllowAccountOwnerFullControl"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }

    actions = [
      "SNS:Publish",
      "SNS:Subscribe",
      "SNS:GetTopicAttributes",
      "SNS:SetTopicAttributes",
      "SNS:ListSubscriptionsByTopic"
    ]

    resources = [aws_sns_topic.alerts.arn]
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.sns_topic.json
}

# The subscription is created in "pending confirmation" state.
# Nothing is delivered until the link in the confirmation email
# is clicked, which is a very easy thing to forget.
resource "aws_sns_topic_subscription" "email" {
  count = var.notification_email == null ? 0 : 1

  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.notification_email
}

# --------------------------------------------------
# Log groups
#
# Created here rather than by the agent, so retention and
# encryption are set from the start instead of defaulting to
# "keep forever, unencrypted".
# --------------------------------------------------

resource "aws_cloudwatch_log_group" "application" {
  name              = local.app_log_group
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = merge(local.common_tags, {
    Name = local.app_log_group
  })
}

resource "aws_cloudwatch_log_group" "nginx" {
  name              = local.nginx_log_group
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = merge(local.common_tags, {
    Name = local.nginx_log_group
  })
}

# --------------------------------------------------
# CloudWatch agent configuration in Parameter Store
#
# The golden AMI ships a config file, and this parameter holds
# the same config so it can be changed and pushed to a running
# fleet without rebuilding the image:
#   amazon-cloudwatch-agent-ctl -a fetch-config -m ec2 \
#     -c ssm:<parameter name> -s
# --------------------------------------------------

resource "aws_ssm_parameter" "cloudwatch_agent_config" {
  name        = "/${var.project_name}/cloudwatch-agent/config"
  description = "CloudWatch agent configuration for ShopEase application instances"
  type        = "String"
  tier        = "Standard"

  value = jsonencode({
    agent = {
      metrics_collection_interval = 60
      run_as_user                 = "root"
    }

    metrics = {
      namespace = var.system_metric_namespace

      append_dimensions = {
        InstanceId           = "$${aws:InstanceId}"
        AutoScalingGroupName = "$${aws:AutoScalingGroupName}"
      }

      aggregation_dimensions = [["AutoScalingGroupName"], []]

      metrics_collected = {
        disk = {
          resources                   = ["/"]
          ignore_file_system_types    = ["sysfs", "devtmpfs", "tmpfs"]
          metrics_collection_interval = 60

          measurement = [
            { name = "used_percent", rename = "DiskUsedPercent", unit = "Percent" },
            { name = "inodes_free" }
          ]
        }

        mem = {
          metrics_collection_interval = 60

          measurement = [
            { name = "mem_used_percent", rename = "MemoryUsedPercent", unit = "Percent" }
          ]
        }

        swap = {
          metrics_collection_interval = 60
          measurement                 = [{ name = "swap_used_percent" }]
        }
      }
    }

    logs = {
      logs_collected = {
        files = {
          collect_list = [
            {
              file_path       = "/var/log/shopease/app.log"
              log_group_name  = local.app_log_group
              log_stream_name = "{instance_id}/application"
              timezone        = "UTC"
            },
            {
              file_path       = "/var/log/nginx/shopease-access.log"
              log_group_name  = local.nginx_log_group
              log_stream_name = "{instance_id}/access"
              timezone        = "UTC"
            },
            {
              file_path       = "/var/log/nginx/shopease-error.log"
              log_group_name  = local.nginx_log_group
              log_stream_name = "{instance_id}/error"
              timezone        = "UTC"
            },
            {
              file_path       = "/var/log/shopease-boot.log"
              log_group_name  = local.app_log_group
              log_stream_name = "{instance_id}/boot"
              timezone        = "UTC"
            }
          ]
        }
      }
    }
  })

  tags = local.common_tags
}

# --------------------------------------------------
# Custom metrics from the application log
#
# The application prints one structured line per business event.
# These filters turn those lines into CloudWatch metrics, which
# is how a business number like "orders placed" becomes
# something you can alarm on. No extra agent, no extra cost per
# API call, and it keeps working if the instance loses its
# PutMetricData permission.
# --------------------------------------------------

resource "aws_cloudwatch_log_metric_filter" "orders_created" {
  name           = "${var.project_name}-orders-created"
  log_group_name = aws_cloudwatch_log_group.application.name

  pattern = "{ $.event = \"order_created\" }"

  metric_transformation {
    name      = "OrdersCreated"
    namespace = var.metric_namespace
    value     = "1"
    unit      = "Count"

    default_value = 0
  }
}

resource "aws_cloudwatch_log_metric_filter" "active_sessions" {
  name           = "${var.project_name}-active-sessions"
  log_group_name = aws_cloudwatch_log_group.application.name

  pattern = "{ $.event = \"session_snapshot\" }"

  metric_transformation {
    name      = "ActiveSessions"
    namespace = var.metric_namespace
    value     = "$.activeSessions"
    unit      = "Count"
  }
}

resource "aws_cloudwatch_log_metric_filter" "database_errors" {
  name           = "${var.project_name}-database-errors"
  log_group_name = aws_cloudwatch_log_group.application.name

  pattern = "{ $.event = \"database_error\" }"

  metric_transformation {
    name      = "DatabaseErrors"
    namespace = var.metric_namespace
    value     = "1"
    unit      = "Count"

    default_value = 0
  }
}

# --------------------------------------------------
# Alarms
# --------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "alb_5xx" {
  alarm_name        = "${var.project_name}-alb-5xx-errors"
  alarm_description = "The load balancer returned more than ${var.alb_5xx_threshold} of its own 5XX responses in five minutes, which usually means no healthy target is left."

  namespace           = "AWS/ApplicationELB"
  metric_name         = "HTTPCode_ELB_5XX_Count"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.alb_5xx_threshold
  treat_missing_data  = "notBreaching"

  dimensions = {
    LoadBalancer = var.alb_arn_suffix
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]

  depends_on = [aws_sns_topic_policy.alerts]
  tags       = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "unhealthy_targets" {
  alarm_name        = "${var.project_name}-unhealthy-targets"
  alarm_description = "At least one application instance is failing its health check."

  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  treat_missing_data  = "notBreaching"

  dimensions = {
    LoadBalancer = var.alb_arn_suffix
    TargetGroup  = var.target_group_arn_suffix
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]

  depends_on = [aws_sns_topic_policy.alerts]
  tags       = local.common_tags
}

# The one that matters most: no healthy target means the site
# is down, whatever every other metric says.
resource "aws_cloudwatch_metric_alarm" "no_healthy_targets" {
  alarm_name        = "${var.project_name}-no-healthy-targets"
  alarm_description = "No healthy application instance is left behind the load balancer. The site is down."

  namespace           = "AWS/ApplicationELB"
  metric_name         = "HealthyHostCount"
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 2
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"

  dimensions = {
    LoadBalancer = var.alb_arn_suffix
    TargetGroup  = var.target_group_arn_suffix
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]

  depends_on = [aws_sns_topic_policy.alerts]
  tags       = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "target_response_time" {
  alarm_name        = "${var.project_name}-slow-responses"
  alarm_description = "Average response time is above ${var.target_response_time_threshold} seconds."

  namespace           = "AWS/ApplicationELB"
  metric_name         = "TargetResponseTime"
  extended_statistic  = "p95"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.target_response_time_threshold
  treat_missing_data  = "notBreaching"

  dimensions = {
    LoadBalancer = var.alb_arn_suffix
    TargetGroup  = var.target_group_arn_suffix
  }

  alarm_actions = [aws_sns_topic.alerts.arn]

  depends_on = [aws_sns_topic_policy.alerts]
  tags       = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "ec2_cpu" {
  alarm_name        = "${var.project_name}-ec2-high-cpu"
  alarm_description = "Fleet CPU is above ${var.ec2_cpu_threshold}%, which is past the scale-out threshold, so check whether Auto Scaling has hit max_size."

  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.ec2_cpu_threshold
  treat_missing_data  = "notBreaching"

  dimensions = {
    AutoScalingGroupName = var.autoscaling_group_name
  }

  alarm_actions = [aws_sns_topic.alerts.arn]

  depends_on = [aws_sns_topic_policy.alerts]
  tags       = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "disk_used" {
  alarm_name        = "${var.project_name}-high-disk-usage"
  alarm_description = "Root filesystem usage is above ${var.disk_used_threshold}%. Reported by the CloudWatch agent, since EC2 does not publish disk usage."

  namespace           = var.system_metric_namespace
  metric_name         = "DiskUsedPercent"
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.disk_used_threshold
  treat_missing_data  = "notBreaching"

  dimensions = {
    AutoScalingGroupName = var.autoscaling_group_name
  }

  alarm_actions = [aws_sns_topic.alerts.arn]

  depends_on = [aws_sns_topic_policy.alerts]
  tags       = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "memory_used" {
  alarm_name        = "${var.project_name}-high-memory-usage"
  alarm_description = "Memory usage is above ${var.memory_used_threshold}%."

  namespace           = var.system_metric_namespace
  metric_name         = "MemoryUsedPercent"
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.memory_used_threshold
  treat_missing_data  = "notBreaching"

  dimensions = {
    AutoScalingGroupName = var.autoscaling_group_name
  }

  alarm_actions = [aws_sns_topic.alerts.arn]

  depends_on = [aws_sns_topic_policy.alerts]
  tags       = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "rds_cpu" {
  alarm_name        = "${var.project_name}-rds-high-cpu"
  alarm_description = "Database CPU is above ${var.rds_cpu_threshold}%."

  namespace           = "AWS/RDS"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.rds_cpu_threshold
  treat_missing_data  = "notBreaching"

  dimensions = {
    DBInstanceIdentifier = var.db_instance_identifier
  }

  alarm_actions = [aws_sns_topic.alerts.arn]

  depends_on = [aws_sns_topic_policy.alerts]
  tags       = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "rds_free_storage" {
  alarm_name        = "${var.project_name}-rds-low-free-storage"
  alarm_description = "Database free storage is below ${floor(var.rds_free_storage_threshold_bytes / 1073741824)} GB. Storage autoscaling should handle it, so investigate if this alarm stays on."

  namespace           = "AWS/RDS"
  metric_name         = "FreeStorageSpace"
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "LessThanThreshold"
  threshold           = var.rds_free_storage_threshold_bytes
  treat_missing_data  = "notBreaching"

  dimensions = {
    DBInstanceIdentifier = var.db_instance_identifier
  }

  alarm_actions = [aws_sns_topic.alerts.arn]

  depends_on = [aws_sns_topic_policy.alerts]
  tags       = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "rds_connections" {
  alarm_name        = "${var.project_name}-rds-high-connections"
  alarm_description = "More than ${var.rds_connection_threshold} database connections are open. A db.t3.micro has a low connection limit, so check the pool size against the fleet size."

  namespace           = "AWS/RDS"
  metric_name         = "DatabaseConnections"
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.rds_connection_threshold
  treat_missing_data  = "notBreaching"

  dimensions = {
    DBInstanceIdentifier = var.db_instance_identifier
  }

  alarm_actions = [aws_sns_topic.alerts.arn]

  depends_on = [aws_sns_topic_policy.alerts]
  tags       = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "application_database_errors" {
  alarm_name        = "${var.project_name}-application-database-errors"
  alarm_description = "The application logged repeated database errors. Derived from the application log by a metric filter."

  namespace           = var.metric_namespace
  metric_name         = "DatabaseErrors"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanThreshold"
  threshold           = 5
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_sns_topic.alerts.arn]

  depends_on = [
    aws_sns_topic_policy.alerts,
    aws_cloudwatch_log_metric_filter.database_errors
  ]

  tags = local.common_tags
}
