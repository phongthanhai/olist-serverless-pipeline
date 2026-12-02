locals {
  account_id = data.aws_caller_identity.current.account_id

  # The account is shared, so every name in a shared namespace (buckets, Glue databases,
  # IAM roles, the workgroup) starts with my username: <username>-olist-..., <username>_olist_bronze.
  prefix    = "${var.name_prefix}-${var.project}"
  db_prefix = replace(local.prefix, "-", "_") # Glue database names can't contain hyphens for Athena

  # One bucket per purpose, so protection and lifecycle rules stay bucket-wide:
  #   raw            simulator drops CSVs; versioned, deletes denied (raw is immutable)
  #   lake           Iceberg warehouse: bronze/, silver/, gold/, audit/
  #   athena-results query results, expire after a few days
  #   artifacts      Glue scripts, Glue temp, Lambda packages, simulator state
  bucket_names = toset(["raw", "lake", "athena-results", "artifacts"])

  # Versioning only where an overwrite must be recoverable. Not on lake: Iceberg keeps its
  # own snapshots, and S3 versions would keep files that snapshot expiry meant to delete.
  versioned_buckets = toset(["raw", "artifacts"])

  layers = toset(["bronze", "silver", "gold", "audit"])

  # Contracts keep logical names (silver.orders); jobs get the real database name as a parameter.
  database = { for l in local.layers : l => "${local.db_prefix}_${l}" }

  bucket     = { for k, b in aws_s3_bucket.this : k => b.bucket }
  bucket_arn = { for k, b in aws_s3_bucket.this : k => b.arn }
}
