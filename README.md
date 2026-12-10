## Nextbike: pipeline danych o systemach rowerów miejskich

Projekt zbiera dane o rowerach publicznych operatora Nextbike z CityBikes API. API pokazuje tylko aktualny stan na stacjach, więc sami musimy zbudować historie. Pipeline zapisuje snapshot, buduje z nich historię i odtwarza przejazdy na podstawie zmian położenia rowerów. Na podstawie zebranych danych środowisko analityczne dostarcza informacji o historii i aktywności stacji w zależności od dni tygodnia i dni ustawowo wolnych od pracy. Działa na AWS i Databricks, a lokalnie uruchomisz go na DuckDB, bez konta w chmurze.

- Skąd, dokąd i w jakich godzinach najczęściej przemieszczają się użytkownicy.
- Które stacje są kandydatami do rebalansingu.
- Na których stacjach najczęściej brakuje rowerów.

## Architektura

Snapshoty stacji lądują w buckecie S3 na AWS. Następnie loader ściąga pliki do warehouse systemu Databricks, gdzie projekt dbt modeluje dane i buduje z nich marty. W ścieżce lokalnej Databricks jest zastąpiony DuckDB.

Oba środowiska dostają te same dane i modelują je tym samym projektem dbt. Różni je droga plików:

- Databricks czyta je z S3, gdzie zapisuje je Lambda.
- Lokalnie `main.py ingest` pobiera snapshot z API prosto na dysk, bez AWS (tak działa Quick start). Opcjonalnie `scripts/pull_from_s3_and_load.sh` dociąga z S3 historię zebraną przez Lambdę.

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
    API -- "main.py ingest (Quick start)" --> LOCAL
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
docker compose up --build    # dashboard -> http://localhost:8501
```

- Usługa `pipeline` wykonuje raz `init-db → ingest → load → dbt build` i kończy pracę. Dashboard startuje dopiero po jej sukcesie.
- Port 8501 zajęty przez inny projekt: `DASHBOARD_PORT=8502 docker compose up` (adres w logu Streamlita to port wewnątrz kontenera, prawdziwy pokazuje `docker compose ps`).
- Ponowne `docker compose up` dokłada jeden snapshot i niczego nie dubluje. Czysty start: `docker compose down -v` (usuwa wolumen z bazą).
- Sieć: domyślnie Metrorower, inną ustawisz przez `NEXTBIKE_API_URL` w `.env` albo w powłoce.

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

## Dane i modelowanie (Data & modeling)

- Projekt pobiera dane z publicznego CityBikes API. Dane źródłowe pochodzą z sieci "Metrorower" (Górnośląsko-Zagłębiowska Metropolia) i są dostępne pod adresem https://api.citybik.es/v2/networks/metrorower
- Dane są aktualizowane i pobierane co minutę.
- Odpowiedzi z serwera są w formacie JSON i mają zagnieżdżoną strukturę:

```
network
└── stations[]
    ├── id, name, latitude, longitude, timestamp, free_bikes, empty_slots
    └── extra
        ├── uid, number, slots
        └── bike_uids[]
