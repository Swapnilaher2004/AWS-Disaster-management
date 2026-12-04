# --------------------------------------------------
# ShopEase IAM
#
# Replaces the shared root SSH credentials of the old
# on-premises server with named users, three groups, MFA
# enforcement, an EC2 instance role, and an explicit deny that
# stops developers destroying the production database.
# --------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition

  common_tags = merge(
    var.common_tags,
    {
      Project   = var.project_name
      ManagedBy = "Terraform"
    }
  )

  group_ids = {
    "administrators" = aws_iam_group.administrators.name
    "developers"     = aws_iam_group.developers.name
    "read-only"      = aws_iam_group.read_only.name
  }

  # Resource prefixes used by the EC2 role. Scoping by name
  # prefix keeps the role least-privilege without creating a
  # dependency cycle between this module and the modules that
  # create the buckets, secrets and file systems.
  s3_bucket_arns = [
    "arn:${local.partition}:s3:::${var.project_name}-assets-*",
    "arn:${local.partition}:s3:::${var.project_name}-uploads-*",
    "arn:${local.partition}:s3:::${var.project_name}-logs-*"
  ]

  s3_object_arns = [for arn in local.s3_bucket_arns : "${arn}/*"]

  secret_arns = [
    "arn:${local.partition}:secretsmanager:${data.aws_region.current.name}:${local.account_id}:secret:${var.project_name}/*",
    "arn:${local.partition}:secretsmanager:${var.dr_region}:${local.account_id}:secret:${var.project_name}/*"
  ]
}

# --------------------------------------------------
# Groups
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

resource "aws_iam_group_policy_attachment" "administrator_access" {
  group      = aws_iam_group.administrators.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AdministratorAccess"
}

resource "aws_iam_group_policy_attachment" "read_only" {
  group      = aws_iam_group.read_only.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/ReadOnlyAccess"
}

# --------------------------------------------------
# Named users
#
# Created without console passwords or access keys on purpose:
# a password set by Terraform would be stored in plaintext in
# state. Issue credentials afterwards with the AWS CLI, which
# forces the holder to rotate on first sign-in:
#   aws iam create-login-profile --user-name shopease-dev \
#       --password '<temp>' --password-reset-required
# --------------------------------------------------

resource "aws_iam_user" "users" {
  for_each = var.iam_users

  name          = each.key
  force_destroy = true

  tags = merge(local.common_tags, {
    Name      = each.key
    IAMGroup  = each.value
    AccessVia = "Console and CLI with MFA"
  })
}

resource "aws_iam_user_group_membership" "users" {
  for_each = var.iam_users

  user   = aws_iam_user.users[each.key].name
  groups = [local.group_ids[each.value]]
}

# --------------------------------------------------
# MFA enforcement
#
# Lets a user sign in and set up their own MFA device, then
# denies every other action until the session is MFA
# authenticated. Not attached to administrators, so a locked out
# MFA device can still be recovered by an administrator.
# --------------------------------------------------

data "aws_iam_policy_document" "enforce_mfa" {
  count = var.enforce_mfa ? 1 : 0

  statement {
    sid    = "AllowViewAccountInfo"
    effect = "Allow"

    actions = [
      "iam:GetAccountPasswordPolicy",
      "iam:ListVirtualMFADevices"
    ]

    resources = ["*"]
  }

  statement {
    sid    = "AllowManageOwnPasswordsAndMFA"
    effect = "Allow"

    actions = [
      "iam:ChangePassword",
      "iam:GetUser",
      "iam:CreateVirtualMFADevice",
      "iam:EnableMFADevice",
      "iam:ListMFADevices",
      "iam:ResyncMFADevice",
      "iam:DeactivateMFADevice",
      "iam:DeleteVirtualMFADevice"
    ]

    resources = [
      "arn:${local.partition}:iam::${local.account_id}:user/&{aws:username}",
      "arn:${local.partition}:iam::${local.account_id}:mfa/&{aws:username}"
    ]
  }

  statement {
    sid    = "DenyEverythingElseWithoutMFA"
    effect = "Deny"

    not_actions = [
      "iam:CreateVirtualMFADevice",
      "iam:EnableMFADevice",
      "iam:GetUser",
      "iam:ListMFADevices",
      "iam:ListVirtualMFADevices",
      "iam:ResyncMFADevice",
      "iam:ChangePassword",
      "iam:GetAccountPasswordPolicy",
      "sts:GetSessionToken"
    ]

    resources = ["*"]

    condition {
      test     = "BoolIfExists"
      variable = "aws:MultiFactorAuthPresent"
      values   = ["false"]
    }
  }
}

