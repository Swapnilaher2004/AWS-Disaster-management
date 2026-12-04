terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"

      # Route 53 health check metrics are published only in
      # us-east-1, so the alarms that watch them must be
      # created there no matter which region the stack runs in.
      configuration_aliases = [
        aws.us_east_1
      ]
    }
  }
}
