"""Landing zone: write ingested records to disk as the pipeline's audit trail / replay source.

Dlaczego osobny krok, a nie prosto do bazy:
- replay bez dotykania źródła - jeśli load padnie albo trzeba przeładować bazę,
  czytasz ten plik, nie odpytujesz źródła drugi raz.
- audit trail - surowe dane można re-processować, jeśli zmieni się logika parsowania.
"""

import json
import logging
import shutil
from datetime import datetime
from pathlib import Path

logger = logging.getLogger(__name__)


def _parse_station_timestamp(raw: str) -> datetime:
    """citybik.es sometimes appends both a numeric offset and a literal 'Z'
    (e.g. '...+00:00Z') - invalid ISO-8601, datetime.fromisoformat() rejects it as-is.
    """
    clean = raw.removesuffix("Z") if raw.endswith("+00:00Z") else raw
    return datetime.fromisoformat(clean)


def save_raw(payload: dict, raw_data_dir: Path) -> Path:
    # stations[0].timestamp stands in for the whole snapshot: citybik.es re-stamps all
    # stations together on each refresh (per-station values differ by < 1 s, verified
    # 2026-11-17), roughly once a minute. Used for both partition and filename so the two
    # never disagree; an unchanged timestamp rewrites the same file instead of adding one.
    ts = _parse_station_timestamp(payload["network"]["stations"][0]["timestamp"])

    out_dir = Path(raw_data_dir) / f"ingest_date={ts:%Y-%m-%d}" / f"ingest_hour={ts:%H}"
    out_dir.mkdir(parents=True, exist_ok=True)

    final_path = out_dir / f"{ts:%Y%m%dT%H%M%SZ}.json"
    with open(final_path, "w") as f:
        json.dump(payload, f, ensure_ascii=False)
    return final_path


def mark_processed(raw_file: Path, processed_data_dir: Path) -> None:
    """Move a raw file out of pending/ once it's been loaded to the destination,
    preserving its ingest_date=/ingest_hour= partition - not stamping a new
    "processed date". This data is the product: the partition must reflect when it
    was collected, not when it happened to get loaded. A replay run days later must
    not reassign a file to a different period just because it moved on a later day.
    """
    ingest_hour_dir = raw_file.parent
    ingest_date_dir = ingest_hour_dir.parent

    out_dir = Path(processed_data_dir) / ingest_date_dir.name / ingest_hour_dir.name
    out_dir.mkdir(parents=True, exist_ok=True)

    shutil.move(raw_file, out_dir / raw_file.name)

    # Clean up now-empty partition folders in pending/, walking up from ingest_hour=
    # to ingest_date= - otherwise pending/ fills up with stale, empty folders over time.
    for empty_dir in (ingest_hour_dir, ingest_date_dir):
        if empty_dir.exists() and not any(empty_dir.iterdir()):
            empty_dir.rmdir()
        else:
            break
