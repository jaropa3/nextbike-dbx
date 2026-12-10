# Runbook

TODO: procedury (symptom -> diagnoza -> komenda -> weryfikacja) w miarę rozwoju pipeline'u.

## Health check
TODO

## Znane awarie (failure modes)

### dbt wisi albo: `Could not set lock on file ".../nextbike.duckdb"`
- **Diagnoza:** DuckDB pozwala na jeden proces z zapisem. Sprawdź, kto trzyma plik:
  `lsof data/duckdb/nextbike.duckdb` i `ps -p <PID> -o pid,stat,etime,args`.
  Stan `T` = proces zatrzymany przez Ctrl+Z. `extensionHost` = otwarte połączenie w rozszerzeniu VSCode.
- **Akcja:** zamknij połączenie w rozszerzeniu albo zakończ własny zawieszony proces (`fg` + Ctrl+C).
- **Weryfikacja:** `uv run python -c "import duckdb; duckdb.connect('data/duckdb/nextbike.duckdb').close()"` przechodzi bez błędu.

### `The source and target schemas on this incremental model are out of sync!`
- **Diagnoza:** `on_schema_change='fail'` zadziałał: SELECT modelu ma inne kolumny niż tabela.
  Lista różnic jest w komunikacie (`Source columns not in target`).
- **Akcja:** `cd dbt_project && uv run dbt build --select <model>+ --full-refresh` (z `--target databricks` dla chmury).
- **Weryfikacja:** zwykły `uv run dbt build --select <model>` przechodzi.

### Task `nextbike_loader` pada: `UNRESOLVED_COLUMN ... value` albo `CF_PATH_DOES_NOT_EXIST_FOR_READ_FILES`
- **Diagnoza:** w S3 nie ma żadnego z 3 folderów `ingest_date=`, które czyta loader (dzień startu + 2 poprzednie, UTC).
  Bez plików `read_files` nie zna kolumn, stąd mylący komunikat. To awaria ingestu albo przerwa zimowa, nie błąd SQL.
  Sprawdź: `aws s3 ls s3://$(terraform -chdir=infra/aws output -raw raw_bucket_name)/ | tail -3`
  i `aws logs tail /aws/lambda/nextbike-duckdb-ingest --since 3h`.
- **Akcja:** napraw Lambdę. W przerwie zimowej (grudzień-luty) zapauzuj job. Po 2 lub więcej nieudanych nocach z rzędu zrób
  backfill brakujących dni (sekcja niżej).
- **Weryfikacja:** następny run `nextbike_daily_dbt` ma status `SUCCESS` (Workflows → Jobs → Runs).

### Mail z alarmu `nextbike-duckdb-ingest-source-stale` (dane ze źródła nieświeże)
- **Diagnoza:** dwie przyczyny dają ten sam alarm, więc najpierw je rozdziel:
  `aws logs tail /aws/lambda/nextbike-duckdb-ingest --since 30m --region eu-central-1`.
  - Są linie `{"event": "ingestion_run", ...}` z dużym `source_lag_seconds` → źródło (citybik.es) oddaje
    zamrożony snapshot. Sprawdź kalendarz: grudzień–luty to przerwa sezonowa Veturilo, a nie awaria.
  - Linii nie ma → Lambda się nie wykonuje albo pada:
    `aws scheduler get-schedule --name nextbike-duckdb-ingest-every-minute --query State`.
- **Akcja:** źródło zamrożone poza sezonem → zgłoszenie do citybik.es (`pybikes`), po naszej stronie nie ma
  nic do restartu. Sezon zimowy → `state = "DISABLED"` harmonogramu w `infra/aws/main.tf` i `terraform apply`
  (alarm pozostanie w stanie ALARM, bo brak przebiegów też go wyzwala).
