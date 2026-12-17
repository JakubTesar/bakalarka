CREATE TABLE benchmark_track (
    track_source_id bigint  PRIMARY KEY,
    source          text    NOT NULL,
    title_norm      text    NOT NULL,
    artist_norm     text    NOT NULL,
    isrc            text,
    duration_ms     integer
);

CREATE OR REPLACE FUNCTION dataset_scope(size integer)
    RETURNS SETOF bigint
    LANGUAGE sql STABLE
AS $$
    WITH spotify AS (
        SELECT track_source_id, external_id, row_number() OVER (ORDER BY track_source_id) AS rn
        FROM track_source
        WHERE source = 'spotify'
    ),
    members AS (
        SELECT track_source_id, rn FROM spotify
        UNION ALL
        SELECT y.track_source_id, s.rn
        FROM track_source y
             JOIN spotify s ON s.external_id = y.raw_metadata ->> 'spotify_track_id'
        WHERE y.source = 'ytmusic'
    ),
    totals AS (
        SELECT rn, sum(count(*)) OVER (ORDER BY rn) AS total
        FROM members
        GROUP BY rn
    )
    SELECT m.track_source_id
    FROM members m
         JOIN totals t ON t.rn = m.rn
    WHERE size IS NULL OR t.total <= size
$$;

CREATE OR REPLACE FUNCTION levenshtein_similarity(a text, b text)
    RETURNS numeric
    LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT
AS $$
    SELECT CASE
               WHEN greatest(length(a), length(b)) = 0 THEN 1
               ELSE 1 - levenshtein(left(a, 255), left(b, 255))::numeric
                        / greatest(length(left(a, 255)), length(left(b, 255)))
           END
$$;

CREATE OR REPLACE FUNCTION match_isrc(run_id bigint)
    RETURNS integer
    LANGUAGE plpgsql
AS $$
DECLARE
    inserted integer;
BEGIN
    INSERT INTO match_result (benchmark_run_id, track_source_id_a, track_source_id_b, score, is_match)
    SELECT run_id, a.track_source_id, b.track_source_id, 1, true
    FROM benchmark_track a
         JOIN benchmark_track b ON b.isrc = a.isrc AND b.track_source_id > a.track_source_id
    WHERE a.isrc IS NOT NULL;
    GET DIAGNOSTICS inserted = ROW_COUNT;
    RETURN inserted;
END
$$;

CREATE OR REPLACE FUNCTION match_trigram(run_id bigint, threshold numeric, candidate_threshold real DEFAULT 0.3)
    RETURNS integer
    LANGUAGE plpgsql
AS $$
DECLARE
    inserted integer;
BEGIN
    PERFORM set_config('pg_trgm.similarity_threshold', candidate_threshold::text, true);

    INSERT INTO match_result (benchmark_run_id, track_source_id_a, track_source_id_b, score, is_match)
    SELECT run_id,
           least(s.track_source_id, y.track_source_id),
           greatest(s.track_source_id, y.track_source_id),
           p.score,
           p.score >= threshold
    FROM benchmark_track s
         JOIN benchmark_track y ON y.source = 'ytmusic' AND y.title_norm % s.title_norm
         CROSS JOIN LATERAL (
             SELECT round((0.7 * similarity(s.title_norm, y.title_norm)
                         + 0.3 * similarity(s.artist_norm, y.artist_norm))::numeric, 4) AS score
         ) AS p
    WHERE s.source = 'spotify';
    GET DIAGNOSTICS inserted = ROW_COUNT;
    RETURN inserted;
END
$$;

CREATE OR REPLACE FUNCTION match_levenshtein(run_id bigint, threshold numeric, use_candidates boolean,
                                             candidate_threshold real DEFAULT 0.3)
    RETURNS integer
    LANGUAGE plpgsql
AS $$
DECLARE
    inserted integer;
BEGIN
    PERFORM set_config('pg_trgm.similarity_threshold', candidate_threshold::text, true);

    INSERT INTO match_result (benchmark_run_id, track_source_id_a, track_source_id_b, score, is_match)
    SELECT run_id,
           least(s.track_source_id, y.track_source_id),
           greatest(s.track_source_id, y.track_source_id),
           p.score,
           p.score >= threshold
    FROM benchmark_track s
         JOIN benchmark_track y
              ON y.source = 'ytmusic'
             AND (NOT use_candidates OR y.title_norm % s.title_norm)
         CROSS JOIN LATERAL (
             SELECT round(0.7 * levenshtein_similarity(s.title_norm, y.title_norm)
                        + 0.3 * levenshtein_similarity(s.artist_norm, y.artist_norm), 4) AS score
         ) AS p
    WHERE s.source = 'spotify'
      AND (use_candidates OR p.score >= threshold);
    GET DIAGNOSTICS inserted = ROW_COUNT;
    RETURN inserted;
END
$$;

CREATE OR REPLACE FUNCTION prepare_benchmark_track(p_dataset_size integer, p_uses_index boolean)
    RETURNS integer
    LANGUAGE plpgsql
AS $$
DECLARE
    size integer;
BEGIN
    PERFORM set_config('client_min_messages', 'warning', true);
    TRUNCATE benchmark_track;
    DROP INDEX IF EXISTS benchmark_track_title_trgm_idx;
    DROP INDEX IF EXISTS benchmark_track_isrc_idx;

    INSERT INTO benchmark_track (track_source_id, source, title_norm, artist_norm, isrc, duration_ms)
    SELECT t.track_source_id, t.source, t.title_norm, coalesce(t.artist_norm, ''), t.isrc, t.duration_ms
    FROM track_source t
    WHERE t.track_source_id IN (SELECT dataset_scope(p_dataset_size));
    GET DIAGNOSTICS size = ROW_COUNT;

    IF p_uses_index THEN
        CREATE INDEX benchmark_track_title_trgm_idx ON benchmark_track USING gin (title_norm gin_trgm_ops);
        CREATE INDEX benchmark_track_isrc_idx ON benchmark_track (isrc) WHERE isrc IS NOT NULL;
    END IF;
    ANALYZE benchmark_track;
    RETURN size;
END
$$;

CREATE OR REPLACE PROCEDURE run_benchmark(p_method text,
                                          p_threshold numeric,
                                          p_dataset_size integer,
                                          p_uses_index boolean,
                                          INOUT p_run_id bigint DEFAULT NULL)
    LANGUAGE plpgsql
AS $$
DECLARE
    started  timestamptz;
    finished timestamptz;
    size     integer;
    matched  integer;
BEGIN
    size := prepare_benchmark_track(p_dataset_size, p_uses_index);

    INSERT INTO benchmark_run (method, dataset_size, uses_index, threshold, params)
    VALUES (p_method, size, p_uses_index, p_threshold,
            jsonb_build_object('requested_size', p_dataset_size, 'weights', jsonb_build_object('title', 0.7, 'artist', 0.3)))
    RETURNING benchmark_run_id INTO p_run_id;

    started := clock_timestamp();
    matched := CASE p_method
                   WHEN 'isrc' THEN match_isrc(p_run_id)
                   WHEN 'trigram' THEN match_trigram(p_run_id, p_threshold)
                   WHEN 'levenshtein' THEN match_levenshtein(p_run_id, p_threshold, p_uses_index)
               END;
    finished := clock_timestamp();

    UPDATE benchmark_run
    SET started_at  = started,
        finished_at = finished,
        duration_ms = round(extract(epoch FROM finished - started)::numeric * 1000, 3),
        params      = params || jsonb_build_object('pairs', matched)
    WHERE benchmark_run_id = p_run_id;
END
$$;
