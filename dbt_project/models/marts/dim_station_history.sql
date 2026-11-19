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
--   i nie powtarzał tego warunku w każdym query z osobna (tak jak dziś robi to
--   int_station_distances.sql).
--
-- Nazwa "dim_station" jest zajęta przez snapshot (nazwy węzłów w dbt są unikalne
-- globalnie) - stąd dim_station_history: ten model eksponuje PEŁNĄ historię SCD2
-- (wiele wierszy per station_id w czasie), nie tylko wersję aktualną.
--
-- Materializacja: view, nie table - to płytki SELECT bez agregacji/joinów,
-- koszt przeliczenia jest znikomy; trzymanie tego jako kolejnej pełnej kopii
-- tabeli (table) tylko duplikowałoby dane snapshotu bez żadnej korzyści.
--
-- UWAGA: na dziś nic w pipeline nie czyta z tego modelu - int_station_distances.sql
-- i fct_hourly.sql wciąż czytają bezpośrednio z surowego snapshotu dim_station.
-- To świadoma decyzja z rozmowy (2026-11-09): minimalna zmiana, bez migracji
-- istniejących ref() - do rozważenia osobno, czy przełączyć je na ten wrapper.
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
    -- timestamptz to DuckDB-owy typ; Databricks ma jeden TIMESTAMP (patrz ten sam fix
    -- w snapshots/dim_station.yml i stg_veturilo.sql).
    dbt_valid_to = {{ 'timestamptz' if target.type == 'duckdb' else 'timestamp' }} '9999-12-31' as is_current
from {{ ref('dim_station') }}
order by station_id, valid_from
