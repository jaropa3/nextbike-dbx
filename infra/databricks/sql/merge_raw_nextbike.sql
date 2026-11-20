-- Insert-only MERGE: never overwrites or deletes existing rows in raw_nextbike.
-- No staging table - the subquery in USING is read, hashed and merged in one statement.
-- Rescans only the current + previous ingest_hour partition (bounded I/O), not the whole
-- bucket, because the dedup key is hash_payload (content), not file path - see docs/runbook.md.
MERGE INTO workspace.nextbike.raw_nextbike AS target
USING (
  SELECT
    sha2(cast(value as binary), 256) AS hash_payload,
    from_json(value, :schema).network AS payload,
    date_format(cast(:trigger_ts as timestamp), 'yyyy-MM-dd') AS ingest_date,
    cast(date_format(cast(:trigger_ts as timestamp), 'HH') as bigint) AS ingest_hour
  FROM read_files(
    concat('s3://nextbike-duckdb-raw-915238109570/ingest_date=',
      date_format(cast(:trigger_ts as timestamp), 'yyyy-MM-dd'),
      '/ingest_hour=', date_format(cast(:trigger_ts as timestamp), 'HH'), '/'),
    format => 'text', wholetext => true
  )
  UNION ALL
  SELECT
    sha2(cast(value as binary), 256) AS hash_payload,
    from_json(value, :schema).network AS payload,
    date_format(cast(:trigger_ts as timestamp) - interval 1 hour, 'yyyy-MM-dd') AS ingest_date,
    cast(date_format(cast(:trigger_ts as timestamp) - interval 1 hour, 'HH') as bigint) AS ingest_hour
  FROM read_files(
    concat('s3://nextbike-duckdb-raw-915238109570/ingest_date=',
      date_format(cast(:trigger_ts as timestamp) - interval 1 hour, 'yyyy-MM-dd'),
      '/ingest_hour=', date_format(cast(:trigger_ts as timestamp) - interval 1 hour, 'HH'), '/'),
    format => 'text', wholetext => true
  )
) AS source
ON target.hash_payload = source.hash_payload
WHEN NOT MATCHED THEN INSERT (hash_payload, payload, ingest_date, ingest_hour, loaded_at)
VALUES (source.hash_payload, source.payload, source.ingest_date, source.ingest_hour, current_timestamp())
