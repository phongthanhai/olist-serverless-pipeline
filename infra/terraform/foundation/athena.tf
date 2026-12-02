resource "aws_athena_workgroup" "this" {
  name        = local.prefix
  description = "Olist pipeline queries. Settings are enforced, so a client can't bypass the scan cap or the results location."

  configuration {
    enforce_workgroup_configuration    = true
    publish_cloudwatch_metrics_enabled = true
    bytes_scanned_cutoff_per_query     = var.athena_bytes_scanned_cutoff

    engine_version {
      selected_engine_version = "Athena engine version 3" # Iceberg MERGE needs v3
    }

    result_configuration {
      output_location = "s3://${local.bucket["athena-results"]}/results/"

      encryption_configuration {
        encryption_option = "SSE_S3"
      }
    }
  }
}
