"""DB initialization: applies schema.sql to the DuckDB file.

Run via `uv run python src/main.py init-db` whenever schema.sql changes - this is a
deploy-time step, not something the ingestion/load pipeline should repeat on every run.

Pure library module - no main()/if __name__ here; main.py's run() CLI is the only
entrypoint for this whole pipeline.
"""

import logging

import duckdb

from config import settings

logger = logging.getLogger(__name__)


def init_db() -> None:
    settings.duckdb_path.parent.mkdir(parents=True, exist_ok=True)
    schema_sql = settings.schema_path.read_text()

    with duckdb.connect(str(settings.duckdb_path)) as con:
        con.execute(schema_sql)

    logger.info(
        "init_db: applied schema_path=%s to duckdb_path=%s",
        settings.schema_path,
        settings.duckdb_path,
    )
