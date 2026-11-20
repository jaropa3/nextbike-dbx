# --- Landing zone bucket (S3 equivalent of data/raw/pending locally) -------------

resource "aws_s3_bucket" "raw" {
  bucket = "${var.project_name}-raw-${data.aws_caller_identity.current.account_id}"

  tags = {
    Environment = "dev"
    Owner       = "jarek"
    Project     = var.project_name
  }
}

resource "aws_s3_bucket_public_access_block" "raw" {
  bucket = aws_s3_bucket.raw.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "raw" {
  bucket = aws_s3_bucket.raw.id

  rule {
    id     = "abort-incomplete-multipart-upload"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# --- Lambda execution role ---------------------------------------------------

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lambda_exec" {
  name               = "${var.project_name}-ingest-lambda-exec"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy_attachment" "lambda_basic_execution" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Scoped to this one bucket's objects - not Resource: "*".
data "aws_iam_policy_document" "lambda_s3_put" {
  statement {
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.raw.arn}/*"]
  }
}

resource "aws_iam_role_policy" "lambda_s3_put" {
  name   = "${var.project_name}-ingest-s3-put"
  role   = aws_iam_role.lambda_exec.id
  policy = data.aws_iam_policy_document.lambda_s3_put.json
}

# --- Lambda function ----------------------------------------------------------

resource "aws_lambda_function" "ingest" {
  function_name    = "${var.project_name}-ingest"
  role             = aws_iam_role.lambda_exec.arn
  handler          = "lambda_handler.handler"
  runtime          = "python3.14"
  timeout          = 30
  filename         = var.lambda_zip_path
  source_code_hash = filebase64sha256(var.lambda_zip_path)

  environment {
    variables = {
      NEXTBIKE_API_URL        = var.nextbike_api_url
      REQUEST_TIMEOUT_SECONDS = tostring(var.request_timeout_seconds)
      RAW_BUCKET_NAME         = aws_s3_bucket.raw.bucket
    }
  }

  tags = {
    Environment = "dev"
    Owner       = "jarek"
    Project     = var.project_name
  }
}

# Retention set explicitly - default "never expire" is a silently growing bill.
resource "aws_cloudwatch_log_group" "ingest" {
  name              = "/aws/lambda/${aws_lambda_function.ingest.function_name}"
  retention_in_days = 14
}

# --- EventBridge Scheduler: invoke the Lambda every minute -------------------

data "aws_iam_policy_document" "scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "scheduler_invoke" {
  name               = "${var.project_name}-ingest-scheduler-invoke"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json
}

data "aws_iam_policy_document" "scheduler_invoke_lambda" {
  statement {
    actions   = ["lambda:InvokeFunction"]
    resources = [aws_lambda_function.ingest.arn]
  }
}

resource "aws_iam_role_policy" "scheduler_invoke_lambda" {
  name   = "${var.project_name}-ingest-invoke"
  role   = aws_iam_role.scheduler_invoke.id
  policy = data.aws_iam_policy_document.scheduler_invoke_lambda.json
}

resource "aws_scheduler_schedule" "ingest_every_minute" {
  name       = "${var.project_name}-ingest-every-minute"
  group_name = "default"

  flexible_time_window {
    mode = "OFF"
  }

  schedule_expression = "rate(1 minute)"

  target {
    arn      = aws_lambda_function.ingest.arn
    role_arn = aws_iam_role.scheduler_invoke.arn
  }
}

# --- Databricks Unity Catalog storage credential role ------------------------
# Created in the console first (Databricks "storage credential" wizard), then
# brought under Terraform via the import blocks below.

locals {
  databricks_uc_role_name = "databricks_unity_catalog_role"
}

data "aws_iam_policy_document" "databricks_uc_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type = "AWS"
      # Self-reference is required by Databricks ("self-assuming role"). Built from
      # the name, not aws_iam_role.databricks_uc.arn, to avoid a dependency cycle.
      identifiers = [
        "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${local.databricks_uc_role_name}",
        var.databricks_uc_master_role_arn,
      ]
    }
    # External ID guards against the confused-deputy problem: only our Databricks
    # account can make the UC master role assume this one.
    condition {
      test     = "StringEquals"
      variable = "sts:ExternalId"
      values   = [var.databricks_external_id]
    }
  }
}

resource "aws_iam_role" "databricks_uc" {
  name               = local.databricks_uc_role_name
  description        = "Allows S3 to call AWS services on your behalf."
  assume_role_policy = data.aws_iam_policy_document.databricks_uc_assume.json
}

# Scoped to the raw bucket only - not Resource: "*".
data "aws_iam_policy_document" "databricks_uc" {
  statement {
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
      "s3:ListBucket",
      "s3:GetBucketLocation",
      "s3:ListBucketMultipartUploads",
      "s3:ListMultipartUploadParts",
      "s3:AbortMultipartUpload",
    ]
    resources = [
      "${aws_s3_bucket.raw.arn}/*",
      aws_s3_bucket.raw.arn,
    ]
  }

  statement {
    actions   = ["sts:AssumeRole"]
    resources = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${local.databricks_uc_role_name}"]
  }
}

resource "aws_iam_role_policy" "databricks_uc" {
  name   = "databricks_unity_catalog_policy"
  role   = aws_iam_role.databricks_uc.id
  policy = data.aws_iam_policy_document.databricks_uc.json
}

# One-off: adopt the console-created resources into state. Safe to delete after
# the first successful apply (import blocks are no-ops once the address is in state).
import {
  to = aws_iam_role.databricks_uc
  id = "databricks_unity_catalog_role"
}

import {
  to = aws_iam_role_policy.databricks_uc
  id = "databricks_unity_catalog_role:databricks_unity_catalog_policy"
}
