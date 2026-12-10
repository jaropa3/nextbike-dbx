## Nextbike: pipeline danych o systemach rowerów miejskich

Projekt zbiera dane o rowerach publicznych operatora Nextbike z CityBikes API. API pokazuje tylko aktualny stan na stacjach, więc sami musimy zbudować historie. Pipeline zapisuje snapshot, buduje z nich historię i odtwarza przejazdy na podstawie zmian położenia rowerów. Na podstawie zebranych danych środowisko analityczne dostarcza informacji o historii i aktywności stacji w zależności od dni tygodnia i dni ustawowo wolnych od pracy. Działa na AWS i Databricks, a lokalnie uruchomisz go na DuckDB, bez konta w chmurze.

## Architektura

Snapshoty stacji lądują w buckecie S3 na AWS. Następnie loader ściąga pliki do warehouse systemu Databricks, gdzie projekt dbt modeluje dane i buduje z nich marty. W ścieżce lokalnej Databricks jest zastąpiony DuckDB.

Oba środowiska dostają te same dane i modelują je tym samym projektem dbt. Różni je droga plików:

- Databricks czyta je z S3, gdzie zapisuje je Lambda.
- Lokalnie Quick start w Dockerze ładuje jeden pełny, nagrany dzień Metroroweru (`scripts/download_sample_day.sh`). W środowisku uv `main.py ingest` pobiera snapshot z API prosto na dysk, bez AWS. Opcjonalnie `scripts/pull_from_s3_and_load.sh` dociąga z S3 historię zebraną przez Lambdę.

```mermaid
flowchart LR
    API(["citybik.es API"])
    INGEST["Ingest AWS<br/>Lambda"]
    S3[("Landing zone<br/>Bucket S3")]
    LOCAL["Ścieżka lokalna<br/>DuckDB"]
    DBX["Ścieżka Databricks<br/>Unity Catalog"]
    DBT["dbt"]
    BI["BI"]
    API --> INGEST --> S3
    API -- "main.py ingest / przykładowy dzień (Quick start)" --> LOCAL
    S3 -. "pull_from_s3 (opcjonalnie)" .-> LOCAL
    LOCAL -- "target dev" --> DBT
    S3 --> DBX -- "target databricks" --> DBT
    DBT --> BI
```

Szczegółowy opis architektury i projektu dbt: [docs/architecture.md](docs/architecture.md) · operacje: [docs/runbook.md](docs/runbook.md).

## Technologie

- Ingest - Python, Pydantic, AWS Lambda, EventBridge Scheduler
- Landing zone - Amazon S3 (JSON, partycje po dacie i godzinie)
- Warehouse - Databricks (Unity Catalog, SQL Warehouse, Jobs), lokalnie DuckDB
- Transformacje i testy danych - dbt (dbt-databricks, dbt-duckdb, dbt_utils)
- Wizualizacja - Streamlit, Plotly, Folium, opcjonalnie Power BI
- Monitoring i alerty - CloudWatch, SNS, testy dbt
- Infrastruktura - Terraform, AWS IAM
- Konteneryzacja - Docker, Docker Compose (lokalny quick start)
- Repozytorium - GitHub (job Databricks pobiera z niego modele dbt)
- CI i jakość kodu - GitHub Actions, pre-commit, ruff, gitleaks, pytest, uv

## Jak uruchomić

### Szybki start (Docker)

Wymagania: Docker z Compose v2. Bez uv, bez `.env`, bez konta w chmurze.

```bash
git clone https://github.com/jaropa3/nextbike-dbx.git
cd nextbike-dbx
docker compose up --build
# dashboard -> http://localhost:8501
# dbt docs  -> http://localhost:8080   (lineage, opisy kolumn, testy)
```

Usługi uruchamiają się po kolei. Każda startuje dopiero po sukcesie poprzedniej:

| Usługa | Co robi | Tryb |
|---|---|---|
| `sample-data` | `init-db` → pobranie nagranego dnia Metroroweru (2026-12-07, 1440 snapshotów, 944 stacje, ~82 MB do pobrania, ~430 MB po rozpakowaniu, GitHub Release, suma sha256) → `load` | jednorazowa |
| `pipeline` | `dbt build` → `dbt docs generate` | jednorazowa |
| `dashboard` | Streamlit, zakładka „Data lineage” z `manifest.json` | stała |
| `dbt-docs` | `dbt docs serve` | stała |

