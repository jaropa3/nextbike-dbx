"""DB initialization: applies schema.sql to the DuckDB file.

Run via `uv run python src/main.py init-db` whenever schema.sql changes - this is a
deploy-time step, not something the ingestion/load pipeline should repeat on every run.

Pure library module - no main()/if __name__ here; main.py's run() CLI is the only
entrypoint for this whole pipeline.
"""

import logging
from pathlib import Path

import duckdb

logger = logging.getLogger(__name__)


def init_db(duckdb_path: Path, schema_path: Path) -> None:
    duckdb_path.parent.mkdir(parents=True, exist_ok=True)
    schema_sql = schema_path.read_text()

    with duckdb.connect(str(duckdb_path)) as con:
        con.execute(schema_sql)

    logger.info(
        "init_db: applied schema_path=%s to duckdb_path=%s",
        schema_path,
        duckdb_path,
    )
