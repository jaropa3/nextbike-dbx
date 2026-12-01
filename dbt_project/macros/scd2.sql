{# SCD2 "high date" sentinel: dbt_valid_to of the current version of a row.
   Single source of truth for every model that needs "is this the current version".
   snapshots/dim_station.yml (dbt_valid_to_current) repeats the literal, because YAML
   snapshot configs cannot call custom macros - change BOTH places together.
   timestamptz is DuckDB's zone-aware type; Databricks has a single TIMESTAMP type. #}
{% macro scd2_high_date() %}
  {{- 'timestamptz' if target.type == 'duckdb' else 'timestamp' }} '9999-12-31'
{%- endmacro %}


{# Boolean expression: true for the current SCD2 version.
   Equality against the sentinel, not `is null` - the snapshot stamps current rows with
   scd2_high_date() (see snapshots/dim_station.yml), so `is null` silently matches nothing
   except legacy rows written before the sentinel was configured. #}
{% macro scd2_is_current(valid_to_column='dbt_valid_to') %}
  {{- valid_to_column }} = {{ scd2_high_date() }}
{%- endmacro %}