- Pierwszy start pobiera ~82 MB (~430 MB JSON-ów po rozpakowaniu). Ponowne `docker compose up` nie pobiera ich drugi raz (znacznik `data/raw/.sample_day_loaded` w wolumenie) i niczego nie dubluje. Czysty start: `docker compose down -v` (usuwa wolumeny z bazą i artefaktami dbt).
- Porty zajęte przez inny projekt: `DASHBOARD_PORT=8502 DBT_DOCS_PORT=8081 docker compose up` (adres w logu Streamlita i dbt to port wewnątrz kontenera, prawdziwy pokazuje `docker compose ps`).
- Po zakończeniu `pipeline` w logu jest 1 WARN: `assert_raw_nextbike_previous_day_complete`, bo nagrany dzień to nie „wczoraj” (patrz „Jakość i testy”). To oczekiwane, nie błąd.
- Świeże dane z API zamiast nagranego dnia: środowisko uv poniżej (`main.py ingest`).

### Środowisko developerskie (uv)

Wymagania: uv(instalacja: curl -LsSf https://astral.sh/uv/install.sh | sh). Wszystkie komendy uruchamiaj z katalogu głównego repo (ścieżki w `.env` są względne, poza `DBT_DUCKDB_PATH`).

```bash
# 1. repozytorium
git clone https://github.com/jaropa3/nextbike-dbx.git
cd nextbike-dbx

# 2. zależności
uv sync

# 3. zmienne środowiskowe - sed wstawia bezwzględną ścieżkę repo do DBT_DUCKDB_PATH
sed "s|/absolute/path/to/repo|$PWD|" .env.example > .env
chmod 600 .env

# 4. tabela raw_nextbike w DuckDB (krok deployu, jednorazowo)
uv run python src/main.py init-db

# 5. pobierz snapshot z API i załaduj go do DuckDB
uv run python src/main.py ingest
uv run python src/main.py load

# 6. dbt: seedy + modele + snapshot SCD2 + testy
cd dbt_project
uv run dbt deps
uv run dbt build
cd ..

# 7. dashboard -> http://localhost:8501
uv run streamlit run streamlit-app/app.py
```

## Wdrożenie w chmurze (opcjonalnie)

Wymagania: Terraform >= 1.5, uprawnienia AWS, workspace Databricks z Unity Catalog i SQL Warehouse oraz `~/.databrickscfg` z sekcją `[DEFAULT]` (`host`, `token`).

Kolejność ma znaczenie: `infra/aws` tworzy bucket, który `infra/databricks` odczytuje.

```bash
# 1. AWS: bucket S3, Lambda, harmonogram, alarm
cd infra/aws
cp terraform.tfvars.example terraform.tfvars && chmod 600 terraform.tfvars   # uzupełnij wartości
./package.sh                          # buduje zip Lambdy, bez niego plan się nie uda
terraform init
terraform apply
terraform output -raw raw_bucket_name # wartość do kroku 2

# 2. Databricks: dostęp do S3, loader, nocny job
cd ../databricks
cp terraform.tfvars.example terraform.tfvars && chmod 600 terraform.tfvars   # uzupełnij wartości
terraform init
terraform apply
```

| Stack | Zmienna w `terraform.tfvars` | Wymagana | Opis |
|---|---|---|---|
| `infra/aws` | `alert_email` | tak | adres dla alarmu o nieświeżych danych |
| `infra/aws` | `nextbike_api_url` | nie | sieć, którą odpytuje Lambda (domyślna: `variables.tf`) |
| `infra/databricks` | `warehouse_id` | tak | ID istniejącego SQL Warehouse |
| `infra/databricks` | `raw_bucket_name` | tak | output `raw_bucket_name` z `infra/aws` |
| `infra/databricks` | `alert_emails` | nie | lista adresów dla e-maili o nieudanym jobie |
| `infra/databricks` | `dbt_git_url` | nie | repo, z którego job pobiera dbt; ustaw przy pracy na forku |

Po `apply`:

- Potwierdź subskrypcję SNS linkiem z e-maila. Bez tego alarm nikogo nie powiadomi.
- Przed pierwszym przebiegiem joba utwórz ręcznie tabelę `workspace.nextbike.raw_nextbike`. Loader robi do niej `MERGE`, ale jej nie tworzy, a `schema.sql` jest w dialekcie DuckDB. DDL dla Databricks nie ma jeszcze w repo.
- Nocny job jest wdrażany jako wstrzymany (`pause_status = "PAUSED"` w `infra/databricks/jobs.tf`).
- Lambda zapisuje pliki pod `network=<id>/ingest_date=.../`, a loader na Databricks czyta jeszcze `ingest_date=.../` z głównego poziomu bucketu. Dopóki ścieżki nie zostaną ujednolicone, job nie zobaczy nowych plików.
