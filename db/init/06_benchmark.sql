CREATE OR REPLACE PROCEDURE run_benchmark_series(p_sizes integer[],
                                                 p_threshold numeric DEFAULT 0.6,
                                                 p_repeats integer DEFAULT 3,
                                                 p_methods text[] DEFAULT ARRAY['isrc', 'trigram', 'levenshtein'],
                                                 INOUT p_series text DEFAULT NULL)
    LANGUAGE plpgsql
AS $$
DECLARE
    v_size   integer;
    v_method text;
    v_index  boolean;
    v_repeat integer;
    v_run_id bigint;
BEGIN
    p_series := coalesce(p_series, to_char(clock_timestamp(), 'YYYY-MM-DD"T"HH24:MI:SS'));

    FOREACH v_size IN ARRAY p_sizes LOOP
        FOREACH v_method IN ARRAY p_methods LOOP
            FOREACH v_index IN ARRAY ARRAY[true, false] LOOP
                FOR v_repeat IN 1 .. p_repeats LOOP
                    v_run_id := NULL;
                    CALL run_benchmark(v_method, p_threshold, v_size, v_index, v_run_id);
                    UPDATE benchmark_run
                    SET params = params || jsonb_build_object('series', p_series, 'repeat', v_repeat)
                    WHERE benchmark_run_id = v_run_id;
                    COMMIT;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
END
$$;

CREATE OR REPLACE VIEW benchmark_summary AS
SELECT r.params ->> 'series'                                                    AS series,
       r.method,
       (r.params ->> 'requested_size')::integer                                 AS requested_size,
       r.dataset_size,
       r.uses_index,
       r.threshold,
       count(*)                                                                 AS runs,
       min(r.duration_ms)                                                       AS min_ms,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY r.duration_ms)::numeric, 3) AS median_ms,
       max(r.duration_ms)                                                       AS max_ms,
       max((r.params ->> 'pairs')::integer)                                     AS pairs
FROM benchmark_run r
WHERE r.duration_ms IS NOT NULL
GROUP BY 1, 2, 3, 4, 5, 6;

CREATE OR REPLACE VIEW benchmark_index_effect AS
SELECT w.series,
       w.method,
       w.dataset_size,
       w.threshold,
       w.median_ms                                     AS with_index_ms,
       o.median_ms                                     AS without_index_ms,
       round(o.median_ms / nullif(w.median_ms, 0), 2)  AS speedup,
       w.pairs                                         AS pairs_with_index,
       o.pairs                                         AS pairs_without_index
FROM benchmark_summary w
     JOIN benchmark_summary o
       ON o.series IS NOT DISTINCT FROM w.series
      AND o.method = w.method
      AND o.dataset_size = w.dataset_size
      AND o.threshold IS NOT DISTINCT FROM w.threshold
      AND NOT o.uses_index
WHERE w.uses_index;

CREATE OR REPLACE FUNCTION explain_method(p_method text,
                                          p_dataset_size integer,
                                          p_uses_index boolean,
                                          p_threshold numeric DEFAULT 0.6,
                                          p_candidate_threshold real DEFAULT 0.3)
    RETURNS SETOF text
    LANGUAGE plpgsql
AS $$
DECLARE
    v_sql text;
BEGIN
    PERFORM prepare_benchmark_track(p_dataset_size, p_uses_index);
    PERFORM set_config('pg_trgm.similarity_threshold', p_candidate_threshold::text, true);

    v_sql := CASE p_method
        WHEN 'isrc' THEN
            'SELECT a.track_source_id, b.track_source_id
             FROM benchmark_track a
                  JOIN benchmark_track b ON b.isrc = a.isrc AND b.track_source_id > a.track_source_id
             WHERE a.isrc IS NOT NULL'
        WHEN 'trigram' THEN
            format('SELECT s.track_source_id, y.track_source_id, p.score, p.score >= %s
                    FROM benchmark_track s
                         JOIN benchmark_track y ON y.source = ''ytmusic'' AND y.title_norm %% s.title_norm
                         CROSS JOIN LATERAL (
                             SELECT round((0.7 * similarity(s.title_norm, y.title_norm)
                                         + 0.3 * similarity(s.artist_norm, y.artist_norm))::numeric, 4) AS score
                         ) AS p
                    WHERE s.source = ''spotify''', p_threshold)
        WHEN 'levenshtein' THEN
            format('SELECT s.track_source_id, y.track_source_id, p.score
                    FROM benchmark_track s
                         JOIN benchmark_track y ON y.source = ''ytmusic'' AND (NOT %L OR y.title_norm %% s.title_norm)
                         CROSS JOIN LATERAL (
                             SELECT round(0.7 * levenshtein_similarity(s.title_norm, y.title_norm)
                                        + 0.3 * levenshtein_similarity(s.artist_norm, y.artist_norm), 4) AS score
                         ) AS p
                    WHERE s.source = ''spotify''
                      AND (%L OR p.score >= %s)', p_uses_index, p_uses_index, p_threshold)
    END;

    IF v_sql IS NULL THEN
        RAISE EXCEPTION 'Unknown method: %', p_method;
    END IF;

    RETURN QUERY EXECUTE 'EXPLAIN (ANALYZE, BUFFERS) ' || v_sql;
END
$$;
