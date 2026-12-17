# Entity resolution hudebních záznamů v PostgreSQL

Praktická část bakalářské práce na Unicorn University. Párování skladeb ze Spotify a YouTube Music pomocí rozšíření `pg_trgm`, `fuzzystrmatch` a `unaccent`.

## Spuštění

```
cp .env.example .env
docker compose up -d
./gradlew run --args="check"
```

## Sběr dat

```
./gradlew run --args="spotify <odkaz na playlist>..."
./gradlew run --args="ytmusic"
```

Data se ukládají do `data/raw` ve formátu JSON Lines.

## Import do databáze

```
./gradlew run --args="import"
```

Surová data se nahrají do tabulky `import_raw` a funkce `import_track_source()` je převede do tabulky `track_source`. Pokud existuje soubor `data/ground_truth.csv`, nahrají se z něj i ručně anotované dvojice do tabulky `ground_truth`.

Soubor `data/ground_truth.csv` obsahuje dvojice Spotify a YouTube Music s ručním rozhodnutím o shodě. Za shodu se považuje stejná nahrávka: oficiální audio, jeho nahrání jiným kanálem a videoklip se stejnou délkou. Živé verze, covery a videoklipy s jinou délkou shodou nejsou.

## Párování a vyhodnocení

```sql
CALL run_benchmark('isrc', 1, NULL, true);
CALL run_benchmark('trigram', 0.6, NULL, true);
CALL run_benchmark('levenshtein', 0.6, 5000, false);

SELECT * FROM benchmark_metrics;
```

Parametry procedury `run_benchmark`: metoda (`isrc`, `trigram`, `levenshtein`), práh skóre, velikost datové sady (`NULL` = všechna data) a použití indexu.

## Měření výkonu

```sql
CALL run_benchmark_series(ARRAY[1000, 5000, 10000], 0.6, 3);

SELECT * FROM benchmark_summary ORDER BY series, method, dataset_size, uses_index DESC;
SELECT * FROM benchmark_index_effect ORDER BY method, dataset_size;

SELECT * FROM explain_method('trigram', 10000, true);
SELECT * FROM explain_method('levenshtein', 10000, false);
```

`run_benchmark_series` spustí každou metodu pro každou velikost s indexem i bez něj a každý běh zopakuje. Po každém běhu se provede commit, proto se procedura volá mimo otevřenou transakci. `benchmark_summary` ukazuje medián, minimum a maximum doby běhu, `benchmark_index_effect` porovnává běhy s indexem a bez něj. `explain_method` připraví stejnou datovou sadu a vrátí výstup `EXPLAIN (ANALYZE, BUFFERS)` dotazu dané metody.

## Struktura

- `db/init` – rozšíření, datový model, import dat, párování, vyhodnocení a měření výkonu
- `src/main/kotlin` – sběr dat a import do databáze
- `data/ground_truth.csv` – ručně anotované dvojice
