# NOTE (nie zweryfikowane empirycznie, w przeciwieństwie do reszty tej sesji - sprawdź
# przed `terraform apply`): dokładna nazwa zasobu i nazwy nested blocków dla "saved query"
# różniły się między wersjami providera databricks/databricks (starsze: databricks_sql_query,
# nowsze: databricks_query). Potwierdź to w registry.terraform.io dla wersji z providers.tf
# zanim uznasz ten resource za gotowy do apply.
resource "databricks_query" "nextbike_loader" {
  display_name = "nextbike_json_to_raw_loader"
  warehouse_id = var.warehouse_id
  catalog      = "workspace"
  schema       = "default"

  query_text = file("${path.module}/sql/merge_raw_nextbike.sql")

  parameter {
    name = "schema"
    text {
      value = var.raw_nextbike_json_schema
    }
  }

  # Celowo bez wartości domyślnej - ręczne "Run" w SQL Editorze ma wymusić świadomy
  # wybór timestampu, nie cichy replay starej wartości. Zaplanowany Job nadpisuje to
  # przez sql_task.parameters poniżej.
  parameter {
    name = "trigger_ts"
    text {
      value = ""
    }
  }
}

resource "databricks_job" "nextbike_hourly_loader" {
  name = "nextbike_hourly_loader"

  # Runy dzielą stan docelowej tabeli (MERGE) - dwa równoległe runy na zachodzących się
  # oknach czasu mogłyby się prześcigać. Ten sam powód, co max_active_runs=1 w Airflow.
  max_concurrent_runs = 1

  # Dynamic value references are only accepted as a job-parameter default - a
  # sql_task.parameters value pointing at {{job.trigger.time...}} directly fails
  # with "Unknown parameters". Tasks reference this via {{job.parameters.trigger_ts}}.
  parameter {
    name    = "trigger_ts"
    default = "{{job.trigger.time.iso_datetime}}"
  }

  task {
    task_key = "nextbike_loader"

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
    # Odpauzuj ręcznie dopiero po sprawdzeniu pierwszego ręcznego runu (Run Now) -
    # ten sam ostrożny krok, który zastosowaliśmy ręcznie w UI przed pierwszym apply.
    pause_status = "PAUSED"
    periodic {
      interval = 1
      unit     = "HOURS"
    }
  }
}
