terraform {
  required_version = ">= 1.11.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Partial config: bucket, key, region, use_lockfile come from backend.hcl (gitignored).
  #   terraform init -backend-config=backend.hcl
  backend "s3" {}
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project    = var.project
      Stack      = "foundation"
      ManagedBy  = "terraform"
      created_by = var.name_prefix
    }
  }
}

data "aws_caller_identity" "current" {}
