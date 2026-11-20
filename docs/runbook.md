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

### Godzinowy job Databricks pada: `CF_PATH_DOES_NOT_EXIST_FOR_READ_FILES`
- **Diagnoza:** job czyta tylko foldery `ingest_hour=` bieżącej i poprzedniej godziny. Brak folderu
  oznacza, że Lambda nic nie zapisała w tej godzinie, więc to objaw awarii ingestu, a nie loadu.
  Sprawdź Lambdę: `aws logs tail /aws/lambda/nextbike-duckdb-ingest --since 3h`
  i folder: `aws s3 ls s3://nextbike-duckdb-raw-915238109570/ingest_date=YYYY-MM-DD/`.
- **Akcja:** napraw Lambdę (najczęściej API citybik.es albo timeout). Retry joba nic nie da, dopóki folderu
  nie ma. Gdy Lambda znowu zapisuje, a przerwa trwała dłużej niż 2h, zrób backfill (sekcja niżej).
- **Weryfikacja:** następny zaplanowany run ma status `SUCCESS` (Workflows → Jobs → Runs).

## Re-run / replay

### Backfill dnia z S3 do `raw_nextbike` (Databricks)
- **Kiedy:** job był spauzowany albo padał dłużej niż 2h. Okno joba (bieżąca + poprzednia godzina)
  nie nadrabia przerw samo, więc starsze godziny nigdy nie zostaną wczytane automatycznie.
- **Diagnoza:** porównaj liczbę plików w S3 z liczbą wierszy w tabeli dla danego dnia:
  `aws s3 ls s3://nextbike-duckdb-raw-915238109570/ingest_date=YYYY-MM-DD/ --recursive | wc -l`
  vs `select count(*) from workspace.nextbike.raw_nextbike where ingest_date = 'YYYY-MM-DD'`.
  Różnica > 0 = brakujące pliki.
- **Komenda:** SQL Editor → nowe query (nie edytuj query podpiętego pod job) → wklej
  `infra/databricks/sql/backfill_raw_nextbike.sql` → parametry `schema` (literał z
  `infra/databricks/variables.tf`) i `backfill_date` → Run. Raz na każdy brakujący dzień.
  Najpierw odpauzuj job, dopiero potem backfill. Odwrotna kolejność zostawia lukę.
- **Bezpieczne do powtórzenia:** tak. Insert-only `MERGE` po `hash_payload`, więc ponowny run
  tego samego dnia wstawia 0 wierszy i nakładanie się z godzinami wczytanymi przez job nic nie psuje.
- **Weryfikacja:** obie liczby z diagnozy są równe (dla bieżącego dnia z dokładnością do ostatnich minut,
  które wczyta następny run joba). Potem `dbt build`, bo backfillowane wiersze mają świeży `loaded_at`,
  więc `stg_veturilo` je podchwyci.
- **Wyjątek:** 2026-11-07 ma w tabeli więcej wierszy niż plików w S3. Godziny 7-14 pochodzą z lokalnego
  `src/main.py ingest` sprzed Lambdy, więc S3 nie jest pełnym źródłem do odtworzenia tego dnia.

## Escalation path
TODO (projekt jednoosobowy - n/a)

## Czego NIE robić

### Nie odpalaj ponownie `scripts/export_raw_to_databricks.py`
- **Dlaczego:** robi `CREATE OR REPLACE TABLE` z lokalnego DuckDB. Skasowałby wszystko, co wstawił
  godzinowy job i backfill, i zastąpił to starszą lokalną kopią. To była jednorazowa migracja.
- **Zamiast tego:** brakujące dane z S3 uzupełniaj backfillem (sekcja Re-run / replay).

### Nie puszczaj zwykłego `dbt run` po przeładowaniu `raw_nextbike` od zera
- **Dlaczego:** `DROP` + ponowny load z `data/raw/processed/` nadaje wszystkim wierszom nowy `loaded_at`.
  `stg_veturilo` dopasowuje w `MERGE` po kluczu **i** po `loaded_at` (`incremental_predicates`),
  więc żaden stary wiersz się nie dopasuje i cała historia wstawi się drugi raz.
- **Zamiast tego:** zaraz po przeładowaniu `cd dbt_project && uv run dbt build --select stg_veturilo+ --full-refresh`.
- **Jeśli już się stało:** objaw = test `unique_stg_veturilo_station_snapshot_key` pada.
  Naprawa = ta sama komenda z `--full-refresh`. Model w całości odtwarza się z raw, więc nic nie ginie.
- **Weryfikacja:** `select sum(len(payload.stations)) from raw_nextbike` = `select count(*) from stg_veturilo`.
