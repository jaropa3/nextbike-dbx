"""Generate synthetic nextbike snapshots for 2025 to load-test the dbt/DuckDB engine.

Not part of the pipeline - a throwaway fixture generator. Reuses the real station
list (id, name, lat/lon, slots) from an existing data/raw/processed/ file so the
partition layout and JSON schema match production; only free_bikes/empty_slots
are randomized per snapshot.
"""

import argparse
import json
import logging
import random
from datetime import date, datetime, timedelta
from pathlib import Path

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
logger = logging.getLogger(__name__)

SECONDS_IN_HOUR = 60 * 60


def load_template_network(template_dir: Path) -> dict:
    template_file = next(template_dir.rglob("*.json"))
    with open(template_file) as f:
        return json.load(f)["network"]


def hourly_timestamps(
    files_per_hour: int, start_date: date, end_date: date
) -> list[datetime]:
    """One random, unique-per-second timestamp set for every (day, hour) bucket in
    [start_date, end_date] (inclusive).

    A flat random sample across the whole range can leave some ingest_hour= partitions
    with zero files by chance - this guarantees every (day, hour) bucket in range gets
    exactly `files_per_hour`.
    """
    num_days = (end_date - start_date).days + 1
    range_start = datetime(start_date.year, start_date.month, start_date.day)
    timestamps = []
    for day in range(num_days):
        for hour in range(24):
            bucket_start = range_start + timedelta(days=day, hours=hour)
            offsets = random.sample(range(SECONDS_IN_HOUR), files_per_hour)
            timestamps.extend(bucket_start + timedelta(seconds=s) for s in offsets)
    return sorted(timestamps)


def build_snapshot(template_network: dict, ts: datetime) -> dict:
    ts_str = f"{ts.isoformat()}+00:00Z"  # match the source's own non-standard "+00:00Z" quirk
    stations = []
    for station in template_network["stations"]:
        slots = station["extra"]["slots"]
        free_bikes = random.randint(0, slots)
        stations.append(
            {
                **station,
                "timestamp": ts_str,
                "free_bikes": free_bikes,
                "empty_slots": slots - free_bikes,
                "extra": {
                    **station["extra"],
                    "bike_uids": [str(600_000 + i) for i in range(free_bikes)],
                },
            }
        )
    return {"network": {**template_network, "stations": stations}}


def write_snapshot(payload: dict, ts: datetime, output_dir: Path) -> None:
    out_dir = output_dir / f"ingest_date={ts:%Y-%m-%d}" / f"ingest_hour={ts:%H}"
    out_dir.mkdir(parents=True, exist_ok=True)
    out_file = out_dir / f"{ts:%Y%m%dT%H%M%SZ}.json"
    with open(out_file, "w") as f:
        json.dump(payload, f, ensure_ascii=False)


def main(
    files_per_hour: int,
    start_date: date,
    end_date: date,
    template_dir: Path,
    output_dir: Path,
) -> None:
    template_network = load_template_network(template_dir)
    timestamps = hourly_timestamps(files_per_hour, start_date, end_date)
    total = len(timestamps)

    started_at = datetime.now()
    for i, ts in enumerate(timestamps, start=1):
        payload = build_snapshot(template_network, ts)
        write_snapshot(payload, ts, output_dir)
        if i % 5000 == 0:
            logger.info("generated %d/%d files", i, total)

    logger.info("done: %d files written in %s", total, datetime.now() - started_at)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--files-per-hour",
        type=int,
        default=22,
        help="minimum files per ingest_date=/ingest_hour= partition",
    )
    parser.add_argument(
        "--start-date",
        type=date.fromisoformat,
        default=date(2025, 1, 1),
        help="first day to generate, inclusive (YYYY-MM-DD)",
    )
    parser.add_argument(
        "--end-date",
        type=date.fromisoformat,
        default=date(2025, 12, 31),
        help="last day to generate, inclusive (YYYY-MM-DD)",
    )
    parser.add_argument(
        "--template-dir",
        type=Path,
        default=Path("data/raw/processed"),
        help="existing dir to pull the real station list (schema template) from",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=Path("data/raw/processed"),
        help="dir to write generated ingest_date=/ingest_hour= partitions into",
    )
    args = parser.parse_args()
    main(
        args.files_per_hour,
        args.start_date,
        args.end_date,
        args.template_dir,
        args.output_dir,
    )
