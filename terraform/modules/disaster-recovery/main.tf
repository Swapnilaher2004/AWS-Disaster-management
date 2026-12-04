# --------------------------------------------------
# ShopEase disaster recovery control plane
#
# The DR design is split across two Terraform states, in two
# regions, and is driven by AWS CLI scripts. That raises an
# obvious question: where do those scripts find out what the
# current topology is, and which region is live?
#
# Here. This module publishes the whole DR topology into SSM
# Parameter Store, so the failover and failback scripts need no
# hardcoded identifiers and no copy-pasted ARNs, and the
# application can report which region it believes is active.
#
# It creates no data-plane resources, so it is safe to apply
# before the DR stack exists.
# --------------------------------------------------

data "aws_caller_identity" "current" {}

locals {
  prefix = "/${var.project_name}"

  common_tags = merge(
    var.common_tags,
    {
      Project   = var.project_name
      ManagedBy = "Terraform"
      Component = "DisasterRecovery"
    }
  )

  topic_arn = var.create_dr_topic ? aws_sns_topic.dr[0].arn : var.sns_topic_arn

  # Every value the failover and failback scripts need. Empty
  # strings are written as "pending" because SSM rejects an
  # empty parameter value, and "pending" reads far better in a
  # runbook than a blank line.
  parameters = {
    "active-region"           = var.primary_region
    "primary/region"          = var.primary_region
    "primary/alb-dns-name"    = var.primary_alb_dns_name
    "primary/db-identifier"   = var.primary_db_identifier
    "primary/db-arn"          = var.primary_db_arn
    "primary/asg-name"        = var.primary_asg_name
    "primary/efs-id"          = var.primary_efs_id
    "primary/golden-ami-id"   = var.golden_ami_id
    "dr/region"               = var.dr_region
    "dr/alb-dns-name"         = var.dr_alb_dns_name
    "dr/db-identifier"        = var.dr_db_identifier
    "dr/asg-name"             = var.dr_asg_name
    "dr/efs-id"               = var.replicated_efs_id
    "dr/kms-key-arn"          = var.replica_kms_key_arn
    "shared/db-secret-name"   = var.db_secret_name
    "shared/instance-profile" = var.instance_profile_name
    "targets/rto-minutes"     = tostring(var.rto_target_minutes)
    "targets/rpo-seconds"     = tostring(var.rpo_target_seconds)
  }
}

# --------------------------------------------------
# DR topology in Parameter Store
# --------------------------------------------------

resource "aws_ssm_parameter" "topology" {
  for_each = local.parameters

  name  = "${local.prefix}/${each.key}"
  type  = "String"
  value = each.value == "" ? "pending" : each.value

  description = "ShopEase disaster recovery topology: ${each.key}"
  tier        = "Standard"

  tags = merge(local.common_tags, {
    Name = "${local.prefix}/${each.key}"
  })

  lifecycle {
    # The failover script flips active-region with the AWS CLI.
    # Terraform must not drag it back to Mumbai while DR is
    # still serving traffic.
    ignore_changes = [value]
  }
}

# --------------------------------------------------
# Runbook, stored next to the infrastructure
#
# A runbook in a wiki is a runbook nobody can reach when the
# wiki is in the region that just went down.
# --------------------------------------------------

resource "aws_ssm_parameter" "runbook" {
  name = "${local.prefix}/runbook/failover"
  type = "String"
  tier = "Standard"

  description = "ShopEase failover runbook"

  value = jsonencode({
    rto_target_minutes = var.rto_target_minutes
    rpo_target_seconds = var.rpo_target_seconds

    detect = [
      "Confirm the outage: aws cloudwatch describe-alarms --alarm-names ${var.project_name}-primary-region-unhealthy --region us-east-1",
      "Confirm the primary endpoint is really down, not just slow",
      "Record the wall-clock time. This is T0 for the RTO measurement."
    ]

    failover = [
      "Run scripts/disaster-recovery/failover.sh. It promotes the replica, scales the DR fleet and records timings.",
      "Promotion is one way. A promoted replica cannot be turned back into a replica of the old primary."
    ]

    verify = [
      "Check DR target health, then place a test order against the DR endpoint",
      "Compare the last order ID in DR against the last order accepted by the primary to measure the real RPO"
    ]

    failback = [
      "Rebuild the primary region, then replicate from the promoted DR database back to Mumbai",
      "Run scripts/disaster-recovery/failback.sh only once the primary is verified healthy"
    ]
  })

  tags = merge(local.common_tags, {
    Name = "${local.prefix}/runbook/failover"
  })
}

# --------------------------------------------------
# DR notifications
# --------------------------------------------------

resource "aws_sns_topic" "dr" {
  count = var.create_dr_topic ? 1 : 0

  name = "${var.project_name}-disaster-recovery-events"

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-disaster-recovery-events"
  })
}

data "aws_iam_policy_document" "dr_topic" {
  count = var.create_dr_topic ? 1 : 0

  statement {
    sid    = "AllowCloudWatchAlarmsToPublish"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }

    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.dr[0].arn]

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

    resources = [aws_sns_topic.dr[0].arn]
  }
}

resource "aws_sns_topic_policy" "dr" {
  count = var.create_dr_topic ? 1 : 0

  arn    = aws_sns_topic.dr[0].arn
  policy = data.aws_iam_policy_document.dr_topic[0].json
}

resource "aws_sns_topic_subscription" "dr_email" {
  count = var.create_dr_topic && var.notification_email != null ? 1 : 0

  topic_arn = aws_sns_topic.dr[0].arn
  protocol  = "email"
  endpoint  = var.notification_email
}

# --------------------------------------------------
# Replication lag alarm
#
# The RPO is a promise about how much data an outage may lose.
# Replica lag is the live measurement of whether that promise is
# currently being kept, so it is alarmed rather than merely
# graphed.
#
# The metric belongs to the replica, so this alarm is created
# only once the DR database exists.
# --------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "replication_lag" {
  count = var.dr_db_identifier == "" ? 0 : 1

  alarm_name        = "${var.project_name}-dr-replica-lag-high"
  alarm_description = "The DR read replica is more than ${var.replication_lag_threshold_seconds} seconds behind, so the ${var.rpo_target_seconds} second RPO is not currently being met."

  namespace           = "AWS/RDS"
  metric_name         = "ReplicaLag"
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.replication_lag_threshold_seconds
  treat_missing_data  = "breaching"

  dimensions = {
    DBInstanceIdentifier = var.dr_db_identifier
  }

  alarm_actions = compact([local.topic_arn])
  ok_actions    = compact([local.topic_arn])

  tags = local.common_tags
}
