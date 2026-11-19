-- Raw landing table: one row per ingested snapshot file, shape inferred empirically
-- from read_json_auto() on real citybik.es responses (see chat history / docs notes).
-- ingest_date/ingest_hour come from the Hive-style partition folders for free.
--
-- CREATE TABLE IF NOT EXISTS is intentional here (unlike in pipeline code) - this file
-- is only ever run deliberately via init_db.py, not on every pipeline run.
CREATE TABLE IF NOT EXISTS raw_nextbike (
    -- sha256 of the raw file bytes (not a re-serialized SQL value) - see loader.py's
    -- read_blob() join. Source-agnostic name ("payload" below, not "network") so a
    -- future source-shape rename doesn't force a table rename too.
    hash_payload VARCHAR UNIQUE,
    -- Load-time watermark (ang. high-water mark), not event-time - set by loader.py's
    -- INSERT via current_timestamp, stable for the whole batch (one value per load run).
    -- Distinct from ingest_date/ingest_hour below, which are the snapshot's OWN
    -- timestamp - needed once an incremental dbt model has to filter "what's new since
    -- the last run" without depending on event-time ordering (late-arriving files).
    loaded_at TIMESTAMPTZ NOT NULL DEFAULT current_timestamp,
    payload STRUCT(
        id VARCHAR,
        name VARCHAR,
        location STRUCT(latitude DOUBLE, longitude DOUBLE, city VARCHAR, country VARCHAR),
        href VARCHAR,
        company VARCHAR[],
        "system" VARCHAR,
        stations STRUCT(
            id VARCHAR,
            name VARCHAR,
            latitude DOUBLE,
            longitude DOUBLE,
            "timestamp" VARCHAR,
            free_bikes BIGINT,
            empty_slots BIGINT,
            extra STRUCT(
                uid VARCHAR,
                number VARCHAR,
                slots BIGINT,
                bike_uids VARCHAR[],
                "virtual" BOOLEAN
            )
        )[]
    ),
    ingest_date DATE,
    ingest_hour BIGINT
);
