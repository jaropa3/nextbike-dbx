output "job_id" {
  value = databricks_job.nextbike_hourly_loader.id
}

output "query_id" {
  value = databricks_query.nextbike_loader.id
}
