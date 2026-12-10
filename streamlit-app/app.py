"""Dashboard: reads the dbt marts baked into data/duckdb/nextbike.duckdb (main schema).

One tab per mart under dbt_project/models/marts/ (dim_dates excluded - it's a pure
calendar dimension with nothing to plot on its own). Station choice and the station
map live above the tabs since they're shared context, not specific to any one mart.

Same shape as the reference app in dane-analizy/veturilo-project/streamlit-app/app.py:
a shared cached DuckDB connection, folium maps, plotly charts. Queries here are ad-hoc
(not dbt models), so they use DuckDB-only syntax (dynamic INTERVAL) freely - this app
only ever points at the DuckDB file, never at Databricks.
"""

import itertools
import json
from datetime import UTC, datetime
from pathlib import Path

import duckdb
import folium
import pandas as pd
import plotly.graph_objects as go
import streamlit as st
from streamlit_folium import st_folium

from config import PROJECT_ROOT, WarehouseSettings

st.set_page_config(page_title="Nextbike / Veturilo", layout="wide")


# 1. One shared read-only connection, cached across reruns/widget interactions.
# read_only=True: this file is dbt's own build target (`dbt run` writes to it) -
# the dashboard must never be the thing holding a write lock on it.
@st.cache_resource
def get_db_connection() -> duckdb.DuckDBPyConnection:
    db_path = WarehouseSettings().dbt_duckdb_path
    if not db_path.exists():
        # Fail fast with a message pointing at the actual missing precondition,
        # instead of a bare FileNotFoundError traceback mid-render.
        st.error(
            f"Nie znaleziono {db_path} - odpal najpierw `cd dbt_project && uv run dbt run`."
        )
        st.stop()
    # DuckDB defaults to the host's time zone and renders every TIMESTAMPTZ in it - pin UTC, the
    # zone the marts use, so the dashboard looks the same on a laptop and on a server.
    return duckdb.connect(str(db_path), read_only=True, config={"TimeZone": "UTC"})


@st.cache_data
def load_station_directory() -> pd.DataFrame:
    con = get_db_connection()
    return con.execute(
        """
        SELECT
            station_id,
            station_name,
            latitude,
            longitude,
            slots_at_station AS capacity
        FROM int_station_current
        ORDER BY station_name
        """
    ).df()


# --- fct_hourly ---------------------------------------------------------------


@st.cache_data
def load_station_occupancy(station_id: str) -> pd.DataFrame:
    con = get_db_connection()
    return con.execute(
        """
        SELECT aggregation_timestamp, bikes_avg, capacity, occupancy_pct
        FROM fct_hourly
        WHERE station_id = ?
        ORDER BY aggregation_timestamp
        """,
        [station_id],
    ).df()


# --- fct_bike_flow_hourly -------------------------------------------------------


@st.cache_data
def load_station_flow(station_id: str) -> pd.DataFrame:
    con = get_db_connection()
    return con.execute(
        """
        SELECT
            aggregation_date + INTERVAL (aggregation_hour) HOUR AS hour_ts,
            bikes_rented,
            bikes_returned
        FROM fct_bike_flow_hourly
        WHERE station_id = ?
        ORDER BY hour_ts
        """,
        [station_id],
    ).df()


# --- fct_bike_trips (OD flows are an ad-hoc aggregation, not a dedicated mart) --


@st.cache_data
def load_destination_routes(station_id: str) -> pd.DataFrame:
    con = get_db_connection()
    return con.execute(
        """
        SELECT
            e.station_name AS "Stacja docelowa",
            COUNT(*) AS "Przejazdy",
            ROUND(AVG(t.distance_km), 2) AS "Dystans (km)",
            ROUND(AVG(t.duration_minutes), 1) AS "Śr. czas (min)"
        FROM fct_bike_trips AS t
        JOIN int_station_current AS e ON e.station_id = t.end_station_id
        WHERE t.start_station_id = ?
          AND t.end_station_id <> t.start_station_id
        GROUP BY e.station_name
        ORDER BY "Przejazdy" DESC
        """,
        [station_id],
    ).df()


