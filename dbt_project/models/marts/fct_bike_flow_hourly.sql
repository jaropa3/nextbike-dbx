{{ config(materialized='table') }}

-- Report: bikes rented (departed) and returned (arrived) per station, per hour.
-- Grain: (station_id, aggregation_date, aggregation_hour). Built on fct_bike_trips -
-- each detected trip contributes exactly one rental count (at start_station_id/
-- start_ts) and one return count (at end_station_id/end_ts), aggregated separately
-- since a trip can straddle an hour boundary (start and end hour can differ).

with trips as (

    select * from {{ ref('fct_bike_trips') }}

),

rentals as (

    select
        start_station_id as station_id,
        cast(start_ts as date) as aggregation_date,
        extract(hour from start_ts)::int as aggregation_hour,
        count(*) as bikes_rented
    from trips
    group by start_station_id, cast(start_ts as date), extract(hour from start_ts)

),

returns as (

    select
        end_station_id as station_id,
        cast(end_ts as date) as aggregation_date,
        extract(hour from end_ts)::int as aggregation_hour,
        count(*) as bikes_returned
    from trips
    group by end_station_id, cast(end_ts as date), extract(hour from end_ts)

),

flow as (

    -- full outer join, not left/right: a station can have rentals with zero returns
    -- in a given hour, or returns with zero rentals - either side alone would drop rows.
    select
        coalesce(r.station_id, t.station_id)             as station_id,
        coalesce(r.aggregation_date, t.aggregation_date) as aggregation_date,
        coalesce(r.aggregation_hour, t.aggregation_hour) as aggregation_hour,
        coalesce(r.bikes_rented, 0)                      as bikes_rented,
        coalesce(t.bikes_returned, 0)                    as bikes_returned
    from rentals as r
    full outer join returns as t
        on r.station_id = t.station_id
        and r.aggregation_date = t.aggregation_date
        and r.aggregation_hour = t.aggregation_hour

)

select
    f.station_id,
    s.station_name,
    f.aggregation_date,
    f.aggregation_hour,
    f.bikes_rented,
    f.bikes_returned
from flow as f
left join {{ ref('int_station_current') }} as s
    on f.station_id = s.station_id
order by f.aggregation_date, f.aggregation_hour, f.station_id
