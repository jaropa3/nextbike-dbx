#!/usr/bin/env bash
set -euo pipefail

# Pulls raw snapshots the AWS Lambda ingest landed in S3, straight into the
# local pending/ landing zone, then runs the same `load` command as the local
# pipeline.
#
# Must run with PROJECT_ROOT as cwd, not src/ - config.py's pending/processed/
# duckdb paths are relative and resolve against cwd at call time, not against
# main.py's own location. Running from src/ would silently look for
# src/data/raw/pending/ (empty) and create a stray src/data/duckdb/*.duckdb -
# no error, just nothing loaded.
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

cd "$PROJECT_ROOT"

# Cursor-based pull (data/raw/state.json), not `aws s3 sync` - see
# scripts/pull_from_s3.py's docstring for why sync doesn't work here.
uv run python scripts/pull_from_s3.py

uv run python src/main.py load

# skrypt uruchamiamy przez bash scripts/pull_from_s3_and_load.sh
