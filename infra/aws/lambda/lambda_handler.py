"""AWS Lambda entrypoint for the ingest step: fetch one snapshot from citybik.es
and write it straight to S3.

Deliberately self-contained - does NOT import src/ingest.py or src/storage.py.
Those modules are wired to a Settings class with required, disk-oriented fields
(pending/processed dirs, DuckDB path) that have nothing to do with Lambda; reusing
them here would mean carrying irrelevant required env vars into the Lambda console
just to satisfy pydantic's fail-fast validation. This is intentional duplication of
the small fetch/validate/key-building logic, not DRY drift - the local CLI path
(src/) and this Lambda path share the same source contract (citybik.es's envelope)
but no shared infrastructure worth coupling to.

No local try/except around the API call or S3 write: letting an exception
propagate uncaught is the idiomatic way to fail in Lambda - it shows up as the
function's CloudWatch "Errors" metric, not something logged and silently
swallowed.
"""

import json
import logging
from datetime import datetime

import boto3
import requests
from pydantic import BaseModel, ConfigDict
from pydantic_settings import BaseSettings

logging.getLogger().setLevel(logging.INFO)
logger = logging.getLogger(__name__)

s3 = boto3.client("s3")


class Settings(BaseSettings):
    nextbike_api_url: str
    request_timeout_seconds: float
    raw_bucket_name: str


settings = Settings()


class Station(BaseModel):
    model_config = ConfigDict(extra="allow")
    timestamp: str


class Network(BaseModel):
    model_config = ConfigDict(extra="allow")
    stations: list[Station]


class NetworkResponse(BaseModel):
    model_config = ConfigDict(extra="allow")
    network: Network


class EmptyNetworkResponseError(Exception):
    """Raised when the API returns a network with no stations - same rationale
    as src/ingest.py::EmptyNetworkResponseError."""


def _parse_station_timestamp(raw: str) -> datetime:
    # citybik.es sometimes appends both a numeric offset and a literal 'Z'
    # (e.g. '...+00:00Z') - invalid ISO-8601 on its own. Same fix as
    # storage.py::_parse_station_timestamp on the local CLI side.
    clean = raw.removesuffix("Z") if raw.endswith("+00:00Z") else raw
    return datetime.fromisoformat(clean)


def handler(event, context):
    r = requests.get(
        settings.nextbike_api_url, timeout=settings.request_timeout_seconds
    )
    r.raise_for_status()
    payload = r.json()

    NetworkResponse.model_validate(payload)
    stations = payload["network"]["stations"]
    if not stations:
        raise EmptyNetworkResponseError("API returned zero stations for this network")

    ts = _parse_station_timestamp(stations[0]["timestamp"])
    key = f"ingest_date={ts:%Y-%m-%d}/ingest_hour={ts:%H}/{ts:%Y%m%dT%H%M%SZ}.json"

    s3.put_object(
        Bucket=settings.raw_bucket_name,
        Key=key,
        Body=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        ContentType="application/json",
    )

    logger.info("ingestion run: ok stations=%d key=%s", len(stations), key)
    return {"stations": len(stations), "key": key}