- **Weryfikacja:** `aws cloudwatch describe-alarms --alarm-names nextbike-duckdb-ingest-source-stale --query 'MetricAlarms[0].StateValue'` zwraca `OK`.
- **Test alarmu (raz, po wdrożeniu):** `aws cloudwatch set-alarm-state --alarm-name nextbike-duckdb-ingest-source-stale --state-value ALARM --state-reason test`. Mail powinien przyjść w ciągu minuty.

### `terraform plan/apply` w `infra/databricks`: `default auth: cannot configure default credentials`
- **Objaw:** provider Databricks nie ma czym się uwierzytelnić (ang. authentication), zwykle w nowym terminalu.
- **Diagnoza:** `ls -l ~/.databrickscfg` (ma istnieć, `-rw-------`) i `env | grep ^DATABRICKS_` (zmienne mają pierwszeństwo przed profilem).
  Plik `.env` **nie** jest źródłem dla Terraforma, czyta go tylko kod Pythona.
- **Komenda:** uzupełnij `~/.databrickscfg` sekcją `[DEFAULT]` z `host` i `token`, potem `chmod 600 ~/.databrickscfg`.
  Nie dopisuj `host` do bloku `provider "databricks"`: w wersji 1.145 jawny `host` blokował wczytanie profilu `DEFAULT`.
- **Weryfikacja:** `terraform -chdir=infra/databricks plan` dochodzi do linii `Plan: ...`.

### dbt na Databricks: `assert_raw_nextbike_previous_day_complete` zwraca wiersze
- **Objaw:** job `nextbike_daily_dbt` jest czerwony, choć marty są odświeżone. Test działa po `dbt build`, żeby alarmować, a nie blokować.
- **Diagnoza:** loader działa przed dbt w tym samym jobie i czyta całe dni, więc to prawdziwa dziura, a nie wyścig harmonogramów.
  24 wiersze = nie ma danych z całego wczorajszego dnia (Lambda albo źródło stoi).
  Porównaj z liczbą plików w S3 (diagnoza w sekcji Backfill).
- **Akcja:** pliki są w S3, a nie w tabeli → uruchom job ponownie. Plików nie ma w S3 → Lambda nie zapisała, danych nie da się odzyskać.
- **Weryfikacja:** każda godzina ma ok. 60 wierszy:
  `cd dbt_project && uv run dbt show --target databricks --inline "select ingest_date, ingest_hour, count(*) n from {{ source('raw','raw_nextbike') }} where ingest_date = cast({{ dbt.dateadd('day', -1, 'current_date') }} as date) group by 1,2 order by 2" --limit 24`

### dbt: test `not_null_except_*` (sloty / `capacity`) zwraca wiersze
- **Objaw:** build pada (`error`, nie `warn`) na `slots_at_station`, `empty_slots_avg` albo `fct_hourly.capacity`.
  NULL jest dozwolony tylko dla stacji z `dbt_project/seeds/stations_without_slots.csv`. Teraz pojawił się dla innej stacji.
- **Diagnoza:** pobierz `station_id` z wyniku testu (`compiled code at ...` w logu, uruchom ten SQL). Potem rozdziel przyczyny:
  `uv run dbt show --inline "select station_name, slots_at_station, valid_from, valid_to from {{ ref('dim_station_history') }} where station_id = '<id>' order by valid_from"`
  - `slots_at_station` jest NULL już w wymiarze → źródło przestało wysyłać `extra.slots` dla tej stacji
    (porównaj z GBFS `station_information.json`: brak `capacity`).
  - `valid_to` w środku godziny, brak nowszej wersji → stacja usunięta przez operatora (`hard_deletes: invalidate`),
    ostatnia godzina w `fct_hourly` nie ma wersji na koniec godziny.
  - Wymiar ma wartość, a `fct_hourly.capacity` jest NULL dla wielu stacji naraz → join point-in-time przestał trafiać (regresja w kodzie).
