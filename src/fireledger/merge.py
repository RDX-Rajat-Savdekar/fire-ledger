"""Join matched records into one row per fire, and publish only what changed."""
import json
import time
import uuid
from collections import Counter, defaultdict

import psycopg
from psycopg.types.json import Jsonb

from fireledger import db, match

# Sources that say "a fire exists". Flights, building inspections and satellite pixels only describe one.
IDENTITY = ("calfire", "wfigs", "frap")
NAMESPACE = uuid.UUID("5a1f8f0e-1c7e-4f39-9a3c-0c4d5c1b7f10")

# Per field, which source to believe, best first, and why. Nothing is averaged: the sources measure different things.
PREFER = {
    "name": (("calfire", "wfigs", "frap"), "name the public knows, from CAL FIRE first"),
    "county": (("calfire", "wfigs"), "CAL FIRE lists every county a fire touched"),
    "acres": (("frap", "wfigs", "calfire", "air"), "final mapped area before other maps, maps before estimates"),
    "reported_location": (("calfire", "wfigs"), "CAL FIRE's point first: federal ones are more often missing or far from the mapped fire"),
    "geom": (("frap", "wfigs", "air", "calfire"), "final mapped outline first; a point only if nothing was mapped"),
}
STARTED = "earliest time any agency reported"


class Groups:
    """Union-find that refuses to put two records of one source into one fire, unless a person says so.

    apart: pairs a person called separate. They stay apart even when a third record matches both.
    """

    def __init__(self, items, apart=()):
        self.parent = {i: i for i in items}
        self.apart = list(apart)
        self.sources = {i: {i[0]} for i in items}

    def find(self, i):
        while self.parent[i] != i:
            self.parent[i] = self.parent[self.parent[i]]
            i = self.parent[i]
        return i

    def join(self, a, b, person_said_so: bool = False) -> bool:
        a, b = self.find(a), self.find(b)
        if a == b:
            return True
        if not person_said_so and self.sources[a] & self.sources[b]:
            return False
        if any({self.find(x), self.find(y)} == {a, b} for x, y in self.apart):
            return False
        self.parent[b] = a
        self.sources[a] |= self.sources[b]
        return True


def judge(pairs: list[match.Pair], people: dict) -> list[list]:
    """Verdict per pair: [pair, verdict, reason], a person's decision first."""
    out = []
    for p in pairs:
        verdict, reason = people.get((p.a_source, p.a_key, p.b_source, p.b_key)) or match.decide(p)
        out.append([p, verdict, reason])
    return out


def group(items: list[tuple], judged: list[list]) -> tuple[Groups, dict]:
    """Join the identity sources, then attach flights and inspections. May turn a "same" into "review"."""
    apart = [((j[0].a_source, j[0].a_key), (j[0].b_source, j[0].b_key)) for j in judged
             if j[1] == "separate" and j[2].startswith("decided")]
    groups = Groups(items, [(a, b) for a, b in apart if b[0] in IDENTITY])
    joins = [j for j in judged if j[1] == "same" and j[0].b_source in IDENTITY]
    # Strongest evidence first: a person, then an official id, then the closest pair.
    joins.sort(key=lambda j: (not j[2].startswith("decided"), "same name" in j[2], j[0].km, j[0].a_key, j[0].b_key))
    for j in joins:
        p = j[0]
        if not groups.join((p.a_source, p.a_key), (p.b_source, p.b_key), j[2].startswith("decided")):
            j[1], j[2] = "review", f"would join records that must stay apart ({j[2]})"

    attached = defaultdict(list)
    for j in judged:
        if j[1] == "same" and j[0].b_source not in IDENTITY:
            attached[j[0].b_source, j[0].b_key].append(j)
    home = {}
    for item, links in attached.items():
        # A person's answer first, then official ids, then names.
        by_id = [j for j in links if j[2].startswith("decided")] or [j for j in links if "same name" not in j[2]] or links
        fires = {groups.find((j[0].a_source, j[0].a_key)) for j in by_id}
        fires -= {groups.find(a) for a, b in apart if b == item}
        if len(fires) == 1:
            home[item] = fires.pop()
        for j in links:
            if home.get(item) != groups.find((j[0].a_source, j[0].a_key)):
                j[1], j[2] = "review", f"fits more than one fire ({j[2]})"
    return groups, home


