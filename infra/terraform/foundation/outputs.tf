output "raw_bucket" {
  value = local.bucket["raw"]
}

output "lake_bucket" {
  value = local.bucket["lake"]
}

output "athena_results_bucket" {
  value = local.bucket["athena-results"]
}

output "artifacts_bucket" {
  value = local.bucket["artifacts"]
}

output "glue_databases" {
  description = "Logical layer -> real Glue database name. Jobs take these as parameters."
  value       = { for l, d in aws_glue_catalog_database.this : l => d.name }
}

output "audit_database" {
  value = aws_glue_catalog_database.this["audit"].name
}

output "athena_workgroup" {
  value = aws_athena_workgroup.this.name
}

output "glue_job_role_arn" {
  value = aws_iam_role.glue_job.arn
}

output "lambda_simulator_role_arn" {
  value = aws_iam_role.lambda_simulator.arn
}

output "step_functions_role_arn" {
  value = aws_iam_role.step_functions.arn
}
