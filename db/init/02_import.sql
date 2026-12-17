CREATE UNLOGGED TABLE import_raw (
    source  text    NOT NULL CHECK (source IN ('spotify', 'ytmusic')),
    line_no integer NOT NULL,
    payload jsonb   NOT NULL,
    PRIMARY KEY (source, line_no)
);

CREATE OR REPLACE FUNCTION duration_to_ms(value text)
    RETURNS integer
    LANGUAGE sql IMMUTABLE STRICT
AS $$
    SELECT sum(part::integer * power(60, n - pos))::integer * 1000
    FROM regexp_split_to_table(value, ':') WITH ORDINALITY AS p(part, pos),
         LATERAL (SELECT array_length(string_to_array(value, ':'), 1) AS n) AS c
    WHERE value ~ '^\d+(:\d{2}){1,2}$'
$$;

CREATE OR REPLACE FUNCTION import_track_source()
    RETURNS TABLE (source text, imported integer)
    LANGUAGE plpgsql
AS $$
DECLARE
    spotify_count integer;
    ytmusic_count integer;
BEGIN
    INSERT INTO track_source (source, external_id, record_type, title, artist, artists, album,
                              duration_ms, isrc, raw_metadata, fetched_at)
    SELECT 'spotify',
           t ->> 'id',
           'track',
           t ->> 'name',
           array_to_string(a.names, ', '),
           a.names,
           t -> 'album' ->> 'name',
           (t ->> 'duration_ms')::integer,
           CASE
               WHEN upper(t -> 'external_ids' ->> 'isrc') ~ '^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$'
                   THEN upper(t -> 'external_ids' ->> 'isrc')
           END,
           r.payload,
           (r.payload ->> 'fetched_at')::timestamptz
    FROM import_raw r
         CROSS JOIN LATERAL (SELECT r.payload -> 'track' AS t) AS x
         CROSS JOIN LATERAL (
             SELECT array_agg(e ->> 'name' ORDER BY ord) AS names
             FROM jsonb_array_elements(t -> 'artists') WITH ORDINALITY AS j(e, ord)
         ) AS a
    WHERE r.source = 'spotify'
    ORDER BY r.line_no
    ON CONFLICT ON CONSTRAINT track_source_source_external_id_key DO NOTHING;
    GET DIAGNOSTICS spotify_count = ROW_COUNT;

    INSERT INTO track_source (source, external_id, record_type, title, artist, artists, album,
                              duration_ms, isrc, raw_metadata, fetched_at)
    SELECT 'ytmusic',
           r.payload ->> 'video_id',
           CASE r.payload ->> 'search_filter' WHEN 'songs' THEN 'song' ELSE 'video' END,
           ttl.title,
           array_to_string(meta.artists, ', '),
           meta.artists,
           CASE WHEN r.payload ->> 'search_filter' = 'songs' THEN meta.album END,
           duration_to_ms(meta.duration),
           NULL,
           r.payload,
           (r.payload ->> 'fetched_at')::timestamptz
    FROM (
        SELECT DISTINCT ON (payload ->> 'video_id') *
        FROM import_raw
        WHERE import_raw.source = 'ytmusic'
        ORDER BY payload ->> 'video_id', line_no
    ) AS r
         CROSS JOIN LATERAL (
             SELECT string_agg(run ->> 'text', '' ORDER BY ord) AS title
             FROM jsonb_array_elements(
                      r.payload -> 'renderer' -> 'flexColumns' -> 0
                          -> 'musicResponsiveListItemFlexColumnRenderer' -> 'text' -> 'runs'
                  ) WITH ORDINALITY AS j(run, ord)
         ) AS ttl
         CROSS JOIN LATERAL (
             SELECT array_agg(txt ORDER BY ord)
                        FILTER (WHERE segment = 0 AND txt NOT IN (', ', ' & ', ' • ')) AS artists,
                    min(txt) FILTER (WHERE browse_id LIKE 'MPRE%')                AS album,
                    (array_agg(txt ORDER BY ord DESC)
                        FILTER (WHERE txt ~ '^\d+(:\d{2}){1,2}$'))[1]           AS duration
             FROM (
                 SELECT ord,
                        run ->> 'text' AS txt,
                        run -> 'navigationEndpoint' -> 'browseEndpoint' ->> 'browseId' AS browse_id,
                        count(*) FILTER (WHERE run ->> 'text' = ' • ') OVER (ORDER BY ord) AS segment
                 FROM jsonb_array_elements(
                          r.payload -> 'renderer' -> 'flexColumns' -> 1
                              -> 'musicResponsiveListItemFlexColumnRenderer' -> 'text' -> 'runs'
                      ) WITH ORDINALITY AS j(run, ord)
             ) AS runs
         ) AS meta
    WHERE ttl.title IS NOT NULL
      AND meta.artists IS NOT NULL
    ON CONFLICT ON CONSTRAINT track_source_source_external_id_key DO NOTHING;
    GET DIAGNOSTICS ytmusic_count = ROW_COUNT;

    RETURN QUERY VALUES ('spotify', spotify_count), ('ytmusic', ytmusic_count);
END
$$;
