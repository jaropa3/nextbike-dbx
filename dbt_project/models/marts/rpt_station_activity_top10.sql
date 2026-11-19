-- Top 10 most and least active stations by average daily moves, separately for working and
-- non-working days.
-- Average = total moves / all days of that type in the data, not / days the station was
-- active: a day without trips counts as 0 instead of being skipped, which would inflate
-- quiet stations. Ranks only stations with at least one move in that day type.
-- Only complete days count: a partial day would enter the denominator as a full day and
-- drag every average down. Unlike the daily report, a flag can't fix this after the fact.
{% set top_n = 10 %}
{{ config(materialized='table') }}

with daily_activity as (
    select
        r.aggregation_date,
        -- Same working-day definition as int_hourly: not a weekend and not a holiday.
        not (d.is_weekend or d.is_holiday) as is_working_day,
        r.station_id,
        r.station_name,
        r.total_moves
    from {{ ref('fct_rebalancing_candidates') }} as r
    inner join {{ ref('dim_dates') }} as d
        on r.aggregation_date = d.date
    inner join {{ ref('int_day_coverage') }} as c
        on r.aggregation_date = c.observation_date
    where c.is_complete_day
),

days_per_type as (
    select
        is_working_day,
        count(distinct aggregation_date) as days_in_period
    from daily_activity
    group by is_working_day
),

station_averages as (
    select
        a.is_working_day,
        a.station_id,
        a.station_name,
        count(*) as active_days,
        p.days_in_period,
        sum(a.total_moves) * 1.0 / p.days_in_period as avg_daily_moves
    from daily_activity as a
    inner join days_per_type as p
        on a.is_working_day = p.is_working_day
    group by a.is_working_day, a.station_id, a.station_name, p.days_in_period
),

ranked as (
    select
        is_working_day,
        station_id,
        station_name,
        avg_daily_moves,
        active_days,
        days_in_period,
        row_number() over (partition by is_working_day order by avg_daily_moves desc, station_id) as most_active_rank,
        row_number() over (partition by is_working_day order by avg_daily_moves asc, station_id) as least_active_rank
    from station_averages
)

select
    is_working_day,
    'most_active' as ranking,
    most_active_rank as activity_rank,
    station_id,
    station_name,
    round(avg_daily_moves, 2) as avg_daily_moves,
    active_days,
    days_in_period
from ranked
where most_active_rank <= {{ top_n }}

union all

select
    is_working_day,
    'least_active' as ranking,
    least_active_rank as activity_rank,
    station_id,
    station_name,
    round(avg_daily_moves, 2) as avg_daily_moves,
    active_days,
    days_in_period
from ranked
where least_active_rank <= {{ top_n }}
