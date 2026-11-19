-- One row per station per ingest snapshot; dedup to the latest state happens downstream.
--
-- merge on a row key (md5 of hash_payload + station id): portable to Databricks, and
-- unambiguous - a non-unique key makes WHEN MATCHED overwrite rows arbitrarily.
--
-- Watermark is loaded_at (load time), not ingest_date (event time): it picks up every row
-- newly loaded into raw, however late its event time, so no lookback window is needed.
-- >= re-merges the last load batch, which the row key turns into a no-op.
--
-- on_schema_change='fail': the model is fully rebuildable from raw in ~20 s, so a schema
-- change should force a deliberate --full-refresh, not silently drop or NULL-fill columns.
--
-- incremental_predicates lets MERGE skip old target rows instead of scanning the whole
-- table. Safe because the key contains hash_payload = one raw row = one loaded_at, so a
-- true match always has equal loaded_at on both sides. A static string on purpose: config()
-- is fixed at parse time, and Delta does not accept subqueries in a MERGE condition.
-- Holds only while a raw row keeps its loaded_at: after reloading raw_nextbike from scratch,
-- run stg_veturilo+ with --full-refresh first, or every row is inserted a second time.
{{ config(
    materialized='incremental',
    incremental_strategy='merge',
    unique_key='station_snapshot_key',
    incremental_predicates=['DBT_INTERNAL_DEST.loaded_at = DBT_INTERNAL_SOURCE.loaded_at'],
    on_schema_change='fail'
) }}

with filtered_raw as (
    select hash_payload, ingest_date, ingest_hour, loaded_at, payload
    from {{ source('raw', 'raw_nextbike') }}
    -- Filter before unnest: DuckDB does not push the predicate through UNNEST.
    {% if is_incremental() %}
    where loaded_at >= (select coalesce(max(loaded_at), timestamp '1900-01-01') from {{ this }})
    {% endif %}
),

unnested as (
    select
        station.id as station_id,
        station.name as station_name,
        {{ dbt_utils.generate_surrogate_key(['raw.hash_payload', 'station.id']) }} as station_snapshot_key,
        raw.hash_payload as hash_payload,
        raw.ingest_date as ingest_date,
        raw.ingest_hour as ingest_hour,
        raw.loaded_at as loaded_at,
        station.latitude as latitude,
        station.longitude as longitude,
        station.timestamp as station_timestamp_raw,
        station.free_bikes as available_bikes,
        station.empty_slots as empty_slots,
        -- try_cast: test stations carry empty strings. uinteger and type[] are DuckDB-only.
        try_cast(station.extra.slots as {{ 'uinteger' if target.type == 'duckdb' else 'bigint' }}) as slots_at_station,
        cast(station.extra.bike_uids as {{ 'uinteger[]' if target.type == 'duckdb' else 'array<bigint>' }}) as bike_uids
    from filtered_raw as raw
    -- Spark SQL has no unnest(); lateral view explode() is its equivalent.
    {% if target.type == 'duckdb' %}
    , unnest(raw.payload.stations) as t(station)
    {% else %}
    lateral view explode(raw.payload.stations) as station
    {% endif %}
),

parsed_timestamps as (
    select
        * {{ 'exclude' if target.type == 'duckdb' else 'except' }} (station_timestamp_raw),
        -- citybik.es appends a stray 'Z' after the offset ("+00:00Z"), invalid ISO-8601.
        date_trunc(
            'second',
            cast(replace(station_timestamp_raw, '+00:00Z', '+00:00') as {{ 'timestamptz' if target.type == 'duckdb' else 'timestamp' }})
        ) as station_timestamp
    from unnested
)

select * from parsed_timestamps
