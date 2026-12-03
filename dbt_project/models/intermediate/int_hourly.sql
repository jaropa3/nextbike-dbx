{{ config(materialized='table') }}

with snapshots as (

    select
        station_id,
        station_name,
        ingest_date,
        ingest_hour,
        available_bikes,
        empty_slots
    from {{ ref('stg_veturilo') }}

),

observed as (

    select
        station_id,
        station_name,
        ingest_date,
        ingest_hour,
        avg(available_bikes)::numeric(6, 2) as available_bikes_avg,
        avg(empty_slots)::numeric(6, 2)      as empty_slots_avg,
        count(*)                            as snapshots_in_hour
    from snapshots
    group by station_id, station_name, ingest_date, ingest_hour
    -- Data-quality floor: an hour averaged from only a handful of snapshots (e.g.
    -- an API gap) is a thin, unreliable average - drop it entirely instead of
    -- publishing a number nobody should trust. HAVING, not a separate WHERE on top
    -- of this CTE, since snapshots_in_hour is itself the aggregate being filtered.
    having count(*) >= {{ var('raw_min_snapshots_per_hour') }}

),

dates as (

    select
        date,
        is_weekend,
        is_holiday
    from {{ ref('int_calendar') }}

)
    select
        o.station_id,
        o.station_name,
        o.ingest_date as aggregation_date,
        o.ingest_hour as aggregation_hour,
        o.available_bikes_avg,
        o.empty_slots_avg,
        o.snapshots_in_hour,
        -- not (weekend or holiday) - reuses int_calendar's own definitions so "working day"
        -- means the same thing everywhere in this project, not a second, drifting copy
        -- of the Polish holiday calendar.
        not (d.is_weekend or d.is_holiday) as is_working_day
    from observed as o
    left join dates as d
        on o.ingest_date = d.date