- **Akcja:** źródło bez slotów, a stacja realnie działa (np. bez stojaków) → dopisz wiersz do seeda z wypełnionym `reason` i `added_on`,
  potem `uv run dbt build --select stations_without_slots+`. Stacja usunięta → to decyzja modelowa (dopisać do seeda albo wyciąć godzinę usunięcia z faktu),
  a nie rutynowa poprawka. Regresja → popraw join w `fct_hourly.sql`, nie dopisuj stacji do seeda.
- **Weryfikacja:** `uv run dbt build --select stations_without_slots+` przechodzi bez `ERROR`.

### Docker quick start: dashboard nie wstaje
- **Objaw:** `docker compose up` kończy się bez dashboardu, `docker compose ps -a` pokazuje `sample-data` albo `pipeline` z `Exited (1)`.
- **Diagnoza:** `docker compose logs sample-data` → `checksum mismatch` (zmienione archiwum / zły URL),
  błąd `curl` (brak sieci, GitHub niedostępny) albo błąd load. `docker compose logs pipeline` → test dbt z `ERROR`.
- **Akcja:** błąd sieci → po prostu `docker compose up` ponownie. Znacznik `data/raw/.sample_day_loaded` powstaje
  dopiero po udanym load, więc nieudany run zostanie powtórzony, a udany nie pobiera 430 MB drugi raz.
  Podejrzenie zepsutego stanu wolumenu → `docker compose down -v && docker compose up --build`.
- **Weryfikacja:** `docker compose ps` → `dashboard` jest `healthy`, http://localhost:8501 odpowiada.

### `not_null_except_fct_hourly_capacity` ERROR dla całych dni (SCD2 młodsze niż dane)
- **Objaw:** test zwraca ~liczba stacji × 24 na dzień, np. 22632 = 943 × 24.
- **Diagnoza:** `select min(dbt_valid_from) from dim_station` vs `select min(station_timestamp) from stg_veturilo`.
  Jeśli snapshot zaczyna się później niż dane → załadowano dane starsze niż początek historii SCD2 (backfill / stary wolumen Dockera).
- **Akcja (Docker):** `docker compose down -v`, potem **sprawdź** `docker volume ls | grep nextbike` (ma być pusto; jeśli nie: `docker volume rm nextbike_warehouse nextbike_dbt-target`), dopiero wtedy `docker compose up --build`. W logu `sample-data` musi być `download:`, nie `skipping download`.
  Dowód, czy wolumen faktycznie usunięto: `docker events --since <czas> --filter type=volume` (zdarzenie `destroy`) albo `docker volume inspect nextbike_warehouse --format '{{.CreatedAt}}'`.
  Lokalnie/produkcja: to decyzja modelowa (przebudowa snapshotu po backfillu), nie poprawka testu ani seeda.
- **Weryfikacja:** `min(dbt_valid_from)` = `min(station_timestamp)`, `dbt build` bez ERROR.

### Docker: zakładka „Data lineage” pusta / dbt docs 404
- **Objaw:** dashboard pokazuje „Brak dbt_project/target/manifest.json” albo http://localhost:8080 nie ma grafu.
- **Diagnoza:** `docker compose logs pipeline | tail` → czy `dbt docs generate` w ogóle się wykonał (nie wykona się, gdy `dbt build` padł);
  `docker compose run --rm --no-deps dbt-docs ls -l dbt_project/target` → czy są `manifest.json`, `catalog.json`, `index.html`.
- **Akcja:** `docker compose up pipeline` (idempotentne), potem `docker compose restart dashboard dbt-docs`.
  Port zajęty przez inny projekt → `DBT_DOCS_PORT=8081 DASHBOARD_PORT=8502 docker compose up`.
- **Weryfikacja:** `curl -sf -o /dev/null -w '%{http_code}\n' http://localhost:${DBT_DOCS_PORT:-8080}/` zwraca `200`.

## Re-run / replay

### Backfill dnia z S3 do `raw_nextbike` (Databricks)
- **Kiedy:** job był spauzowany albo padał 2 lub więcej nocy z rzędu. Okno loadera (dzień startu + 2 poprzednie, UTC)
  samo nadrabia jedną nieudaną noc, ale starszych dni nigdy nie wczyta automatycznie.