def stable_ids(clusters: dict, before: dict) -> dict:
    """A fire keeps its id as records come and go. Biggest claim wins; ties go to the smallest key."""
    claims = []
    for root, members in clusters.items():
        for fire_id, n in Counter(before[m] for m in members if m in before).items():
            claims.append((-n, min(members), root, fire_id))
    ids, taken = {}, set(before.values())
    used = set()
    for _, _, root, fire_id in sorted(claims, key=lambda c: (c[0], c[1], str(c[3]))):
        if root not in ids and fire_id not in used:
            ids[root] = fire_id
            used.add(fire_id)
    for root, members in clusters.items():
        if root not in ids:
            seed = "/".join(min(members))
            while (new := uuid.uuid5(NAMESPACE, seed)) in taken | used:
                seed += "+"
            ids[root] = new
            used.add(new)
    return ids


def choose(field: str, records: list[dict]) -> tuple[dict | None, str]:
    """The winning record for one field. Records without the value do not take part."""
    have = [r for r in records if r[field] is not None]
    if not have:
        return None, ""
    if field == "started_at":
        return min(have, key=lambda r: (r[field], r["source"])), STARTED
    order, why = PREFER[field]
    have = [r for r in have if r["source"] in order]
    if not have:
        return None, ""
    best = min(order.index(r["source"]) for r in have)
    same_rank = [r for r in have if order.index(r["source"]) == best]
    # Only flights can repeat here: the newest one shows the fire at its fullest known extent.
    return max(same_rank, key=lambda r: (r["reported_at"] is not None, r["reported_at"], r["id"])
               if r["reported_at"] else (False, r["id"])), why


def merge(conn: psycopg.Connection) -> dict:
    """Rebuild every fire from current records in one transaction. Rows that did not change are not touched."""
    began = time.time()
    with conn.transaction():
        conn.execute("SELECT pg_advisory_xact_lock(7012)")  # one merge at a time
        pairs = match.candidate_pairs(conn)
        items = [tuple(r) for r in conn.execute("SELECT source, key FROM item WHERE source = ANY(%s) ORDER BY 1, 2",
                                                (list(IDENTITY),))]
        people = match.human_decisions()
        judged = judge(pairs, people)
        groups, home = group(items, judged)

        clusters = defaultdict(list)
        for i in items:
            clusters[groups.find(i)].append(i)
        before = {(s, k): f for s, k, f in conn.execute("SELECT source, source_key, fire_id FROM fire_member")}
        ids = stable_ids(clusters, before)
        doubtful = {ids[groups.find((p.a_source, p.a_key))] for p, v, _ in judged if v == "review"}
        doubtful |= {ids[groups.find((p.b_source, p.b_key))] for p, v, _ in judged
                     if v == "review" and p.b_source in IDENTITY}

        member = [(s, k, ids[root]) for root, ms in clusters.items() for s, k in ms]
        member += [(s, k, ids[root]) for (s, k), root in home.items()]
        _write(conn, member, doubtful, judged)
        changed = _publish(conn)
        # Said out loud, because damage nobody could place would otherwise just be missing from the map.
        loose = dict(conn.execute("""
            SELECT 'unplaced ' || source, count(*) FROM item WHERE source IN ('air', 'dins') AND NOT EXISTS (
                SELECT FROM fire_member f WHERE (f.source, f.source_key) = (item.source, item.key)) GROUP BY 1"""))
        # A decision about a record that no longer exists has no effect; that should not pass unnoticed.
        unused = len(people.keys() - {(p.a_source, p.a_key, p.b_source, p.b_key) for p in pairs})
        loose |= {"decisions without a pair": unused} if unused else {}
    verdicts = Counter(v for _, v, _ in judged)
    return {"fires": len(clusters), "compared": len(judged), **verdicts, **changed, **loose, "seconds": round(time.time() - began, 1)}


