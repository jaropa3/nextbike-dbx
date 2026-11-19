-- ==============================================================================
-- MODEL: fct_rebalancing_candidates.sql
--
-- CEL MODELU:
-- Flaguje dni, w których dana stacja miała silnie niezbalansowany ruch rowerów
-- (dużo więcej wypożyczeń niż zwrotów, albo odwrotnie) - w realnym bike-sharingu
-- to sygnał dla serwisu, że rowery trzeba fizycznie przewieźć ciężarówką
-- (ang. truck-based/manual rebalancing), bo stacja sama się nie zbalansuje.
-- Grain: (station_id, aggregation_date).
--
-- Próg 0.6 / min. 10 ruchów dziennie to ILUSTRACYJNA heurystyka, nie
-- skalibrowana wartość biznesowa - w realnej firmie ten próg ustala się na
-- podstawie danych operacyjnych (np. ile rowerów faktycznie trzeba dowieźć),
-- nie z góry. Nie traktuj tego jako "prawidłowej" granicy.
-- ==============================================================================

{{ config(materialized='table') }}

with daily_flow as (

    -- station_name jest tu bezpieczne w group by: fct_bike_flow_hourly dociąga
    -- je z int_station_current (aktualna wersja), więc dla danego station_id
    -- wartość jest identyczna w każdym wierszu - bez ryzyka rozbicia grain.
    select
        station_id,
        station_name,
        aggregation_date,
        sum(bikes_rented) as bikes_rented,
        sum(bikes_returned) as bikes_returned
    from {{ ref('fct_bike_flow_hourly') }}
    group by station_id, station_name, aggregation_date

),

imbalance as (

    select
        station_id,
        station_name,
        aggregation_date,
        bikes_rented,
        bikes_returned,
        bikes_returned - bikes_rented as net_flow,
        bikes_rented + bikes_returned as total_moves,
        -- -1 = wszystko wypożyczenia (stacja się wyludnia z rowerów), +1 = wszystko
        -- zwroty (stacja się zapełnia), 0 = w pełni zbalansowana.
        round(
            (bikes_returned - bikes_rented)::double
                / nullif(bikes_rented + bikes_returned, 0),
            2
        ) as imbalance_ratio
    from daily_flow

)

select
    station_id,
    station_name,
    aggregation_date,
    bikes_rented,
    bikes_returned,
    net_flow,
    total_moves,
    imbalance_ratio,
    -- Minimalny ruch (10), żeby nie flagować stacji z 1 wypożyczeniem i 0 zwrotów
    -- jako "w 100% niezbalansowanej" - to szum z małej liczby obserwacji, nie sygnał.
    (total_moves >= 10 and abs(imbalance_ratio) >= 0.6) as is_rebalancing_candidate
from imbalance
order by aggregation_date, station_id
