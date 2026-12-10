variable "warehouse_id" {
  description = "Existing SQL Warehouse ID the loader query and the daily job run on"
  type        = string
}

variable "raw_bucket_name" {
  description = "Landing-zone bucket created by infra/aws (terraform -chdir=../aws output -raw raw_bucket_name)"
  type        = string
}

variable "catalog" {
  description = "Unity Catalog catalog holding raw_nextbike and the dbt models."
  type        = string
  default     = "workspace"
}

variable "schema" {
  description = "Schema holding raw_nextbike and the dbt models."
  type        = string
  default     = "nextbike"
}

# Must match payload.network.id that the Lambda writes into the S3 key (network=<id>/...).
# Switch back to "veturilo-nextbike-warsaw" when Veturilo's season starts in March.
variable "network_id" {
  description = "citybik.es network id - the network=<id>/ prefix the loader reads from S3."
  type        = string
  default     = "metrorower"
}

variable "project_name" {
  description = "Short project slug used to tag AWS resources (same value as infra/aws)."
  type        = string
  default     = "nextbike-duckdb"
}

variable "aws_region" {
  description = "AWS region of the raw bucket."
  type        = string
  default     = "eu-central-1"
}

variable "dbt_git_url" {
  description = "Git repo the dbt job checks out (dbt_project/ inside it)."
  type        = string
  default     = "https://github.com/jaropa3/nextbike-dbx"
}

variable "dbt_git_branch" {
  description = "Branch the dbt job runs from."
  type        = string
  default     = "main"
}

# One literal struct schema shared by the loader query and the manual backfill - kept
# here, not duplicated in jobs.tf, so there is exactly one place to update if the
# citybik.es response shape ever changes (Single Source of Truth, see CLAUDE.md).
variable "raw_nextbike_json_schema" {
  description = "Static from_json() schema for one citybik.es network snapshot"
  type        = string
  default     = "struct<network:struct<id:string,name:string,location:struct<latitude:double,longitude:double,city:string,country:string>,href:string,company:array<string>,system:string,stations:array<struct<id:string,name:string,latitude:double,longitude:double,timestamp:string,free_bikes:bigint,empty_slots:bigint,extra:struct<uid:string,number:string,slots:bigint,bike_uids:array<string>,virtual:boolean>>>>>"
}

variable "alert_emails" {
  description = "Who gets an email when the daily job fails. Kept in tfvars, not in code (personal data)."
  type        = list(string)
  default     = []
}