def _write(conn, member, doubtful, judged) -> None:
    """Members, facts and decisions for this run, in staging tables. The phones cannot see these."""
    conn.execute("CREATE TEMP TABLE m (source text, source_key text, fire_id uuid, PRIMARY KEY (source, source_key)) ON COMMIT DROP")
    with conn.cursor().copy("COPY m FROM STDIN") as copy:
        for row in member:
            copy.write_row(row)
    conn.execute("CREATE TEMP TABLE doubtful (fire_id uuid PRIMARY KEY) ON COMMIT DROP")
    with conn.cursor().copy("COPY doubtful FROM STDIN") as copy:
        for f in doubtful:
            copy.write_row((f,))

    conn.execute("TRUNCATE match_decision")
    with conn.cursor().copy("COPY match_decision FROM STDIN") as copy:
        for p, verdict, reason in judged:
            evidence = {"names": [p.a_name, p.b_name], "acres": [p.a_acres, p.b_acres], "days": p.days,
                        "km": round(p.km, 2), "same_incident": p.same_incident, "same_irwin": p.same_irwin}
            copy.write_row((p.a_source, p.a_key, p.b_source, p.b_key, verdict, reason, json.dumps(evidence),
                            match.RULE_VERSION))

    records = defaultdict(list)
    cur = conn.cursor(row_factory=psycopg.rows.dict_row)
    for r in cur.execute("""
            SELECT m.fire_id, s.id, s.source, s.name, s.started_at, s.started_on, s.acres, s.county, s.reported_at,
                   s.id AS geom,
                   CASE s.source WHEN 'calfire' THEN round(ST_X(s.geom)::numeric, 5) || ' ' || round(ST_Y(s.geom)::numeric, 5)
                        WHEN 'wfigs' THEN (s.original->>'attr_InitialLongitude') || ' ' || (s.original->>'attr_InitialLatitude')
                   END AS reported_location
            FROM m JOIN source_record s USING (source, source_key) WHERE s.is_current AND s.source <> 'dins'"""):
        records[r["fire_id"]].append(r)
    conn.execute("""CREATE TEMP TABLE f (id uuid PRIMARY KEY, name text, started_at timestamptz, started_on date,
                    acres float8, county text, reported_location text, geom_record bigint) ON COMMIT DROP""")
    conn.execute("CREATE TEMP TABLE fact (LIKE fire_fact) ON COMMIT DROP")
    facts, fires = [], []
    for fire_id, rs in records.items():
        won = {}
        for field in ("name", "started_at", "acres", "county", "reported_location", "geom"):
            winner, why = choose(field, rs)
            won[field] = winner
            for r in rs:
                if r[field] is not None and winner is not None:
                    v = r[field]
                    value = f"record {v}" if field == "geom" else v.isoformat() if field == "started_at" else str(v)
                    facts.append((fire_id, field, r["id"], value, r is winner, why if r is winner else "not chosen: " + why))
        get = lambda k: won[k] and won[k][k]
        day = won["started_at"]["started_on"] if won["started_at"] else min(
            (r["started_on"] for r in rs if r["started_on"]), default=None)
        fires.append((fire_id, get("name"), get("started_at"), day, get("acres"), get("county"), get("reported_location"),
                      get("geom")))
    with conn.cursor().copy("COPY f FROM STDIN") as copy:
        for row in fires:
            copy.write_row(row)
    with conn.cursor().copy("COPY fact FROM STDIN") as copy:
        for row in facts:
            copy.write_row(row)


