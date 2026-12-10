#!/usr/bin/env bash
# Downloads one full recorded day of raw citybik.es snapshots (Metrorower, 2026-12-07, 1440 files,
# 944 stations) and stages it in the landing zone, so the pipeline can be shown on real volume
# without AWS. Same network as the default NEXTBIKE_API_URL - one network per DuckDB file.
# Only stages files - the load stays a separate step:
#
#   bash scripts/download_sample_day.sh
#   uv run python src/main.py load
#   (cd dbt_project && uv run dbt build)
#
# Safe to re-run: files already loaded are skipped by the loader (UNIQUE hash_payload).
#
# The archive is a GitHub Release asset, not part of git: ~430 MB of JSON in the history would
# be downloaded by every clone forever. Its checksum lives here, in git, so every run gets
# exactly the same bytes or fails.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

SAMPLE_DAY_URL="${SAMPLE_DAY_URL:-https://github.com/jaropa3/nextbike-dbx/releases/download/sample-data-v2/metrorower-sample-2026-12-07.tar.gz}"
# Change together with the archive - a new archive means a new release tag and a new checksum.
SAMPLE_DAY_SHA256="8fe056461d9b5f6c8fd87208423049fbc8978becffa235352e360802659223dd"
# Same variable and default as .env.example, so the loader reads from where this script writes.
PENDING_RAW_DATA_DIR="${PENDING_RAW_DATA_DIR:-data/raw/pending}"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
ARCHIVE="$WORK_DIR/sample_day.tar.gz"

sha256_of() {
    # sha256sum on Linux, shasum on macOS
    if command -v sha256sum >/dev/null; then
        sha256sum "$1" | cut -d' ' -f1
    else
        shasum -a 256 "$1" | cut -d' ' -f1
    fi
}

echo "download: $SAMPLE_DAY_URL"
# --fail: an HTTP error must stop the script, not save an HTML error page as the archive.
curl --fail --location --show-error --retry 3 --connect-timeout 10 \
    --output "$ARCHIVE" "$SAMPLE_DAY_URL"

# Verify before extracting: never unpack bytes that are not the expected archive.
actual_sha256="$(sha256_of "$ARCHIVE")"
if [[ "$actual_sha256" != "$SAMPLE_DAY_SHA256" ]]; then
    echo "checksum mismatch: expected $SAMPLE_DAY_SHA256, got $actual_sha256" >&2
    exit 1
fi

mkdir -p "$PENDING_RAW_DATA_DIR"
# The archive holds ingest_date=.../ingest_hour=.../*.json - the same Hive layout save_raw() writes.
tar --extract --gzip --no-same-owner --file "$ARCHIVE" --directory "$PENDING_RAW_DATA_DIR"

file_count="$(tar --list --gzip --file "$ARCHIVE" | grep -c '\.json$')"
echo "staged: files=$file_count dir=$PENDING_RAW_DATA_DIR"
echo "next: uv run python src/main.py load && (cd dbt_project && uv run dbt build)"