resource "aws_iam_policy" "enforce_mfa" {
  count = var.enforce_mfa ? 1 : 0

  name        = "${var.project_name}-enforce-mfa"
  description = "Require MFA for every action except self-service credential setup"
  policy      = data.aws_iam_policy_document.enforce_mfa[0].json

  tags = local.common_tags
}

resource "aws_iam_group_policy_attachment" "enforce_mfa_developers" {
  count = var.enforce_mfa ? 1 : 0

  group      = aws_iam_group.developers.name
  policy_arn = aws_iam_policy.enforce_mfa[0].arn
}

resource "aws_iam_group_policy_attachment" "enforce_mfa_read_only" {
  count = var.enforce_mfa ? 1 : 0

  group      = aws_iam_group.read_only.name
  policy_arn = aws_iam_policy.enforce_mfa[0].arn
}

# --------------------------------------------------
# Developer policy
#
# Read and inspect everything needed to debug the platform.
# --------------------------------------------------

data "aws_iam_policy_document" "developer" {
  statement {
    sid    = "InspectInfrastructure"
    effect = "Allow"

    actions = [
      "ec2:Describe*",
      "elasticloadbalancing:Describe*",
      "autoscaling:Describe*",
      "rds:Describe*",
      "rds:ListTagsForResource",
      "elasticfilesystem:Describe*",
      "backup:Describe*",
      "backup:List*",
      "dlm:Get*",
      "route53:Get*",
      "route53:List*",
      "kms:Describe*",
      "kms:List*"
    ]

    resources = ["*"]
  }

  statement {
    sid    = "ReadMonitoring"
    effect = "Allow"

    actions = [
      "cloudwatch:Get*",
      "cloudwatch:List*",
      "cloudwatch:Describe*",
      "logs:Get*",
      "logs:Describe*",
      "logs:StartQuery",
      "logs:StopQuery",
      "logs:FilterLogEvents",
      "sns:List*",
      "sns:GetTopicAttributes"
    ]

    resources = ["*"]
  }

  statement {
    sid    = "ListAllBuckets"
    effect = "Allow"

    actions = [
      "s3:ListAllMyBuckets",
      "s3:GetBucketLocation"
    ]

    resources = ["*"]
  }

  statement {
    sid    = "ListApplicationBuckets"
    effect = "Allow"

    actions = ["s3:ListBucket"]

    resources = local.s3_bucket_arns
  }

  statement {
    sid    = "ReadApplicationObjects"
    effect = "Allow"

    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion"
    ]

    resources = local.s3_object_arns
  }

  statement {
    sid    = "ConnectThroughSessionManager"
    effect = "Allow"

    actions = [
      "ssm:StartSession",
      "ssm:TerminateSession",
      "ssm:ResumeSession",
      "ssm:DescribeSessions",
      "ssm:GetConnectionStatus",
      "ssm:DescribeInstanceInformation",
      "ssm:GetParameter",
      "ssm:GetParameters",
      "ssm:GetParametersByPath"
    ]

    resources = ["*"]
  }
}

resource "aws_iam_policy" "developer" {
  name        = "${var.project_name}-developer-policy"
  description = "Read and inspect ShopEase infrastructure"
  policy      = data.aws_iam_policy_document.developer.json

  tags = local.common_tags
}

resource "aws_iam_group_policy_attachment" "developer" {
  group      = aws_iam_group.developers.name
  policy_arn = aws_iam_policy.developer.arn
}

# --------------------------------------------------
# Production database guardrail
#
# An explicit Deny, so it wins even if a developer is later
# granted a broader Allow by mistake. This is the control that
# answers "nothing stops someone deleting the database".
# --------------------------------------------------

data "aws_iam_policy_document" "deny_production_database_deletion" {
  statement {
    sid    = "DenyDeletingProductionDatabases"
    effect = "Deny"

    actions = [
      "rds:DeleteDBInstance",
      "rds:DeleteDBCluster",
      "rds:DeleteDBSnapshot",
      "rds:DeleteDBClusterSnapshot",
      "rds:DeleteDBSubnetGroup",
      "rds:DeleteDBParameterGroup",
      "rds:StopDBInstance",
      "rds:RebootDBInstance",
      "rds:ModifyDBInstance",
      "rds:PromoteReadReplica",
      "rds:RestoreDBInstanceToPointInTime"
    ]

    resources = ["*"]
  }

  statement {
    sid    = "DenyDisablingBackupsAndSnapshots"
    effect = "Deny"

    actions = [
      "ec2:DeleteSnapshot",
      "dlm:DeleteLifecyclePolicy",
      "dlm:UpdateLifecyclePolicy",
      "backup:DeleteBackupVault",
      "backup:DeleteBackupPlan",
      "backup:DeleteRecoveryPoint",
      "backup:DeleteBackupSelection"
    ]

    resources = ["*"]
  }

  statement {
    sid    = "DenyTamperingWithEncryptionKeys"
    effect = "Deny"

    actions = [
      "kms:ScheduleKeyDeletion",
      "kms:DisableKey",
      "kms:DisableKeyRotation",
      "kms:PutKeyPolicy"
    ]

    resources = ["*"]
  }
}

