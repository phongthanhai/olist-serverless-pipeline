terraform {
  # 1.11+ for S3 native state locking (use_lockfile) in the foundation backend.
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

  # No backend block: this stack's own state stays local (gitignored).
  # It only holds one bucket; if the file is lost, `terraform import` brings it back.
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project    = var.project
      Stack      = "bootstrap"
      ManagedBy  = "terraform"
      created_by = var.name_prefix
    }
  }
}
