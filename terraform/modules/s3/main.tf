
# --------------------------------------------------
# Account and bucket naming information
# --------------------------------------------------

data "aws_caller_identity" "current" {}

locals {
  bucket_names = {
    assets = "${var.project_name}-assets-${data.aws_caller_identity.current.account_id}-${var.primary_region}"
    uploads = "${var.project_name}-uploads-${data.aws_caller_identity.current.account_id}-${var.primary_region}"
    logs = "${var.project_name}-logs-${data.aws_caller_identity.current.account_id}-${var.primary_region}"
  }

  replica_bucket_names = {
    for key, name in local.bucket_names :
    key => "${name}-dr-${var.replica_region}"
  }

  common_tags = merge(
    var.common_tags,
    {
      Project   = var.project_name
      ManagedBy = "Terraform"
      Service   = "S3"
    }
  )
}

# --------------------------------------------------
# Primary Region Buckets
# Mumbai
# --------------------------------------------------

resource "aws_s3_bucket" "primary" {
  for_each = local.bucket_names

  bucket        = each.value
  force_destroy = false

  tags = merge(local.common_tags, {
    Name        = each.value
    Environment = "Primary"
    Purpose     = each.key
  })
}

# --------------------------------------------------
# DR Region Buckets
# Hyderabad
# --------------------------------------------------

resource "aws_s3_bucket" "replica" {
  provider = aws.replica
  for_each = local.replica_bucket_names

  bucket        = each.value
  force_destroy = false

  tags = merge(local.common_tags, {
    Name        = each.value
    Environment = "DR"
    Purpose     = each.key
  })
}

# --------------------------------------------------
# Versioning - Primary Buckets
# --------------------------------------------------

resource "aws_s3_bucket_versioning" "primary" {
  for_each = aws_s3_bucket.primary

  bucket = each.value.id

  versioning_configuration {
    status = "Enabled"
  }
}

# --------------------------------------------------
# Versioning - DR Buckets
# --------------------------------------------------

resource "aws_s3_bucket_versioning" "replica" {
  provider = aws.replica
  for_each = aws_s3_bucket.replica

  bucket = each.value.id

  versioning_configuration {
    status = "Enabled"
  }
}

# --------------------------------------------------
# Encryption - Primary Buckets
# SSE-S3
# --------------------------------------------------

resource "aws_s3_bucket_server_side_encryption_configuration" "primary" {
  for_each = aws_s3_bucket.primary

  bucket = each.value.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }

    bucket_key_enabled = true
  }
}

# --------------------------------------------------
# Encryption - DR Buckets
# --------------------------------------------------

resource "aws_s3_bucket_server_side_encryption_configuration" "replica" {
  provider = aws.replica
  for_each = aws_s3_bucket.replica

  bucket = each.value.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }

    bucket_key_enabled = true
  }
}

# --------------------------------------------------
# Block Public Access - Primary
# --------------------------------------------------

