{# Needed by int_station_distances (ST_Distance_Spheroid/ST_Point) - DuckDB doesn't
   load the spatial extension by default. Verified here, not assumed: ran INSTALL/LOAD
   + a real ST_Distance_Spheroid call in a throwaway connection before wiring this in
   (2026-11-08).
   DuckDB's extension system doesn't exist on other adapters, so this no-ops
   everywhere else - the spatial models themselves will still need a Databricks-native
   equivalent (H3 / Mosaic) before they can actually run on that target. #}
{% macro load_spatial_extension() %}
  {% if target.type == 'duckdb' %}
    INSTALL spatial; LOAD spatial;
  {% else %}
    SELECT 1;
  {% endif %}
{% endmacro %}
