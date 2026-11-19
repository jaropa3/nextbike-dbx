-- ==============================================================================
-- MODEL: fct_station_daily.sql
--
-- CEL MODELU:
-- Dzienne podsumowanie stanu stacji: średnie/min/max dostępnych rowerów i wolnych
-- miejsc, oraz ile GODZIN w ciągu dnia stacja była w pełni pusta albo w pełni
-- pełna - prosty proxy "awarii" (bez pełnej detekcji epizodów na surowych
-- snapshotach - to byłby osobny, dokładniejszy model, jeśli kiedyś potrzebny).
-- Grain: (station_id, aggregation_date).
--
-- "Cała godzina pusta/pełna": available_bikes_avg (średnia po snapshotach W TEJ
-- GODZINIE, z int_hourly) = 0 oznacza, że KAŻDY snapshot w tej godzinie miał
-- 0 rowerów - nie chwilowy spadek, tylko cała godzina bez roweru na stacji.
-- Analogicznie empty_slots_avg = 0 dla "pełnej" stacji.
--
-- station_name NIE jest grupowany razem z int_hourly - nazwa stacji może się
-- zmienić w czasie (śledzi to dim_station_history), więc dociągamy ją jako
-- aktualną wartość z int_station_current, tak jak w fct_bike_flow_hourly
-- (fakt i wymiar rozłączone).
-- ==============================================================================

{{ config(materialized='table') }}

with hourly as (

    select
        station_id,
        aggregation_date,
        is_working_day,
        available_bikes_avg,
        empty_slots_avg
    from {{ ref('int_hourly') }}

),

daily as (

    select
        station_id,
        aggregation_date,
        -- is_working_day jest identyczne dla każdej godziny tego samego dnia
        -- (dociągnięte z dim_dates po samej dacie w int_hourly) - max() tylko
        -- wybiera tę jedną wartość, nie agreguje różnych.
        max(is_working_day) as is_working_day,
        round(avg(available_bikes_avg), 2) as available_bikes_avg,
        min(available_bikes_avg) as available_bikes_min,
        max(available_bikes_avg) as available_bikes_max,
        round(avg(empty_slots_avg), 2) as empty_slots_avg,
        count(*) as hours_observed,
        count(*) filter (where available_bikes_avg = 0) as hours_empty,
        count(*) filter (where empty_slots_avg = 0) as hours_full
    from hourly
    group by station_id, aggregation_date

)

select
    d.station_id,
    s.station_name,
    d.aggregation_date,
    d.is_working_day,
    d.available_bikes_avg,
    d.available_bikes_min,
    d.available_bikes_max,
    d.empty_slots_avg,
    d.hours_observed,
    d.hours_empty,
    d.hours_full
from daily as d
left join {{ ref('int_station_current') }} as s
    on d.station_id = s.station_id
order by d.aggregation_date, d.station_id
