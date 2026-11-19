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

## Re-run / replay
TODO - sprawdzić idempotencję przed ponownym uruchomieniem.

## Escalation path
TODO (projekt jednoosobowy - n/a)

## Czego NIE robić

### Nie puszczaj zwykłego `dbt run` po przeładowaniu `raw_nextbike` od zera
- **Dlaczego:** `DROP` + ponowny load z `data/raw/processed/` nadaje wszystkim wierszom nowy `loaded_at`.
  `stg_veturilo` dopasowuje w `MERGE` po kluczu **i** po `loaded_at` (`incremental_predicates`),
  więc żaden stary wiersz się nie dopasuje i cała historia wstawi się drugi raz.
- **Zamiast tego:** zaraz po przeładowaniu `cd dbt_project && uv run dbt build --select stg_veturilo+ --full-refresh`.
- **Jeśli już się stało:** objaw = test `unique_stg_veturilo_station_snapshot_key` pada.
  Naprawa = ta sama komenda z `--full-refresh`. Model w całości odtwarza się z raw, więc nic nie ginie.
- **Weryfikacja:** `select sum(len(payload.stations)) from raw_nextbike` = `select count(*) from stg_veturilo`.
