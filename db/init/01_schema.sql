CREATE TABLE track_canonical (
    track_canonical_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    title              text        NOT NULL,
    artist             text        NOT NULL,
    isrc               text,
    created_at         timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE track_source (
    track_source_id    bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source             text        NOT NULL CHECK (source IN ('spotify', 'ytmusic')),
    external_id        text        NOT NULL,
    record_type        text        NOT NULL CHECK (record_type IN ('track', 'song', 'video')),
    title              text        NOT NULL,
    artist             text        NOT NULL,
    artists            text[]      NOT NULL,
    album              text,
    duration_ms        integer     CHECK (duration_ms > 0),
    isrc               text        CHECK (isrc ~ '^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$'),
    raw_metadata       jsonb       NOT NULL,
    fetched_at         timestamptz NOT NULL,
    track_canonical_id bigint      REFERENCES track_canonical (track_canonical_id) ON DELETE SET NULL,
    UNIQUE (source, external_id)
);

CREATE INDEX track_source_source_idx    ON track_source (source);
CREATE INDEX track_source_isrc_idx      ON track_source (isrc) WHERE isrc IS NOT NULL;
CREATE INDEX track_source_canonical_idx ON track_source (track_canonical_id);

CREATE TABLE ground_truth (
    track_source_id_a bigint      NOT NULL REFERENCES track_source (track_source_id) ON DELETE CASCADE,
    track_source_id_b bigint      NOT NULL REFERENCES track_source (track_source_id) ON DELETE CASCADE,
    is_match          boolean     NOT NULL,
    note              text,
    annotated_at      timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (track_source_id_a, track_source_id_b),
    CHECK (track_source_id_a < track_source_id_b)
);

CREATE TABLE benchmark_run (
    benchmark_run_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    method           text        NOT NULL CHECK (method IN ('isrc', 'trigram', 'levenshtein')),
    dataset_size     integer     NOT NULL CHECK (dataset_size > 0),
    uses_index       boolean     NOT NULL,
    threshold        numeric,
    params           jsonb       NOT NULL DEFAULT '{}',
    started_at       timestamptz NOT NULL DEFAULT clock_timestamp(),
    finished_at      timestamptz,
    duration_ms      numeric
);

CREATE TABLE match_result (
    benchmark_run_id  bigint  NOT NULL REFERENCES benchmark_run (benchmark_run_id) ON DELETE CASCADE,
    track_source_id_a bigint  NOT NULL REFERENCES track_source (track_source_id) ON DELETE CASCADE,
    track_source_id_b bigint  NOT NULL REFERENCES track_source (track_source_id) ON DELETE CASCADE,
    score             numeric NOT NULL,
    is_match          boolean NOT NULL,
    PRIMARY KEY (benchmark_run_id, track_source_id_a, track_source_id_b),
    CHECK (track_source_id_a < track_source_id_b)
);
