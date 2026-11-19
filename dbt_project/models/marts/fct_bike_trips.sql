-- ==============================================================================
-- MODEL: fct_bike_trips.sql
--
-- CEL MODELU:
-- 1. Tabela faktów: wykrywanie rzeczywistych podróży rowerowych.
-- 2. Algorytm: jeśli ten sam rower w kolejnych obserwacjach zmienia stację (A != B),
--    między tymi dwoma zdarzeniami odbyła się podróż.
-- 3. LEAD() w oknie analitycznym: PARTITION BY bike_uid ORDER BY station_timestamp
--    (ziarno sekund/minut z int_bike_states - ingest_hour byłby za grubym ziarnem,
--    patrz komentarz w int_bike_states.sql).
-- 4. Dołącza dystans z int_station_distances (1 JOIN zamiast przeliczania
--    ST_Distance dla każdego przejazdu z osobna).
-- 5. Odrzuca artefakty: podróże < 1 min, > 12h, oraz "podróże" > 45 km/h (transport
--    serwisowy/laweta, nie jazda miejska).
--
-- KOREKTA względem wklejonego szkicu: station_uid -> station_id (int_bike_states
-- i int_station_distances używają station_id jako biznesowego klucza - station_uid
-- nie istnieje w tym projekcie, patrz czat).
-- ==============================================================================

{{ config(materialized='table') }}

with station_changes as (

    select
        bike_uid,
        station_id as start_station_id,
        station_timestamp as start_ts,
        lead(station_id) over (partition by bike_uid order by station_timestamp) as next_station_id,
        lead(station_timestamp) over (partition by bike_uid order by station_timestamp) as next_ts
    from {{ ref('int_bike_states') }}

),

trips_raw as (

    -- next_station_id is not null odrzuca ostatnią obserwację w serii każdego roweru
    -- (brak kolejnego zdarzenia -> nie wiadomo, czy/dokąd rower pojechał dalej).
    select
        bike_uid,
        start_station_id,
        next_station_id as end_station_id,
        start_ts,
        next_ts as end_ts,
        cast(next_ts as date) as dt,
        -- date_diff() istnieje po obu stronach, ale jednostka to DuckDB string literal
        -- ('minute'), a Databricks chce ten sam identyfikator bez cudzysłowów (minute) -
        -- z cudzysłowem traktuje go jako nierozpoznaną jednostkę (zweryfikowane 2026-11-10).
        date_diff({{ "'minute'" if target.type == 'duckdb' else 'minute' }}, start_ts, next_ts) as duration_minutes
    from station_changes
    where next_station_id is not null
      and start_station_id != next_station_id

),

trips_with_distance as (

    select
        t.bike_uid,
        t.start_station_id,
        t.end_station_id,
        t.start_ts,
        t.end_ts,
        t.dt,
        t.duration_minutes,
        d.distance_km
    from trips_raw as t
    left join {{ ref('int_station_distances') }} as d
        on t.start_station_id = d.start_station_id
       and t.end_station_id = d.end_station_id
    -- < 1 min: artefakt danych (rower "pojawił się i zniknął" w tej samej minucie)
    -- > 720 min (12h): awaria API, porzucony rower poza stacją, błąd systemowy
    where t.duration_minutes between 1 and 720

)

select
    bike_uid,
    start_station_id,
    end_station_id,
    start_ts,
    end_ts,
    dt,
    duration_minutes,
    round(distance_km, 3) as distance_km,
    round(distance_km / (duration_minutes / 60.0), 2) as speed_kmh
from trips_with_distance
-- > 45 km/h: transport roweru busem serwisowym/lawetą, nie jazda miejska
-- (zgodnie z opisem i testem accepted_range w models/marts/models.yml).
where (distance_km / (duration_minutes / 60.0)) <= 45.0
order by dt, start_ts, end_ts
