
provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "ShopEase"
      Environment = "Primary"
      ManagedBy   = "Terraform"
    }
  }
}
