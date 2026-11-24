# nextbike-duckdb

## Co to i po co

TODO: 1-2 zdania — jaki problem rozwiązuje ten projekt (pipeline danych dla systemu roweru miejskiego Nextbike).

## Jak uruchomić

```bash
# 1. zainstaluj zależności (uv)
uv sync

# 2. skopiuj i wypełnij zmienne środowiskowe
cp .env.example .env
chmod 600 .env

# 3. zainicjuj bazę / schemat
# TODO: skrypt init_db.py albo dbt run

# 4. uruchom dbt
cd dbt_project
uv run dbt deps
uv run dbt run

# 5. uruchom dashboard
uv run streamlit run streamlit-app/app.py
```

## Jak działa

TODO: krótki opis przepływu danych (bronze -> silver -> gold), patrz [docs/architecture.md](docs/architecture.md).

## Decisions & trade-offs

- DuckDB zamiast Postgres/Snowflake, bo projekt jednoosobowy i lokalny — kosztem braku współbieżnego dostępu wielu userów.
- plik ma w naziwe zamiast now czas z stations[0]["timestamp"]. sprawdzilem eimpirycznie i czas dla stacji zmienia się tylko co minute i kojejnosc stacji sie nie zmiania

**Poza zakresem (świadomie):** disaster recovery, formalne SLO/error budget, feature flags, testy wydajnościowe, exactly-once — nieproporcjonalne do skali tego projektu.

## Co bym poprawił

DuckDB zawsze zwraca "goły" TIMESTAMP, bez strefy. Skoro Twój updated_at: first_observed_at jest TIMESTAMPTZ, ten mismatch będzie się pojawiał zawsze — to nie do naprawienia przez refresh.
 Gdy naiwny TIMESTAMP z snapshot_get_time() trafia do kolumny TIMESTAMPTZ, DuckDB dorzuca strefę sesji, w której akurat działa dbt snapshot — czyli jeśli kiedyś odpalisz to z kontenera CI/AWS z inną domyślną strefą niż lokalnie, ten konkretny timestamp "usunięcia stacji" przesunie się o godziny względem tego, co zapisałbyś lokalnie. To jest dokładnie "działa lokalnie, inaczej w chmurze" z Twoich reguł.
