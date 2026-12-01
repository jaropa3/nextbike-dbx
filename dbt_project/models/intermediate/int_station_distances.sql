-- ==============================================================================
-- MODEL: int_station_distances.sql
-- MATERIALIZACJA: table (zwykła tabela w DuckDB) - zgodnie z resztą warstwy
-- intermediate (int_hourly, int_station_current też są table).
--
-- CEL MODELU:
-- 1. Pre-kalkulacja macierzy odległości geodezyjnych między wszystkimi stacjami.
-- 2. Uzasadnienie: liczymy ST_Distance_Spheroid raz dla ~N*N par stacji, zamiast
--    wywoływać ją dla każdego z milionów przejazdów w fct_bike_trips.
--
-- PRZENIESIONE z models/marts/dim_station_distances.sql (2026-11-08): to jest
-- krok pomocniczy dla fct_bike_trips, nie samodzielny mart konsumowany przez BI -
-- stąd intermediate + prefiks int_, nie dim_. Wcześniej był materialized='external'
-- (parquet w data/silver/) - zmienione na 'table', bo nikt poza fct_bike_trips nie
-- czyta tego pliku, a external wymagał ręcznie tworzonego katalogu na dysku
-- (DuckDB COPY nie tworzy brakujących katalogów - IO Error, nie auto-mkdir).
--
-- KOREKTY względem wklejonego szkicu (zweryfikowane w tym projekcie, nie z pamięci -
-- patrz czat 2026-11-08):
-- - ref('dim_stations') -> ref('dim_station') - modelu w liczbie mnogiej nie ma;
--   dim_station to snapshot SCD2 zdefiniowany w snapshots/dim_station.yml.
-- - kolumny id/station_uid -> station_id - dim_station nie ma surogatu "id" ani
--   kolumny "station_uid"; jedyny biznesowy klucz to station_id (string z citybik.es).
-- - rozszerzenie "spatial" (ST_Distance_Spheroid/ST_Point) nie jest domyślnie
--   wczytane w DuckDB - dodane INSTALL/LOAD do dbt_project.yml on-run-start.
-- - dim_station to SCD2 (wiele wersji per station_id w czasie) - CTE poniżej bierze
--   tylko aktualną wersję (makro scd2_is_current: dbt_valid_to = sentinel 9999-12-31,
--   nie `is null`); bez tego filtra CROSS JOIN pomnożyłby pary przez każdą
--   historyczną wersję metadanych każdej stacji.
-- - czyta snapshot dim_station bezpośrednio, nie mart dim_station_history (2026-11-30):
--   intermediate nie może zależeć od martów (odwrócenie warstw) - mart to kontrakt
--   dla BI, a jego zmiana nie może po cichu psuć fct_bike_trips i dalszych modeli.
-- ==============================================================================

{{ config(materialized='table') }}

with current_stations as (

    select
        station_id,
        station_name,
        latitude,
        longitude
    from {{ ref('dim_station') }}
    where {{ scd2_is_current('dbt_valid_to') }}
      and latitude is not null
      and longitude is not null

)

select
    s1.station_id as start_station_id,
    s1.station_name as start_station_name,
    s1.latitude as start_latitude,
    s1.longitude as start_longitude,

    s2.station_id as end_station_id,
    s2.station_name as end_station_name,
    s2.latitude as end_latitude,
    s2.longitude as end_longitude,

    -- Ta sama stacja -> 0.0 km bez wołania ST_Distance_Spheroid (i bez ryzyka,
    -- że zwróci coś niezerowego dla identycznych współrzędnych przez błąd zmiennoprzecinkowy).
    --
    -- ST_Distance_Spheroid/ST_Point to funkcje rozszerzenia spatial DuckDB - Databricks
    -- nie ma w czystym SQL żadnego odpowiednika (pełne wsparcie geoprzestrzenne wymaga
    -- doinstalowania biblioteki typu Mosaic/Sedona na klastrze). Zamiast podmieniać nazwę
    -- funkcji 1:1, Databricks liczy ten sam dystans wzorem Haversine'a - czystą
    -- trygonometrią (sin/cos/asin/radians), bez żadnego rozszerzenia, więc działa
    -- identycznie na każdym silniku SQL. Koszt: Haversine liczy po idealnej kuli, nie
    -- elipsoidzie jak ST_Distance_Spheroid - różnica rzędu ułamków metra na dystansach
    -- miejskich (zweryfikowane na warehouse 2026-11-10: Centralna-Lotnisko ~7.6km,
    -- zgadza się z realnym dystansem), bez praktycznego znaczenia tutaj.
    case
        when s1.station_id = s2.station_id then 0.0
        {% if target.type == 'duckdb' %}
        else round(
            st_distance_spheroid(
                st_point(s1.longitude, s1.latitude),
                st_point(s2.longitude, s2.latitude)
            ) / 1000.0,
            3
        )
        {% else %}
        else round(
            2 * 6371 * asin(sqrt(
                power(sin(radians(s2.latitude - s1.latitude) / 2), 2) +
                cos(radians(s1.latitude)) * cos(radians(s2.latitude)) *
                power(sin(radians(s2.longitude - s1.longitude) / 2), 2)
            )),
            3
        )
        {% endif %}
    end as distance_km

from current_stations as s1
cross join current_stations as s2
order by start_station_id, end_station_id