def _publish(conn) -> dict:
    """Write to the tables phones read. Only rows that really differ get a new change number."""
    conn.execute("""
        CREATE TEMP TABLE next ON COMMIT DROP AS
        WITH damage AS (
            SELECT fire_id, jsonb_object_agg(class, n) AS counts FROM (
                SELECT m.fire_id, s.original->>'DAMAGE' AS class, count(*) AS n
                FROM m JOIN source_record s ON m.source = 'dins' AND s.source = 'dins' AND s.is_current
                     AND m.source_key = coalesce(s.incident_id, '') || '|' || s.name
                GROUP BY 1, 2) x GROUP BY 1
        ), seen AS (  -- January 2025, one box around Los Angeles: elsewhere we did not look
            SELECT f.id, count(v.id) AS n, min(v.reported_at) AS first_seen
            FROM f JOIN source_record g ON g.id = f.geom_record
                 AND ST_Within(g.geom, ST_MakeEnvelope(-118.95, 32.75, -117.64, 34.85, 4326))
                 AND f.started_on BETWEEN '2025-01-01' AND '2025-01-31'
            LEFT JOIN source_record v ON v.source = 'viirs' AND v.is_current
                 AND v.original->>'confidence' <> 'l' AND v.original->>'type' = '0'
                 AND (v.reported_at AT TIME ZONE 'America/Los_Angeles')::date BETWEEN f.started_on AND f.started_on + 30
                 AND ST_DWithin(ST_Transform(v.geom, 3310), ST_Transform(g.geom, 3310), 1000)
            GROUP BY f.id)
        SELECT f.id, f.name, f.started_on, f.started_at, f.acres, f.county,
               ST_GeomFromText('POINT(' || f.reported_location || ')', 4326) AS reported_location,
               CASE WHEN d.counts IS NULL THEN '{"checked": false}'::jsonb
                    ELSE jsonb_build_object('checked', true, 'buildings', d.counts) END AS damage,
               CASE WHEN s.id IS NULL THEN '{"checked": false}'::jsonb
                    ELSE jsonb_build_object('checked', true, 'detections', s.n, 'first_seen', s.first_seen) END AS satellite,
               f.id IN (SELECT fire_id FROM doubtful) AS needs_review,
               -- Phones get an outline within 10 m of the source. The full one stays in source_record.
               ST_Transform(ST_SimplifyPreserveTopology(ST_Transform(g.geom, 3310), 10), 4326) AS geom
        FROM f JOIN source_record g ON g.id = f.geom_record
        LEFT JOIN damage d ON d.fire_id = f.id LEFT JOIN seen s ON s.id = f.id""")
    written = conn.execute("""
        INSERT INTO fire AS old (id, name, started_on, started_at, acres, county, damage, satellite, needs_review, reported_location, geom)
        SELECT id, name, started_on, started_at, acres, county, damage, satellite, needs_review, reported_location, geom FROM next n
        WHERE NOT EXISTS (SELECT FROM fire o WHERE o.id = n.id AND NOT o.deleted
            AND (o.name, o.started_on, o.started_at, o.acres, o.county, o.damage, o.satellite, o.needs_review)
                IS NOT DISTINCT FROM
                (n.name, n.started_on, n.started_at, n.acres, n.county, n.damage, n.satellite, n.needs_review)
            AND ST_AsBinary(o.reported_location) IS NOT DISTINCT FROM ST_AsBinary(n.reported_location)
            AND ST_AsBinary(o.geom) = ST_AsBinary(n.geom))
        ON CONFLICT (id) DO UPDATE SET
            (name, started_on, started_at, acres, county, damage, satellite, needs_review, reported_location, geom,
             deleted) =
            (EXCLUDED.name, EXCLUDED.started_on, EXCLUDED.started_at, EXCLUDED.acres, EXCLUDED.county, EXCLUDED.damage,
             EXCLUDED.satellite, EXCLUDED.needs_review, EXCLUDED.reported_location, EXCLUDED.geom, false)""").rowcount
    removed = conn.execute("""UPDATE fire SET deleted = true
                              WHERE NOT deleted AND id NOT IN (SELECT id FROM next)""").rowcount
    conn.execute("""TRUNCATE fire_fact, fire_member;
                    INSERT INTO fire_member SELECT * FROM m;
                    INSERT INTO fire_fact SELECT * FROM fact""")
    return {"written": written, "removed": removed}


def main() -> None:
    with db.connect() as conn:
        db.create_schema(conn)
        print(merge(conn))


if __name__ == "__main__":
    main()
