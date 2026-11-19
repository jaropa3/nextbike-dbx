variable "aws_region" {
  description = "AWS region for all resources."
  type        = string
  default     = "eu-central-1"
}

variable "project_name" {
  description = "Short project slug used to name/tag resources."
  type        = string
  default     = "nextbike-duckdb"
}

variable "nextbike_api_url" {
  description = "citybik.es network endpoint the Lambda polls."
  type        = string
  default     = "https://api.citybik.es/v2/networks/veturilo-nextbike-warsaw"
}

variable "request_timeout_seconds" {
  description = "HTTP client timeout (seconds) for the Lambda's call to citybik.es."
  type        = number
  default     = 10
}

variable "lambda_zip_path" {
  description = "Path to the built deployment zip (see package.sh)."
  type        = string
  default     = "../build/ingest_lambda.zip"
}
