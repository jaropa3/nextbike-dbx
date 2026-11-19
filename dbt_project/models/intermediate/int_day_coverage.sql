-- Which days have full snapshot coverage. A day is complete when every one of its 24 hours
-- has at least one snapshot - catches both the still-running current day and outage days
-- (e.g. the pipeline starting mid-day), which a "last day only" rule would miss.
-- Dates and hours use the dbt session timezone - the same cast(... as date) that
-- fct_bike_flow_hourly uses for aggregation_date, so the two always line up.
{{ config(materialized='table') }}

select
    cast(station_timestamp as date) as observation_date,
    count(distinct extract(hour from station_timestamp)) as hours_observed,
    count(distinct extract(hour from station_timestamp)) = 24 as is_complete_day
from {{ ref('stg_veturilo') }}
group by cast(station_timestamp as date)
