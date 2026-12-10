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
import sys
from datetime import UTC, datetime

import boto3
import requests
from pydantic import BaseModel, ConfigDict
from pydantic_settings import BaseSettings

logging.getLogger().setLevel(logging.INFO)
logger = logging.getLogger(__name__)

# Input for the CloudWatch metric filter in infra/aws/alerting.tf. JSON filter patterns
# only match a log event that is a bare JSON object, but the runtime's root handler
# prefixes every line with "[INFO]\t<time>\t<request_id>\t" - so this logger writes
# straight to stdout, unformatted, and does not propagate to root (no duplicate line).
run_summary_logger = logging.getLogger("ingest.run_summary")
_run_summary_handler = logging.StreamHandler(sys.stdout)
_run_summary_handler.setFormatter(logging.Formatter("%(message)s"))
run_summary_logger.addHandler(_run_summary_handler)
run_summary_logger.propagate = False
run_summary_logger.setLevel(logging.INFO)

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
    id: str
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
    # Networks share one bucket: without this prefix their snapshots would land in the
    # same partitions and be loaded downstream as a single network.
    network_id = payload["network"]["id"]
    key = (
        f"network={network_id}/ingest_date={ts:%Y-%m-%d}/"
        f"ingest_hour={ts:%H}/{ts:%Y%m%dT%H%M%SZ}.json"
    )

    s3.put_object(
        Bucket=settings.raw_bucket_name,
        Key=key,
        Body=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        ContentType="application/json",
    )

    # Computed after put_object on purpose: monitoring code must never cost a snapshot.
    # An HTTP 200 with a frozen snapshot is not an error, so staleness is reported as a
    # metric (alarmed in alerting.tf) instead of raised - the file still lands in S3.
    source_lag_seconds = round((datetime.now(UTC) - ts).total_seconds())
    run_summary_logger.info(
        json.dumps(
            {
                "event": "ingestion_run",
                "status": "ok",
                "request_id": context.aws_request_id,
                "stations": len(stations),
                "key": key,
                "source_timestamp": ts.isoformat(),
                "source_lag_seconds": source_lag_seconds,
            }
        )
    )
    return {"stations": len(stations), "key": key}