- **Diagnoza:** porównaj liczbę plików w S3 z liczbą wierszy w tabeli dla danego dnia:
  `aws s3 ls s3://$(terraform -chdir=infra/aws output -raw raw_bucket_name)/ingest_date=YYYY-MM-DD/ --recursive | wc -l`
  vs `select count(*) from workspace.nextbike.raw_nextbike where ingest_date = 'YYYY-MM-DD'`.
  Różnica > 0 = brakujące pliki.
- **Komenda:** SQL Editor → zapisane query `nextbike_backfill_raw` (wdrażane przez Terraform z
  `infra/databricks/sql/backfill_raw_nextbike.sql`, parametr `schema` już ustawiony) → wpisz
  `backfill_date` (`YYYY-MM-DD`) → Run. Raz na każdy brakujący dzień. Nie wklejaj pliku `.sql`
  ręcznie - to szablon (`templatefile()`), nazwy tabeli i bucketu wstawia Terraform.
  Najpierw odpauzuj job, dopiero potem backfill. Odwrotna kolejność zostawia lukę.
- **Bezpieczne do powtórzenia:** tak. Insert-only `MERGE` po `hash_payload`, więc ponowny run
  tego samego dnia wstawia 0 wierszy i nakładanie się z dniami wczytanymi przez job nic nie psuje.
- **Weryfikacja:** obie liczby z diagnozy są równe (dla bieżącego dnia z dokładnością do ostatnich minut,
  które wczyta następny run joba). Potem `dbt build`, bo backfillowane wiersze mają świeży `loaded_at`,
  więc `stg_veturilo` je podchwyci.
- **Wyjątek:** 2026-11-07 ma w tabeli więcej wierszy niż plików w S3. Godziny 7-14 pochodzą z lokalnego
  `src/main.py ingest` sprzed Lambdy, więc S3 nie jest pełnym źródłem do odtworzenia tego dnia.

## Escalation path
TODO (projekt jednoosobowy - n/a)

## Czego NIE robić

### Nie wyciszaj testu `not_null_except` przez `severity: warn` ani przez dopisanie stacji do seeda „na próbę”
- Seed to lista **znanych, uzasadnionych** wyjątków. Każdy wiersz bez `reason` albo dopisany tylko po to, żeby build przeszedł, ukrywa kolejną awarię.
  Gdy stacja z seeda znów wysyła sloty, usuń jej wiersz.

### Nie odpalaj ponownie `scripts/export_raw_to_databricks.py`
- **Dlaczego:** robi `CREATE OR REPLACE TABLE` z lokalnego DuckDB. Skasowałby wszystko, co wstawił
  nocny job i backfill, i zastąpił to starszą lokalną kopią. To była jednorazowa migracja.
- **Zamiast tego:** brakujące dane z S3 uzupełniaj backfillem (sekcja Re-run / replay).

### Nie puszczaj zwykłego `dbt run` po przeładowaniu `raw_nextbike` od zera
- **Dlaczego:** `DROP` + ponowny load z `data/raw/processed/` nadaje wszystkim wierszom nowy `loaded_at`.
  `stg_veturilo` dopasowuje w `MERGE` po kluczu **i** po `loaded_at` (`incremental_predicates`),
  więc żaden stary wiersz się nie dopasuje i cała historia wstawi się drugi raz.
- **Zamiast tego:** zaraz po przeładowaniu `cd dbt_project && uv run dbt build --select stg_veturilo+ --full-refresh`.
- **Jeśli już się stało:** objaw = test `unique_stg_veturilo_station_snapshot_key` pada.
  Naprawa = ta sama komenda z `--full-refresh`. Model w całości odtwarza się z raw, więc nic nie ginie.
- **Weryfikacja:** `select sum(len(payload.stations)) from raw_nextbike` = `select count(*) from stg_veturilo`.
