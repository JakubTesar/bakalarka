CREATE OR REPLACE FUNCTION normalize_text(value text)
    RETURNS text
    LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT
AS $$
    SELECT btrim(regexp_replace(
        lower(immutable_unaccent(replace(translate(value, '’‘´`“”„', '''''''''"""'), '''', ''))),
        '[^[:alnum:]]+', ' ', 'g'))
$$;

CREATE OR REPLACE FUNCTION normalize_artist(artists text[])
    RETURNS text
    LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT
AS $$
    SELECT string_agg(name, ' ' ORDER BY name)
    FROM (SELECT DISTINCT normalize_text(a) AS name FROM unnest(artists) AS a) AS n
    WHERE name <> ''
$$;

CREATE OR REPLACE FUNCTION normalize_title(title text, artists text[])
    RETURNS text
    LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT
AS $$
DECLARE
    result text := translate(title, '’‘´`“”„', '''''''''"""');
    artist text;
BEGIN
    FOREACH artist IN ARRAY artists LOOP
        IF lower(result) LIKE lower(artist) || ' - %' THEN
            result := substr(result, length(artist) + 4);
            EXIT;
        END IF;
    END LOOP;

    result := regexp_replace(result, '[\(\[]\s*(feat|ft|featuring|with)\.?\s[^\)\]]*[\)\]]', ' ', 'gi');
    result := regexp_replace(result, '\s(feat|ft|featuring)\.?\s[^-–—|\(\[]*', ' ', 'gi');
    result := regexp_replace(result,
        '[\(\[](?![^\)\]]*(live|remaster|remix|acoustic|version|edit|demo|cover))[^\)\]]*(official|video|audio|lyric|visuali[sz]er|\mhd\M|4k|explicit)[^\)\]]*[\)\]]',
        ' ', 'gi');

    RETURN normalize_text(result);
END
$$;

ALTER TABLE track_source
    ADD COLUMN title_norm  text GENERATED ALWAYS AS (normalize_title(title, artists)) STORED,
    ADD COLUMN artist_norm text GENERATED ALWAYS AS (normalize_artist(artists)) STORED;
