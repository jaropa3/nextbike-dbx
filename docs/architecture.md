# Architektura

Przepływ: Lambda (`infra/aws/lambda/`, co minutę, EventBridge Scheduler) → S3 `nextbike-duckdb-raw-<account>/ingest_date=/ingest_hour=/`
→ `scripts/pull_from_s3.py` → `data/raw/pending/` → `src/main.py load` → DuckDB `raw_nextbike` → dbt (staging → intermediate → marts + SCD2 `dim_station`) → Streamlit.

Gałąź Databricks: S3 raw bucket ← external location `nextbike_raw_landing` (storage credential = IAM `databricks_unity_catalog_role`)
→ job `nextbike_hourly_loader` (SQL MERGE do `workspace.nextbike.raw_nextbike`, co godzinę)
→ job `nextbike_daily_dbt` (01:00 Europe/Warsaw: `dbt source freshness` → `dbt build`, kod z gita przez `git_source`).

## Infrastruktura (IaC) — dwa stacki Terraform, lokalny state
- `infra/aws/` — tylko ingest: bucket raw, Lambda + rola, scheduler. Apply jako pierwszy.
- `infra/databricks/` — providery databricks + aws:
  - `storage.tf`: rola IAM (trust: UC master role + self-assume, ExternalId z credentiala) + storage credential + external location,
  - `jobs.tf`: zapytania loadera i backfillu (`sql/*.sql` jako szablony `templatefile()`) + job godzinowy + job dbt,
  - `imports.tf`: jednorazowe przejęcie zasobów wyklikanych w UI (do usunięcia po pierwszym apply).
- Ręczny backfill: zapisane query `nextbike_backfill_raw` (patrz runbook).
- Tagi AWS przez `default_tags` w providerze (oba stacki), nie per zasób.
