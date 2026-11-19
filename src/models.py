"""Contract with the citybik.es API - validates only the envelope keys ingest() and
storage.py actually index into (network.stations[].timestamp), not a full mirror of
every field citybik.es happens to return.

extra="allow" lets unknown fields pass through untouched - this is a thin shape check
to fail fast and visibly if the source changes its envelope, not a full schema/business
validation. The raw payload is stored as-is regardless (model_validate() is called for
its side effect; its result is discarded).
"""

from pydantic import BaseModel, ConfigDict


class Station(BaseModel):
    model_config = ConfigDict(extra="allow")

    timestamp: str


class Network(BaseModel):
    model_config = ConfigDict(extra="allow")

    stations: list[Station]


class NetworkResponse(BaseModel):
    model_config = ConfigDict(extra="allow")

    network: Network
