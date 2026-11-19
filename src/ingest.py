"""Extract stage: fetch the network snapshot from citybik.es and validate its shape
before anything downstream (storage.py's save_raw) touches it.

Pure library module - no main()/if __name__ here; main.py's run() CLI is the only
entrypoint for this whole pipeline.
"""

import requests

from config import settings
from models import NetworkResponse


class EmptyNetworkResponseError(Exception):
    """Raised when the API returns a network with no stations.

    Fail fast here: an empty stations list means there is no timestamp to derive the
    snapshot filename/partition from downstream, and it likely signals an API outage
    rather than a real, momentarily-empty network - not something to silently skip.
    """


def API_response_validate(payload):
    # Shape contract first (models.py) - raises pydantic.ValidationError if citybik.es
    # changed its envelope (missing/renamed keys), before any business-rule check below.
    NetworkResponse.model_validate(payload)

    if not payload["network"]["stations"]:
        raise EmptyNetworkResponseError("API returned zero stations for this network")


def ingest(url: str):
    r = requests.get(url, timeout=settings.request_timeout_seconds)
    r.raise_for_status()
    payload = r.json()
    API_response_validate(payload)

    return payload
