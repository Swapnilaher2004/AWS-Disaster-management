# --------------------------------------------------
# Providers
#
# Three provider configurations, because this stack genuinely
# spans three regions:
#
#   default   Mumbai, where the platform runs
#   dr        Hyderabad, for the S3 replica buckets, the KMS
#             replica key and the DR backup vault, all of which
#             must be created from the primary state so that
#             replication can reference them
#   us_east_1 Route 53 publishes health check metrics only in
#             us-east-1, so alarms on them must be created there
# --------------------------------------------------

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = var.common_tags
  }
}

provider "aws" {
  alias  = "dr"
  region = var.dr_region

  default_tags {
    tags = var.common_tags
  }
}

provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"

  default_tags {
    tags = var.common_tags
  }
}
