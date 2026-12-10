-- Insert-only MERGE: never overwrites or deletes existing rows in raw_nextbike.
-- No staging table - the subquery in USING is read, hashed and merged in one statement.
-- Reads three whole UTC days (trigger day + two previous), not the whole bucket: the daily run
-- needs yesterday plus today's first minutes, the extra day lets the next run heal a failed one.
-- Overlap between runs is free of duplicates because the dedup key is hash_payload (content).
-- The {a,b,c} glob tolerates a missing day folder; it fails only when all three are missing.
-- Longer gaps: backfill_raw_nextbike.sql, see docs/runbook.md.
MERGE INTO ${raw_table} AS target
USING (
  SELECT
    sha2(cast(value as binary), 256) AS hash_payload,
    from_json(value, :schema).network AS payload,
    cast(regexp_extract(_metadata.file_path, 'ingest_date=([0-9-]+)', 1) as date) AS ingest_date,
    cast(regexp_extract(_metadata.file_path, 'ingest_hour=([0-9]+)', 1) as bigint) AS ingest_hour
  FROM read_files(
    concat('s3://${raw_bucket_name}/network=${network_id}/ingest_date={',
      date_format(cast(:trigger_ts as timestamp), 'yyyy-MM-dd'), ',',
      date_format(cast(:trigger_ts as timestamp) - interval 1 day, 'yyyy-MM-dd'), ',',
      date_format(cast(:trigger_ts as timestamp) - interval 2 days, 'yyyy-MM-dd'), '}/'),
    format => 'text', wholetext => true
  )
) AS source
ON target.hash_payload = source.hash_payload
WHEN NOT MATCHED THEN INSERT (hash_payload, payload, ingest_date, ingest_hour, loaded_at)
VALUES (source.hash_payload, source.payload, source.ingest_date, source.ingest_hour, current_timestamp())
