# --------------------------------------------------
# ShopEase application tier
#
# Replaces the single on-premises server: a launch template
# built on the golden AMI, an Auto Scaling Group spread across
# every Availability Zone, and CPU alarms that add capacity
# during a flash sale and give it back afterwards.
# --------------------------------------------------

locals {
  common_tags = merge(var.common_tags, {
    Project   = var.project_name
    ManagedBy = "Terraform"
  })

  user_data = templatefile("${path.module}/templates/app_runtime.sh.tftpl", {
    aws_region             = var.aws_region
    application_port       = var.application_port
    web_port               = var.web_port
    artifact_bucket        = var.artifact_bucket
    artifact_prefix        = var.artifact_prefix
    artifact_region        = var.artifact_region
    app_version            = var.app_version
    db_secret_id           = var.db_secret_id
    db_host_override       = var.db_host_override
    db_name                = var.db_name
    db_pool_size           = var.db_pool_size
    db_read_only           = var.db_read_only ? "true" : "false"
    assets_bucket          = var.assets_bucket
    uploads_bucket         = var.uploads_bucket
    efs_file_system_id     = var.efs_file_system_id
    deployment_region_role = var.deployment_region_role
    metric_namespace       = var.metric_namespace
  })
}

# --------------------------------------------------
# Launch template
# --------------------------------------------------

resource "aws_launch_template" "app" {
  name_prefix   = "${var.project_name}-app-"
  description   = "ShopEase application instances built from the golden AMI"
  image_id      = var.ami_id
  instance_type = var.instance_type
  key_name      = var.key_name

  vpc_security_group_ids = [var.app_security_group_id]

  iam_instance_profile {
    name = var.instance_profile_name
  }

  user_data = base64encode(local.user_data)

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
    instance_metadata_tags      = "enabled"
  }

  monitoring {
    enabled = true
  }

  block_device_mappings {
    device_name = "/dev/xvda"

    ebs {
      volume_size = var.root_volume_size
      volume_type = "gp3"

      # The AWS managed EBS key. A customer managed key here
      # would also need a grant for the Auto Scaling
      # service-linked role, and a missing grant shows up only
      # as an opaque launch failure.
      encrypted             = true
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"

    tags = merge(local.common_tags, {
      Name = "${var.project_name}-app-instance"
      Role = "Application"
    })
  }

  # One volume tag_specifications block only. Two blocks with the
  # same resource_type make EC2 reject the launch template.
  tag_specifications {
    resource_type = "volume"

    tags = merge(local.common_tags, {
      Name   = "${var.project_name}-app-root-volume"
      Backup = "Daily"
    })
  }

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-app-launch-template"
  })

  lifecycle {
    create_before_destroy = true
  }
}

# --------------------------------------------------
# Auto Scaling Group
# --------------------------------------------------

resource "aws_autoscaling_group" "app" {
  name = "${var.project_name}-app-asg"

  min_size         = var.min_size
  max_size         = var.max_size
  desired_capacity = var.desired_capacity

  vpc_zone_identifier = var.app_subnet_ids
  target_group_arns   = var.target_group_arns

  # An instance counts as healthy only once the load balancer
  # says so, which is what makes a crashed application get
  # replaced instead of staying in service.
  health_check_type         = "ELB"
  health_check_grace_period = var.health_check_grace_period

  # Terraform waits for this many instances to pass the health
  # check before reporting success. Scoped to min_size so a
  # single slow instance cannot fail the whole apply.
  min_elb_capacity          = var.desired_capacity > 0 ? var.min_size : 0
  wait_for_capacity_timeout = var.wait_for_capacity_timeout

  default_cooldown     = var.scaling_cooldown
  termination_policies = ["OldestLaunchTemplate", "OldestInstance"]
  metrics_granularity  = "1Minute"

  enabled_metrics = [
    "GroupMinSize",
    "GroupMaxSize",
    "GroupDesiredCapacity",
    "GroupInServiceInstances",
    "GroupPendingInstances",
    "GroupTerminatingInstances",
    "GroupTotalInstances"
  ]

  launch_template {
    id      = aws_launch_template.app.id
    version = aws_launch_template.app.latest_version
  }

  instance_refresh {
    strategy = "Rolling"

    preferences {
      min_healthy_percentage = var.min_healthy_percentage
      instance_warmup        = tostring(var.health_check_grace_period)
    }

    triggers = ["tag"]
  }

  dynamic "tag" {
    for_each = merge(local.common_tags, {
      Name       = "${var.project_name}-app-instance"
      AppVersion = var.app_version
    })

    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }

  # Scaling policies change desired_capacity at runtime, so
  # Terraform must not reset it on the next apply.
  lifecycle {
    ignore_changes = [desired_capacity]
  }
}

# --------------------------------------------------
# Scale out and scale in
# --------------------------------------------------

resource "aws_autoscaling_policy" "scale_out" {
  name                   = "${var.project_name}-scale-out"
  autoscaling_group_name = aws_autoscaling_group.app.name
  adjustment_type        = "ChangeInCapacity"
  scaling_adjustment     = 1
  cooldown               = var.scaling_cooldown
  policy_type            = "SimpleScaling"
}

resource "aws_autoscaling_policy" "scale_in" {
  name                   = "${var.project_name}-scale-in"
  autoscaling_group_name = aws_autoscaling_group.app.name
  adjustment_type        = "ChangeInCapacity"
  scaling_adjustment     = -1
  cooldown               = var.scaling_cooldown
  policy_type            = "SimpleScaling"
}

resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  alarm_name          = "${var.project_name}-asg-cpu-high"
  alarm_description   = "Average Auto Scaling Group CPU is above ${var.scale_out_cpu_threshold}%, so add an instance"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = var.scaling_evaluation_periods
  metric_name         = "CPUUtilization"
  namespace           = "AWS/EC2"
  period              = var.scaling_alarm_period
  statistic           = "Average"
  threshold           = var.scale_out_cpu_threshold
  treat_missing_data  = "notBreaching"

  dimensions = {
    AutoScalingGroupName = aws_autoscaling_group.app.name
  }

  alarm_actions = compact([
    aws_autoscaling_policy.scale_out.arn,
    var.sns_topic_arn
  ])

  tags = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "cpu_low" {
  alarm_name          = "${var.project_name}-asg-cpu-low"
  alarm_description   = "Average Auto Scaling Group CPU is below ${var.scale_in_cpu_threshold}%, so give an instance back"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = var.scaling_evaluation_periods
  metric_name         = "CPUUtilization"
  namespace           = "AWS/EC2"
  period              = var.scaling_alarm_period
  statistic           = "Average"
  threshold           = var.scale_in_cpu_threshold
  treat_missing_data  = "notBreaching"

  dimensions = {
    AutoScalingGroupName = aws_autoscaling_group.app.name
  }

  alarm_actions = [aws_autoscaling_policy.scale_in.arn]

  tags = local.common_tags
}

# --------------------------------------------------
# Scaling notifications
# --------------------------------------------------

resource "aws_autoscaling_notification" "scaling_events" {
  count = var.sns_topic_arn == null ? 0 : 1

  group_names = [aws_autoscaling_group.app.name]
  topic_arn   = var.sns_topic_arn

  notifications = [
    "autoscaling:EC2_INSTANCE_LAUNCH",
    "autoscaling:EC2_INSTANCE_LAUNCH_ERROR",
    "autoscaling:EC2_INSTANCE_TERMINATE",
    "autoscaling:EC2_INSTANCE_TERMINATE_ERROR"
  ]
}
