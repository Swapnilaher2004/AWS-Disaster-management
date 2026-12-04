# --------------------------------------------------
# ShopEase dashboard
#
# One page an on-call engineer can read top to bottom: traffic
# and errors, then fleet capacity and health, then host metrics
# the agent provides, then the database, then the business
# numbers pulled out of the application log.
# --------------------------------------------------

locals {
  dashboard_widgets = concat(
    [
      {
        type   = "text"
        x      = 0
        y      = 0
        width  = 24
        height = 2

        properties = {
          markdown = join("\n", [
            "# ShopEase ${var.environment} region dashboard - ${var.aws_region}",
            "Load balancer `${var.alb_arn_suffix}` | Auto Scaling Group `${var.autoscaling_group_name}` | Database `${var.db_instance_identifier}`"
          ])
        }
      },

      # ---------- Traffic and errors ----------
      {
        type   = "metric"
        x      = 0
        y      = 2
        width  = 12
        height = 6

        properties = {
          title   = "Requests and errors"
          region  = var.aws_region
          view    = "timeSeries"
          stacked = false
          period  = 300
          stat    = "Sum"

          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", var.alb_arn_suffix, { label = "Requests" }],
            [".", "HTTPCode_Target_2XX_Count", ".", ".", { label = "2XX" }],
            [".", "HTTPCode_Target_4XX_Count", ".", ".", { label = "4XX" }],
            [".", "HTTPCode_Target_5XX_Count", ".", ".", { label = "Target 5XX" }],
            [".", "HTTPCode_ELB_5XX_Count", ".", ".", { label = "Load balancer 5XX" }]
          ]
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 2
        width  = 12
        height = 6

        properties = {
          title  = "Response time"
          region = var.aws_region
          view   = "timeSeries"
          period = 300

          metrics = [
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", var.alb_arn_suffix, "TargetGroup", var.target_group_arn_suffix, { stat = "Average", label = "Average" }],
            ["...", { stat = "p95", label = "p95" }],
            ["...", { stat = "p99", label = "p99" }]
          ]

          yAxis = {
            left = {
              label     = "Seconds"
              showUnits = false
            }
          }

          annotations = {
            horizontal = [
              {
                label = "Alarm threshold"
                value = var.target_response_time_threshold
              }
            ]
          }
        }
      },

      # ---------- Fleet ----------
      {
        type   = "metric"
        x      = 0
        y      = 8
        width  = 12
        height = 6

        properties = {
          title  = "Target health"
          region = var.aws_region
          view   = "timeSeries"
          period = 60
          stat   = "Average"

          metrics = [
            ["AWS/ApplicationELB", "HealthyHostCount", "LoadBalancer", var.alb_arn_suffix, "TargetGroup", var.target_group_arn_suffix, { label = "Healthy", color = "#2ca02c" }],
            [".", "UnHealthyHostCount", ".", ".", ".", ".", { label = "Unhealthy", color = "#d62728" }]
          ]

          annotations = {
            horizontal = [
              {
                label = "Site is down below this"
                value = 1
                fill  = "below"
                color = "#d62728"
              }
            ]
          }
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 8
        width  = 12
        height = 6

        properties = {
          title  = "Auto Scaling capacity and CPU"
          region = var.aws_region
          view   = "timeSeries"
          period = 60

          metrics = [
            ["AWS/AutoScaling", "GroupInServiceInstances", "AutoScalingGroupName", var.autoscaling_group_name, { stat = "Average", label = "In service" }],
            [".", "GroupDesiredCapacity", ".", ".", { stat = "Average", label = "Desired" }],
            [".", "GroupMaxSize", ".", ".", { stat = "Average", label = "Maximum" }],
            ["AWS/EC2", "CPUUtilization", "AutoScalingGroupName", var.autoscaling_group_name, { stat = "Average", label = "CPU %", yAxis = "right" }]
          ]

          yAxis = {
            left  = { label = "Instances", showUnits = false, min = 0 }
            right = { label = "CPU %", showUnits = false, min = 0, max = 100 }
          }

          annotations = {
            horizontal = [
              { label = "Scale out", value = 60, yAxis = "right" },
              { label = "Scale in", value = 30, yAxis = "right" }
            ]
          }
        }
      },

      # ---------- Host metrics from the agent ----------
      {
        type   = "metric"
        x      = 0
        y      = 14
        width  = 12
        height = 6

        properties = {
          title  = "Disk and memory, from the CloudWatch agent"
          region = var.aws_region
          view   = "timeSeries"
          period = 300
          stat   = "Average"

          metrics = [
            [var.system_metric_namespace, "DiskUsedPercent", "AutoScalingGroupName", var.autoscaling_group_name, { label = "Root disk used %" }],
            [var.system_metric_namespace, "MemoryUsedPercent", "AutoScalingGroupName", var.autoscaling_group_name, { label = "Memory used %" }]
          ]

          yAxis = {
            left = { min = 0, max = 100, showUnits = false }
          }

          annotations = {
            horizontal = [
              { label = "Disk alarm", value = var.disk_used_threshold }
            ]
          }
        }
      },

      # ---------- Database ----------
      {
        type   = "metric"
        x      = 12
        y      = 14
        width  = 12
        height = 6

        properties = {
          title  = "Database load"
          region = var.aws_region
          view   = "timeSeries"
          period = 300
          stat   = "Average"

          metrics = [
            ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", var.db_instance_identifier, { label = "CPU %" }],
            [".", "DatabaseConnections", ".", ".", { label = "Connections", yAxis = "right" }]
          ]

          yAxis = {
            left  = { label = "CPU %", min = 0, max = 100, showUnits = false }
            right = { label = "Connections", min = 0, showUnits = false }
          }
        }
      },
      {
        type   = "metric"
        x      = 0
        y      = 20
        width  = 12
        height = 6

        properties = {
          title  = "Database storage and latency"
          region = var.aws_region
          view   = "timeSeries"
          period = 300
          stat   = "Average"

          metrics = [
            ["AWS/RDS", "FreeStorageSpace", "DBInstanceIdentifier", var.db_instance_identifier, { label = "Free storage" }],
            [".", "ReadLatency", ".", ".", { label = "Read latency", yAxis = "right" }],
            [".", "WriteLatency", ".", ".", { label = "Write latency", yAxis = "right" }]
          ]
        }
      },

      # ---------- Business metrics from the log ----------
      {
        type   = "metric"
        x      = 12
        y      = 20
        width  = 12
        height = 6

        properties = {
          title  = "Orders, sessions and database errors"
          region = var.aws_region
          view   = "timeSeries"
          period = 300

          metrics = [
            [var.metric_namespace, "OrdersCreated", { stat = "Sum", label = "Orders placed" }],
            [var.metric_namespace, "ActiveSessions", { stat = "Average", label = "Active sessions" }],
            [var.metric_namespace, "DatabaseErrors", { stat = "Sum", label = "Database errors", color = "#d62728" }]
          ]
        }
      },

      # ---------- Recent errors ----------
      {
        type   = "log"
        x      = 0
        y      = 26
        width  = 24
        height = 6

        properties = {
          title  = "Recent application errors"
          region = var.aws_region
          view   = "table"

          query = join("\n", [
            "SOURCE '${local.app_log_group}'",
            "| fields @timestamp, @message",
            "| filter @message like /(?i)(error|fail|unavailable)/",
            "| sort @timestamp desc",
            "| limit 20"
          ])
        }
      }
    ],

    # ---------- Shared storage, only when EFS is wired in ----------
    var.efs_file_system_id == null ? [] : [
      {
        type   = "metric"
        x      = 0
        y      = 32
        width  = 24
        height = 6

        properties = {
          title  = "Shared uploads on EFS"
          region = var.aws_region
          view   = "timeSeries"
          period = 300

          metrics = [
            ["AWS/EFS", "ClientConnections", "FileSystemId", var.efs_file_system_id, { stat = "Sum", label = "Client connections" }],
            [".", "DataWriteIOBytes", ".", ".", { stat = "Sum", label = "Bytes written" }],
            [".", "DataReadIOBytes", ".", ".", { stat = "Sum", label = "Bytes read" }],
            [".", "PercentIOLimit", ".", ".", { stat = "Average", label = "Percent of IO limit", yAxis = "right" }]
          ]
        }
      }
    ]
  )
}

resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = local.dashboard_name

  dashboard_body = jsonencode({
    widgets = local.dashboard_widgets
  })
}
