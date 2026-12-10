locals {
  # Values rendered into sql/*.sql - the SQL files carry no account- or env-specific names.
  sql_vars = {
    raw_table       = "${var.catalog}.${var.schema}.raw_nextbike"
    raw_bucket_name = var.raw_bucket_name
    network_id      = var.network_id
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
# the operator never edits the one the daily job is wired to.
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

# One job for load -> build -> completeness test: the order is enforced by depends_on, not by two
# schedules that only happen to line up.
resource "databricks_job" "nextbike_daily_dbt" {
  name = "nextbike_daily_dbt"

  # Runs share the state of raw_nextbike and the dbt tables (MERGE) - two concurrent runs
  # could race. Same reason as max_active_runs=1 in Airflow.
  max_concurrent_runs = 1
  performance_target  = "STANDARD"

  # Dynamic value references are only accepted as a job-parameter default - a
  # sql_task.parameters value pointing at {{job.trigger.time...}} directly fails
  # with "Unknown parameters". Tasks reference this via {{job.parameters.trigger_ts}}.
  parameter {
    name    = "trigger_ts"
    default = "{{job.trigger.time.iso_datetime}}"
  }

  # dbt code is checked out from git on every run - the job always runs what is merged
  # on the branch, never a stale copy uploaded to the workspace.
  git_source {
    url      = var.dbt_git_url
    provider = "gitHub"
    branch   = var.dbt_git_branch
  }

  # UTC like the data: runs 30 min after the UTC day closes, all year round. In Europe/Warsaw the
  # same clock time would drift to 23:30 UTC in summer and cut the day short.
  # Local time: 01:30 in winter, 02:30 in summer.
  schedule {
    quartz_cron_expression = "0 30 0 * * ?"
    timezone_id            = "UTC"
    # Pause whenever the network in var.network_id stops updating (e.g. Veturilo's Dec-Feb
    # break): no new snapshots means every run fails the completeness test and emails.
    pause_status = "UNPAUSED"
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
      # Same versions as uv.lock - bump both together. dbt-core is pinned explicitly because
      # dbt-databricks only sets a range, so the job would silently pick up every new release.
      dependencies        = ["dbt-core==1.12.6", "dbt-databricks==1.10.9"]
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
      task_key = "nextbike_loader"
    }

    dbt_task {
      source            = "GIT"
      project_directory = "dbt_project"

      # The completeness test runs last and on its own: inside `dbt build` its failure would skip
      # stg_veturilo and every mart below it. This way the marts are refreshed first, and a thin
      # day still fails the run and sends the email.
      commands = [
        "dbt deps",
        "dbt build --exclude assert_raw_nextbike_previous_day_complete",
        "dbt test --select assert_raw_nextbike_previous_day_complete",
      ]
      catalog      = var.catalog
      schema       = var.schema
      warehouse_id = var.warehouse_id
    }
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
}