resource "aws_s3_bucket_public_access_block" "primary" {
  for_each = aws_s3_bucket.primary

  bucket = each.value.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# --------------------------------------------------
# Block Public Access - DR
# --------------------------------------------------

resource "aws_s3_bucket_public_access_block" "replica" {
  provider = aws.replica
  for_each = aws_s3_bucket.replica

  bucket = each.value.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# --------------------------------------------------
# Object Ownership - Primary
# --------------------------------------------------

resource "aws_s3_bucket_ownership_controls" "primary" {
  for_each = aws_s3_bucket.primary

  bucket = each.value.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# --------------------------------------------------
# Object Ownership - DR
# --------------------------------------------------

resource "aws_s3_bucket_ownership_controls" "replica" {
  provider = aws.replica
  for_each = aws_s3_bucket.replica

  bucket = each.value.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# --------------------------------------------------
# HTTPS-only Bucket Policies - Primary
# --------------------------------------------------

data "aws_iam_policy_document" "primary_bucket_policy" {
  for_each = aws_s3_bucket.primary

  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = ["s3:*"]

    resources = [
      each.value.arn,
      "${each.value.arn}/*"
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "primary" {
  for_each = aws_s3_bucket.primary

  bucket = each.value.id
  policy = data.aws_iam_policy_document.primary_bucket_policy[each.key].json

  depends_on = [
    aws_s3_bucket_public_access_block.primary
  ]
}

# --------------------------------------------------
# HTTPS-only Bucket Policies - DR
# --------------------------------------------------

data "aws_iam_policy_document" "replica_bucket_policy" {
  provider = aws.replica
  for_each = aws_s3_bucket.replica

  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = ["s3:*"]

    resources = [
      each.value.arn,
      "${each.value.arn}/*"
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "replica" {
  provider = aws.replica
  for_each = aws_s3_bucket.replica

  bucket = each.value.id
  policy = data.aws_iam_policy_document.replica_bucket_policy[each.key].json

  depends_on = [
    aws_s3_bucket_public_access_block.replica
  ]
}

# --------------------------------------------------
# Lifecycle Configuration - Primary Buckets
# --------------------------------------------------

resource "aws_s3_bucket_lifecycle_configuration" "primary" {
  for_each = aws_s3_bucket.primary

  bucket = each.value.id

  rule {
    id     = "archive-and-cleanup"
    status = "Enabled"

    filter {}

    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }

    noncurrent_version_expiration {
      noncurrent_days = var.noncurrent_version_retention_days
    }
  }

  dynamic "rule" {
    for_each = each.key == "logs" ? [1] : []

    content {
      id     = "expire-old-logs"
      status = "Enabled"

      filter {}

      expiration {
        days = var.log_retention_days
      }
    }
  }
}

# --------------------------------------------------
# Lifecycle Configuration - DR Buckets
# --------------------------------------------------

resource "aws_s3_bucket_lifecycle_configuration" "replica" {
  provider = aws.replica
  for_each = aws_s3_bucket.replica

  bucket = each.value.id

  rule {
    id     = "archive-and-cleanup"
    status = "Enabled"

    filter {}

    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }

    noncurrent_version_expiration {
      noncurrent_days = var.noncurrent_version_retention_days
    }
  }

  dynamic "rule" {
    for_each = each.key == "logs" ? [1] : []

    content {
      id     = "expire-old-logs"
      status = "Enabled"

      filter {}

      expiration {
        days = var.log_retention_days
      }
    }
  }
}

# --------------------------------------------------
# S3 Replication IAM Trust Policy
# --------------------------------------------------

data "aws_iam_policy_document" "replication_assume_role" {
  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["s3.amazonaws.com"]
    }

    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "replication" {
  name               = "${var.project_name}-s3-replication-role"
  assume_role_policy = data.aws_iam_policy_document.replication_assume_role.json

  tags = local.common_tags
}

# --------------------------------------------------
# Replication IAM Permissions
# --------------------------------------------------

data "aws_iam_policy_document" "replication" {
  statement {
    sid    = "ReadSourceBucketConfiguration"
    effect = "Allow"

    actions = [
      "s3:GetReplicationConfiguration",
      "s3:ListBucket"
    ]

    resources = [
      for bucket in aws_s3_bucket.primary : bucket.arn
    ]
  }

  statement {
    sid    = "ReadSourceObjectVersions"
    effect = "Allow"

    actions = [
      "s3:GetObjectVersionForReplication",
      "s3:GetObjectVersionAcl",
      "s3:GetObjectVersionTagging"
    ]

    resources = [
      for bucket in aws_s3_bucket.primary : "${bucket.arn}/*"
    ]
  }

  statement {
    sid    = "WriteReplicatedObjects"
    effect = "Allow"

    actions = [
      "s3:ReplicateObject",
      "s3:ReplicateDelete",
      "s3:ReplicateTags"
    ]

    resources = [
      for bucket in aws_s3_bucket.replica : "${bucket.arn}/*"
    ]
  }
}

resource "aws_iam_policy" "replication" {
  name        = "${var.project_name}-s3-replication-policy"
  description = "Permissions for cross-region S3 replication"
  policy      = data.aws_iam_policy_document.replication.json

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "replication" {
  role       = aws_iam_role.replication.name
  policy_arn = aws_iam_policy.replication.arn
}

# --------------------------------------------------
# Cross-Region Replication Configuration
# --------------------------------------------------

resource "aws_s3_bucket_replication_configuration" "primary" {
  for_each = aws_s3_bucket.primary

  bucket = each.value.id
  role   = aws_iam_role.replication.arn

  rule {
    id       = "replicate-${each.key}-to-dr"
    priority = 1
    status   = var.enable_replication ? "Enabled" : "Disabled"

    filter {}

    delete_marker_replication {
      status = "Enabled"
    }

    destination {
      bucket        = aws_s3_bucket.replica[each.key].arn
      storage_class = "STANDARD"
    }
  }

  depends_on = [
    aws_s3_bucket_versioning.primary,
    aws_s3_bucket_versioning.replica,
    aws_iam_role_policy_attachment.replication
  ]
}
