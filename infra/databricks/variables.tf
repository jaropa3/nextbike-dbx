variable "databricks_host" {
  description = "Workspace URL, e.g. https://dbc-xxxxxxxx.cloud.databricks.com"
  type        = string
}

variable "databricks_token" {
  description = "Personal access token. Inject via TF_VAR_databricks_token, never hardcode."
  type        = string
  sensitive   = true
}

variable "warehouse_id" {
  description = "Existing SQL Warehouse ID the loader query and job run on"
  type        = string
}

# One literal struct schema shared by both query parameters below - kept here, not
# duplicated in job.tf, so there is exactly one place to update if the citybik.es
# response shape ever changes (Single Source of Truth, see CLAUDE.md).
variable "raw_nextbike_json_schema" {
  description = "Static from_json() schema for one citybik.es network snapshot"
  type        = string
  default     = "struct<network:struct<id:string,name:string,location:struct<latitude:double,longitude:double,city:string,country:string>,href:string,company:array<string>,system:string,stations:array<struct<id:string,name:string,latitude:double,longitude:double,timestamp:string,free_bikes:bigint,empty_slots:bigint,extra:struct<uid:string,number:string,slots:bigint,bike_uids:array<string>,virtual:boolean>>>>>"
}
