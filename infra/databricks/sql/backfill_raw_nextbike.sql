-- Manual backfill of one whole ingest_date from S3 into raw_nextbike (run per day, by hand).
-- Deployed by Terraform as the saved query "nextbike_backfill_raw" - table and bucket names are
-- rendered by templatefile() at apply time, so open that query in the SQL Editor instead of pasting this file.
-- Use when the daily job missed two or more nights in a row (its 3-day window heals only one).
-- Same idempotent insert-only MERGE as merge_raw_nextbike.sql, so overlapping with days the
-- job already loaded is safe; re-running the same day inserts 0 rows.
-- read_files() on the day folder recurses into its ingest_hour= subfolders, so the hour is
-- taken from the file path - there is no :trigger_ts here.
-- Parameters: :schema (same literal as the loader query), :backfill_date ('YYYY-MM-DD').
MERGE INTO ${raw_table} AS target
USING (
  SELECT
    sha2(cast(value as binary), 256) AS hash_payload,
    from_json(value, :schema).network AS payload,
    cast(:backfill_date as date) AS ingest_date,
    cast(regexp_extract(_metadata.file_path, 'ingest_hour=([0-9]+)', 1) as bigint) AS ingest_hour
  FROM read_files(
    concat('s3://${raw_bucket_name}/network=${network_id}/ingest_date=', :backfill_date, '/'),
    format => 'text', wholetext => true
  )
) AS source
ON target.hash_payload = source.hash_payload
WHEN NOT MATCHED THEN INSERT (hash_payload, payload, ingest_date, ingest_hour, loaded_at)
VALUES (source.hash_payload, source.payload, source.ingest_date, source.ingest_hour, current_timestamp())
