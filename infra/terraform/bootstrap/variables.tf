variable "name_prefix" {
  description = "My IAM username. The sandbox account only lets me use S3 buckets named <username>-*, and the account is shared, so every name starts with it. Set in terraform.tfvars (gitignored)."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,30}$", var.name_prefix))
    error_message = "Use the lowercase IAM username (letters, digits, hyphens)."
  }
}

variable "project" {
  description = "Prefix for resource names."
  type        = string
  default     = "olist"
}

variable "region" {
  description = "AWS region for the state bucket. Use the same region as the foundation stack."
  type        = string
  default     = "us-east-1" # the sandbox account denies every other region
}