```

- Pełna odpowiedź z API trafia do surowego pliku `*.json`. Na AWS EventBridge Scheduler wywołuje Lambdę co minutę. Lokalnie możliwe jest ręczne wywoływanie `main.py ingest` lub pobieranie plików gotowym skryptem z S3: `bash scripts/pull_from_s3_and_load.sh` (wymaga uprawnień AWS do odczytu bucketu oraz `RAW_BUCKET_NAME` w `.env`; wartość: `terraform -chdir=infra/aws output -raw raw_bucket_name`)
- Pliki są partycjonowane po dacie i godzinie. Timestamp z API jest w UTC i ta strefa czasowa obowiązuje w całym projekcie.
- Orkiestrator (Job) raz dziennie ściąga pliki z bucketu S3 do SQL warehouse systemu Databricks i wgrywa do bazy, następnie uruchamia pełny dbt build. Lokalnie dane do bazy ładuje `main.py load`.
- Ilość stacji to 944 (stan na 7.12.2026). Aktywność na każdej stacji jest porównywana co minutę. Więc ilość danych rośnie lawinowo. Po jednym miesiącu surowe pliki i rozmiar bazy wynosił ok 20GB.
- projekt dbt modeluje dane z podziałem na 3 warstwy. scd2 i incremental.
  -
## Jakość i testy (Data quality & testing)

- Pydantic sprawdza strukturę odpowiedzi API (`network.stations[]`, `timestamp` każdej stacji), a pusta lista stacji przerywa ingest. Błędny snapshot nie trafia do landing zone.
- Testy danych dbt
  - `not_null`, `unique`, zakresy wartości i unikalność ziarna (grain) w modelach.
  - `assert_raw_nextbike_previous_day_complete` sprawdza, czy każda godzina poprzedniego dnia ma co najmniej 50 snapshotów. Ten sam próg (`raw_min_snapshots_per_hour` w `dbt_project.yml`) odrzuca niepełne godziny w `int_hourly`. W targecie `dev` test daje ostrzeżenie, więc po Quick starcie oczekiwane są 3 WARN: ten test i dwa `not_null` na stacji bez stojaków.
  - na Databricks ten sam test działa jako osobny krok po `dbt build`. Luka w danych nie blokuje więc odświeżenia martów, ale job kończy się błędem i wysyła e-mail.
- pytest sprawdza, czy `.env.example` zawiera wszystkie wymagane klucze.
- Pre-commit uruchamia ruff i gitleaks przed każdym commitem.
- CI (GitHub Actions) ma dwa workflow, oba bez sekretów:
  - `python-ci.yml`: `pytest` przy każdym pull requeście i pushu na `main` (lokalnie: `uv run pytest`).
  - `dbt-ci.yml`: `dbt parse` i `dbt build` na małym, nagranym zestawie danych w DuckDB, gdy zmienia się projekt dbt, `src/`, `schema.sql`, dane testowe lub zależności (lokalnie: `bash scripts/dbt_build_fixtures.sh`). Gałęzi SQL tylko dla Databricks nie sprawdza.
- Brakuje testów `storage.py` i `loader.py`.

## Alerty

- Ingest: alarm CloudWatch wysyła e-mail przez SNS, gdy najnowszy snapshot ma ponad 15 minut albo brakuje udanych przebiegów Lambdy. Wykrycie trwa do ok. 30 minut.
- Databricks: e-mail po nieudanym jobie (jeden nocny job: loader → dbt build → test kompletności).

## Decyzje i kompromisy (Design decisions & trade-offs)

- DuckDB zamiast Postgres/Snowflake, bo projekt jednoosobowy i lokalny — kosztem braku współbieżnego dostępu wielu userów.
- Plik ma w nazwie czas z `stations[0]["timestamp"]` zamiast `now()`. Sprawdziłem empirycznie, że czas stacji zmienia się tylko co minutę, a kolejność stacji się nie zmienia.
- Metrorower publikuje tylko numery stacji (bez nazw i adresów). Sprawdzone w CityBikes, Nextbike API i GBFS. Region/miasto można dociągnąć potencjalnie z GBFS system_regions.
- Lambda (`infra/aws/lambda/lambda_handler.py`) celowo duplikuje logikę ingestu z `src/` (modele Pydantic, walidacja, parsowanie timestampu, format klucza `ingest_date=/ingest_hour=/<ts>.json`) zamiast ją importować, bo `src/config.py::IngestSettings` zakłada lokalny dysk (`pending_raw_data_dir`), które w Lambdzie nie mają sensu, a to ~30 linii czystej logiki („duplication is cheaper than the wrong abstraction”). Kosztem jest ryzyko rozjazdu: format klucza to kontrakt między Lambdą, `pull_from_s3.py` i loaderem, więc zmiana w jednym miejscu musi trafić do drugiego. Odrzucona alternatywa: jeden plik z `if local / if aws`, bo gałęzie środowiskowe rozlewają się po logice i zip Lambdy wiózłby zależności lokalne. Docelowo: wspólny czysty moduł (`build_snapshot_key`, modele) + dwa cienkie adaptery zapisu (dysk / S3).
- W agregacjach godzinowych celowo odrzucamy godziny, w których liczba snapshotów jest mniejsza niż 50, jako niepełne dane.
- **Idempotencja po hashu pliku.** `hash_payload` to sha256 zawartości pliku. W DuckDB duplikat odrzuca `UNIQUE` + `ON CONFLICT DO NOTHING`, a na Databricks `MERGE`, który tylko wstawia nowe wiersze, bo Delta nie wymusza `UNIQUE`. Ten sam plik można załadować dowolną liczbę razy bez dubli. Kosztem jest to, że loader musi przeczytać cały plik, żeby stwierdzić, że już go zna.
- **Watermark `loaded_at` z `>=` w `stg_veturilo`.** Model przyrostowy filtruje po czasie załadowania, a nie po czasie snapshotu, więc spóźnione pliki (late-arriving data) też zostaną przetworzone. `>=` zamiast `>` ponownie czyta ostatnią paczkę, żeby nie zgubić wierszy z tym samym `loaded_at`. Duble usuwa `merge` po `station_snapshot_key` (hash pliku + id stacji). Kosztem jest ponowne przeliczenie jednej paczki, a po przeładowaniu `raw_nextbike` od zera potrzebny jest `--full-refresh`.
- **SCD2 i złączenie point-in-time.** Snapshot `dim_station` trzyma historię nazwy, położenia i pojemności stacji. `fct_hourly` bierze pojemność obowiązującą w danej godzinie (`valid_from <= godzina < valid_to`), a nie dzisiejszą, więc zmiana liczby stojaków nie przepisuje historycznego obłożenia. Kosztem jest `NULL` w pojemności dla godzin sprzed początku historii.
- **Loader na Databricks czyta 3 dni UTC, a nie 7.** Job startuje o 00:30 UTC, więc potrzebuje wczorajszego dnia i początku dzisiejszego. Trzeci dzień to zapas, który sam naprawia jedną nieudaną noc. Loader nie pamięta wczytanych plików i co noc czyta całe okno: 3 dni to ok. 2,9 tys. plików, a 7 dni to ok. 8,7 tys. (z dnia startu jest dopiero pół godziny), w większości już załadowanych. O nieudanej nocy informuje e-mail, a dłuższą przerwę uzupełnia ręczny backfill ([runbook](docs/runbook.md)).
- **Test kompletności po buildzie, a nie przed nim.** Wewnątrz `dbt build` błąd tego testu pominąłby `stg_veturilo` i wszystkie marty, więc jedna luka w ingeście zatrzymałaby cały raport. Dlatego job najpierw odświeża marty, a potem test kończy go błędem i wysyła e-mail. Kosztem jest to, że marty mogą pokazać niepełny dzień, zanim ktoś zareaguje. Niepełne godziny i tak odrzuca `int_hourly`.
- **Docker: jeden obraz, dwie usługi, nazwany wolumen.** `pipeline` (jednorazowa) i `dashboard` (stała) używają tego samego obrazu. Kolejność wymusza `depends_on: service_completed_successfully`, bo DuckDB pozwala na jednego pisarza, a dashboard montuje wolumen tylko do odczytu. Nazwany wolumen zamiast `./data`, żeby kontener nie blokował lokalnego pliku DuckDB. Ścieżki ustawia obraz, a compose tylko zachowanie (URL API, timeout), więc quick start nie wymaga `.env`. Próg snapshotów jest w kontenerze obniżony do 1, bo jeden świeży snapshot nie spełni 50 na godzinę. Kosztem jest zmiana kodu wymagająca `--build` (kod jest w obrazie, nie montowany) i jeden snapshot zamiast historii.
- Dane testowe dla CI (`tests/fixtures/raw/`) są w gicie, choć `data/` jest w `.gitignore`. CI startuje ze świeżego `git clone`, więc bez nich `dbt build` nie miałby czego załadować. To 24 prawdziwe snapshoty Metroroweru z 2026-12-04 (17:12–18:05 UTC), przycięte do 9 stacji: ok. 84 KB z publicznego API, bez danych osobowych. Wśród nich jest stacja bez stojaków, czyli przypadek brzegowy ze źródła. Są podzielone na dwie paczki, bo gałęzie `is_incremental()` działają dopiero przy drugim buildzie. Kosztem jest ręczna aktualizacja, gdy zmieni się format API, oraz obniżony w CI próg snapshotów na godzinę (1 zamiast 50). Odrzucona alternatywa: pobieranie danych z S3 w CI, bo wymagałoby sekretów, a wynik zależałby od zewnętrznej usługi.

## Znane ograniczenia i poza zakresem (świadomie)

- Brak orkiestratora do lokalnego runu. Pliki pobieramy i ładujemy do bazy ręcznie.
- Poza zakresem: disaster recovery, formalne SLO/error budget, feature flags, testy wydajnościowe.
- Pola `station.extra.uid` i `station.extra.number` z API celowo nie trafiają do modelu, bo nic z nich nie korzysta (KISS). W sieciach opartych na Nextbike (jak Metrorower) `number` to numer stacji widoczny na stacji i w aplikacji, odrębny od `station_id`.
- Przejazdy są wywnioskowane. Nie widać pętli A → A, a przewóz serwisowy poniżej 45 km/h wygląda jak przejazd.
- Jedna stacja Metroroweru (na 944) nie podaje liczby stojaków (`slots`, `empty_slots`), choć stoją na niej rowery. Testy `not_null` na tych polach dają więc ostrzeżenie, a nie błąd.
- Marty godzinowe potrzebują co najmniej 50 snapshotów na godzinę, więc w ścieżce uv po pierwszym przebiegu są puste (Docker obniża próg do 1). Wypełnią się po ok. godzinie wywoływania `ingest` co minutę albo po pobraniu historii z S3.
- Wpływ pogody na popyt poza zakresem. Wymagałoby to zbierania danych pogodowych i porównywania z istniejącymi modelami.

## Co bym poprawił

- **Wspólny moduł ingestu.** Lambda i `src/` duplikują logikę (patrz Decisions). Docelowo: jeden czysty moduł + dwa cienkie adaptery zapisu (dysk / S3).
- **`docker compose up` w CI.** Job, który po świeżym `git clone` buduje obraz i sprawdza, że pipeline kończy się sukcesem, a dashboard odpowiada na `/_stcore/health`.
- **Narzędzie do migracji.** DDL `raw_nextbike` żyje w `schema.sql` stosowanym przez `init-db`. Przy zmianach schematu lepsze byłyby wersjonowane migracje.
- **Tabela z logami runów i testów dbt.**

-----------------------------
konwencja "staging = view" (którą masz w wielu dbt style guide'ach) zakłada, że staging to lekki pass-through. Tutaj stg_veturilo robi realną, kosztowną transformację (UNNEST + parsing), nie tylko SELECT kolumn — to złamanie założenia, na którym stoi ta konwencja. Konwencje są dobre, dopóki trzymają się swoich założeń; gdy model w stagingu faktycznie coś "robi" (nie tylko przemianowuje kolumny), warto zapytać, czy wciąż powinien być widokiem.
-----------------------------

dbt source freshness jest skonfigurowane w models/staging/source.yml:

```yaml
loaded_at_field: loaded_at
freshness:
  warn_after: {count: 2, period: hour}
  error_after: {count: 6, period: hour}
