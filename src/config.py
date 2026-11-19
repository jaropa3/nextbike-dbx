"""Configuration layer (ang. config layer) - single source of truth for project paths."""

from pathlib import Path
from pydantic import BaseModel, ConfigDict, Field, HttpUrl, SecretStr
from pydantic_settings import BaseSettings, SettingsConfigDict
# src/config.py -> parents[1] is the project root.

PROJECT_ROOT = Path(__file__).resolve().parents[1]

class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=PROJECT_ROOT / ".env", env_file_encoding="utf-8")

    request_timeout_seconds: float
    request_delay_seconds: float
    pending_raw_data_dir: Path
    processed_raw_data_dir: Path
    nextbike_api_url: str
    duckdb_path: Path
    schema_path: Path
    databricks_token: str
    
settings = Settings()