# --------------------------------------------------
# Providers
#
# The default provider is Hyderabad, because everything this
# stack creates lives there. The primary alias exists so the
# stack can read the Mumbai golden AMI and the replication
# source without a second Terraform run.
# --------------------------------------------------

provider "aws" {
  region = var.dr_region

  default_tags {
    tags = var.common_tags
  }
}

provider "aws" {
  alias  = "primary"
  region = var.primary_region

  default_tags {
    tags = var.common_tags
  }
}