@st.cache_data
def load_selected_route(station_id: str, destination_name: str) -> pd.DataFrame:
    con = get_db_connection()
    return con.execute(
        """
        SELECT
            s.station_name AS start_station_name,
            s.latitude AS start_latitude,
            s.longitude AS start_longitude,
            e.station_name AS end_station_name,
            e.latitude AS end_latitude,
            e.longitude AS end_longitude,
            COUNT(*) AS trips_count
        FROM fct_bike_trips AS t
        JOIN int_station_current AS s ON s.station_id = t.start_station_id
        JOIN int_station_current AS e ON e.station_id = t.end_station_id
        WHERE t.start_station_id = ?
          AND e.station_name = ?
        GROUP BY ALL
        """,
        [station_id, destination_name],
    ).df()


# --- fct_station_daily ----------------------------------------------------------


@st.cache_data
def load_station_daily(station_id: str) -> pd.DataFrame:
    con = get_db_connection()
    return con.execute(
        """
        SELECT
            aggregation_date,
            available_bikes_avg,
            available_bikes_min,
            available_bikes_max,
            empty_slots_avg,
            hours_observed,
            hours_empty,
            hours_full
        FROM fct_station_daily
        WHERE station_id = ?
        ORDER BY aggregation_date
        """,
        [station_id],
    ).df()


# --- fct_rebalancing_candidates -------------------------------------------------


@st.cache_data
def load_rebalancing_leaderboard(top_n: int = 15) -> pd.DataFrame:
    con = get_db_connection()
    return con.execute(
        """
        SELECT
            station_name,
            COUNT(*) FILTER (WHERE is_rebalancing_candidate) AS rebalancing_days,
            COUNT(*) AS days_observed
        FROM fct_rebalancing_candidates
        GROUP BY station_name
        ORDER BY rebalancing_days DESC
        LIMIT ?
        """,
        [top_n],
    ).df()


@st.cache_data
def load_rebalancing_for_station(station_id: str) -> pd.DataFrame:
    con = get_db_connection()
    return con.execute(
        """
        SELECT aggregation_date, net_flow, total_moves, imbalance_ratio, is_rebalancing_candidate
        FROM fct_rebalancing_candidates
        WHERE station_id = ?
        ORDER BY aggregation_date
        """,
        [station_id],
    ).df()


# --- rpt_station_activity_* -----------------------------------------------------


@st.cache_data
def load_activity_top10(is_working_day: bool) -> pd.DataFrame:
    con = get_db_connection()
    return con.execute(
        """
        SELECT ranking, activity_rank, station_name, avg_daily_moves, active_days, days_in_period
        FROM rpt_station_activity_top10
        WHERE is_working_day = ?
        ORDER BY ranking, activity_rank
        """,
        [is_working_day],
    ).df()


@st.cache_data
def load_activity_daily(is_working_day: bool) -> pd.DataFrame:
    con = get_db_connection()
    return con.execute(
        """
        SELECT aggregation_date, ranking, activity_rank, station_name, total_moves
        FROM rpt_station_activity_daily
        WHERE is_working_day = ?
        ORDER BY aggregation_date DESC, ranking DESC, activity_rank
        """,
        [is_working_day],
    ).df()


# --- dim_station_history --------------------------------------------------------


@st.cache_data
def load_station_history(station_id: str) -> pd.DataFrame:
    con = get_db_connection()
    return con.execute(
        """
        SELECT station_name, slots_at_station AS capacity, valid_from, valid_to, is_current
        FROM dim_station_history
        WHERE station_id = ?
        ORDER BY valid_from
        """,
        [station_id],
    ).df()


@st.cache_data
def count_stations_with_history_changes() -> int:
    con = get_db_connection()
    return con.execute(
        """
        SELECT COUNT(*)
        FROM (SELECT station_id FROM dim_station_history GROUP BY station_id HAVING COUNT(*) > 1)
        """
    ).fetchone()[0]


# --- overview (warehouse metadata, not a mart) ----------------------------------
# ttl=300: unlike the marts, these numbers change with every load, so an unbounded
# cache would show a stale "last load" until the app restarts.


@st.cache_data(ttl=300)
def load_database_size() -> str:
    con = get_db_connection()
    return con.execute("SELECT database_size FROM pragma_database_size()").fetchone()[0]


