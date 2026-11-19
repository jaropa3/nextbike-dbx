-- Station freshness / health-check: when did we last hear from each station.
-- Deliberately NOT part of dim_station - a dimension row only gets rewritten when
-- check_cols changes, so a "last seen" column living there would freeze at whatever
-- value it had when the row was last written and quietly lie about freshness on
-- every run in between (see int_station_current's comment on why it was removed
-- from there). Query this model for "is this station still reporting" (docs/runbook.md
-- health check), or join it to dim_station ad hoc when a dashboard needs both current
-- metadata and current freshness side by side.
--
-- table, not view (2026-11-09): this used to be the live/"as of right now" version of
-- this check, by virtue of stg_veturilo itself being a view recomputed from raw data
-- on every query. Now that stg_veturilo is materialized as a table (see its own
-- comment - the UNNEST was too expensive to redo on every query), this model is only
-- ever as fresh as stg_veturilo's last `dbt run`, whether it's a view or a table
-- itself - so making it a table too costs nothing extra and avoids a second
-- from-scratch aggregation over 1.2M+ rows on every read. For a TRUE real-time
-- freshness check against the raw landing zone, see `dbt source freshness` on
-- raw_nextbike instead (models/staging/source.yml) - that one queries the source
-- directly and is not affected by this.
{{ config(materialized='table') }}

select
    station_id,
    max(station_timestamp) as last_seen_at
from {{ ref('stg_veturilo') }}
group by station_id
