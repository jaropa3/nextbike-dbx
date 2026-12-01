{{ config(materialized='view') }}

-- Consumer-facing date dimension (BI, rpt_* models). All calendar logic lives in
-- intermediate/int_calendar.sql - this mart is a thin, stable contract over it, the same
-- wrapper pattern as dim_station_history over the dim_station snapshot.
-- view, not table: a shallow SELECT over ~1k rows, a second physical copy buys nothing.

select
    date,
    dow,
    week,
    is_weekend,
    is_holiday
from {{ ref('int_calendar') }}