@st.cache_data(ttl=300)
def load_raw_stats() -> pd.Series:
    con = get_db_connection()
    return (
        con.execute(
            """
            SELECT
                COUNT(*) AS raw_files,
                COUNT(DISTINCT loaded_at) AS load_batches,
                MIN(loaded_at) AS first_loaded_at,
                MAX(loaded_at) AS last_loaded_at,
                MIN(ingest_date) AS first_ingest_date,
                -- Event-time freshness (newest API snapshot), as opposed to load-time
                -- freshness above: a load that ran 1 min ago can still carry hours-old
                -- data if the Lambda / S3 pull stalled. Partitions are UTC.
                MAX(ingest_date + INTERVAL (ingest_hour) HOUR) AS last_snapshot_hour_utc
            FROM raw_nextbike
            """
        )
        .df()
        .iloc[0]
    )


@st.cache_data(ttl=300)
def load_table_inventory() -> pd.DataFrame:
    con = get_db_connection()
    # estimated_size comes from DuckDB's catalog (no table scan) - exact for append-only
    # tables, approximate after deletes (e.g. the incremental merge into stg_veturilo).
    # Views have no stored rows, hence NULL.
    return con.execute(
        """
        SELECT
            t.table_name AS "Obiekt",
            CASE t.table_type WHEN 'VIEW' THEN 'widok' ELSE 'tabela' END AS "Typ",
            d.estimated_size AS "Wiersze (szac.)"
        FROM information_schema.tables AS t
        LEFT JOIN duckdb_tables() AS d
            ON d.schema_name = t.table_schema AND d.table_name = t.table_name
        WHERE t.table_schema = 'main'
        ORDER BY d.estimated_size DESC NULLS LAST
        """
    ).df()


