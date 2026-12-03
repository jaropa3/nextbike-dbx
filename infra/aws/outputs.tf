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

output "alerts_topic_arn" {
  value = aws_sns_topic.alerts.arn
}

output "source_stale_alarm_name" {
  value = aws_cloudwatch_metric_alarm.source_stale.alarm_name
}
