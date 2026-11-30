# Architektura

Snapshoty stacji Veturilo co minutę lądują w S3, skąd dwiema ścieżkami — lokalną (DuckDB) i
chmurową (Databricks) — trafiają do `raw_nextbike`, a jeden projekt dbt buduje z nich marty.
Pełny opis i decyzje: [README](../README.md) · operacje: [runbook](runbook.md).
Schematy tabel (DBML): [raw_nextbike](diagrams/raw_nextbike.dbml) · [marty](diagrams/nextbike_mart.dbml).

## Przegląd (end-to-end)

```mermaid
flowchart LR
    API(["citybik.es API<br/>veturilo-nextbike-warsaw"])

    subgraph AWS["AWS — infra/aws"]
        SCHED["EventBridge Scheduler<br/>rate(1 minute)"]
        LAMBDA["Lambda<br/>Pydantic + Fail Fast"]
        S3[("S3 raw bucket<br/>ingest_date=/ingest_hour=/&lt;api_ts&gt;.json")]
        CW["CloudWatch Logs<br/>14 dni"]
    end

    subgraph LOCAL["Ścieżka lokalna — src/, scripts/"]
        PULL["pull_from_s3.py<br/>kursor StartAfter → state.json"]
        INGEST["main.py ingest<br/>lokalny odpowiednik Lambdy"]
        PENDING["data/raw/pending/"]
        LOAD["main.py load<br/>1× INSERT, sha256 pliku<br/>ON CONFLICT DO NOTHING"]
        PROCESSED["data/raw/processed/"]
        RAW_D[("DuckDB<br/>raw_nextbike")]
    end

    subgraph DBX["Databricks — infra/databricks"]
        EXT["External location<br/>rola IAM UC"]
        HOURLY["nextbike_hourly_loader<br/>co 1 h · MERGE insert-only<br/>okno: bieżąca + poprzednia h"]
        RAW_X[("workspace.nextbike<br/>raw_nextbike")]
        DAILY["nextbike_daily_dbt<br/>01:30 Europe/Warsaw<br/>freshness → build"]
    end

    subgraph GH["GitHub"]
        REPO["repo: dbt_project/<br/>gałąź var.dbt_git_branch"]
        CI["GitHub Actions dbt-ci.yml<br/>push main + PR · bez sekretów<br/>deps → parse → compile"]
    end

    DBT["dbt build<br/>staging → intermediate → marts<br/>+ SCD2 dim_station<br/>(lineage niżej)"]
    subgraph BI["Warstwa prezentacji"]
        APP["Streamlit<br/>streamlit-app/app.py"]
        PBI["Power BI<br/>konektor Databricks"]
    end

    SCHED -.-> LAMBDA
    API --> LAMBDA --> S3
    LAMBDA -.-> CW

    S3 --> PULL --> PENDING
    API --> INGEST --> PENDING
    PENDING --> LOAD --> RAW_D
    LOAD -. po commicie .-> PROCESSED

    S3 --> EXT --> HOURLY --> RAW_X
    REPO -. "git_source: checkout<br/>przy każdym runie" .-> DAILY
    DAILY -. uruchamia .-> DBT
    CI -. "waliduje kod" .-> REPO

    RAW_D -- "target dev<br/>(lokalna kopia repo, ręcznie)" --> DBT
    RAW_X -- "target databricks" --> DBT
    DBT -- "marty · dev" --> APP
    DBT -- "marty · prod<br/>SQL Warehouse" --> PBI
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
    end

    subgraph SNAP["snapshots"]
        snap["dim_station<br/>SCD2 · check"]
    end

    subgraph MART["marts"]
        dd["dim_dates<br/>table"]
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
    SEED --> dd
    stg --> bs & sc & hr & dc & ls
    dd --> hr
    sc --> snap --> dsh
    dsh --> sd & fh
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
    class bs,sc,hr,dc,sd,ls,snap inter
    class dd,dsh,trips,flow,fh,fsd,reb,rpt mart
```

## Legenda

- `-->` przepływ danych · `-.->` sterowanie (harmonogram, trigger, logi, CI).
- `[( )]` tabela / plik danych · `[ ]` kod lub job · `([ ])` system zewnętrzny · `{{ }}` test.
- Kolory w lineage: szary raw/seed · niebieski staging · pomarańczowy intermediate + snapshot · zielony marts.
- Marty bez dopisku materializacji to `table`.
