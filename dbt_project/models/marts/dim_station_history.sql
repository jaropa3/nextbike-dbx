-- ==============================================================================
-- MODEL: dim_station_history.sql
--
-- CEL MODELU:
-- Mart wrapper nad snapshotem dim_station (snapshots/dim_station.yml). Oddziela
-- kontrakt dla konsumenta (BI, inne zespoły) od szczegółów implementacji dbt:
-- - usuwa dbt_scd_id / dbt_updated_at (czysty hash/mechanika narzędzia, bez
--   znaczenia biznesowego - nikt w BI nie filtruje po dbt_scd_id),
-- - przemianowuje dbt_valid_from/dbt_valid_to -> valid_from/valid_to (prefiks
--   "dbt_" sygnalizuje "szczegół silnika", a to ma być stabilna nazwa kontraktu),
-- - dodaje is_current, żeby konsument nie musiał znać sentinela
--   timestamptz '9999-12-31' (patrz snapshots/dim_station.yml dbt_valid_to_current)
--   i nie powtarzał tego warunku w każdym query z osobna.
--
-- Nazwa "dim_station" jest zajęta przez snapshot (nazwy węzłów w dbt są unikalne
-- globalnie) - stąd dim_station_history: ten model eksponuje PEŁNĄ historię SCD2
-- (wiele wierszy per station_id w czasie), nie tylko wersję aktualną.
--
-- Materializacja: view, nie table - to płytki SELECT bez agregacji/joinów,
-- koszt przeliczenia jest znikomy; trzymanie tego jako kolejnej pełnej kopii
-- tabeli (table) tylko duplikowałoby dane snapshotu bez żadnej korzyści.
--
-- Konsumenci: fct_hourly (join point-in-time, mart -> mart) i BI. Modele intermediate
-- celowo NIE czytają z tego marta (intermediate nie zależy od martów) - one biorą
-- snapshot dim_station + makro scd2_is_current (macros/scd2.sql).
-- ==============================================================================

{{ config(materialized='view') }}

select
    station_id,
    station_name,
    latitude,
    longitude,
    slots_at_station,
    first_observed_at,
    dbt_valid_from as valid_from,
    dbt_valid_to as valid_to,
    {{ scd2_is_current('dbt_valid_to') }} as is_current
from {{ ref('dim_station') }}
order by station_id, valid_from
