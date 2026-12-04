# --------------------------------------------------
# ShopEase object storage
#
# Three buckets per region:
#   assets  - product images and static files, taken off the
#             application servers entirely
#   uploads - customer uploads
#   logs    - ALB access logs and operational logs
#
# Everything is versioned, encrypted, private, HTTPS-only and
# replicated to Hyderabad.
#
# assets and uploads use the multi-region customer managed key.
# logs stays on SSE-S3 because Elastic Load Balancing writes
# access logs with the bucket default and SSE-S3 is the
# interoperable choice for a log sink.
# --------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

# Account that Elastic Load Balancing uses to deliver access
# logs in the primary region.
data "aws_elb_service_account" "primary" {
  count = var.enable_alb_access_logs ? 1 : 0
}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition

  bucket_names = {
    assets  = "${var.project_name}-assets-${local.account_id}-${var.primary_region}"
    uploads = "${var.project_name}-uploads-${local.account_id}-${var.primary_region}"
    logs    = "${var.project_name}-logs-${local.account_id}-${var.primary_region}"
  }

  replica_bucket_names = {
    for key, name in local.bucket_names :
    key => "${name}-dr"
  }

  # Buckets encrypted with the customer managed key.
  kms_buckets = var.kms_key_arn == null ? [] : ["assets", "uploads"]

  common_tags = merge(
    var.common_tags,
    {
      Project   = var.project_name
      ManagedBy = "Terraform"
      Service   = "S3"
    }
  )

  # Explicit patterns rather than "**". A bare "**" would walk
  # node_modules, which is thousands of files that must never be
  # uploaded (the build runs npm install on the instance), and
  # would also sweep up a local .env. Listing the application's
  # own directories keeps the plan fast and makes exactly what
  # gets deployed visible here.
  app_files = var.app_source_dir == null ? toset([]) : setunion(
    fileset(var.app_source_dir, "*.js"),
    fileset(var.app_source_dir, "*.json"),
    fileset(var.app_source_dir, "config/**/*.js"),
    fileset(var.app_source_dir, "controllers/**/*.js"),
    fileset(var.app_source_dir, "lib/**/*.js"),
    fileset(var.app_source_dir, "routes/**/*.js"),
    fileset(var.app_source_dir, "scripts/**/*.mjs"),
    fileset(var.app_source_dir, "public/**")
  )

  content_types = {
    js    = "application/javascript"
    json  = "application/json"
    html  = "text/html"
    css   = "text/css"
    svg   = "image/svg+xml"
    png   = "image/png"
    jpg   = "image/jpeg"
    ico   = "image/x-icon"
    txt   = "text/plain"
    md    = "text/markdown"
    sh    = "text/x-shellscript"
    empty = "application/octet-stream"
  }
}

# --------------------------------------------------
# Buckets
# --------------------------------------------------

resource "aws_s3_bucket" "primary" {
  for_each = local.bucket_names

  bucket        = each.value
  force_destroy = var.force_destroy

  tags = merge(local.common_tags, {
    Name        = each.value
    Environment = "Primary"
    Purpose     = each.key
  })
}

resource "aws_s3_bucket" "replica" {
  provider = aws.replica
  for_each = local.replica_bucket_names

  bucket        = each.value
  force_destroy = var.force_destroy

  tags = merge(local.common_tags, {
    Name        = each.value
    Environment = "DR"
    Purpose     = each.key
  })
}

# --------------------------------------------------
# Versioning
# Required for replication, and the basis of the "oops, restore
# that object" recovery story.
# --------------------------------------------------

resource "aws_s3_bucket_versioning" "primary" {
  for_each = aws_s3_bucket.primary

  bucket = each.value.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_versioning" "replica" {
  provider = aws.replica
  for_each = aws_s3_bucket.replica

  bucket = each.value.id

  versioning_configuration {
    status = "Enabled"
  }
}

# --------------------------------------------------
# Encryption
# --------------------------------------------------

