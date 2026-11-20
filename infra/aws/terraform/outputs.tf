output "raw_bucket_name" {
  value = aws_s3_bucket.raw.bucket
}

output "lambda_function_name" {
  value = aws_lambda_function.ingest.function_name
}

output "lambda_function_arn" {
  value = aws_lambda_function.ingest.arn
}

output "schedule_name" {
  value = aws_scheduler_schedule.ingest_every_minute.name
}

output "databricks_uc_role_arn" {
  value = aws_iam_role.databricks_uc.arn
}