def format_age(moment: datetime) -> str:
    minutes = int((datetime.now(UTC) - moment).total_seconds() // 60)
    if minutes < 60:
        return f"{minutes} min temu"
    if minutes < 48 * 60:
        return f"{minutes // 60} h temu"
    return f"{minutes // (24 * 60)} dni temu"


# --- data lineage (read from dbt's own manifest, not hand-drawn) ----------------
# manifest.json is regenerated by every `dbt parse/compile/build`, so the graph below
# can never drift from the actual ref()/source() calls - a hand-maintained diagram would.

DBT_MANIFEST_PATH = PROJECT_ROOT / "dbt_project" / "target" / "manifest.json"

# Medallion naming (Databricks) mapped onto dbt's own folder convention. Not 1:1 by
# definition: intermediate is still "silver" (conformed, not consumer-shaped), and the
# SCD2 snapshot is silver too - it preserves history, the gold dim_station_history
# view is what exposes it to consumers.
LAYER_BY_DBT_FOLDER = {"staging": "silver", "intermediate": "silver", "marts": "gold"}
LAYER_FILL_COLORS = {"bronze": "#e8c39e", "silver": "#d9dde3", "gold": "#f5d76e"}

# Upstream of dbt's source(): not in the manifest because dbt never sees it.
INGESTION_STEPS = [
    ("api", "citybik.es API"),
    ("lambda", "AWS Lambda\\n(co minutę)"),
    ("s3", "S3 / data/raw/\\nJSON, ingest_date=/ingest_hour="),
]


@st.cache_data
def load_dbt_manifest(manifest_path: Path, modified_at: float) -> dict:
    # modified_at is only part of the cache key: a fresh `dbt build` rewrites the file
    # and invalidates the cache without needing a TTL.
    return json.loads(manifest_path.read_text())


def classify_layer(node: dict) -> str:
    if node["resource_type"] in ("source", "seed"):
        return "bronze"
    if node["resource_type"] == "snapshot":
        return "silver"
    dbt_folder = node["fqn"][1] if len(node["fqn"]) > 2 else ""
    return LAYER_BY_DBT_FOLDER.get(dbt_folder, "silver")


def extract_lineage(manifest: dict, project_name: str) -> pd.DataFrame:
    """One row per dbt node of this project (source/seed/model/snapshot) with its layer
    and parent node names. Tests, macros and package nodes are left out."""
    lineage_resource_types = {"source", "seed", "model", "snapshot"}
    all_nodes = {**manifest["nodes"], **manifest["sources"]}
    rows = [
        {
            "unique_id": unique_id,
            "name": node["name"],
            "resource_type": node["resource_type"],
            "materialized": node.get("config", {}).get("materialized")
            or node["resource_type"],
            "layer": classify_layer(node),
            "parents": [
                all_nodes[parent]["name"]
                for parent in node.get("depends_on", {}).get("nodes", [])
                if parent in all_nodes
            ],
            "description": node.get("description") or "",
        }
        for unique_id, node in all_nodes.items()
        if node["resource_type"] in lineage_resource_types
        and node["package_name"] == project_name
    ]
    lineage = pd.DataFrame(rows)
    # Ordered categorical so sorting follows the data flow, not the alphabet
    # (bronze, gold, silver).
    lineage["layer"] = pd.Categorical(
        lineage["layer"], categories=list(LAYER_FILL_COLORS), ordered=True
    )
    return lineage


def build_lineage_dot(lineage: pd.DataFrame, row_counts: dict[str, int]) -> str:
    """Graphviz DOT for the bronze -> silver -> gold flow, one cluster per layer."""
    lines = [
        "digraph lineage {",
        "  rankdir=LR; nodesep=0.25; ranksep=0.6;",
        '  node [shape=box, style="rounded,filled", fontname="Helvetica", fontsize=10];',
        '  edge [color="#7f8c8d"];',
    ]
    for layer, fill_color in LAYER_FILL_COLORS.items():
        lines.append(f"  subgraph cluster_{layer} {{")
        lines.append(
            f'    label="{layer.upper()}"; fontname="Helvetica-Bold"; style=filled; '
            f'color="{fill_color}"; fillcolor="{fill_color}40";'
        )
        if layer == "bronze":
            for step_id, step_label in INGESTION_STEPS:
                lines.append(
                    f'    "{step_id}" [label="{step_label}", fillcolor="white", '
                    'style="rounded,dashed,filled"];'
                )
        for node in lineage[lineage["layer"] == layer].itertuples():
            rows = row_counts.get(node.name)
            rows_label = f"\\n~{rows:,} wierszy" if rows is not None else ""
            lines.append(
                f'    "{node.name}" [label="{node.name}\\n({node.materialized})'
                f'{rows_label}", fillcolor="{fill_color}"];'
            )
        lines.append("  }")

    ingestion_ids = [step_id for step_id, _ in INGESTION_STEPS]
    for upstream, downstream in itertools.pairwise(ingestion_ids):
        lines.append(f'  "{upstream}" -> "{downstream}";')
    for source_name in lineage.loc[lineage["resource_type"] == "source", "name"]:
        lines.append(f'  "{ingestion_ids[-1]}" -> "{source_name}" [label="load"];')
    for node in lineage.itertuples():
        for parent in node.parents:
            lines.append(f'  "{parent}" -> "{node.name}";')
    lines.append("}")
    return "\n".join(lines)


# Katalog stacji z int_station_current (zawsze aktualna wersja SCD2) - współdzielony
# kontekst, nie część żadnego konkretnego martu, więc żyje nad zakładkami.
metadata = load_station_directory()
uid_by_name = metadata.set_index("station_name")["station_id"].to_dict()
station_names = metadata["station_name"].tolist()

with st.sidebar:
    st.header("Stacja")
    selected_name = st.selectbox("Stacja", station_names)
selected_uid = uid_by_name[selected_name]

m = folium.Map(
    location=[metadata["latitude"].mean(), metadata["longitude"].mean()],
    zoom_start=11,
    tiles="OpenStreetMap",
)
for _, row in metadata.iterrows():
    is_selected = row["station_id"] == selected_uid
    folium.CircleMarker(
        location=[row["latitude"], row["longitude"]],
        radius=7,
        color="#e74c3c" if is_selected else "#3498db",
        fill=True,
        fill_color="#e74c3c" if is_selected else "#3498db",
        fill_opacity=1.0 if is_selected else 0.6,
        popup=folium.Popup(
            f"<b>{row['station_name']}</b><br>Capacity: {row['capacity']}",
            max_width=200,
        ),
    ).add_to(m)

# Dynamiczny key=f"map_{selected_uid}", żeby mapa wyśrodkowała się na nowo po zmianie stacji.
st_folium(
    m,
    use_container_width=True,
    height=400,
    returned_objects=[],
    key=f"map_{selected_uid}",
)

(
    tab_overview,
    tab_lineage,
    tab_hourly,
    tab_flow,
    tab_trips,
    tab_daily,
    tab_rebalancing,
    tab_activity,
    tab_history,
) = st.tabs(
    [
        "Overview",
        "Data lineage",
        "Obsadzenie (fct_hourly)",
        "Ruch godzinowy (fct_bike_flow_hourly)",
        "Trasy (fct_bike_trips)",
        "Podsumowanie dzienne (fct_station_daily)",
        "Rebalancing (fct_rebalancing_candidates)",
        "Aktywność stacji (rpt_station_activity)",
        "Historia stacji (dim_station_history)",
    ]
)

with tab_overview:
    raw_stats = load_raw_stats()
    table_inventory = load_table_inventory()
    last_loaded_at = raw_stats["last_loaded_at"].to_pydatetime()
    last_snapshot = (
        raw_stats["last_snapshot_hour_utc"].to_pydatetime().replace(tzinfo=UTC)
    )

    col_size, col_load, col_snapshot, col_objects = st.columns(4)
    col_size.metric("Rozmiar bazy", load_database_size())
    col_load.metric(
        "Ostatni load (UTC)",
        f"{last_loaded_at:%Y-%m-%d %H:%M}",
        format_age(last_loaded_at),
        delta_color="off",
    )
    col_snapshot.metric(
        "Najnowszy snapshot (godz. UTC)",
        f"{last_snapshot:%Y-%m-%d %H:00}",
        format_age(last_snapshot),
        delta_color="off",
    )
    col_objects.metric(
        "Tabele / widoki",
        f"{(table_inventory['Typ'] == 'tabela').sum()} / "
        f"{(table_inventory['Typ'] == 'widok').sum()}",
    )

    col_files, col_batches, col_since, col_stations = st.columns(4)
    col_files.metric("Pliki w raw_nextbike", f"{raw_stats['raw_files']:,}")
    col_batches.metric("Load batche", f"{raw_stats['load_batches']:,}")
    col_since.metric("Dane od", f"{raw_stats['first_ingest_date']:%Y-%m-%d}")
    col_stations.metric("Stacje (aktualne)", f"{len(metadata):,}")

    st.subheader("Obiekty w hurtowni")
    st.dataframe(table_inventory, hide_index=True, width="stretch")

with tab_lineage:
    if not DBT_MANIFEST_PATH.exists():
        st.info(
            f"Brak {DBT_MANIFEST_PATH.relative_to(PROJECT_ROOT)} - odpal "
            "`cd dbt_project && uv run dbt parse`, żeby wygenerować graf zależności."
        )
    else:
        manifest = load_dbt_manifest(
            DBT_MANIFEST_PATH, DBT_MANIFEST_PATH.stat().st_mtime
        )
        lineage = extract_lineage(manifest, manifest["metadata"]["project_name"])
        row_counts = (
            load_table_inventory()
            .dropna(subset=["Wiersze (szac.)"])
            .set_index("Obiekt")["Wiersze (szac.)"]
            .astype(int)
            .to_dict()
        )
        st.caption(
            f"Graf wygenerowany z dbt `manifest.json` (dbt "
            f"{manifest['metadata']['dbt_version']}, "
            f"{manifest['metadata']['generated_at'][:16].replace('T', ' ')} UTC). "
            "Przerywane ramki = ingestia poza dbt."
        )
        st.graphviz_chart(build_lineage_dot(lineage, row_counts), width="stretch")

        col_bronze, col_silver, col_gold = st.columns(3)
        with col_bronze:
            st.markdown(
                """
#### 🥉 Bronze - dane surowe
**Co:** odpowiedź API 1:1, bez żadnej logiki.
- pliki JSON w landing zone (S3 → `data/raw/`, partycje Hive
  `ingest_date=/ingest_hour=`, UTC)
- `raw_nextbike`: 1 wiersz = 1 plik, `payload` jako STRUCT,
  `hash_payload` UNIQUE (idempotentny load)
- seed `holidays` (dane referencyjne)

**Po co:** replay bez ponownego pytania API, audit trail.
"""
            )
        with col_silver:
            st.markdown(
                """
#### 🥈 Silver - oczyszczone i ujednolicone
**Co:** rozwinięcie (`UNNEST`) stacji, typy, deduplikacja, logika domenowa.
- `stg_veturilo`: stacja × snapshot, incremental `merge`
  po `station_snapshot_key`, watermark `loaded_at`
- `int_*`: stany rowerów, agregaty godzinowe, odległości
- snapshot `dim_station`: historia atrybutów stacji (SCD2)

**Po co:** jedna, zaufana wersja faktów, z której budujemy wszystkie marty.
"""
            )
        with col_gold:
            st.markdown(
                """
#### 🥇 Gold - marty pod konsumenta
**Co:** schemat gwiazdy - fakty (`fct_*`) + wymiary (`dim_*`)
w ziarnie, którego potrzebuje odbiorca.
- obsadzenie godzinowe i dzienne
- przejazdy i ruch wypożyczeń/zwrotów
- kandydaci do rebalancingu

**Po co:** zakładki tego dashboardu czytają wyłącznie ten poziom
(+ `int_station_current` jako katalog stacji).
"""
            )

        st.subheader("Modele")
        layer_filter = st.multiselect(
            "Warstwa", list(LAYER_FILL_COLORS), default=list(LAYER_FILL_COLORS)
        )
        st.dataframe(
            lineage[lineage["layer"].isin(layer_filter)][
                ["layer", "name", "materialized", "parents", "description"]
            ].sort_values(["layer", "name"]),
            hide_index=True,
            width="stretch",
        )

with tab_hourly:
    occupancy = load_station_occupancy(selected_uid)
    occupancy_fig = go.Figure()
    occupancy_fig.add_trace(
        go.Scatter(
            x=occupancy["aggregation_timestamp"],
            y=occupancy["bikes_avg"],
            name="Rowery dostępne",
            mode="lines",
        )
    )
    occupancy_fig.add_trace(
        go.Scatter(
            x=occupancy["aggregation_timestamp"],
            y=occupancy["occupancy_pct"],
            name="Obsadzenie (%)",
            mode="lines",
            yaxis="y2",
        )
    )
    occupancy_fig.update_layout(
        title=f"Obsadzenie stacji: {selected_name} (godziny UTC)",
        height=400,
        margin={"l": 0, "r": 0, "t": 40, "b": 0},
        yaxis={"title": "Rowery"},
        yaxis2={
            "title": "Obsadzenie (%)",
            "overlaying": "y",
            "side": "right",
            "range": [0, 100],
        },
    )
    st.plotly_chart(occupancy_fig, width="stretch", config={"displayModeBar": False})

with tab_flow:
    flow = load_station_flow(selected_uid)
    flow_fig = go.Figure()
    flow_fig.add_trace(
        go.Scatter(
            x=flow["hour_ts"], y=flow["bikes_rented"], name="Wypożyczenia", mode="lines"
        )
    )
    flow_fig.add_trace(
        go.Scatter(
            x=flow["hour_ts"], y=flow["bikes_returned"], name="Zwroty", mode="lines"
        )
    )
    flow_fig.update_layout(
        title=f"Ruch godzinowy: {selected_name} (godziny UTC)",
        height=400,
        margin={"l": 0, "r": 0, "t": 40, "b": 0},
    )
    st.plotly_chart(flow_fig, width="stretch", config={"displayModeBar": False})

with tab_trips:
    st.subheader(f"Trasy docelowe ze stacji: {selected_name}")
    destination_routes = load_destination_routes(selected_uid)
    st.dataframe(destination_routes, hide_index=True, width="stretch")

    if not destination_routes.empty:
        destination_name = st.selectbox(
            "Trasa na mapie",
            destination_routes["Stacja docelowa"].tolist(),
            key="destination_route_select",
        )
        route = load_selected_route(selected_uid, destination_name).iloc[0]
        route_map = folium.Map(
            location=[
                (route["start_latitude"] + route["end_latitude"]) / 2,
                (route["start_longitude"] + route["end_longitude"]) / 2,
            ],
            zoom_start=13,
            tiles="CartoDB positron",
        )
        folium.Marker(
            [route["start_latitude"], route["start_longitude"]],
            tooltip=f"Start: {route['start_station_name']}",
            icon=folium.Icon(color="green", icon="play"),
        ).add_to(route_map)
        folium.Marker(
            [route["end_latitude"], route["end_longitude"]],
            tooltip=f"Cel: {route['end_station_name']}",
            icon=folium.Icon(color="red", icon="flag"),
        ).add_to(route_map)
        folium.PolyLine(
            locations=[
                [route["start_latitude"], route["start_longitude"]],
                [route["end_latitude"], route["end_longitude"]],
            ],
            color="#e4572e",
            weight=6,
            opacity=0.8,
            tooltip=f"{int(route['trips_count'])} przejazdów",
        ).add_to(route_map)
        st_folium(
            route_map,
            use_container_width=True,
            height=450,
            returned_objects=[],
            key=f"route_map_{selected_uid}_{destination_name}",
        )
    else:
        st.info("Brak wykrytych przejazdów z tej stacji.")

with tab_daily:
    daily = load_station_daily(selected_uid)
    if daily.empty:
        st.info("Brak dziennych podsumowań dla tej stacji.")
    else:
        range_fig = go.Figure()
        range_fig.add_trace(
            go.Scatter(
                x=daily["aggregation_date"],
                y=daily["available_bikes_max"],
                name="Max",
                mode="lines",
                line={"width": 0},
                showlegend=False,
            )
        )
        range_fig.add_trace(
            go.Scatter(
                x=daily["aggregation_date"],
                y=daily["available_bikes_min"],
                name="Zakres min-max",
                mode="lines",
                line={"width": 0},
                fill="tonexty",
                fillcolor="rgba(52, 152, 219, 0.2)",
            )
        )
        range_fig.add_trace(
            go.Scatter(
                x=daily["aggregation_date"],
                y=daily["available_bikes_avg"],
                name="Średnia",
                mode="lines",
            )
        )
        range_fig.update_layout(
            title=f"Dostępne rowery dzień po dniu: {selected_name}",
            height=400,
            margin={"l": 0, "r": 0, "t": 40, "b": 0},
            yaxis={"title": "Rowery"},
        )
        st.plotly_chart(range_fig, width="stretch", config={"displayModeBar": False})

        # hours_empty/hours_full - prosty proxy "awarii" opisany w fct_station_daily.sql:
        # cała godzina bez roweru / bez wolnego miejsca, nie chwilowy spadek.
        outage_fig = go.Figure()
        outage_fig.add_trace(
            go.Bar(
                x=daily["aggregation_date"],
                y=daily["hours_empty"],
                name="Godziny bez roweru",
            )
        )
        outage_fig.add_trace(
            go.Bar(
                x=daily["aggregation_date"],
                y=daily["hours_full"],
                name="Godziny bez miejsca",
            )
        )
        outage_fig.update_layout(
            title="Godziny pełnej niedostępności",
            height=300,
            margin={"l": 0, "r": 0, "t": 40, "b": 0},
            barmode="overlay",
            yaxis={"title": "Godziny / dzień", "range": [0, 24]},
        )
        st.plotly_chart(outage_fig, width="stretch", config={"displayModeBar": False})

with tab_rebalancing:
    st.caption(
        "Heurystyka ilustracyjna (próg 0.6 / min. 10 ruchów dziennie), nie skalibrowana "
        "wartość biznesowa - patrz komentarz w fct_rebalancing_candidates.sql."
    )
    leaderboard = load_rebalancing_leaderboard()
    leaderboard_fig = go.Figure(
        go.Bar(
            x=leaderboard["rebalancing_days"],
            y=leaderboard["station_name"],
            orientation="h",
        )
    )
    leaderboard_fig.update_layout(
        title="Stacje najczęściej wymagające ręcznego rebalancingu",
        height=450,
        margin={"l": 0, "r": 0, "t": 40, "b": 0},
        xaxis={"title": "Dni oznaczone jako rebalancing candidate"},
        yaxis={"autorange": "reversed"},
    )
    st.plotly_chart(leaderboard_fig, width="stretch", config={"displayModeBar": False})

    st.subheader(f"Dobowy balans dla: {selected_name}")
    station_rebalancing = load_rebalancing_for_station(selected_uid)
    if station_rebalancing.empty:
        st.info("Brak dziennych danych o balansie dla tej stacji.")
    else:
        flagged = station_rebalancing[station_rebalancing["is_rebalancing_candidate"]]
        imbalance_fig = go.Figure()
        imbalance_fig.add_trace(
            go.Scatter(
                x=station_rebalancing["aggregation_date"],
                y=station_rebalancing["imbalance_ratio"],
                name="imbalance_ratio",
                mode="lines",
            )
        )
        imbalance_fig.add_trace(
            go.Scatter(
                x=flagged["aggregation_date"],
                y=flagged["imbalance_ratio"],
                name="Dni do rebalancingu",
                mode="markers",
                marker={"color": "#e74c3c", "size": 9},
            )
        )
        imbalance_fig.update_layout(
            title="-1 = tylko wypożyczenia, +1 = tylko zwroty, 0 = zbalansowana",
            height=350,
            margin={"l": 0, "r": 0, "t": 40, "b": 0},
            yaxis={"range": [-1, 1]},
        )
        st.plotly_chart(
            imbalance_fig, width="stretch", config={"displayModeBar": False}
        )

with tab_activity:
    day_type = st.radio(
        "Typ dnia", ["Dni robocze", "Dni wolne (weekendy i święta)"], horizontal=True
    )
    is_working_day = day_type == "Dni robocze"

    top10 = load_activity_top10(is_working_day)
    if top10.empty:
        st.info("Brak danych dla tego typu dnia.")
    else:
        st.caption(
            f"Średnia = suma ruchów (wypożyczenia + zwroty) / {top10['days_in_period'].iloc[0]} "
            "dni tego typu w danych; dzień bez ruchu liczy się jako 0. "
            "Rankowane są tylko stacje z co najmniej jednym ruchem."
        )
        most_col, least_col = st.columns(2)
        for column, ranking, title in [
            (most_col, "most_active", "TOP 10 najbardziej aktywnych"),
            (least_col, "least_active", "TOP 10 najmniej aktywnych"),
        ]:
            subset = top10[top10["ranking"] == ranking]
            fig = go.Figure(
                go.Bar(
                    x=subset["avg_daily_moves"],
                    y=subset["station_name"],
                    orientation="h",
                    customdata=subset[["active_days", "days_in_period"]],
                    hovertemplate=(
                        "%{y}<br>średnio %{x} ruchów/dzień<br>"
                        "aktywna %{customdata[0]} z %{customdata[1]} dni<extra></extra>"
                    ),
                )
            )
            fig.update_layout(
                title=title,
                height=400,
                margin={"l": 0, "r": 0, "t": 40, "b": 0},
                xaxis={"title": "Średnia ruchów / dzień"},
                yaxis={"autorange": "reversed"},
            )
            column.plotly_chart(fig, width="stretch", config={"displayModeBar": False})

    st.subheader("3 najbardziej i 3 najmniej aktywne stacje każdego dnia")
    daily = load_activity_daily(is_working_day)
    st.dataframe(
        daily.rename(
            columns={
                "aggregation_date": "Data",
                "ranking": "Ranking",
                "activity_rank": "Miejsce",
                "station_name": "Stacja",
                "total_moves": "Ruchy",
            }
        ),
        hide_index=True,
        width="stretch",
    )

with tab_history:
    changed_count = count_stations_with_history_changes()
    st.metric("Stacje z więcej niż jedną wersją SCD2", changed_count)
    if changed_count == 0:
        st.caption(
            "Dotąd żadna stacja nie zmieniła śledzonych atrybutów (np. slots_at_station) "
            "od pierwszego snapshotu - mechanizm SCD2 jest podłączony, ale jeszcze nic "
            "nie miał do wychwycenia. Patrz dim_station.yml / docs/runbook.md."
        )

    st.subheader(f"Wersje SCD2 dla: {selected_name} (czas UTC)")
    history = load_station_history(selected_uid)
    st.dataframe(history, hide_index=True, width="stretch")