resource "aws_s3_bucket_server_side_encryption_configuration" "primary" {
  for_each = aws_s3_bucket.primary

  bucket = each.value.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = contains(local.kms_buckets, each.key) ? "aws:kms" : "AES256"
      kms_master_key_id = contains(local.kms_buckets, each.key) ? var.kms_key_arn : null
    }

    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "replica" {
  provider = aws.replica
  for_each = aws_s3_bucket.replica

  bucket = each.value.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = contains(local.kms_buckets, each.key) && var.replica_kms_key_arn != null ? "aws:kms" : "AES256"
      kms_master_key_id = contains(local.kms_buckets, each.key) && var.replica_kms_key_arn != null ? var.replica_kms_key_arn : null
    }

    bucket_key_enabled = true
  }
}

# --------------------------------------------------
# Public access blocks and object ownership
# --------------------------------------------------

resource "aws_s3_bucket_public_access_block" "primary" {
  for_each = aws_s3_bucket.primary

  bucket = each.value.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_public_access_block" "replica" {
  provider = aws.replica
  for_each = aws_s3_bucket.replica

  bucket = each.value.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "primary" {
  for_each = aws_s3_bucket.primary

  bucket = each.value.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_ownership_controls" "replica" {
  provider = aws.replica
  for_each = aws_s3_bucket.replica

  bucket = each.value.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# --------------------------------------------------
# Bucket policies
#
# Every bucket denies plain HTTP. The logs bucket additionally
# allows the Elastic Load Balancing log delivery account to
# write ALB access logs under its prefix.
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

  dynamic "statement" {
    for_each = each.key == "logs" && var.enable_alb_access_logs ? [1] : []

    content {
      sid    = "AllowALBLogDelivery"
      effect = "Allow"

      principals {
        type        = "AWS"
        identifiers = [data.aws_elb_service_account.primary[0].arn]
      }

      actions = ["s3:PutObject"]

      resources = [
        "${each.value.arn}/${var.alb_access_logs_prefix}/AWSLogs/${local.account_id}/*"
      ]
    }
  }

  dynamic "statement" {
    for_each = each.key == "logs" && var.enable_alb_access_logs ? [1] : []

    content {
      sid    = "AllowLogDeliveryServiceAclCheck"
      effect = "Allow"

      principals {
        type        = "Service"
        identifiers = ["delivery.logs.amazonaws.com"]
      }

      actions = [
        "s3:PutObject",
        "s3:GetBucketAcl"
      ]

      resources = [
        each.value.arn,
        "${each.value.arn}/${var.alb_access_logs_prefix}/AWSLogs/${local.account_id}/*"
      ]

      condition {
        test     = "StringEquals"
        variable = "aws:SourceAccount"
        values   = [local.account_id]
      }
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

data "aws_iam_policy_document" "replica_bucket_policy" {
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
# Lifecycle rules
#
# Assets and uploads: clean up old versions and incomplete
# multipart uploads. Logs: Standard-IA at 30 days, deleted at
# 90, which is the retention the case study asks for.
# --------------------------------------------------

resource "aws_s3_bucket_lifecycle_configuration" "primary" {
  for_each = aws_s3_bucket.primary

  bucket = each.value.id

  rule {
    id     = "abort-incomplete-uploads"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  rule {
    id     = "expire-noncurrent-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = var.noncurrent_version_retention_days
    }
  }

  dynamic "rule" {
    for_each = each.key == "logs" ? [1] : []

    content {
      id     = "archive-then-expire-logs"
      status = "Enabled"

      filter {}

      transition {
        days          = var.log_transition_days
        storage_class = "STANDARD_IA"
      }

      expiration {
        days = var.log_retention_days
      }
    }
  }

  depends_on = [aws_s3_bucket_versioning.primary]
}

resource "aws_s3_bucket_lifecycle_configuration" "replica" {
  provider = aws.replica
  for_each = aws_s3_bucket.replica

  bucket = each.value.id

  rule {
    id     = "abort-incomplete-uploads"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  rule {
    id     = "expire-noncurrent-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = var.noncurrent_version_retention_days
    }
  }

  dynamic "rule" {
    for_each = each.key == "logs" ? [1] : []

    content {
      id     = "archive-then-expire-logs"
      status = "Enabled"

      filter {}

      transition {
        days          = var.log_transition_days
        storage_class = "STANDARD_IA"
      }

      expiration {
        days = var.log_retention_days
      }
    }
  }

  depends_on = [aws_s3_bucket_versioning.replica]
}

# --------------------------------------------------
# Cross-region replication role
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

data "aws_iam_policy_document" "replication" {
  statement {
    sid    = "ReadSourceBucketConfiguration"
    effect = "Allow"

    actions = [
      "s3:GetReplicationConfiguration",
      "s3:ListBucket"
    ]

    resources = [for bucket in aws_s3_bucket.primary : bucket.arn]
  }

  statement {
    sid    = "ReadSourceObjectVersions"
    effect = "Allow"

    actions = [
      "s3:GetObjectVersion",
      "s3:GetObjectVersionForReplication",
      "s3:GetObjectVersionAcl",
      "s3:GetObjectVersionTagging",
      "s3:GetObjectRetention",
      "s3:GetObjectLegalHold"
    ]

    resources = [for bucket in aws_s3_bucket.primary : "${bucket.arn}/*"]
  }

  statement {
    sid    = "WriteReplicatedObjects"
    effect = "Allow"

    actions = [
      "s3:ReplicateObject",
      "s3:ReplicateDelete",
      "s3:ReplicateTags",
      "s3:ObjectOwnerOverrideToBucketOwner"
    ]

    resources = [for bucket in aws_s3_bucket.replica : "${bucket.arn}/*"]
  }

  # Replication of SSE-KMS objects: decrypt in Mumbai with the
  # primary key, encrypt in Hyderabad with the replica key.
  dynamic "statement" {
    for_each = var.kms_key_arn == null ? [] : [1]

    content {
      sid    = "DecryptSourceObjects"
      effect = "Allow"

      actions = ["kms:Decrypt"]

      resources = [var.kms_key_arn]

      condition {
        test     = "StringLike"
        variable = "kms:ViaService"
        values   = ["s3.${var.primary_region}.amazonaws.com"]
      }
    }
  }

  dynamic "statement" {
    for_each = var.replica_kms_key_arn == null ? [] : [1]

    content {
      sid    = "EncryptReplicatedObjects"
      effect = "Allow"

      actions = [
        "kms:Encrypt",
        "kms:GenerateDataKey"
      ]

      resources = [var.replica_kms_key_arn]

      condition {
        test     = "StringLike"
        variable = "kms:ViaService"
        values   = ["s3.${var.replica_region}.amazonaws.com"]
      }
    }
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
# Replication configuration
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

    # Without this, objects encrypted with the customer managed
    # key are silently skipped by replication.
    dynamic "source_selection_criteria" {
      for_each = contains(local.kms_buckets, each.key) ? [1] : []

      content {
        sse_kms_encrypted_objects {
          status = "Enabled"
        }
      }
    }

    destination {
      bucket        = aws_s3_bucket.replica[each.key].arn
      storage_class = "STANDARD"

      dynamic "encryption_configuration" {
        for_each = contains(local.kms_buckets, each.key) && var.replica_kms_key_arn != null ? [1] : []

        content {
          replica_kms_key_id = var.replica_kms_key_arn
        }
      }

      metrics {
        status = "Enabled"

        event_threshold {
          minutes = 15
        }
      }
    }
  }

  depends_on = [
    aws_s3_bucket_versioning.primary,
    aws_s3_bucket_versioning.replica,
    aws_iam_role_policy_attachment.replication
  ]
}

# --------------------------------------------------
# Application artifact upload
#
# The golden AMI build pulls the Node.js application from here
# instead of having it pasted into user data, which keeps the
# build well under the 16 KB user data limit and makes the
# deployed version an explicit, versioned artifact.
# --------------------------------------------------

resource "aws_s3_object" "application" {
  for_each = local.app_files

  bucket = aws_s3_bucket.primary["assets"].id
  key    = "${var.app_artifact_prefix}/${each.value}"
  source = "${var.app_source_dir}/${each.value}"

  # Detects edits to the application source on the next apply.
  source_hash = filemd5("${var.app_source_dir}/${each.value}")

  content_type = lookup(
    local.content_types,
    lower(element(split(".", each.value), length(split(".", each.value)) - 1)),
    local.content_types["empty"]
  )

  tags = merge(local.common_tags, {
    Name      = each.value
    Component = "ApplicationArtifact"
  })

  depends_on = [aws_s3_bucket_versioning.primary]
}
