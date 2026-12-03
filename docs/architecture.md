# Architektura

Snapshoty stacji Veturilo co minutę lądują w S3, skąd dwiema ścieżkami — lokalną (DuckDB) i
chmurową (Databricks) — trafiają do `raw_nextbike`, a jeden projekt dbt buduje z nich marty.
Pełny opis i decyzje: [README](../README.md) · operacje: [runbook](runbook.md).
Schematy tabel (DBML): [raw_nextbike](diagrams/raw_nextbike.dbml) · [marty](diagrams/nextbike_mart.dbml).

## Kontekst (big picture)

Wspólny rdzeń, dwa środowiska uruchomieniowe: obie ścieżki czytają ten sam kontrakt plików w S3
i budują marty tym samym projektem dbt. Szczegóły każdego bloku w sekcjach niżej.

```mermaid
flowchart LR
    API(["citybik.es API"])
    INGEST["Ingest AWS<br/>Lambda"]
    S3[("S3 raw<br/>ingest_date=/ingest_hour=/")]
    LOCAL["Ścieżka lokalna<br/>DuckDB"]
    DBX["Ścieżka Databricks<br/>Unity Catalog"]
    DBT["dbt<br/>1 projekt · 2 targety"]
    BI["BI"]

    API --> INGEST --> S3
    S3 --> LOCAL -- "target dev" --> DBT
    S3 --> DBX -- "target databricks" --> DBT
    DBT --> BI
```

## Ingest (AWS) — `infra/aws`

```mermaid
flowchart LR
    API(["citybik.es API<br/>veturilo-nextbike-warsaw"])
    SCHED["EventBridge Scheduler<br/>rate(1 minute)"]
    LAMBDA["Lambda<br/>Pydantic + Fail Fast"]
    S3[("S3 raw bucket<br/>ingest_date=/ingest_hour=/&lt;api_ts&gt;.json")]
    CW["CloudWatch Logs<br/>14 dni"]

    SCHED -.-> LAMBDA
    API --> LAMBDA --> S3
    LAMBDA -.-> CW
```

## Ścieżka lokalna — `src/`, `scripts/`

Granica idempotencji: podział `pending/` → `processed/` + `UNIQUE(hash_payload)` z `ON CONFLICT DO NOTHING`.

```mermaid
flowchart LR
    S3[("S3 raw bucket")]
    API(["citybik.es API"])

    subgraph LOCAL["Ścieżka lokalna"]
        PULL["pull_from_s3.py<br/>kursor StartAfter → state.json"]
        INGEST["main.py ingest<br/>lokalny odpowiednik Lambdy"]
        PENDING["data/raw/pending/"]
        LOAD["main.py load<br/>1× INSERT, sha256 pliku<br/>ON CONFLICT DO NOTHING"]
        PROCESSED["data/raw/processed/"]
        RAW_D[("DuckDB<br/>raw_nextbike")]
    end

    DBT["dbt build · target dev<br/>(lokalna kopia repo, ręcznie)"]
    APP["Streamlit<br/>streamlit-app/app.py"]

    S3 --> PULL --> PENDING
    API --> INGEST --> PENDING
    PENDING --> LOAD --> RAW_D
    LOAD -. po commicie .-> PROCESSED
    RAW_D --> DBT -- "marty" --> APP
```

## Ścieżka Databricks — `infra/databricks`

Granica idempotencji: `MERGE` insert-only z oknem 3 dni UTC (dzień startu + 2 poprzednie).

```mermaid
flowchart LR
    S3[("S3 raw bucket")]

    subgraph DBX["Databricks"]
        EXT["External location<br/>rola IAM UC"]
        LOADER["task nextbike_loader<br/>MERGE insert-only<br/>okno: 3 dni UTC"]
        RAW_X[("workspace.nextbike<br/>raw_nextbike")]
        DAILY["nextbike_daily_dbt<br/>01:30 Europe/Warsaw<br/>loader → build → test kompletności"]
        DBT["dbt build · target databricks<br/>SQL Warehouse"]
    end

    subgraph GH["GitHub"]
        REPO["repo: dbt_project/<br/>gałąź var.dbt_git_branch"]
        CI["GitHub Actions dbt-ci.yml<br/>push main + PR · bez sekretów<br/>deps → parse → compile"]
    end

    PBI["Power BI<br/>konektor Databricks"]

    S3 --> EXT --> LOADER --> RAW_X --> DBT
    REPO -. "git_source: checkout<br/>przy każdym runie" .-> DAILY
    DAILY -. 1 .-> LOADER
    DAILY -. 2 .-> DBT
    CI -. "waliduje kod" .-> REPO
    DBT -- "marty · prod" --> PBI
```

## Lineage dbt

```mermaid
flowchart LR
    RAW[("source: raw.raw_nextbike")]
    SEED[("seed: holidays")]

    subgraph STG["staging"]
        stg["stg_veturilo<br/>incremental merge<br/>key: station_snapshot_key"]
    end

    subgraph INT["intermediate"]
        bs["int_bike_states<br/>incremental merge"]
        sc["int_station_current<br/>table"]
        hr["int_hourly<br/>table"]
        dc["int_day_coverage<br/>table"]
        sd["int_station_distances<br/>table"]
        ls["stations_last_seen<br/>table"]
        cal["int_calendar<br/>table"]
    end

    subgraph SNAP["snapshots"]
        snap["dim_station<br/>SCD2 · check"]
    end

    subgraph MART["marts"]
        dd["dim_dates<br/>view"]
        dsh["dim_station_history<br/>view"]
        trips["fct_bike_trips"]
        flow["fct_bike_flow_hourly"]
        fh["fct_hourly"]
        fsd["fct_station_daily"]
        reb["fct_rebalancing_candidates"]
        rpt["rpt_station_activity_daily<br/>rpt_station_activity_top10"]
    end

    TEST{{"test: raw previous day complete<br/>error: databricks · warn: dev"}}

    RAW --> stg
    RAW -.-> TEST
    SEED --> cal --> dd & hr
    stg --> bs & sc & hr & dc & ls
    sc --> snap --> dsh & sd
    dsh --> fh
    bs & sd --> trips --> flow --> reb --> rpt
    sc --> flow & fsd
    hr --> fh & fsd
    dd & dc --> rpt

    classDef raw fill:#8a8a8a,stroke:#555,color:#fff
    classDef stage fill:#3b82c4,stroke:#1f5a91,color:#fff
    classDef inter fill:#d08a2e,stroke:#9a6216,color:#fff
    classDef mart fill:#3f9a5c,stroke:#256b3c,color:#fff
    class RAW,SEED raw
    class stg stage
    class bs,sc,hr,dc,sd,ls,cal,snap inter
    class dd,dsh,trips,flow,fh,fsd,reb,rpt mart
```

## Legenda

- `-->` przepływ danych · `-.->` sterowanie (harmonogram, trigger, logi, CI).
- `[( )]` tabela / plik danych · `[ ]` kod lub job · `([ ])` system zewnętrzny · `{{ }}` test.
- Kolory w lineage: szary raw/seed · niebieski staging · pomarańczowy intermediate + snapshot · zielony marts.
- Marty bez dopisku materializacji to `table`.
- Strzałki idą tylko w dół warstw (raw → staging → intermediate/snapshot → marts); intermediate nigdy nie czyta z martów.
  Logika współdzielona żyje niżej (`int_calendar`, makro `scd2_is_current`), a marty `dim_*` są jej cienkim kontraktem dla BI.
