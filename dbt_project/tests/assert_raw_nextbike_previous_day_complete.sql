-- Returns one row per hour of yesterday (UTC) that has too few snapshots in raw.
-- Event time (ingest_date/ingest_hour), not loaded_at: catches gaps that already healed
-- and that source freshness on loaded_at cannot see.
--
-- error only on databricks, where the load is scheduled; on dev (DuckDB) raw is filled by a
-- manual S3 pull, so a gap there usually means "didn't pull yesterday", not a broken pipeline.
--
-- target.type, not target.name: the Databricks job generates its own profile and calls the
-- target 'databricks_cluster', so a check on the name silently fell back to warn there.
{{ config(severity = 'error' if target.type == 'databricks' else 'warn') }}

with expected_hours as (

    -- generate_series builds numbers via power(2, i), which returns DOUBLE on DuckDB
    select cast(generated_number - 1 as bigint) as ingest_hour
    from ( {{ dbt_utils.generate_series(24) }} ) as series

),

loaded_per_hour as (

    select
        ingest_hour,
        count(*) as snapshot_count
    from {{ source('raw', 'raw_nextbike') }}
    where ingest_date = cast({{ dbt.dateadd('day', -1, 'current_date') }} as date)
    group by ingest_hour

)

select
    e.ingest_hour,
    coalesce(l.snapshot_count, 0) as snapshot_count
from expected_hours as e
-- left join from the full 24-hour spine: an hour with zero rows has no group in
-- loaded_per_hour at all, so an inner join would silently hide the worst gap.
left join loaded_per_hour as l
    on l.ingest_hour = e.ingest_hour
-- Lambda fires every minute (~60/hour); single lost minutes are normal (2026-11-10 had 1439),
-- so the default allows up to 10 missing snapshots per hour before failing.
where coalesce(l.snapshot_count, 0) < {{ var('raw_min_snapshots_per_hour') }}
