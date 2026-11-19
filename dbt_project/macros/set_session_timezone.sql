{# Pins the session to UTC on duckdb - dbt-duckdb's snapshot_get_time() hardcodes
   now()::timestamp local to the session, so without this a `dbt snapshot` run would
   pick up whatever TimeZone the laptop/CI/AWS host defaults to.
   DuckDB's `SET TimeZone=` assignment syntax is adapter-specific and errors out
   verbatim on other adapters (e.g. Databricks: "Unsupported configuration
   TimeZone='UTC'"), so this no-ops everywhere else.
   Verified Databricks SQL Warehouse session is UTC by default (2026-11-09) - no
   equivalent SET statement needed there. #}
{% macro set_session_timezone() %}
  {% if target.type == 'duckdb' %}
    SET TimeZone='UTC';
  {% else %}
    SELECT 1;
  {% endif %}
{% endmacro %}
