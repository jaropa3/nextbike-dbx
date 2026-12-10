# syntax=docker/dockerfile:1
# One image for the whole local pipeline (ingest, load, dbt) and the dashboard; compose.yaml
# picks the command per service.
FROM python:3.14-slim

# Official uv image instead of `curl | sh`: the version is pinned and no installer script runs
# at build time. Keep in step with the uv version used locally and in CI.
COPY --from=ghcr.io/astral-sh/uv:0.11.29 /uv /usr/local/bin/uv

# UV_PYTHON_DOWNLOADS=never: use the base image's Python, never a second downloaded one.
# UV_LINK_MODE=copy: the uv cache is a separate mount, so hardlinks would fail.
ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON_DOWNLOADS=never \
    PATH="/app/.venv/bin:$PATH" \
    PYTHONUNBUFFERED=1

WORKDIR /app

# curl for scripts/download_sample_day.sh - the same script runs on the host and in the
# sample-data service, so its URL and checksum live in one place. Lists removed in the same RUN,
# otherwise they stay in the layer.
RUN apt-get update \
    && apt-get install --yes --no-install-recommends curl ca-certificates \
    && rm -rf /var/lib/apt/lists/*

# Dependencies before code: this layer is rebuilt only when uv.lock changes, not on every edit.
RUN --mount=type=cache,target=/root/.cache/uv \
    --mount=type=bind,source=uv.lock,target=uv.lock \
    --mount=type=bind,source=pyproject.toml,target=pyproject.toml \
    uv sync --frozen --no-dev --no-install-project

COPY . .
RUN --mount=type=cache,target=/root/.cache/uv \
    uv sync --frozen --no-dev

# Paths belong to the image layout, so the image owns them (not compose, not .env). Absolute
# DBT_DUCKDB_PATH: src/config.py requires it, because dbt runs from dbt_project/.
ENV DBT_DUCKDB_PATH=/app/data/duckdb/nextbike.duckdb \
    SCHEMA_PATH=schema.sql \
    PENDING_RAW_DATA_DIR=data/raw/pending \
    PROCESSED_RAW_DATA_DIR=data/raw/processed

# dbt packages at build time: a container start does not depend on hub.getdbt.com.
RUN cd dbt_project && dbt deps

# Non-root: dbt writes target/ and logs/ into dbt_project/, the pipeline writes data/ and logs/.
# dbt_project/target must exist in the image: an empty named volume copies the owner of its
# mount point, and a path missing from the image would be created as root - dbt (uid 1000)
# could not write manifest.json into it.
RUN useradd --create-home --uid 1000 app \
    && mkdir -p data/duckdb data/raw/pending data/raw/processed logs dbt_project/target \
    && chown -R app:app data logs dbt_project
USER app

# 8501 Streamlit dashboard, 8080 dbt docs serve
EXPOSE 8501 8080

CMD ["python", "src/main.py", "--help"]
