"""Load stage: bulk-load new landing-zone files into DuckDB, then mark them processed.

Not a row-by-row JSON parser - DuckDB reads the files itself via read_json_auto() in a
single INSERT (the bulk-load equivalent of COPY). This module only decides WHICH files
are new and orchestrates load -> mark_processed(), the pending/processed idempotency
boundary already built in storage.py.

Assumes `raw_table` already exists with a schema compatible with read_json_auto()'s
output - DDL/table creation is deliberately not here (schema belongs in a migration/
init script, not in every pipeline run). Run against a table that doesn't exist yet and
DuckDB will raise immediately (fail fast) rather than this module silently creating one.

Pure library module - no main()/if __name__ here. The only entrypoint for this whole
pipeline is main.py's run() CLI; a module calling its own main() independently was how
we ended up with configure_logging() invoked from three different places.
"""

import logging
from pathlib import Path

import duckdb

from storage import mark_processed

logger = logging.getLogger(__name__)

RAW_TABLE = "raw_nextbike"


def find_pending_files(pending_dir: Path) -> list[Path]:
    """Every landing-zone file not yet moved to processed/, oldest filename first."""
    return sorted(Path(pending_dir).rglob("*.json"))


def load_pending_files(
    con: duckdb.DuckDBPyConnection,
    pending_dir: Path,
    processed_dir: Path,
    raw_table: str = RAW_TABLE,
) -> int:
    """Load every currently-pending file in one INSERT, then move each to processed/.

    One INSERT for the whole batch, not one per file: a single DuckDB statement is
    atomic, so a genuine failure (bad file, schema mismatch) rolls back the entire
    batch - no file gets marked processed unless the load actually committed.

    ON CONFLICT (hash_payload) DO NOTHING: a duplicate hash is not a batch failure - it
    means this exact content is already loaded (e.g. a file reappeared in pending/ via
    a replay). That row is silently skipped, but the file is still marked processed
    below, since its content is already safely in the table and doesn't need retrying.
    inserted_count vs len(files) exposes the gap when that happens - see the log line.
    """
    files = find_pending_files(pending_dir)
    if not files:
        logger.info("load: no pending files")
        return 0

    file_paths = [str(f) for f in files]
    (inserted_count,) = con.execute(
        f"""
        INSERT INTO {raw_table}
        SELECT
            sha256(blob.content) AS hash_payload,
            current_timestamp AS loaded_at,
            json.network AS payload,
            json.ingest_date,
            json.ingest_hour
        FROM read_json_auto(?, filename=true) AS json
        JOIN read_blob(?) AS blob ON json.filename = blob.filename
        ON CONFLICT (hash_payload) DO NOTHING
        """,
        [file_paths, file_paths],
    ).fetchone()

    for raw_file in files:
        mark_processed(raw_file, processed_dir)

    logger.info(
        "load: files=%d inserted=%d skipped_duplicates=%d table=%s",
        len(files),
        inserted_count,
        len(files) - inserted_count,
        raw_table,
    )
    return len(files)
