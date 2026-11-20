terraform {
  required_providers {
    databricks = {
      source  = "databricks/databricks"
      version = "~> 1.58"
    }
  }
}

# host/token come from TF_VAR_databricks_host / TF_VAR_databricks_token env vars
# (never commit a token - same rule as .env for the Python side of this project).
provider "databricks" {
  host  = var.databricks_host
  token = var.databricks_token
}
