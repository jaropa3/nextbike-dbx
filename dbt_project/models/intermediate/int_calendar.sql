{{ config(materialized='table') }}

-- Calendar logic (date spine + weekend/holiday flags) kept BELOW the marts layer, so that
-- intermediate models (int_hourly) can use it without depending on a mart - marts are the
-- public contract for BI, not building blocks for lower layers. dim_dates only exposes it.

-- Calendar covering the range the pipeline reports on.
--
-- A model rather than a seed: the dates are generated, and a ~1k-row CSV of things a SELECT can
-- compute would rot the moment the range needs extending. Only the part no formula produces —
-- which days are public holidays — is hand-maintained, as seeds/holidays.csv.
--
-- Range is fixed rather than derived from observed data on purpose: a calendar that shrinks
-- when ingestion stalls would make gaps invisible in exactly the reports meant to reveal them.

with spine as (

    -- generate_series() called in a SELECT list (no FROM) returns one row holding the whole
    -- range as a TIMESTAMP[] - unnest() is what turns that single array into one row per date.
    -- Neither generate_series() nor unnest() exist on Databricks/Spark - its equivalent pair
    -- is sequence()+explode() (same shape: one array literal, exploded into one row per date).
    {% if target.type == 'duckdb' %}
    select unnest(generate_series(
        date '2025-01-01',
        date '2027-12-31',
        interval '1 day'
    ))::date as date
    {% else %}
    select explode(sequence(
        date '2025-01-01',
        date '2027-12-31',
        interval 1 day
    )) as date
    {% endif %}

),

holidays as (

    select date from {{ ref('holidays') }}

),

with_dow as (

    select
        date,
        -- 0 = Sunday, matching EXTRACT(DOW) rather than ISO (Postgres/DuckDB convention) -
        -- but on Databricks/Spark EXTRACT(DOW) is 1=Sunday..7=Saturday, not 0=Sunday..6=Saturday.
        -- Verified directly on the warehouse (2026-11-10): same function name, different
        -- indexing. Shift by 1 there so "dow" means the same day-of-week number on both
        -- engines, not just one that happens to pass a [0,6] range test.
        {{ 'extract(dow from date)' if target.type == 'duckdb' else '(extract(dow from date) - 1)' }}::smallint as dow,
        extract(week from date)::smallint as week
    from spine

)

select
    s.date,
    s.dow,
    s.week,
    s.dow in (0, 6)      as is_weekend,
    h.date is not null   as is_holiday
from with_dow as s
left join holidays as h on h.date = s.date
