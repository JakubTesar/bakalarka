CREATE OR REPLACE VIEW benchmark_metrics AS
SELECT r.benchmark_run_id,
       r.method,
       r.threshold,
       r.dataset_size,
       r.uses_index,
       r.duration_ms,
       m.tp,
       m.fp,
       m.fn,
       round(m.tp::numeric / nullif(m.tp + m.fp, 0), 4) AS precision,
       round(m.tp::numeric / nullif(m.tp + m.fn, 0), 4) AS recall,
       round(2 * m.tp::numeric / nullif(2 * m.tp + m.fp + m.fn, 0), 4) AS f1
FROM benchmark_run r
     CROSS JOIN LATERAL (
         SELECT count(*) FILTER (WHERE g.is_match AND coalesce(mr.is_match, false))     AS tp,
                count(*) FILTER (WHERE NOT g.is_match AND coalesce(mr.is_match, false)) AS fp,
                count(*) FILTER (WHERE g.is_match AND NOT coalesce(mr.is_match, false)) AS fn
         FROM ground_truth g
              LEFT JOIN match_result mr
                     ON mr.benchmark_run_id = r.benchmark_run_id
                    AND mr.track_source_id_a = g.track_source_id_a
                    AND mr.track_source_id_b = g.track_source_id_b
         WHERE g.track_source_id_a IN (SELECT dataset_scope((r.params ->> 'requested_size')::integer))
           AND g.track_source_id_b IN (SELECT dataset_scope((r.params ->> 'requested_size')::integer))
     ) AS m;

CREATE OR REPLACE VIEW annotation_candidates AS
SELECT s.track_source_id AS spotify_id,
       y.track_source_id AS ytmusic_id,
       s.external_id     AS spotify_external_id,
       y.external_id     AS ytmusic_external_id,
       s.artist          AS spotify_artist,
       s.title           AS spotify_title,
       s.album           AS spotify_album,
       to_char(make_interval(secs => s.duration_ms / 1000.0), 'MI:SS') AS spotify_duration,
       y.record_type     AS ytmusic_type,
       y.artist          AS ytmusic_artist,
       y.title           AS ytmusic_title,
       y.album           AS ytmusic_album,
       to_char(make_interval(secs => y.duration_ms / 1000.0), 'MI:SS') AS ytmusic_duration
FROM track_source s
     JOIN track_source y ON y.source = 'ytmusic' AND y.raw_metadata ->> 'spotify_track_id' = s.external_id
WHERE s.source = 'spotify';

CREATE OR REPLACE FUNCTION add_ground_truth(spotify_external_id text, ytmusic_external_id text,
                                            match boolean, note text DEFAULT NULL)
    RETURNS void
    LANGUAGE sql
AS $$
    INSERT INTO ground_truth (track_source_id_a, track_source_id_b, is_match, note)
    SELECT least(s.track_source_id, y.track_source_id), greatest(s.track_source_id, y.track_source_id), match, note
    FROM track_source s, track_source y
    WHERE s.source = 'spotify' AND s.external_id = spotify_external_id
      AND y.source = 'ytmusic' AND y.external_id = ytmusic_external_id
    ON CONFLICT (track_source_id_a, track_source_id_b)
        DO UPDATE SET is_match = excluded.is_match, note = excluded.note, annotated_at = now()
$$;
