CREATE EXTENSION IF NOT EXISTS postgis;

-- ---------- pipeline ----------
-- One row per downloaded file. The bytes stay on disk; the checksum ties a row to them.
CREATE TABLE IF NOT EXISTS raw_file (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source     text        NOT NULL,
    path       text        NOT NULL UNIQUE,
    url        text        NOT NULL,
    fetched_at timestamptz NOT NULL,
    sha256     text        NOT NULL
);

-- One row per version of a source's record. Same key and same content: nothing is added.
CREATE TABLE IF NOT EXISTS source_record (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source        text   NOT NULL,
    dataset       text   NOT NULL,          -- source and season; one snapshot covers exactly one dataset
    source_key    text   NOT NULL,
    content_hash  text   NOT NULL,
    raw_file_id   bigint NOT NULL REFERENCES raw_file,
    is_current    boolean NOT NULL DEFAULT true,
    name          text,
    started_at    timestamptz,          -- null when the source gives a day only
    started_on    date,                 -- Los Angeles calendar day
    acres         double precision,     -- null means not reported, never zero
    incident_id   text,                 -- normalised, e.g. 2025-CALFD-738
    irwin_id      text,                 -- normalised, lower case, no braces
    county        text,
    reported_at   timestamptz,          -- when the source says it last changed the record
    method        text,                 -- how the value was made, e.g. mapped perimeter
    geom          geometry(Geometry, 4326),
    geom_repaired boolean NOT NULL DEFAULT false,
    original      jsonb  NOT NULL,      -- the attributes exactly as received
    UNIQUE (source, source_key, content_hash)
);
CREATE UNIQUE INDEX IF NOT EXISTS source_record_current ON source_record (source, source_key) WHERE is_current;
CREATE INDEX IF NOT EXISTS source_record_geom ON source_record USING gist (geom);

CREATE TABLE IF NOT EXISTS quarantine (
    raw_file_id bigint NOT NULL REFERENCES raw_file,
    source_key  text   NOT NULL,
    reason      text   NOT NULL,
    original    jsonb  NOT NULL,
    PRIMARY KEY (raw_file_id, source_key, reason)
);

-- ---------- sync ----------
-- Made once per database. A phone holding a cursor from a wiped database must start again, not skip ahead.
CREATE TABLE IF NOT EXISTS server (one boolean PRIMARY KEY DEFAULT true CHECK (one), epoch uuid NOT NULL DEFAULT gen_random_uuid());
INSERT INTO server DEFAULT VALUES ON CONFLICT DO NOTHING;

CREATE SEQUENCE IF NOT EXISTS change_seq;

-- Numbers must become visible in order, or a phone that has seen 42 never asks for a late 41.
-- Taking the lock before the number, and holding it until commit, guarantees that.
CREATE OR REPLACE FUNCTION stamp_change() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM pg_advisory_xact_lock(7011);
    NEW.seq := nextval('change_seq');
    NEW.changed_at := clock_timestamp();
    -- Everywhere this row has ever been, so a phone watching the old place hears that it left.
    IF TG_OP = 'UPDATE' THEN
        NEW.seen_area := ST_Envelope(ST_Collect(OLD.seen_area, NEW.geom));
    ELSE
        NEW.seen_area := ST_Envelope(NEW.geom);
    END IF;
    RETURN NEW;
END $$;

CREATE TABLE IF NOT EXISTS fire (
    id         uuid PRIMARY KEY,
    name       text NOT NULL,
    started_on date,
    started_at timestamptz,
    acres      double precision,
    county     text,
    damage     jsonb NOT NULL,          -- counts per damage class; "checked": false means nobody inspected
    satellite  jsonb NOT NULL,          -- "checked": false means no satellite file covers this fire
    needs_review boolean NOT NULL,
    geom       geometry(Geometry, 4326) NOT NULL,
    deleted    boolean NOT NULL DEFAULT false,
    seq        bigint NOT NULL,
    changed_at timestamptz NOT NULL,
    seen_area  geometry(Geometry, 4326) NOT NULL
);

-- Where agencies say it was reported, often the nearest road junction. Added later, so existing databases get it too.
ALTER TABLE fire ADD COLUMN IF NOT EXISTS reported_location geometry(Point, 4326);

-- Every value any source gave, the chosen one and the ones that lost, with source and time.
CREATE TABLE IF NOT EXISTS fire_fact (
    fire_id     uuid   NOT NULL REFERENCES fire,
    field       text   NOT NULL,
    record_id   bigint NOT NULL REFERENCES source_record,
    value       text   NOT NULL,
    chosen      boolean NOT NULL,
    reason      text   NOT NULL,
    PRIMARY KEY (fire_id, field, record_id)
);
CREATE UNIQUE INDEX IF NOT EXISTS fire_fact_one_winner ON fire_fact (fire_id, field) WHERE chosen;

-- Which source record belongs to which fire. A fire keeps its id across reruns through this table.
CREATE TABLE IF NOT EXISTS fire_member (
    source     text NOT NULL,
    source_key text NOT NULL,
    fire_id    uuid NOT NULL REFERENCES fire,
    PRIMARY KEY (source, source_key)
);

CREATE TABLE IF NOT EXISTS match_decision (
    a_source text NOT NULL, a_key text NOT NULL,
    b_source text NOT NULL, b_key text NOT NULL,
    verdict  text NOT NULL CHECK (verdict IN ('same', 'separate', 'review')),
    reason   text NOT NULL,
    evidence jsonb NOT NULL,
    rule_version int NOT NULL,
    PRIMARY KEY (a_source, a_key, b_source, b_key)
);

CREATE TABLE IF NOT EXISTS report (
    id          uuid PRIMARY KEY,       -- made on the phone
    version     int  NOT NULL,
    note        text NOT NULL,
    status      text NOT NULL,
    device_id   text NOT NULL,          -- a claim: there is no sign-in
    device_time timestamptz NOT NULL,   -- a claim: phone clocks can be wrong
    geom        geometry(Point, 4326) NOT NULL,
    deleted     boolean NOT NULL DEFAULT false,
    seq         bigint NOT NULL,
    changed_at  timestamptz NOT NULL,
    seen_area   geometry(Geometry, 4326) NOT NULL
);

-- One row per phone action the server has decided on. A resend finds its row and gets the same answer.
CREATE TABLE IF NOT EXISTS applied_op (
    op_id       uuid PRIMARY KEY,
    report_id   uuid NOT NULL,
    body        jsonb NOT NULL,         -- kept, so the text that lost a conflict is not lost
    result      jsonb NOT NULL,
    received_at timestamptz NOT NULL DEFAULT now()
);

DO $$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['fire', 'report'] LOOP
        EXECUTE format('CREATE INDEX IF NOT EXISTS %I ON %I (seq)', t || '_seq', t);
        EXECUTE format('CREATE INDEX IF NOT EXISTS %I ON %I USING gist (seen_area)', t || '_area', t);
        EXECUTE format('CREATE OR REPLACE TRIGGER stamp BEFORE INSERT OR UPDATE ON %I
                        FOR EACH ROW EXECUTE FUNCTION stamp_change()', t);
    END LOOP;
END $$;

-- Finished documents: weather grid, fire spread and checks from firerisk-la, and "now" from the official live feeds. Read whole, replaced whole.
CREATE TABLE IF NOT EXISTS published (
    name        text PRIMARY KEY,
    etag        text NOT NULL,          -- checksum of body: a phone that has it gets 304 and downloads nothing
    body        text NOT NULL,
    imported_at timestamptz NOT NULL DEFAULT now()
);
