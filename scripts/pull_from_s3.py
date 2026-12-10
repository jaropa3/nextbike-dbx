"""Incrementally pull new ingest objects from the AWS landing-zone bucket
straight into the local pending/ landing zone, using a cursor instead of
comparing local file state.

Why not `aws s3 sync`: its local-file comparison uses lstat, not stat - tried
and reverted a symlink-based dedup trick (2026-11-08) because of exactly this:
sync saw each symlink's OWN size (the target path's length), not the real
target file's size, decided every symlinked file "differed" from S3, and
re-downloaded + overwrote all of them on every run.

Tracking our own cursor needs no local comparison at all: S3 ListObjectsV2's
StartAfter does the filtering server-side. Keys sort lexicographically =
chronologically here (ingest_date=.../ingest_hour=.../<ISO timestamp>.json),
so "last pulled key" is a valid cursor - this relies on that naming scheme
(see storage.py::save_raw), not on object LastModified or local timestamps.
"""

import json
import logging
from pathlib import Path

import boto3

from config import S3PullSettings

logger = logging.getLogger(__name__)

PROJECT_ROOT = Path(__file__).resolve().parents[1]
STATE_PATH = PROJECT_ROOT / "data" / "raw" / "state.json"
PENDING_DIR = PROJECT_ROOT / "data" / "raw" / "pending"


def read_cursor() -> str | None:
    if not STATE_PATH.exists() or not STATE_PATH.read_text().strip():
        return None
    return json.loads(STATE_PATH.read_text()).get("last_pulled_s3_key")


def write_cursor(key: str) -> None:
    # Atomic write: tmp file + rename, never a half-written state.json even if
    # this process gets killed mid-write.
    tmp_path = STATE_PATH.with_suffix(".tmp")
    tmp_path.write_text(json.dumps({"last_pulled_s3_key": key}))
    tmp_path.replace(STATE_PATH)


def list_new_keys(s3, bucket: str, after_key: str | None) -> list[str]:
    paginator = s3.get_paginator("list_objects_v2")
    kwargs = {"Bucket": bucket}
    if after_key:
        kwargs["StartAfter"] = after_key
    return [
        obj["Key"]
        for page in paginator.paginate(**kwargs)
        for obj in page.get("Contents", [])
    ]


def pull(bucket: str) -> None:
    s3 = boto3.client("s3")
    cursor = read_cursor()
    logger.info("pull: cursor=%s", cursor)

    keys = list_new_keys(s3, bucket, cursor)
    if not keys:
        logger.info("pull: no new objects")
        return

    for key in keys:
        # Drop the network= prefix locally: DuckDB would expose it as a Hive column that
        # shadows the JSON "network" field, and the load would fail.
        dest = PENDING_DIR / key[key.index("ingest_date=") :]
        dest.parent.mkdir(parents=True, exist_ok=True)
        s3.download_file(bucket, key, str(dest))

    # Cursor advances only after every key in this batch has downloaded - if
    # download_file raises partway, this line never runs, so the next run
    # re-lists (and harmlessly re-downloads/overwrites) from the same point
    # instead of silently skipping whatever came after the failure.
    write_cursor(keys[-1])
    logger.info("pull: downloaded=%d first=%s last=%s", len(keys), keys[0], keys[-1])


if __name__ == "__main__":
    logging.basicConfig(
        level=logging.INFO, format="%(asctime)s | %(levelname)s | %(message)s"
    )
    pull(S3PullSettings().raw_bucket_name)
