output "loader_job_id" {
  value = databricks_job.nextbike_hourly_loader.id
}

output "dbt_job_id" {
  value = databricks_job.nextbike_daily_dbt.id
}

output "query_id" {
  value = databricks_query.nextbike_loader.id
}

output "uc_role_arn" {
  value = aws_iam_role.databricks_uc.arn
}

output "backfill_query_id" {
  value = databricks_query.nextbike_backfill.id
}
