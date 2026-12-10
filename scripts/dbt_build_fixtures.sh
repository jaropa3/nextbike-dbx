#!/usr/bin/env bash
# Runs the real load + `dbt build` on the small recorded dataset in tests/fixtures/raw,
# in a throwaway DuckDB file. Same command locally and in CI; needs no .env and no secrets,
# and never touches data/ or dbt_project/target/.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

# Exported variables win over .env, so a local run cannot reach the real warehouse.
export PENDING_RAW_DATA_DIR="$WORK_DIR/pending"
export PROCESSED_RAW_DATA_DIR="$WORK_DIR/processed"
export DBT_DUCKDB_PATH="$WORK_DIR/fixtures.duckdb"
export SCHEMA_PATH="schema.sql"
export DBT_TARGET="ci"
export DBT_TARGET_PATH="$WORK_DIR/target"

uv run python src/main.py init-db

# Two batches on purpose: is_incremental() branches only run when the table already exists.
for batch in batch_1 batch_2; do
    echo "=== $batch ==="
    # Copy: the loader moves files out of pending/ once they are loaded.
    cp -r "tests/fixtures/raw/$batch" "$PENDING_RAW_DATA_DIR"
    uv run python src/main.py load
    # The fixtures hold 24 snapshots in total; the production threshold (50 per hour) would
    # filter out every row and leave the hourly marts and their tests empty.
    (cd dbt_project && uv run dbt build --vars '{raw_min_snapshots_per_hour: 1}')
    rm -rf "$PENDING_RAW_DATA_DIR"
done
