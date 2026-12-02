output "state_bucket" {
  description = "Bucket that holds the remote state of the other stacks."
  value       = aws_s3_bucket.tfstate.bucket
}

output "backend_hcl" {
  description = "Paste into infra/terraform/foundation/backend.hcl (gitignored)."
  value       = <<-EOT
    bucket       = "${aws_s3_bucket.tfstate.bucket}"
    key          = "foundation/terraform.tfstate"
    region       = "${var.region}"
    use_lockfile = true
    encrypt      = true
  EOT
}
