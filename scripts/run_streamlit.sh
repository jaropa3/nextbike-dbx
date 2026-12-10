#!/usr/bin/env bash
set -euo pipefail

# Launches the dashboard on the DuckDB file set in .env (DBT_DUCKDB_PATH).
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

cd "$PROJECT_ROOT"

uv run streamlit run streamlit-app/app.py

# skrypt uruchamiamy przez bash scripts/run_streamlit.sh
