"""Configuration layer (ang. config layer) - single source of truth for project paths
and per-stage settings.

One Settings class per independently-run stage, so each stage fails fast only on the
keys it actually uses (`init-db` must not require the API URL). No instance is created
at import time: entrypoints (main.py, streamlit-app, scripts) instantiate the class they
need - importing this module never validates anything, which keeps it importable from
tests and from code that only needs PROJECT_ROOT.
"""

from pathlib import Path
from typing import Annotated

from pydantic import AfterValidator, SecretStr
from pydantic_settings import BaseSettings, SettingsConfigDict

# src/config.py -> parents[1] is the project root.

PROJECT_ROOT = Path(__file__).resolve().parents[1]

# One shared .env, several Settings classes - each reads only the keys it declares.
# extra="ignore" is required: BaseSettings defaults to extra="forbid", so without it every
# class would have to declare every key in .env (one component's secret would leak into,
# and become mandatory for, every other component).
_ENV_FILE_CONFIG = SettingsConfigDict(
    env_file=PROJECT_ROOT / ".env", env_file_encoding="utf-8", extra="ignore"
)


def _require_absolute(path: Path) -> Path:
    if not path.is_absolute():
        raise ValueError(f"must be an absolute path, got '{path}'")
    return path


# dbt reads the same variable (dbt_project/profiles.yml) but runs from dbt_project/, so a
# relative value would silently point Python and dbt at two different DuckDB files.
AbsolutePath = Annotated[Path, AfterValidator(_require_absolute)]


class IngestSettings(BaseSettings):
    """`main.py ingest`: fetch from citybik.es, land the raw file in pending/."""

    model_config = _ENV_FILE_CONFIG

    nextbike_api_url: str
    request_timeout_seconds: float
    pending_raw_data_dir: Path


class LoadSettings(BaseSettings):
    """`main.py load`: bulk-load pending/ into DuckDB, move files to processed/."""

    model_config = _ENV_FILE_CONFIG

    pending_raw_data_dir: Path
    processed_raw_data_dir: Path
    dbt_duckdb_path: AbsolutePath


class WarehouseSettings(BaseSettings):
    """`main.py init-db` and the Streamlit dashboard - only the DuckDB file + its DDL."""

    model_config = _ENV_FILE_CONFIG

    dbt_duckdb_path: AbsolutePath
    schema_path: Path


class S3PullSettings(BaseSettings):
    """scripts/pull_from_s3.py only - optional, so it is not part of the .env.example
    contract test; the local pipeline (API -> disk -> DuckDB) never touches S3."""

    model_config = _ENV_FILE_CONFIG

    # Same env var name as the Lambda that writes to this bucket (infra/aws/main.tf).
    raw_bucket_name: str


class DatabricksExportSettings(BaseSettings):
    """scripts/export_raw_to_databricks.py only - optional, so it is not part of the
    .env.example contract test; the local pipeline never requires a Databricks token."""

    model_config = _ENV_FILE_CONFIG

    # Same env var names as dbt_project/profiles.yml's `databricks` target, so the script
    # and dbt always connect to the same workspace/warehouse - one value, two readers.
    databricks_host: str  # without https:// - the SQL connector expects a bare hostname
    databricks_http_path: str
    # SecretStr: repr/str/log output shows '**********', not the token itself.
    databricks_token: SecretStr
