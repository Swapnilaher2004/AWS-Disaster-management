# --------------------------------------------------
# Terraform state
#
# Local state is the default so that `terraform init` followed
# by `terraform apply` works with no prior setup.
#
# To move to the encrypted, versioned S3 backend that the
# bootstrap stack creates:
#
#   1. cd ../../bootstrap && terraform init && terraform apply
#   2. note the terraform_state_bucket_name output
#   3. uncomment the block below and fill in the bucket name
#   4. terraform init -migrate-state
#
# use_lockfile replaces the old DynamoDB lock table: Terraform
# 1.10 and later lock state with a conditional write in S3
# itself, so there is no second resource to pay for or forget.
# --------------------------------------------------

# terraform {
#   backend "s3" {
#     bucket       = "shopease-tfstate-<ACCOUNT_ID>-ap-south-1"
#     key          = "primary/terraform.tfstate"
#     region       = "ap-south-1"
#     encrypt      = true
#     use_lockfile = true
#   }
# }
