# Least privilege: each role gets only what today's design needs. The Lambda and
# Step Functions roles start with logging only (or nothing); their permissions are
# added on the day the function or state machine is written (Day 9, Day 22).

locals {
  glue_arn_prefix = "arn:aws:glue:${var.region}:${local.account_id}"
  logs_arn_prefix = "arn:aws:logs:${var.region}:${local.account_id}:log-group"
}

# ---------- Glue jobs (bronze, silver, gold) ----------

resource "aws_iam_role" "glue_job" {
  name        = "${local.prefix}-glue-job"
  description = "Glue PySpark jobs: read raw, read/write the Iceberg lake and the four layer databases."

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "glue.amazonaws.com" }
      Action    = "sts:AssumeRole"
      # Only Glue acting for this account can assume the role (confused-deputy guard).
      Condition = { StringEquals = { "aws:SourceAccount" = local.account_id } }
    }]
  })
}

resource "aws_iam_role_policy" "glue_job" {
  name = "glue-job-access"
  role = aws_iam_role.glue_job.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Listing is bucket-level. Spark and Iceberg list with varying prefixes, so I don't
        # restrict by s3:prefix; listing shows key names, not data.
        Sid      = "ListPipelineBuckets"
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation"]
        Resource = [local.bucket_arn["raw"], local.bucket_arn["lake"], local.bucket_arn["artifacts"]]
      },
      {
        Sid      = "ReadRaw"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = ["${local.bucket_arn["raw"]}/*"]
      },
      {
        # Delete is needed for Iceberg snapshot expiry, orphan cleanup and partition overwrites.
        Sid      = "ReadWriteLake"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload"]
        Resource = [for l in local.layers : "${local.bucket_arn["lake"]}/${l}/*"]
      },
      {
        Sid      = "ReadScripts"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = ["${local.bucket_arn["artifacts"]}/glue/scripts/*"]
      },
      {
        Sid      = "ReadWriteGlueTemp"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload"]
        Resource = ["${local.bucket_arn["artifacts"]}/glue/temp/*"]
      },
      {
        Sid    = "CatalogLayerDatabases"
        Effect = "Allow"
        Action = [
          "glue:GetDatabase", "glue:GetDatabases",
          "glue:GetTable", "glue:GetTables", "glue:CreateTable", "glue:UpdateTable", "glue:DeleteTable",
          "glue:GetPartition", "glue:GetPartitions", "glue:BatchGetPartition",
          "glue:CreatePartition", "glue:BatchCreatePartition", "glue:UpdatePartition",
          "glue:DeletePartition", "glue:BatchDeletePartition",
        ]
        Resource = concat(
          ["${local.glue_arn_prefix}:catalog"],
          [for l in local.layers : "${local.glue_arn_prefix}:database/${local.database[l]}"],
          [for l in local.layers : "${local.glue_arn_prefix}:table/${local.database[l]}/*"],
        )
      },
      {
        Sid      = "WriteGlueLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = ["${local.logs_arn_prefix}:/aws-glue/*"]
      },
      {
        # PutMetricData has no resource-level permissions, so Resource must be "*";
        # the namespace condition limits it to Glue's own job metrics.
        Sid       = "PublishGlueMetrics"
        Effect    = "Allow"
        Action    = ["cloudwatch:PutMetricData"]
        Resource  = "*"
        Condition = { StringEquals = { "cloudwatch:namespace" = "Glue" } }
      },
    ]
  })
}

# ---------- Lambda (simulator, Day 9) ----------

resource "aws_iam_role" "lambda_simulator" {
  name        = "${local.prefix}-lambda-simulator"
  description = "Simulator Lambda. Only logging for now; S3 and audit access are added on Day 9."

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "lambda_simulator_logs" {
  name = "write-own-logs"
  role = aws_iam_role.lambda_simulator.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "WriteSimulatorLogs"
      Effect   = "Allow"
      Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = ["${local.logs_arn_prefix}:/aws/lambda/${local.prefix}-*"]
    }]
  })
}

# ---------- Step Functions (orchestration, Day 22) ----------

# Trust only, no permissions yet. Which Glue jobs it starts and which topic it publishes to
# don't exist yet, so any policy written today would be a guess (or a wildcard).
resource "aws_iam_role" "step_functions" {
  name        = "${local.prefix}-step-functions"
  description = "Pipeline state machine. Permissions are added on Day 22."

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "states.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = { StringEquals = { "aws:SourceAccount" = local.account_id } }
    }]
  })
}
