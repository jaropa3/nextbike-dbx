-- One row per station: its CURRENT run of unchanged metadata, with first_observed_at
-- as the real event-time boundary of when that run started - not just the latest poll.
-- Feeds dim_station (dbt snapshot / SCD2) via snapshots/dim_station.yml's
-- `updated_at: first_observed_at`, so dbt_valid_from reflects when the ingest first
-- saw this exact state, not when `dbt snapshot` happened to be run.
--
-- Gaps-and-islands pattern: compare each row to the previous observation of the same
-- station (ordered by station_timestamp); a new "island" starts whenever a tracked
-- attribute changes. Tracked attributes here MUST stay in sync with
-- snapshots/dim_station.yml's check_cols (station_name, latitude, longitude,
-- slots_at_station) - if one changes, change the other, or first_observed_at stops
-- matching what dbt actually detects as a change.
--
-- table, not view: this is 4x lag() + sum()/max() over() + group by over all of
-- stg_veturilo's history, which keeps growing as ingestion runs - as a view it was
-- being recomputed from scratch on every single query that touched it, including
-- once per data test (measured ~2s per query at ~170k stg_veturilo rows). As a table
-- it's paid once per `dbt run`, not N times per `dbt build`.
{{ config(materialized='table') }}

with ordered as (

    select
        station_id,
        station_name,
        latitude,
        longitude,
        slots_at_station,
        station_timestamp,
        lag(station_name) over (
            partition by station_id order by station_timestamp
        ) as prev_station_name,
        lag(latitude) over (
            partition by station_id order by station_timestamp
        ) as prev_latitude,
        lag(longitude) over (
            partition by station_id order by station_timestamp
        ) as prev_longitude,
        lag(slots_at_station) over (
            partition by station_id order by station_timestamp
        ) as prev_slots_at_station
    from {{ ref('stg_veturilo') }}

),

flagged as (

    select
        *,
        -- IS DISTINCT FROM, not !=: treats NULL-vs-value as a real change instead
        -- of silently evaluating to NULL/false.
        case
            when prev_station_name is null
                or station_name is distinct from prev_station_name
                or latitude is distinct from prev_latitude
                or longitude is distinct from prev_longitude
                or slots_at_station is distinct from prev_slots_at_station
            then 1
            else 0
        end as is_new_island
    from ordered

),

islands as (

    select
        *,
        -- running total of "new island" flags = a stable id per unbroken run of
        -- identical metadata, in chronological order.
        sum(is_new_island) over (
            partition by station_id order by station_timestamp
        ) as island_id
    from flagged

),

current_island as (

    select
        *,
        max(island_id) over (partition by station_id) as latest_island_id
    from islands

)

select
    station_id,
    station_name,
    latitude,
    longitude,
    slots_at_station,
    min(station_timestamp) as first_observed_at
    -- last_seen_at deliberately NOT here: this feeds dim_station (dbt snapshot), which
    -- only rewrites a row when check_cols changes - a "last seen" column would freeze
    -- at whatever value it had when the row was last written, lying about freshness on
    -- every run in between. Live freshness lives in stations_last_seen instead.
from current_island
where island_id = latest_island_id
group by station_id, station_name, latitude, longitude, slots_at_station
order by station_name
