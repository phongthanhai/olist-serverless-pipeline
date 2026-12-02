# Offline checks of the foundation stack: `terraform test` from infra/terraform/foundation.
# The AWS provider is mocked, so nothing is created and no credentials are needed.
# Each run asserts one property I care about (privacy, immutability, least privilege, cost guards).

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "000000000000"
    }
  }
}

variables {
  name_prefix = "tester"
}

run "buckets_are_private_and_tls_only" {
  command = apply

  assert {
    condition     = alltrue([for b in aws_s3_bucket.this : startswith(b.bucket, "tester-olist-")])
    error_message = "Bucket names must start with <username>- (the sandbox denies any other bucket)."
  }

  assert {
    condition     = length(aws_s3_bucket.this) == 4
    error_message = "Expected exactly 4 buckets: raw, lake, athena-results, artifacts."
  }

  assert {
    condition = alltrue([
      for b in aws_s3_bucket_public_access_block.this :
      b.block_public_acls && b.block_public_policy && b.ignore_public_acls && b.restrict_public_buckets
    ])
    error_message = "Every bucket must block all public access."
  }

  assert {
    condition = alltrue([
      for p in aws_s3_bucket_policy.this : anytrue([
        for s in jsondecode(p.policy).Statement :
        s.Effect == "Deny" && try(s.Condition.Bool["aws:SecureTransport"], "") == "false"
      ])
    ])
    error_message = "Every bucket policy must deny non-TLS requests."
  }
}

run "raw_is_immutable" {
  command = apply

  assert {
    condition     = aws_s3_bucket_versioning.this["raw"].versioning_configuration[0].status == "Enabled"
    error_message = "Raw must be versioned so an overwrite keeps the previous copy."
  }

  assert {
    condition = anytrue([
      for s in jsondecode(aws_s3_bucket_policy.this["raw"].policy).Statement :
      s.Effect == "Deny" && contains(flatten([s.Action]), "s3:DeleteObject") && contains(flatten([s.Action]), "s3:DeleteObjectVersion")
    ])
    error_message = "Raw bucket policy must deny deleting objects and object versions."
  }

  assert {
    condition     = !contains(keys(aws_s3_bucket_versioning.this), "lake")
    error_message = "Lake must not be versioned: Iceberg snapshots handle history."
  }
}

run "glue_role_is_least_privilege" {
  command = apply

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_role_policy.glue_job.policy).Statement :
      alltrue([for a in flatten([s.Action]) : !endswith(a, ":*") && a != "*"])
    ])
    error_message = "Glue policy must not use wildcard actions."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_role_policy.glue_job.policy).Statement :
      !contains(flatten([s.Resource]), "*") || can(s.Condition)
    ])
    error_message = "A Resource of \"*\" is only allowed with a Condition."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_role_policy.glue_job.policy).Statement :
      alltrue([for a in flatten([s.Action]) : !contains(["s3:PutObject", "s3:DeleteObject"], a)]) ||
      alltrue([for r in flatten([s.Resource]) : !startswith(r, aws_s3_bucket.this["raw"].arn)])
    ])
    error_message = "Glue must not be able to write or delete in raw."
  }

  assert {
    condition     = jsondecode(aws_iam_role.glue_job.assume_role_policy).Statement[0].Principal.Service == "glue.amazonaws.com"
    error_message = "Only the Glue service may assume the Glue role."
  }
}

run "step_functions_role_has_no_permissions_yet" {
  command = apply

  assert {
    condition     = jsondecode(aws_iam_role.step_functions.assume_role_policy).Statement[0].Principal.Service == "states.amazonaws.com"
    error_message = "Only Step Functions may assume its role."
  }
}

run "catalog_has_the_four_layers" {
  command = apply

  assert {
    condition     = toset([for d in aws_glue_catalog_database.this : d.name]) == toset(["tester_olist_bronze", "tester_olist_silver", "tester_olist_gold", "tester_olist_audit"])
    error_message = "Expected one Glue database per layer, prefixed with the username."
  }

  assert {
    condition = alltrue([
      for k, d in aws_glue_catalog_database.this :
      d.location_uri == "s3://${aws_s3_bucket.this["lake"].bucket}/${k}/"
    ])
    error_message = "Each database must point at its own prefix in the lake bucket."
  }
}

run "athena_workgroup_guards_cost" {
  command = apply

  assert {
    condition     = aws_athena_workgroup.this.configuration[0].enforce_workgroup_configuration
    error_message = "Workgroup settings must be enforced."
  }

  assert {
    condition     = aws_athena_workgroup.this.configuration[0].bytes_scanned_cutoff_per_query >= 10485760
    error_message = "Scan cap must be set (Athena's minimum is 10 MB)."
  }

  assert {
    condition     = aws_athena_workgroup.this.configuration[0].engine_version[0].selected_engine_version == "Athena engine version 3"
    error_message = "Engine v3 is needed for Iceberg MERGE."
  }
}

run "everything_stays_in_us_east_1" {
  command = plan

  assert {
    condition     = var.region == "us-east-1"
    error_message = "The sandbox account denies every region except us-east-1."
  }
}

run "username_prefix_is_required_and_lowercase" {
  command = plan

  variables {
    name_prefix = "PhongTH35"
  }

  expect_failures = [var.name_prefix]
}
