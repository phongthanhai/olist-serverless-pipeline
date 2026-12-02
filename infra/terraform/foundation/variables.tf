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
  description = "AWS region for everything in this stack."
  type        = string
  default     = "us-east-1" # the sandbox account denies every other region
}

variable "athena_bytes_scanned_cutoff" {
  description = "Athena cancels any query in the workgroup that scans more than this many bytes (minimum 10 MB)."
  type        = number
  default     = 1073741824 # 1 GiB; the whole Olist dataset is about 120 MB as CSV
}

variable "athena_results_retention_days" {
  description = "Days before Athena query results are deleted."
  type        = number
  default     = 7
}

variable "glue_temp_retention_days" {
  description = "Days before Glue temporary files are deleted."
  type        = number
  default     = 7
}