```

Dwie rzeczy do zapamiętania:

- `loaded_at` to czas załadowania wiersza (ang. load time), ustawiany przez loader jako `current_timestamp`. Wcześniej freshness było liczone z `ingest_date` + `ingest_hour`, czyli z czasu snapshotu (ang. event time). Freshness po `loaded_at` odpowiada na pytanie „kiedy ostatnio weszło coś nowego”. Nie rozróżnia padniętego loadera od zamrożonego źródła (powtórzony plik ma ten sam hash, więc nic nie wchodzi) i nie wykryje luki w środku dnia. Lukę wykrywa `assert_raw_nextbike_previous_day_complete`.
- `dbt source freshness` to osobna komenda CLI, a nie część `dbt build`. W tym projekcie nie uruchamia jej żaden job, służy do ręcznej diagnozy: `cd dbt_project && uv run dbt source freshness`.
------------------------------------------
raw_nextbike jest append-only i rośnie bez ograniczenia (1440 pliki dziennie x 944 stacji daje 1,359 mln wierszy dziennie). Nawet jako table, dbt run będzie od zera przerabiał całą historię przy każdym uruchomieniu — koszt builda będzie rósł liniowo z każdym kolejnym ingestem w nieskończoność.
-------------------------------------------
rozdzielenie station_timestamp i ingest_date/ingest_hour ma sens, a nie jest duplikacją (DRY-violation): ingest_date/ingest_hour nie da się użyć do ORDER BY przy wykrywaniu kolejności zdarzeń — kilka snapshotów z tej samej godziny byłyby dla takiego sortowania "równe" (dokładnie to zaznacza komentarz w int_bike_states.sql, który sam napisałeś). Z drugiej strony station_timestamp nie nadaje się bezpośrednio jako klucz GROUP BY do agregacji godzinowej — to continuous value, każdy wiersz miałby własną grupę, musiałbyś robić date_trunc/extract w każdym modelu z osobna (złamanie Single Source of Truth, o którym jest reguła w Twoim CLAUDE.md — ta sama logika truncation w 5 miejscach). Trzymanie obu jako gotowych kolumn to uniknięcie tego powielania.

Ciekawy przykład odwrotnej operacji — w fct_hourly.sql rekonstruujesz z powrotem pełny timestamp z grubego bucketu: (aggregation_date + interval (aggregation_hour) hour) at time zone 'UTC' — bo na tym etapie station_timestamp już nie istnieje (zgubiony przy avg() w int_hourly), a do point-in-time joina z dim_station_history potrzebujesz czegoś porównywalnego z valid_from/valid_to. To pokazuje, że kierunek "gruby bucket → precyzyjny timestamp" też bywa potrzebny, nie tylko "precyzyjny → gruby".
-------------------------------------------
Spłaszczanie własnej, zagnieżdżonej struktury JSON jednego źródła (payload.stations[]) jest dość powszechnie traktowane jako wciąż-staging-owa odpowiedzialność - bo to wciąż "oczyszczenie JEDNEGO źródła do użytecznej, płaskiej postaci", nie łączenie czegoś z czymś. ale sama logika "jedno źródło, zero joinów z innymi źródłami" jest zachowana
--------------------------------------------
Sprawdziłem bezpośrednio na warehouse: extract(dow from ...) dla niedzieli daje na Databricksie 1, nie 0 jak w DuckDB. Databricks liczy dni tygodnia 1–7 (niedziela=1), DuckDB 0–6 (niedziela=0) — oba zaczynają tydzień od niedzieli, ale inaczej indeksują.
---------------------------------------------
wzór Haversine'a (ang.) - liczy odległość między dwoma punktami lat/lon czysto przez trygonometrię (sin, cos, atan2, radians), bez żadnego rozszerzenia. Działa identycznie na każdym silniku SQL, bo nie jest niczyją specjalną funkcją. Jedyny koszt: Haversine liczy po idealnej kuli, nie elipsoidzie jak ST_Distance_Spheroid. To różnica rzędu ułamków metra na dystansach miejskich
----------------------------------------------
w dim_date dla databricks extract(dow) to nie błąd składni, a inna semantyka tej samej nazwy funkcji
----------------------------------------------
Dostęp Databricks do S3 (`infra/databricks/storage.tf`): rola IAM → Storage Credential → External Location w Unity Catalog. Loader czyta pliki prosto z bucketu przez `read_files()`, bez kluczy AWS w kodzie. `scripts/export_raw_to_databricks.py` był jednorazową migracją z lokalnego DuckDB. Kolejny krok to Auto Loader albo `COPY INTO`, które pamiętają wczytane pliki.
------------------------------------------------
w dbt stg_veturilo
Model używa dwóch osobnych filtrów:

1. **Co przeczytać z raw:** `where loaded_at >= (select max(loaded_at) from {{ this }})` w bloku `is_incremental()`. `{{ this }}` to zmienna dbt z pełną nazwą tabeli budowanej przez ten model (ang. self-reference). Filtr zależy więc od stanu tabeli, a nie od zegara, i przerwa w ładowaniu niczego nie gubi.
2. **Co przeszukać w tabeli docelowej podczas `MERGE`:** `incremental_predicates=['DBT_INTERNAL_DEST.loaded_at = DBT_INTERNAL_SOURCE.loaded_at']`. Dzięki temu `MERGE` może pominąć stare wiersze.

Predykat jest celowo statycznym tekstem, bez `~` i `{{ this }}`: `config()` jest ustalany przy parsowaniu, a Delta nie przyjmuje podzapytań w warunku `MERGE`. Jest bezpieczny, bo klucz zawiera `hash_payload`, a jeden wiersz raw ma jeden `loaded_at`. Po przeładowaniu `raw_nextbike` od zera `loaded_at` się zmienia, więc trzeba uruchomić `stg_veturilo+` z `--full-refresh`.
------------------------------------------------
w definicji mechanizmu incremental „>= jest celowe. loaded_at to current_timestamp z momentu load'u, czyli jedna wartość na całą paczkę. Przy > każdy wiersz, który trafił do raw z tym samym loaded_at co ostatni przetworzony, ale nie załapał się do poprzedniego runu, przepadłby po cichu (ang. silent data loss). >= za każdym razem przetwarza ostatnią paczkę jeszcze raz (ang. reprocessing the boundary).
Duplikatów nie ma dzięki strategii merge i unikalnemu kluczowi wiersza station_snapshot_key = md5(hash_payload + station_id). Wiersze z powtórzonej paczki trafiają w WHEN MATCHED, nadpisują się identycznymi wartościami i stan się nie zmienia (ang. no-op). Model jest więc idempotentny (ang. idempotent). Wolę przetworzyć coś dwa razy, niż zgubić dane: to wzorzec at-least-once + idempotentny zapis. Przy append ten sam filtr dublowałby ostatnią paczkę w każdym runie."
------------------------------------------------
dbx job_sql_query
read_files() to funkcja Databricks SQL, która czyta pliki z chmury (S3, Volumes) bezpośrednio w zapytaniu, bez tworzenia tabeli. To funkcja tabelaryczna (ang. table-valued function, TVF): wywołujesz ją w FROM jak tabelę, a ona zwraca wiersze. W naszym MERGE siedzi tutaj:


```sql
FROM read_files(
  concat('s3://<raw-bucket>/ingest_date={', <dzień startu>, ',', <dzień - 1>, ',', <dzień - 2>, '}/'),
  format => 'text',
  wholetext => true
)
```

Co robi z argumentami:

ścieżka: listuje wszystkie obiekty pod tym prefixem w S3, rekurencyjnie (dlatego wystarczy folder dnia, bez podawania godzin); `{a,b,c}` wybiera kilka folderów i toleruje brak któregoś z nich,
format => 'text': czyta plik jako surowy tekst, bez parsowania,
wholetext => true: cały plik to jeden wiersz. Bez tej opcji każda linia pliku byłaby osobnym wierszem.
------------------------------------------------
Ogólna zasada brzmi: jedno CTE = jeden logiczny krok transformacji (ang. one CTE, one job). Zmiana grainu to najsilniejszy powód, żeby postawić granicę, ale nie jedyny.

Typowe granice CTE
Granica	Przykład	Dlaczego osobno
Zmiana grainu	unnest, group by, złączenie, które mnoży wiersze (ang. fan-out)	zmienia się znaczenie jednego wiersza i oczekiwana liczba wierszy, więc to tu sprawdzasz count(*)
Konieczność techniczna	filtr po wyniku funkcji okna, użycie kolumny wyliczonej wcześniej, agregat z agregatu	SQL nie pozwala tego zrobić w jednym SELECT (wyjątek: QUALIFY dla funkcji okna)
Import źródła	jedno CTE na każdy ref()/source() na górze pliku	konwencja ze style guide dbt Labs (ang. import CTEs): od razu widać wszystkie zależności modelu
Etap logiki	czyszczenie/rzutowanie → wzbogacenie złączeniem → filtr biznesowy	każdy etap da się nazwać i debugować osobno (select * from etap_2 limit 10)
W Twoim projekcie widać to w fct_bike_trips.sql: station_changes (funkcja okna) → trips_raw (filtr po wyniku lead(), czyli konieczność techniczna) → trips_with_distance (wzbogacenie złączeniem). Każda granica ma inny powód.

Heurystyki, czy jest ich za mało czy za dużo
Za mało: opisując CTE, musisz użyć „i” („rozwija tablicę i liczy klucz i filtruje”). Wtedy podziel.
Za dużo: CTE robi coś trywialnego (zmienia nazwę jednej kolumny) albo nie umiesz go sensownie nazwać (cte1, step2). Wtedy połącz albo przemyśl. Brak dobrej nazwy to sygnał, że krok nie jest logiczną całością.
Koszt wydajności to zwykle nie argument. CTE użyte raz optymalizator i tak wkleja do zapytania, więc podział robisz pod czytelność i debugowanie, a nie pod silnik.
Krótko: zmiana grainu to granica obowiązkowa (zawsze stawiaj tam CTE), a pozostałe granice wynikają z zasady „jeden krok, jedna nazwa”.

Pytanie rekrutacyjne: „Masz model dbt z jednym SELECT na 200 linii. Jak go podzielisz?” Dobra odpowiedź: najpierw CTE importujące źródła, potem granice tam, gdzie zmienia się grain lub SQL tego wymaga, na końcu final. Po każdej zmianie grainu sprawdzasz liczbę wierszy, a refaktor weryfikujesz porównaniem wyniku przed i po (EXCEPT w obie strony albo audit_helper).
------------------------------------------------
jak jest rozpoznawane które pliki pobrac i wgrac w dbx

Nie ma żadnej listy plików ani pliku stanu (ang. state file). Decyzja zapada w dwóch krokach: najpierw które foldery czytać (z czasu), potem które wiersze wstawić (z hasha).

Krok 1: ścieżki wyliczane z czasu wyzwolenia

Databricks podstawia `trigger_ts`, czyli moment startu joba w UTC. SQL buduje z niego trzy foldery dni. Przykład dla nocnego runu o 00:30 UTC:

```text
trigger_ts = 2026-11-19T00:30:00Z
  → ingest_date=2026-11-19/   (dzień startu, pierwsze pół godziny)
  → ingest_date=2026-11-18/   (wczoraj, pełny dzień)
  → ingest_date=2026-11-17/   (zapas na jedną nieudaną noc)