Standardowa poprawka: wymusić TimeZone='UTC' dla sesji DuckDB (hook on-run-start w dbt_project.yml, zgodnie z Twoją zasadą "czas w UTC").
-------------------------
standardowe rozwiązanie w realnej pracy: jeśli widok jest kosztowny i ma wielu konsumentów (testy + downstream modele), materializuje się go jako table ({{ config(materialized='table') }}), płacąc koszt raz na dbt run, a nie N razy na każde zapytanie.
----------------------------
rezygnuje station.extra.uid i station.extra.number... celowo nie dociągane do modelu, bo nic z niego nie krozysta (KISS) ... to pola z API citybik.es - dla sieci oparte na Nextbike (jak Veturilo) to numer stacji używany w systemie/aplikacji Nextbike (ten, który widzisz na fizycznej stacji albo w ich appce), odrębny od station_id
-----------------------------
konwencja "staging = view" (którą masz w wielu dbt style guide'ach) zakłada, że staging to lekki pass-through. Tutaj stg_veturilo robi realną, kosztowną transformację (UNNEST + parsing), nie tylko SELECT kolumn — to złamanie założenia, na którym stoi ta konwencja. Konwencje są dobre, dopóki trzymają się swoich założeń; gdy model w stagingu faktycznie coś "robi" (nie tylko przemianowuje kolumny), warto zapytać, czy wciąż powinien być widokiem.
-----------------------------
<20 snaphotów w godzinie odrzucamy celowo odrzucamy
------------------------------
dbt source freshness działa w models/staging/source.yml

loaded_at_field: "(ingest_date + interval (ingest_hour) hour) at time zone 'UTC'"
freshness:
  warn_after: {count: 2, period: hour}
  error_after: {count: 6, period: hour}

Dwie rzeczy do zapamiętania (zweryfikowane w zainstalowanym dbt 1.12.6, nie z pamięci):

loaded_at_field to surowy fragment SQL wstrzykiwany w max({{ loaded_at_field }}) (sprawdziłem makro freshness.sql), nie musi być gołą kolumną — stąd mogłem skleić ingest_date + ingest_hour w timestamp, bo raw_nextbike nie ma osobnej kolumny "kiedy loader to zapisał" — tylko event-time z samego payloadu (patrz komentarz w source.yml, dokładnie to, przed czym ostrzega reguła projektu: nie mylić event-time źródła z czasem rzeczywistego ładowania).
dbt source freshness to osobna komenda CLI, nie część dbt build/dbt run — w realnym projekcie leci jako odrębny krok w orkiestratorze (np. Airflow task przed dbt build, albo cron co X minut), bo to pytanie "czy ingestion żyje", nie "czy transformacja się policzyła". To jest dokładnie Twój punkt #4 z brainstormu i naturalny kandydat do sekcji health check w docs/runbook.md (uv run dbt source freshness jako pierwsza komenda do sprawdzenia, gdy coś wygląda martwo).
------------------------------------------
raw_nextbike jest ściśle append-only i rośnie bez ograniczenia (3504 pliki → 1,2 mln wierszy już teraz, i to tylko z testowania). Nawet jako table, dbt run będzie od zera przerabiał całą historię przy każdym uruchomieniu — koszt builda będzie rósł liniowo z każdym kolejnym ingestem w nieskończoność. incremental (filtr typu where ingest_date >= (select max(ingest_date) from {{ this }}), z is_incremental()) przetwarza tylko nowe pliki i dokleja je do istniejącej tabeli — to jest realny wzorzec produkcyjny na rosnące źródła, i dokładnie to, o co pytają na rozmowach (incremental load to jedna z reguł w Twoim własnym CLAUDE.md: "upewnij się, że incremental load działa poprawnie").

Ale — i to jest ważne zastrzeżenie, nie tylko entuzjazm dla ładnego wzorca: incremental ma realny koszt, który dziś niewidocznie masz za darmo. Teraz, jako view, każda poprawka logiki w stg_veturilo (np. ten bug z parsowaniem timestampu, który naprawiliśmy wcześniej) automatycznie przelicza się na całej historii przy następnym dbt build — za darmo, bez myślenia. Jako incremental, poprawka logiki dotyczy tylko nowych wierszy, dopóki nie zrobisz świadomego dbt build --full-refresh. To jest pułapka, w którą wiele zespołów wpada: ktoś naprawia bug, build przechodzi zielono, a stare dane cicho zostają zepsute, bo nikt nie pamiętał o --full-refresh.
-------------------------------------------
rozdzielenie station_timestamp i ingest_date/ingest_hour ma sens, a nie jest duplikacją (DRY-violation): ingest_date/ingest_hour nie da się użyć do ORDER BY przy wykrywaniu kolejności zdarzeń — kilka snapshotów z tej samej godziny byłyby dla takiego sortowania "równe" (dokładnie to zaznacza komentarz w int_bike_states.sql, który sam napisałeś). Z drugiej strony station_timestamp nie nadaje się bezpośrednio jako klucz GROUP BY do agregacji godzinowej — to continuous value, każdy wiersz miałby własną grupę, musiałbyś robić date_trunc/extract w każdym modelu z osobna (złamanie Single Source of Truth, o którym jest reguła w Twoim CLAUDE.md — ta sama logika truncation w 5 miejscach). Trzymanie obu jako gotowych kolumn to uniknięcie tego powielania.

Ciekawy przykład odwrotnej operacji — w fct_hourly.sql rekonstruujesz z powrotem pełny timestamp z grubego bucketu: (aggregation_date + interval (aggregation_hour) hour) at time zone 'UTC' — bo na tym etapie station_timestamp już nie istnieje (zgubiony przy avg() w int_hourly), a do point-in-time joina z dim_station_history potrzebujesz czegoś porównywalnego z valid_from/valid_to. To pokazuje, że kierunek "gruby bucket → precyzyjny timestamp" też bywa potrzebny, nie tylko "precyzyjny → gruby".
-------------------------------------------
Spłaszczanie własnej, zagnieżdżonej struktury JSON jednego źródła (dokładnie Twój przypadek: payload.stations[]) jest dość powszechnie traktowane jako wciąż-staging-owa odpowiedzialność — bo to wciąż "oczyszczenie JEDNEGO źródła do użytecznej, płaskiej postaci", nie łączenie czegoś z czymś. To nie jest dla mnie 100% pewne jak jakiś formalny dokument (nie mam tu internetu, żeby to zweryfikować), ale sama logika "jedno źródło, zero joinów z innymi źródłami" jest zachowana
--------------------------------------------
Sprawdziłem bezpośrednio na warehouse: extract(dow from ...) dla niedzieli daje na Databricksie 1, nie 0 jak w DuckDB. Databricks liczy dni tygodnia 1–7 (niedziela=1), DuckDB 0–6 (niedziela=0) — oba zaczynają tydzień od niedzieli, ale inaczej indeksują.
---------------------------------------------
ST_Distance_Spheroid/ST_Point to funkcje z rozszerzenia spatial DuckDB (ang. extension) — liczą dokładną odległość geodezyjną na elipsoidzie. Databricks nie ma wbudowanego odpowiednika w czystym SQL (ma H3 do siatek hexagonalnych, co to nie to samo zadanie; pełne wsparcie geoprzestrzenne wymaga doinstalowania biblioteki typu Mosaic/Sedona na klastrze — zbyt duży kaliber na ten etap nauki).

To, czego tu trzeba, to nie zamiana nazwy funkcji 1:1, a inna formuła: wzór Haversine'a (ang.) — liczy odległość między dwoma punktami lat/lon czysto przez trygonometrię (sin, cos, atan2, radians), bez żadnego rozszerzenia. Działa identycznie na każdym silniku SQL, bo nie jest niczyją specjalną funkcją. Jedyny koszt: Haversine liczy po idealnej kuli, nie elipsoidzie jak ST_Distance_Spheroid — różnica rzędu ułamków metra na dystansach miejskich (stacje Veturilo w Warszawie), czyli bez praktycznego znaczenia tutaj.

To jest w zasadzie ciekawszy kawałek SQL niż dotychczasowe poprawki (prawdziwa formuła matematyczna, nie tylko zamiana słowa-klucza) — chcesz spróbować napisać wariant Haversine dla Databricksa sam (zostawiam st_distance_spheroid dla DuckDB nietknięte, dopisać {% else %} z formułą)
----------------------------------------------
w dim_date dla databricks extract(dow) to nie błąd składni, a inna semantyka tej samej nazwy funkcji
----------------------------------------------
DO ZWERYFIKOWANIA !!!
"w produkcji zrobiłbym to przez External Location + Auto Loader; tutaj boto3-bridge, bo Free Edition nie dawał dostępu do konfiguracji Storage Credentials dla zewnętrznego konta AWS"
------------------------------------------------
w dbt stg_veturilo
"~ to w Jinja operator łączenia stringów (ang. string concatenation) — podobnie jak + w Pythonie do stringów, tylko ~ zawsze zamienia na tekst, nawet jeśli coś nie jest stringiem.

{{ this }} to zmienna dbt, która w trakcie kompilacji modelu zwraca pełną nazwę tej właśnie tabeli, którą dbt za chwilę zbuduje — czyli model odwołuje się do samego siebie.

Użyłem tego, żeby złożyć fragment SQL-a jako gotowy string: 'sprawdź, jaka jest najnowsza data w mojej własnej tabeli, i filtruj dane wejściowe względem niej' — a nie względem zegara systemowego (current_date()), bo zegar nie wie, czy load miał przerwę. {{ this }} to jedyny sposób, żeby ten string znał nazwę własnej tabeli bez wpisywania jej na twardo (hardcode) — co złamałoby zasadę Single Source of Truth, jeśli tabela zmieni kiedyś nazwę albo schemat."

Jedna zdanie-skrót na wypadek, gdyby ucięli Ci czas: "~ skleja tekst, this to self-reference modelu do samego siebie — razem budują predykat, który filtruje względem własnego stanu tabeli, nie względem zegara."
------------------------------------------------
w definicji mechanizmu incremental „>= jest celowe. loaded_at to current_timestamp z momentu load'u, czyli jedna wartość na całą paczkę. Przy > każdy wiersz, który trafił do raw z tym samym loaded_at co ostatni przetworzony, ale nie załapał się do poprzedniego runu, przepadłby po cichu (ang. silent data loss). >= za każdym razem przetwarza ostatnią paczkę jeszcze raz (ang. reprocessing the boundary).
Duplikatów nie ma dzięki strategii merge i unikalnemu kluczowi wiersza station_snapshot_key = md5(hash_payload + station_id). Wiersze z powtórzonej paczki trafiają w WHEN MATCHED, nadpisują się identycznymi wartościami i stan się nie zmienia (ang. no-op). Model jest więc idempotentny (ang. idempotent). Wolę przetworzyć coś dwa razy, niż zgubić dane: to wzorzec at-least-once + idempotentny zapis. Przy append ten sam filtr dublowałby ostatnią paczkę w każdym runie."
------------------------------------------------
dbx job_sql_query
read_files() to funkcja Databricks SQL, która czyta pliki z chmury (S3, Volumes) bezpośrednio w zapytaniu, bez tworzenia tabeli. To funkcja tabelaryczna (ang. table-valued function, TVF): wywołujesz ją w FROM jak tabelę, a ona zwraca wiersze. W naszym MERGE siedzi tutaj:


FROM read_files(
  concat('s3://nextbike-duckdb-raw-915238109570/ingest_date=', ..., '/ingest_hour=', ..., '/'),
  format => 'text',
  wholetext => true
)
Co robi z argumentami:

ścieżka: listuje wszystkie obiekty pod tym prefixem w S3, rekurencyjnie (dlatego folder całego dnia zadziałał w backfillu),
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

Databricks podstawia trigger_ts = moment odpalenia joba w UTC, zaokrąglony do minuty. Z tego SQL buduje dwie ścieżki. Przykład dla runu o 13:00 UTC:


trigger_ts = 2026-11-19T13:00:00Z
  → s3://.../ingest_date=2026-11-19/ingest_hour=13/   (bieżąca godzina, prawie pusta)
  → s3://.../ingest_date=2026-11-19/ingest_hour=12/   (poprzednia, pełna)
read_files() listuje i czyta wszystkie pliki z tych dwóch folderów, ok. 60–120 sztuk. Starszych folderów w ogóle nie dotyka, więc koszt nie rośnie z historią bucketa.

Krok 2: które wiersze trafią do tabeli

Dla każdego przeczytanego pliku liczony jest sha2(...) z całej treści. MERGE porównuje te hashe z raw_nextbike.hash_payload (z całą tabelą, nie tylko z ostatnią godziną):

hash już jest → plik pominięty (wczytany w poprzednim runie albo przez export_raw_to_databricks.py),
hasha nie ma → INSERT z loaded_at = current_timestamp().
Folder ingest_hour=12 jest czytany dwa razy: o 12:00 (jako bieżący, częściowy) i o 13:00 (jako poprzedni, pełny). Za drugim razem wchodzą tylko pliki dopisane po 12:00, resztę odsiewa hash. To właśnie "pamięć" systemu: zamiast pliku stanu tę rolę pełni sama tabela docelowa.

Gdzie to się nie domyka (warto znać na rozmowę):

Przerwa dłuższa niż 1h. Job spauzowany albo padnięty o 14:00 i 15:00 → run o 16:00 czyta tylko foldery 16 i 15. Folder 14 nie zostanie nigdy wczytany automatycznie, bo nie ma mechanizmu nadrabiania (ang. catch-up). Trzeba ręcznie odpalić run_now z nadpisanym trigger_ts.
------------------------------------------------
Inkrementalność chroni transformację, ale nie chroni testów ani modeli table. Przy rosnącej historii nocny build zwalnia z tygodnia na tydzień, choć dzienny przyrost danych się nie zmienia, a modele są "inkrementalne". To bardzo częsty problem w realnych projektach. Dzisiejszy build już to pokazuje: na najwolniejszej liście są właśnie testy pełnotabelowe i jedyny duży model table.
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
W firmie zwykle ktoś inny (analityk BI) buduje raport. Ty, jako DE, odpowiadasz za kroki 0–1: stabilne marty, uprawnienia i świeżość danych. Granica „DE kończy się na martach” to bardzo częsty podział ról.
Single Source of Truth: metryki liczysz w dbt, a DAX tylko agreguje (SUM, AVERAGE). Ta sama logika „godzina pusta” w dbt i drugi raz w DAX to klasyczne źródło rozjazdów w liczbach między zespołami.
-----------------------------------------------
Zasoby grupujesz według cyklu życia (ang. lifecycle), a nie według dostawcy chmury.
-------------------------------------------------

TODO.
zobaczy projekt na githubie. ocenic czy cos jeszcze z niego potrzebuje, moze jakies inspiracje
latka i ostrzezenie assertu dla dbt build na databricks. zmiana godziny nextbike_daily_dbt na 1:30
ingest z api przez eventbridge na aws co minute do bucketu na s3 -> tworzymy role IAM na aws dla bucketu s3 -> dbx catalog, create credencial, create an external location -> tworzymy 1h job loadera na dbx -> integracja dbx z github -> tworzymy drugi job na dbx dbt source freshness i dbt build (modele dbt na githubie). 1x dziennie o 1 w nocy -> alert na maila w razie fail -> Access tokens na dbc dla powerBI -> partner connect integration na dbx dla power BI desktop. 


sprzawdzic jak działa CDC i architektura event-driven IRL

notatki o power BI

Nie, dane nie będą aktualne. W trybie Import (ang. Import mode) Power BI trzyma własną kopię danych z chwili ostatniego odświeżenia (ang. refresh). Jutro zobaczysz dokładnie to, co było przy ostatnim Refresh

Import vs DirectQuery (ang. trade-off):

Import: szybkie wizualizacje i zero kosztu SQL Warehouse przy przeglądaniu raportu. Za to dane są tak świeże jak ostatni refresh, a w Pro masz limit 8 odświeżeń dziennie.
DirectQuery: zawsze aktualne dane, bo każde kliknięcie wysyła zapytanie do Databricks. Ale warehouse musi być wtedy uruchomiony, co kosztuje (FinOps!), a raport działa wolniej.
W praktyce w firmach najczęściej spotkasz Import plus scheduled refresh ustawiony po jobie dbt. Coraz częściej odświeżenie Power BI to po prostu ostatni krok w Databricks Workflow (task typu Power BI), a nie osobny harmonogram „o 7:00 i miejmy nadzieję”. To jest dokładnie wzorzec znacznika zatwierdzenia (ang. commit marker): downstream rusza dopiero, kiedy upstream skończył.