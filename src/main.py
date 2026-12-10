import argparse
import logging
import time

import duckdb
import pydantic
import requests

from config import IngestSettings, LoadSettings, WarehouseSettings
from ingest import EmptyNetworkResponseError, ingest
from init_db import init_db
from loader import load_pending_files
from logger import configure_logging
from storage import save_raw

logger = logging.getLogger(__name__)


def run_ingest() -> None:
    settings = IngestSettings()
    logger.info("ingestion run: start")
    start = time.monotonic()

    try:
        response = ingest(settings.nextbike_api_url, settings.request_timeout_seconds)
        final_path = save_raw(response, settings.pending_raw_data_dir)
    except (
        requests.RequestException,
        pydantic.ValidationError,
        EmptyNetworkResponseError,
    ):
        # Nothing to retry/fallback to here - log so the failure lands in the daily
        # log file too, not just stderr's traceback, then let it crash (fail fast).
        logger.exception(
            "ingestion run: failed after duration_seconds=%.2f",
            time.monotonic() - start,
        )
        raise

    station_count = len(response["network"]["stations"])
    logger.info(
        "ingestion run: ok stations=%d path=%s duration_seconds=%.2f",
        station_count,
        final_path,
        time.monotonic() - start,
    )


def run_load() -> None:
    settings = LoadSettings()
    settings.dbt_duckdb_path.parent.mkdir(parents=True, exist_ok=True)
    with duckdb.connect(str(settings.dbt_duckdb_path)) as con:
        load_pending_files(
            con, settings.pending_raw_data_dir, settings.processed_raw_data_dir
        )


def run_init_db() -> None:
    settings = WarehouseSettings()
    init_db(settings.dbt_duckdb_path, settings.schema_path)


# One dispatch table, one place that knows every subcommand name - adding a new stage
# (e.g. "transform") means adding one function + one entry here, nothing else.
COMMANDS = {
    "ingest": run_ingest,
    "load": run_load,
    "init-db": run_init_db,
}


def run() -> None:
    """The one entrypoint for this whole pipeline (see chat: Airflow will eventually
    replace this CLI as the orchestration layer - until then, this is that layer).
    configure_logging() is called exactly once, here, never inside loader.py/init_db.py.
    """
    parser = argparse.ArgumentParser(description="nextbike-duckdb pipeline")
    parser.add_argument("command", choices=sorted(COMMANDS))
    args = parser.parse_args()

    configure_logging()
    COMMANDS[args.command]()


if __name__ == "__main__":
    run()