```

`read_files()` czyta wszystkie pliki z tych folderów, ok. 2,9 tys. sztuk. Starszych dni nie dotyka, więc liczba czytanych plików nie rośnie z historią bucketu.

Krok 2: które wiersze trafią do tabeli

Dla każdego przeczytanego pliku liczony jest sha2(...) z całej treści. MERGE porównuje te hashe z raw_nextbike.hash_payload (z całą tabelą, nie tylko z ostatnimi dniami):

hash już jest → plik pominięty (wczytany w poprzednim runie albo przez export_raw_to_databricks.py),
hasha nie ma → INSERT z loaded_at = current_timestamp().

Każdy dzień jest czytany w trzech kolejnych nocach: najpierw jako dzień startu (częściowy), potem jako wczoraj (pełny), na końcu jako zapas. Za każdym razem wchodzą tylko pliki, których jeszcze nie ma w tabeli, resztę odsiewa hash. To właśnie „pamięć” systemu: zamiast pliku stanu tę rolę pełni sama tabela docelowa.

Gdzie to się nie domyka (warto znać na rozmowę):

Jedną nieudaną noc naprawia następny run. Po dwóch lub więcej nieudanych nocach z rzędu najstarszy dzień wypada z okna i nie zostanie wczytany automatycznie. Trzeba uruchomić zapisane query `nextbike_backfill_raw` osobno dla każdego brakującego dnia (docs/runbook.md).
------------------------------------------------
external Volume na własnym buckecie S3, bo:

masz pełną kontrolę: lifecycle policies (Glacier), szyfrowanie kluczem KMS, replikację, Object Lock na raw;
inne usługi AWS (Lambda, Athena, Glue, partnerzy przez S3) mają dostęp do tych samych plików;
nie ma lock-inu: dane zostają u Ciebie nawet po odejściu od Databricksa;
koszty storage i transferu widzisz na rachunku AWS;
governance zostaje w UC, bo ludzie dalej używają ścieżki /Volumes/... z grantami, a IAM ma tylko rola Databricksa.
------------------------------------------------
Job w Databricks Workflows ... Workflows (lewy pasek) → Jobs → Create Job.
W przeciwieństwie do lokalnego pull_from_s3.py + data/raw/state.json (gdzie sam musiałeś zbudować kursor last_pulled_s3_key, bo samo kopiowanie plików z S3 nie ma żadnej wbudowanej idempotencji), COPY INTO ma to wbudowane:

"COPY INTO is retryable and idempotent — files in the source location that have already been loaded are skipped on subsequent runs."

Stan trzyma w metadanych powiązanych z tabelą docelową (nie w checkpoincie, który musiałbyś wskazać jak w Auto Loaderze)
------------------------------------------------
Rozważałem rozgrzewanie warehouse'u (SELECT 1 przed dbt build). Odrzucone: zmierzone opóźnienie (~3 min... 175 s "Waiting for cluster" to start serverless compute joba, czyli środowiska, w którym instaluje się dbt-databricks i działa proces dbt. To nie jest SQL warehouse... sam freshness trwa 1s) to start serverless compute joba, nie warehouse'u, a nocny job nie ma SLA. Wzorzec ma sens przy klasycznym warehousie i dashboardzie z godziną gotowości.
Pełny obraz unu (357 s): start compute joba 175 s → klonowanie, dbt deps, parsowanie ok. 65 s → dbt build 95 s, z czego warehouse faktycznie przetwarza dane przez ułamek (równolegle 164 s, z czego 1/3 to planowanie). Wąskim gardłem przy tej skali nie jest moc obliczeniowa, tylko liczba rund i infrastruktura wokół. Dlatego większy warehouse czy rozgrzewka nic by nie dały.
------------------------------------------------
Nocny job ma dwa zadania: `nextbike_loader` → `dbt_build` (`infra/databricks/jobs.tf`). Drugie wykonuje po kolei `dbt deps`, `dbt build` bez testu kompletności i na końcu sam test kompletności. Osobnego zadania `dbt_freshness_check` przed buildem już nie ma. Dane są ładowane w tym samym jobie tuż przed buildem, a gdy loader padnie, `depends_on` nie uruchomi dbt. Luki w danych zgłasza test kompletności, już po odświeżeniu martów.

-----------------------------------------------
Od 1 grudnia w Warszawie Veturilo jest niedostępne – sezon zakończył się 30 listopada i rowery wróciły do magazynów na trzymiesięczną przerwę zimową. Od tego czasu API przestaje wystawiać nowe snaphoty co minutę. Żeby przetwarzać dane w tym okresie można zmienić nerwork id (zmiana NEXTBIKE_API_URL w env) np. na metrorower. To system na Śląsku, który działa całym rokiem.

Przy zmianie na metrorower trzeba wówczas zmienić test `not_null` na `slots_at_station` / `empty_slots_avg` z `severity: warn` zamiast domyślnego `error`. Test na sieci Metrorower pokazał (1 z 944) stację z `empty_slots = null`, przy której realnie stoją rowery - najpewniej strefa parkowania bez stojaków.
-----------------------------------------------
Dlaczego nie 7 dni? Każdy dodatkowy dzień naprawia jedną kolejną nieudaną noc, ale co noc płacisz za ponowne czytanie tych samych plików. Po awarii dostajesz maila, więc masz dobę na reakcję, zanim padnie druga noc. Dłuższe przerwy załatwia backfill.

W firmach to się nazywa okno wsteczne (ang. lookback window) i dobiera się je do tego, jak szybko zespół reaguje na awarie. Na weekend bez dyżuru lepsze byłyby 4-5 dni. Auto Loader i COPY INTO omijają ten problem, bo pamiętają wczytane pliki.
-----------------------------------------------

TODO.

co oznacza znormalizowana baza vs denormaliza

ingest z api przez eventbridge na aws co minute do bucketu na s3 -> tworzymy role IAM na aws dla bucketu s3 -> dbx catalog, create credencial, create an external location -> integracja dbx z github (modele dbt) -> jeden nocny job na dbx o 00:30 UTC: loader, potem dbt build, potem test kompletności -> alert na maila w razie fail -> Access tokens na dbc dla powerBI -> partner connect integration na dbx dla power BI desktop.

sprzawdzic jak działa CDC i architektura event-driven IRL
-------------------------------------------------
OD 121 Dane i modelowanie prznieść do architecture. dodac slajdy ze streamlite w readme. scalić ostatnie 3ptk w jeden
-----------------
dodaj do repo skrypt do pobrania przykladowego dnia z danymi
