-- Daily report: the most and least active stations per day, by total moves (rentals + returns).
-- Ranks only stations with at least one move that day (fct_rebalancing_candidates has no
-- zero rows) - a fully idle station is an outage signal, not a "least active" one.
-- Ties are broken by station_id so the top N is deterministic between runs.
-- Incomplete days are kept but flagged: a partial day's ranking is not comparable.
{% set top_n = 3 %}
{{ config(materialized='table') }}

with daily_activity as (
    select
        r.aggregation_date,
        -- Same working-day definition as int_hourly: not a weekend and not a holiday.
        not (d.is_weekend or d.is_holiday) as is_working_day,
        coalesce(c.is_complete_day, false) as is_complete_day,
        r.station_id,
        r.station_name,
        r.total_moves
    from {{ ref('fct_rebalancing_candidates') }} as r
    inner join {{ ref('dim_dates') }} as d
        on r.aggregation_date = d.date
    left join {{ ref('int_day_coverage') }} as c
        on r.aggregation_date = c.observation_date
),

ranked as (
    select
        aggregation_date,
        is_working_day,
        is_complete_day,
        station_id,
        station_name,
        total_moves,
        row_number() over (partition by aggregation_date order by total_moves desc, station_id) as most_active_rank,
        row_number() over (partition by aggregation_date order by total_moves asc, station_id) as least_active_rank
    from daily_activity
)

select
    aggregation_date,
    is_working_day,
    is_complete_day,
    'most_active' as ranking,
    most_active_rank as activity_rank,
    station_id,
    station_name,
    total_moves
from ranked
where most_active_rank <= {{ top_n }}

union all

select
    aggregation_date,
    is_working_day,
    is_complete_day,
    'least_active' as ranking,
    least_active_rank as activity_rank,
    station_id,
    station_name,
    total_moves
from ranked
where least_active_rank <= {{ top_n }}
