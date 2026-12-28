-- Everything that could be one fire: one row per item, position in metres (EPSG:3310, California Albers).
-- Outlines are thinned to 30 m for comparing only: distances are used at 1 km and coarser.
-- Buildings are inspected one by one, so DINS is grouped to one item per incident first.
CREATE TEMP TABLE item ON COMMIT DROP AS
SELECT source, source_key AS key, name, started_on, (reported_at AT TIME ZONE 'America/Los_Angeles')::date AS seen_on,
       acres, incident_id, irwin_id, ST_Simplify(ST_Transform(geom, 3310), 30, true) AS geom
FROM source_record WHERE is_current AND source IN ('calfire', 'wfigs', 'frap', 'air') AND geom IS NOT NULL
UNION ALL
SELECT 'dins', coalesce(incident_id, '') || '|' || name, name, min(started_on), NULL, NULL, incident_id, NULL,
       ST_ConvexHull(ST_Collect(ST_Transform(geom, 3310)))
FROM source_record WHERE is_current AND source = 'dins' GROUP BY incident_id, name;
CREATE INDEX ON item USING gist (geom);
ANALYZE item;

-- Compare only pairs that could possibly match: the same official id, or close in place and time.
-- Everything else is separate without being written down.
-- A flight says when a fire was seen, not when it began, so its window runs forward from the start.
CREATE TEMP TABLE pair ON COMMIT DROP AS
WITH ranked AS (
    SELECT *, array_position(ARRAY['calfire', 'wfigs', 'frap', 'dins', 'air'], source) AS rank FROM item
), candidate AS (
    SELECT a.source a_source, a.key a_key, b.source b_source, b.key b_key
    FROM ranked a JOIN ranked b ON a.rank < b.rank AND a.rank <= 3 AND a.incident_id = b.incident_id
    UNION
    SELECT a.source, a.key, b.source, b.key
    FROM ranked a JOIN ranked b ON a.rank < b.rank AND a.rank <= 3 AND a.irwin_id = b.irwin_id
    UNION
    SELECT a.source, a.key, b.source, b.key
    FROM ranked a JOIN ranked b ON a.rank < b.rank AND a.rank <= 3 AND ST_DWithin(a.geom, b.geom, 30000)
     AND CASE WHEN b.source = 'air' THEN b.seen_on - a.started_on BETWEEN -2 AND 90
              ELSE abs(b.started_on - a.started_on) <= 10 END
)
SELECT c.*, a.name AS a_name, b.name AS b_name, a.acres AS a_acres, b.acres AS b_acres,
       a.incident_id = b.incident_id AS same_incident, a.irwin_id = b.irwin_id AS same_irwin,
       CASE WHEN b.source = 'air' THEN b.seen_on ELSE b.started_on END - a.started_on AS days,
       ST_Distance(a.geom, b.geom) / 1000 AS km
FROM candidate c
JOIN item a ON (a.source, a.key) = (c.a_source, c.a_key)
JOIN item b ON (b.source, b.key) = (c.b_source, c.b_key);
