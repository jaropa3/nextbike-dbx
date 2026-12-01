"""One-off migration: copy raw_nextbike from local DuckDB to Databricks, so
dbt can run end-to-end against the `databricks` target (not just `dev`/duckdb).

This is a manual snapshot refresh, not a recurring pipeline stage - the real
ingestion (src/main.py) only ever writes to DuckDB. Re-run by hand whenever the
Databricks copy needs to catch up with local data. Safe to re-run: export always
re-reads the current table, upload overwrites the same Volume path, and the final
load is CREATE OR REPLACE TABLE - a partial/failed previous run never leaves a
half-loaded table behind.

Three stages, each independently callable:
  1. export_to_parquet - DuckDB raw_nextbike -> local Parquet file (atomic write)
  2. upload_to_volume  - Parquet file -> Unity Catalog Volume (Files API)
  3. load_into_table   - CREATE OR REPLACE TABLE ... AS SELECT FROM read_files(volume path)
"""

import logging
from pathlib import Path

import duckdb
from databricks import sql
from databricks.sdk import WorkspaceClient
from databricks.sql.exc import RequestError
from tenacity import (
    before_sleep_log,
    retry,
    retry_if_exception_type,
    stop_after_attempt,
    wait_exponential_jitter,
)

from config import PROJECT_ROOT, DatabricksExportSettings, WarehouseSettings

logger = logging.getLogger(__name__)

EXPORT_PATH = PROJECT_ROOT / "data" / "export" / "raw_nextbike.parquet"

VOLUME_PATH = "/Volumes/workspace/nextbike/raw_landing/raw_nextbike.parquet"
TARGET_TABLE = "workspace.nextbike.raw_nextbike"
SOURCE_TABLE = "raw_nextbike"


def export_to_parquet(
    duckdb_path: Path, export_path: Path, table: str = SOURCE_TABLE
) -> int:
    """Export `table` to Parquet. Atomic write (tmp file + rename) so a crash
    mid-COPY never leaves a half-written file at the real export path."""
    export_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = export_path.with_suffix(".tmp")

    with duckdb.connect(str(duckdb_path), read_only=True) as con:
        (row_count,) = con.execute(f"select count(*) from {table}").fetchone()
        con.execute(f"COPY {table} TO '{tmp_path}' (FORMAT PARQUET)")

    tmp_path.replace(export_path)
    logger.info("export: table=%s rows=%d path=%s", table, row_count, export_path)
    return row_count


def upload_to_volume(local_path: Path, volume_path: str, host: str, token: str) -> None:
    client = WorkspaceClient(host=f"https://{host}", token=token)
    with local_path.open("rb") as f:
        client.files.upload(volume_path, f, overwrite=True)
    logger.info(
        "upload: path=%s size_bytes=%d -> %s",
        local_path,
        local_path.stat().st_size,
        volume_path,
    )


@retry(
    # Serverless SQL warehouse cold-starting from state=STOPPED (auto_stop_mins)
    # can return a transient 400 "Cannot create the resource, please try again
    # later." on OpenSession, which the connector itself treats as non-retryable
    # (gives up after 1 attempt) - retry at this level instead. Whole function is
    # safe to repeat: CREATE OR REPLACE TABLE, no partial-write state (see module
    # docstring).
    retry=retry_if_exception_type(RequestError),
    wait=wait_exponential_jitter(initial=2, max=30),
    stop=stop_after_attempt(5),
    before_sleep=before_sleep_log(logger, logging.WARNING),
    reraise=True,
)
def load_into_table(
    volume_path: str, target_table: str, host: str, http_path: str, token: str
) -> int:
    with (
        sql.connect(
            server_hostname=host, http_path=http_path, access_token=token
        ) as conn,
        conn.cursor() as cur,
    ):
        cur.execute(
            f"""
                CREATE OR REPLACE TABLE {target_table}
                AS SELECT * FROM read_files('{volume_path}', format => 'parquet')
                """
        )
        cur.execute(f"select count(*) from {target_table}")
        (row_count,) = cur.fetchone()
    logger.info("load: table=%s rows=%d", target_table, row_count)
    return row_count


def run() -> None:
    # Validated before any work starts: a missing DATABRICKS_* key fails here, not after the
    # Parquet export has already run.
    settings = DatabricksExportSettings()
    # Same DuckDB file the pipeline loads into (DUCKDB_PATH in .env). PROJECT_ROOT / keeps a
    # relative .env value independent of the cwd; an absolute value replaces PROJECT_ROOT.
    duckdb_path = PROJECT_ROOT / WarehouseSettings().duckdb_path
    # Unwrapped only here, at the edge where the SDK/connector needs the raw string.
    token = settings.databricks_token.get_secret_value()

    export_to_parquet(duckdb_path, EXPORT_PATH)
    upload_to_volume(EXPORT_PATH, VOLUME_PATH, settings.databricks_host, token)
    load_into_table(
        VOLUME_PATH,
        TARGET_TABLE,
        settings.databricks_host,
        settings.databricks_http_path,
        token,
    )


if __name__ == "__main__":
    logging.basicConfig(
        level=logging.INFO, format="%(asctime)s | %(levelname)s | %(message)s"
    )
    run()
