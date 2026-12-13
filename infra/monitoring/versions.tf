terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # bucket and region come from ../backend.hcl.
  backend "s3" {
    key          = "exitnode/monitoring.tfstate"
    use_lockfile = true
    encrypt      = true
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = "exitnode"
      ManagedBy = "opentofu"
      Stack     = "monitoring"
    }
  }
}
