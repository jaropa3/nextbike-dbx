-- One row per bike per raw snapshot: which station a bike was docked at, and when.
-- Unnests stg_veturilo.bike_uids (wide array -> one row per bike); the input for
-- fct_bike_trips.
--
-- Incremental merge on a row key (hash_payload + bike_uid), watermark loaded_at - the same
-- pattern as stg_veturilo. Full rebuilds were the costliest step: ~10x stg_veturilo's rows.
--
-- incremental_predicates prunes the target scan in MERGE. Safe: the key contains
-- hash_payload, one raw file has one loaded_at, so a true match always has equal loaded_at.
{{ config(
    materialized='incremental',
    incremental_strategy='merge',
    unique_key='bike_state_key',
    incremental_predicates=["DBT_INTERNAL_DEST.loaded_at = DBT_INTERNAL_SOURCE.loaded_at"],
    on_schema_change='fail'
) }}

with new_station_snapshots as (
    select
        station_id,
        station_name,
        hash_payload,
        ingest_date,
        ingest_hour,
        loaded_at,
        station_timestamp,
        bike_uids
    from {{ ref('stg_veturilo') }}
    -- Filter before unnest: DuckDB does not push the predicate through UNNEST.
    {% if is_incremental() %}
    where loaded_at >= (select coalesce(max(loaded_at), timestamp '1900-01-01') from {{ this }})
    {% endif %}
),

-- unnest in its own CTE: the key needs bike_uid, and referencing an alias from the same
-- SELECT is not portable. Spark has no unnest(); explode() is its equivalent.
unnested_bikes as (
    select
        station_id,
        station_name,
        hash_payload,
        ingest_date,
        ingest_hour,
        loaded_at,
        station_timestamp,
        {{ 'unnest' if target.type == 'duckdb' else 'explode' }}(bike_uids) as bike_uid
    from new_station_snapshots
)

select
    {{ dbt_utils.generate_surrogate_key(['hash_payload', 'bike_uid']) }} as bike_state_key,
    station_id,
    station_name,
    hash_payload,
    ingest_date,
    ingest_hour,
    loaded_at,
    station_timestamp,
    bike_uid
from unnested_bikes
