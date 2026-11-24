locals {
  # Values rendered into sql/*.sql - the SQL files carry no account- or env-specific names.
  sql_vars = {
    raw_table       = "${var.catalog}.${var.schema}.raw_nextbike"
    raw_bucket_name = var.raw_bucket_name
  }
}

resource "databricks_query" "nextbike_loader" {
  display_name = "nextbike_json_to_raw_loader"
  warehouse_id = var.warehouse_id
  catalog      = var.catalog
  schema       = "default"

  query_text = templatefile("${path.module}/sql/merge_raw_nextbike.sql", local.sql_vars)

  parameter {
    name  = "schema"
    title = "schema"
    text_value {
      value = var.raw_nextbike_json_schema
    }
  }

  # Deliberately no default - a manual "Run" in the SQL Editor must force a conscious
  # timestamp choice, not silently replay an old value. The scheduled job overrides it
  # via sql_task.parameters below.
  parameter {
    name  = "trigger_ts"
    title = "trigger_ts"
    text_value {
      value = ""
    }
  }
}

# Not scheduled - run by hand per missing day (docs/runbook.md). Kept as a saved query so
# the operator never edits the one the hourly job is wired to.
resource "databricks_query" "nextbike_backfill" {
  display_name = "nextbike_backfill_raw"
  warehouse_id = var.warehouse_id
  catalog      = var.catalog
  schema       = "default"

  query_text = templatefile("${path.module}/sql/backfill_raw_nextbike.sql", local.sql_vars)

  parameter {
    name  = "schema"
    title = "schema"
    text_value {
      value = var.raw_nextbike_json_schema
    }
  }

  # Empty on purpose - the operator must type the day being backfilled ('YYYY-MM-DD').
  parameter {
    name  = "backfill_date"
    title = "backfill_date"
    text_value {
      value = ""
    }
  }
}

resource "databricks_job" "nextbike_hourly_loader" {
  name = "nextbike_hourly_loader"

  # Runs share the target table's state (MERGE) - two concurrent runs on overlapping
  # time windows could race. Same reason as max_active_runs=1 in Airflow.
  max_concurrent_runs = 1
  performance_target  = "PERFORMANCE_OPTIMIZED"

  # Dynamic value references are only accepted as a job-parameter default - a
  # sql_task.parameters value pointing at {{job.trigger.time...}} directly fails
  # with "Unknown parameters". Tasks reference this via {{job.parameters.trigger_ts}}.
  parameter {
    name    = "trigger_ts"
    default = "{{job.trigger.time.iso_datetime}}"
  }

  queue {
    enabled = true
  }

  # A silently failing loader means dbt keeps building on stale raw data - alert on it.
  email_notifications {
    on_failure = var.alert_emails
  }

  task {
    task_key = "nextbike_loader"

    # Safe to retry: the MERGE is insert-only on hash_payload, so a re-run inserts 0 rows
    # for files that already landed.
    max_retries               = 1
    min_retry_interval_millis = 300000
    retry_on_timeout          = true

    sql_task {
      warehouse_id = var.warehouse_id
      query {
        query_id = databricks_query.nextbike_loader.id
      }
      parameters = {
        trigger_ts = "{{job.parameters.trigger_ts}}"
      }
    }
  }

  trigger {
    pause_status = "UNPAUSED"
    periodic {
      interval = 1
      unit     = "HOURS"
    }
  }
}

resource "databricks_job" "nextbike_daily_dbt" {
  name                = "nextbike_daily_dbt"
  max_concurrent_runs = 1
  performance_target  = "STANDARD"

  # dbt code is checked out from git on every run - the job always runs what is merged
  # on the branch, never a stale copy uploaded to the workspace.
  git_source {
    url      = var.dbt_git_url
    provider = "gitHub"
    branch   = var.dbt_git_branch
  }

  # 01:30:00 Warsaw time - after the hourly loader has landed the last hour of the day.
  schedule {
    quartz_cron_expression = "0 30 1 * * ?"
    timezone_id            = "Europe/Warsaw"
    pause_status           = "UNPAUSED"
  }

  queue {
    enabled = true
  }

  email_notifications {
    on_failure = var.alert_emails
  }

  environment {
    environment_key = "dbt-default"
    spec {
      dependencies        = ["dbt-databricks==1.10.9"]
      environment_version = "6"
    }
  }

  # Tasks listed alphabetically by task_key - the provider keeps them sorted that way,
  # so any other order shows up as a phantom diff on every plan. Run order comes from
  # depends_on, not from position in this file.
  task {
    task_key        = "dbt_build"
    environment_key = "dbt-default"

    depends_on {
      task_key = "dbt_freshness_check"
    }

    dbt_task {
      source            = "GIT"
      project_directory = "dbt_project"
      commands          = ["dbt deps", "dbt build"]
      catalog           = var.catalog
      schema            = var.schema
      warehouse_id      = var.warehouse_id
    }
  }

  # Freshness first (see depends_on above): stale raw data fails the run before marts are built.
  task {
    task_key        = "dbt_freshness_check"
    environment_key = "dbt-default"

    dbt_task {
      source            = "GIT"
      project_directory = "dbt_project"
      commands          = ["dbt deps", "dbt source freshness"]
      catalog           = var.catalog
      schema            = var.schema
      warehouse_id      = var.warehouse_id
    }
  }
}
