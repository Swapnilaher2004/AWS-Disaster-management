
provider "aws" {
  region = var.dr_region

  default_tags {
    tags = {
      Project     = "ShopEase"
      Environment = "DR"
      ManagedBy   = "Terraform"
    }
  }
}

provider "aws" {
  alias  = "primary"
  region = var.primary_region
}
