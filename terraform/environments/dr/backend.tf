# --------------------------------------------------
# Terraform state
#
# Local state by default, the same as the primary stack, so
# `terraform init` followed by `terraform apply` works with no
# prior setup. The state bucket the bootstrap stack creates
# lives in Mumbai and holds both states under different keys.
#
# To move to the S3 backend:
#
#   1. uncomment the block below and fill in the bucket name
#      from the bootstrap output
#   2. terraform init -migrate-state
# --------------------------------------------------

# terraform {
#   backend "s3" {
#     bucket       = "shopease-tfstate-<ACCOUNT_ID>-ap-south-1"
#     key          = "dr/terraform.tfstate"
#     region       = "ap-south-1"
#     encrypt      = true
#     use_lockfile = true
#   }
# }
