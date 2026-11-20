# Architektura

Przepływ: Lambda (`infra/aws/lambda/`, co minutę, EventBridge Scheduler) → S3 `nextbike-duckdb-raw-<account>/ingest_date=/ingest_hour=/`
→ `scripts/pull_from_s3.py` → `data/raw/pending/` → `src/main.py load` → DuckDB `raw_nextbike` → dbt (staging → intermediate → marts + SCD2 `dim_station`) → Streamlit.

Gałąź Databricks: S3 raw bucket ← Unity Catalog storage credential (IAM `databricks_unity_catalog_role`, `infra/aws/terraform`) → job z `infra/databricks/`.

## Infrastruktura (IaC)
- `infra/aws/terraform/` — bucket raw, Lambda + rola, scheduler, rola IAM Databricks UC (trust: UC master role + self-assume, ExternalId; uprawnienia tylko do raw bucketu). Lokalny state.
- `infra/databricks/` — Terraform joba Databricks + SQL (`merge_raw_nextbike.sql`, `backfill_raw_nextbike.sql`).
