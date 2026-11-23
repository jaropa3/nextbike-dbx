terraform {
  required_version = ">= 1.5"

  required_providers {
    databricks = {
      source  = "databricks/databricks"
      version = "~> 1.145"
    }
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

# No host/token here - both come from Databricks unified auth: ~/.databrickscfg [DEFAULT]
# locally, DATABRICKS_HOST + DATABRICKS_CLIENT_ID/SECRET env vars in CI. An explicit
# host in this block stopped the DEFAULT profile from being picked up (provider 1.145).
provider "databricks" {}

# This stack owns the AWS side of Databricks access too (IAM role for the storage
# credential): grouped by lifecycle, not by cloud vendor - drop Databricks, drop the role.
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
