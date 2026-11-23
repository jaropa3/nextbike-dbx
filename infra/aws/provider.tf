terraform {
  required_version = ">= 1.5"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # No backend block -> local ./terraform.tfstate on disk. Deliberate for this
  # solo learning project (see README "Decisions & trade-offs"): a remote S3
  # backend + state locking only pays off once a second person or CI applies
  # against the same state, which doesn't happen here yet.
}

provider "aws" {
  region = var.aws_region
  # Applied to every AWS resource in this stack - no per-resource tag blocks to forget.
  default_tags {
    tags = {
      Environment = "dev"
      Owner       = "jarek"
      Project     = var.project_name
    }
  }
}

data "aws_caller_identity" "current" {}