resource "aws_iam_policy" "deny_production_database_deletion" {
  name        = "${var.project_name}-deny-production-database-deletion"
  description = "Explicitly denies destructive database, backup and key operations"
  policy      = data.aws_iam_policy_document.deny_production_database_deletion.json

  tags = local.common_tags
}

resource "aws_iam_group_policy_attachment" "deny_production_database_deletion" {
  group      = aws_iam_group.developers.name
  policy_arn = aws_iam_policy.deny_production_database_deletion.arn
}

resource "aws_iam_group_policy_attachment" "deny_production_database_deletion_read_only" {
  group      = aws_iam_group.read_only.name
  policy_arn = aws_iam_policy.deny_production_database_deletion.arn
}

# --------------------------------------------------
# EC2 instance role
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

# Session Manager: shell access to private instances with no
# SSH key, no open port and no bastion hop.
resource "aws_iam_role_policy_attachment" "ec2_ssm" {
  role       = aws_iam_role.ec2.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# CloudWatch agent: disk and memory metrics plus log shipping.
resource "aws_iam_role_policy_attachment" "ec2_cloudwatch" {
  role       = aws_iam_role.ec2.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/CloudWatchAgentServerPolicy"
}

data "aws_iam_policy_document" "ec2_application" {
  statement {
    sid    = "ReadApplicationBuckets"
    effect = "Allow"

    actions = [
      "s3:ListBucket",
      "s3:GetBucketLocation"
    ]

    resources = local.s3_bucket_arns
  }

  statement {
    sid    = "ReadAndWriteApplicationObjects"
    effect = "Allow"

    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion",
      "s3:PutObject",
      "s3:DeleteObject"
    ]

    resources = local.s3_object_arns
  }

  statement {
    sid    = "ReadDatabaseCredentials"
    effect = "Allow"

    actions = [
      "secretsmanager:GetSecretValue",
      "secretsmanager:DescribeSecret"
    ]

    resources = local.secret_arns
  }

  statement {
    sid    = "ReadRuntimeConfiguration"
    effect = "Allow"

    actions = [
      "ssm:GetParameter",
      "ssm:GetParameters",
      "ssm:GetParametersByPath"
    ]

    resources = [
      "arn:${local.partition}:ssm:*:${local.account_id}:parameter/${var.project_name}/*",
      "arn:${local.partition}:ssm:*:${local.account_id}:parameter/AmazonCloudWatch-*"
    ]
  }

  statement {
    sid    = "MountSharedUploads"
    effect = "Allow"

    actions = [
      "elasticfilesystem:ClientMount",
      "elasticfilesystem:ClientWrite",
      "elasticfilesystem:DescribeMountTargets",
      "elasticfilesystem:DescribeFileSystems"
    ]

    resources = ["*"]
  }

  statement {
    sid    = "PublishCustomMetricsAndLogs"
    effect = "Allow"

    actions = [
      "cloudwatch:PutMetricData",
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams",
      "logs:DescribeLogGroups"
    ]

    resources = ["*"]
  }

  statement {
    sid    = "DecryptWithProjectKey"
    effect = "Allow"

    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey",
      "kms:DescribeKey"
    ]

    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [local.account_id]
    }
  }

  statement {
    sid    = "DescribeOwnInstanceForRegionAwareness"
    effect = "Allow"

    actions = [
      "ec2:DescribeTags",
      "ec2:DescribeInstances",
      "autoscaling:DescribeAutoScalingInstances"
    ]

    resources = ["*"]
  }
}

resource "aws_iam_policy" "ec2_application" {
  name        = "${var.project_name}-ec2-application-policy"
  description = "Runtime permissions for ShopEase application instances"
  policy      = data.aws_iam_policy_document.ec2_application.json

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "ec2_application" {
  role       = aws_iam_role.ec2.name
  policy_arn = aws_iam_policy.ec2_application.arn
}

resource "aws_iam_instance_profile" "ec2" {
  name = "${var.project_name}-ec2-instance-profile"
  role = aws_iam_role.ec2.name

  tags = local.common_tags
}

# --------------------------------------------------
# Optional Terraform automation role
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

resource "aws_iam_role_policy_attachment" "terraform" {
  count = var.create_terraform_role && var.terraform_trusted_principal_arn != null ? 1 : 0

  role       = aws_iam_role.terraform[0].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AdministratorAccess"
}

# --------------------------------------------------
# Account password policy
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
