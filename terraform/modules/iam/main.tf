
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
# IAM Groups
# --------------------------------------------------

resource "aws_iam_group" "administrators" {
  name = "${var.project_name}-administrators"
}

resource "aws_iam_group" "developers" {
  name = "${var.project_name}-developers"
}

resource "aws_iam_group" "read_only" {
  name = "${var.project_name}-read-only"
}

# --------------------------------------------------
# Administrator Group Policy
# --------------------------------------------------

resource "aws_iam_group_policy_attachment" "administrator_access" {
  group      = aws_iam_group.administrators.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

# --------------------------------------------------
# Developer Policy
# --------------------------------------------------

data "aws_iam_policy_document" "developer_policy" {
  statement {
    sid    = "EC2ReadAccess"
    effect = "Allow"

    actions = [
      "ec2:Describe*",
      "elasticloadbalancing:Describe*",
      "autoscaling:Describe*"
    ]

    resources = ["*"]
  }

  statement {
    sid    = "CloudWatchReadAccess"
    effect = "Allow"

    actions = [
      "cloudwatch:Get*",
      "cloudwatch:List*",
      "cloudwatch:Describe*",
      "logs:Get*",
      "logs:Describe*",
      "logs:FilterLogEvents"
    ]

    resources = ["*"]
  }

  statement {
    sid    = "S3ListAccess"
    effect = "Allow"

    actions = [
      "s3:ListAllMyBuckets",
      "s3:GetBucketLocation"
    ]

    resources = ["*"]
  }

  dynamic "statement" {
    for_each = var.application_s3_bucket_arn == null ? [] : [var.application_s3_bucket_arn]

    content {
      sid    = "ApplicationBucketAccess"
      effect = "Allow"

      actions = [
        "s3:ListBucket"
      ]

      resources = [statement.value]
    }
  }

  dynamic "statement" {
    for_each = var.application_s3_bucket_arn == null ? [] : [var.application_s3_bucket_arn]

    content {
      sid    = "ApplicationObjectReadAccess"
      effect = "Allow"

      actions = [
        "s3:GetObject"
      ]

      resources = ["${statement.value}/*"]
    }
  }
}

resource "aws_iam_policy" "developer" {
  name        = "${var.project_name}-developer-policy"
  description = "Read and inspect ShopEase infrastructure"
  policy      = data.aws_iam_policy_document.developer_policy.json

  tags = local.common_tags
}

resource "aws_iam_group_policy_attachment" "developer" {
  group      = aws_iam_group.developers.name
  policy_arn = aws_iam_policy.developer.arn
}

# --------------------------------------------------
# Read-only Auditor Policy
# --------------------------------------------------

resource "aws_iam_group_policy_attachment" "read_only" {
  group      = aws_iam_group.read_only.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# --------------------------------------------------
# EC2 Instance Role
# --------------------------------------------------

data "aws_iam_policy_document" "ec2_assume_role" {
  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }

    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "ec2" {
  name               = "${var.project_name}-ec2-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json

  tags = local.common_tags
}

# --------------------------------------------------
# EC2 Systems Manager Access
# --------------------------------------------------

resource "aws_iam_role_policy_attachment" "ec2_ssm" {
  role       = aws_iam_role.ec2.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# --------------------------------------------------
# EC2 CloudWatch Monitoring Access
# --------------------------------------------------

resource "aws_iam_role_policy_attachment" "ec2_cloudwatch" {
  role       = aws_iam_role.ec2.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

# --------------------------------------------------
# EC2 Instance Profile
# --------------------------------------------------

resource "aws_iam_instance_profile" "ec2" {
  name = "${var.project_name}-ec2-instance-profile"
  role = aws_iam_role.ec2.name

  tags = local.common_tags
}

# --------------------------------------------------
# Optional Terraform Automation Role
# --------------------------------------------------

data "aws_iam_policy_document" "terraform_assume_role" {
  count = var.create_terraform_role && var.terraform_trusted_principal_arn != null ? 1 : 0

  statement {
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = [var.terraform_trusted_principal_arn]
    }

    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "terraform" {
  count = var.create_terraform_role && var.terraform_trusted_principal_arn != null ? 1 : 0

  name               = "${var.project_name}-terraform-role"
  assume_role_policy = data.aws_iam_policy_document.terraform_assume_role[0].json

  tags = local.common_tags
}

# --------------------------------------------------
# IAM Account Password Policy
# --------------------------------------------------

resource "aws_iam_account_password_policy" "main" {
  count = var.enable_iam_password_policy ? 1 : 0

  minimum_password_length        = 14
  require_lowercase_characters   = true
  require_uppercase_characters   = true
  require_numbers                = true
  require_symbols                = true
  allow_users_to_change_password = true
  max_password_age               = 90
  password_reuse_prevention      = 5
  hard_expiry                    = false
}
