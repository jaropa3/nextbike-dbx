#!/usr/bin/env bash
set -euo pipefail

# Launches the dashboard. Must run with PROJECT_ROOT as cwd, not streamlit-app/ -
# same reason as pull_from_s3_and_load.sh: config.py's duckdb_path is relative and
# resolves against cwd at call time, not against app.py's own location. Running
# from streamlit-app/ would silently look for streamlit-app/data/duckdb/*.duckdb
# (missing) instead of the real data/duckdb/nextbike.duckdb.
PROJECT_ROOT="/home/mycka/projects/nextbike-duckdb"

cd "$PROJECT_ROOT"

uv run streamlit run streamlit-app/app.py

# skrypt uruchamiamy przez bash scripts/run_streamlit.sh
