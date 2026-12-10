{{ config(materialized='table') }}

-- Station occupancy, hour by hour. Grain: one row per (station_id, aggregation_date, aggregation_hour).

with hourly as (

    select
        station_id,
        station_name,
        aggregation_date,
        aggregation_hour,
        available_bikes_avg as bikes_avg,
        empty_slots_avg,
        snapshots_in_hour,
        is_working_day,
        -- UTC-anchored, independent of the session's TimeZone setting (DuckDB defaults
        -- to the host's zone, not UTC) - needed so this lines up
        -- correctly against dim_station_history's valid_from/valid_to regardless of
        -- where dbt happens to run (laptop vs CI vs AWS).
        -- `INTERVAL (expr) unit` (dynamic interval) and postfix `AT TIME ZONE` are both
        -- DuckDB-only syntax. Databricks has no equivalent of either - but its session
        -- is already UTC by default (verified 2026-11-09, see profiles.yml),
        -- so plain interval arithmetic already lands on the right instant there.
        {% if target.type == 'duckdb' %}
        (aggregation_date + interval (aggregation_hour) hour) at time zone 'UTC'
        {% else %}
        aggregation_date + aggregation_hour * interval 1 hour
        {% endif %}
            as aggregation_timestamp
    from {{ ref('int_hourly') }}

),

stations as (

    -- All SCD2 versions, not just the current one - the join below needs the full
    -- valid-time window of each version to pick the capacity that applied AT the
    -- fact's own hour, not today's capacity.
    select
        station_id,
        slots_at_station as capacity,
        valid_from,
        valid_to
    from {{ ref('dim_station_history') }}

),

joined as (

    select
        h.station_id,
        h.station_name,
        h.aggregation_date,
        h.aggregation_hour,
        h.aggregation_timestamp,
        h.bikes_avg,
        h.empty_slots_avg,
        h.snapshots_in_hour,
        h.is_working_day,
        s.capacity
    from hourly as h
    -- Point-in-time join on the END of the hour: pick the version in effect at the hour's
    -- last instant. Matching on the hour's start missed the hour in which a version begins
    -- (valid_from is mid-hour, e.g. 18:12 > 18:00), so a station's first hour and every
    -- change hour got NULL capacity. End-of-hour (half-open: valid_from < end <= valid_to)
    -- always matches exactly one version, so the fact grain stays one row per hour.
    -- Remaining NULLs are honest "we don't know": the source sends no slots, or the
    -- station was removed before the hour ended (hard_deletes: invalidate).
    left join stations as s
        on h.station_id = s.station_id
        and s.valid_from < h.aggregation_timestamp + interval 1 hour
        and s.valid_to >= h.aggregation_timestamp + interval 1 hour

),

metrics as (

    select
        *,
        -- nullif chroni przed dzieleniem przez zero: stacje wirtualne bywają zgłaszane
        -- z capacity 0. NULL w liczniku (godzina-luka) propaguje się tutaj sam.
        round(bikes_avg / nullif(capacity, 0) * 100, 1) as raw_occupancy_pct
    from joined

)

select
    -- `* exclude (...)` to DuckDB-only - Databricks ma ten sam efekt pod `* except (...)`.
    * {{ 'exclude' if target.type == 'duckdb' else 'except' }} (raw_occupancy_pct),
    case
        when raw_occupancy_pct > 100 then 100
        else raw_occupancy_pct
    end                                                         as occupancy_pct,
    -- "capacity" (slots) jest wartością nominalną, nie fizycznym limitem - w nextbike/Veturilo
    -- rower można zostawić obok pełnej stacji. ~40% stacji regularnie przekracza slots
    -- (zweryfikowane 2026-11-06) - to nie jest błąd danych, to realna cecha systemu.
    bikes_avg > capacity                                        as is_overflowing
from metrics
