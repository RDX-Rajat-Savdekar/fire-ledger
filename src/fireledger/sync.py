"""What a phone can ask the server: what changed since last time, and please store these actions."""
import hashlib
import json
from typing import Literal
from uuid import UUID

import psycopg
from psycopg.rows import dict_row
from psycopg.types.json import Jsonb
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, ValidationError

Bbox = tuple[float, float, float, float]


class StartAgain(Exception):
    """The phone's bookmark does not belong to this database or this map area."""


# ---------- pull ----------
def _area_tag(bbox: Bbox) -> str:
    return hashlib.sha256(json.dumps(bbox).encode()).hexdigest()[:8]


def _open_cursor(cursor: str | None, epoch: UUID, bbox: Bbox) -> int:
    if not cursor:
        return 0
    try:
        got_epoch, area, seq = cursor.split(".")
        seq = int(seq)
    except ValueError:
        raise StartAgain("unreadable cursor") from None
    if got_epoch != epoch.hex:
        raise StartAgain("the server database was rebuilt")
    if area != _area_tag(bbox):
        raise StartAgain("the map area changed")
    return seq


CHANGES = """
WITH area AS (SELECT ST_MakeEnvelope(%(w)s, %(s)s, %(e)s, %(n)s, 4326) AS box),
page AS (
    SELECT * FROM (
        SELECT 'fire' AS kind, id, seq, deleted, geom, seen_area FROM fire
        UNION ALL
        SELECT 'report', id, seq, deleted, geom, seen_area FROM report) x, area
    WHERE seq > %(since)s AND seen_area && box
    ORDER BY seq LIMIT %(limit)s)
SELECT p.kind, p.id, p.seq, (p.deleted OR NOT ST_Intersects(p.geom, p.box)) AS gone,
       CASE p.kind
       WHEN 'fire' THEN (SELECT jsonb_build_object('name', name, 'started_on', started_on, 'started_at', started_at,
            'acres', acres, 'county', county, 'damage', damage, 'satellite', satellite, 'needs_review', needs_review,
            'reported_location', ST_AsGeoJSON(reported_location, 5)::jsonb,
            'changed_at', changed_at) FROM fire WHERE id = p.id)
       ELSE (SELECT jsonb_build_object('version', version, 'note', note, 'status', status, 'device_id', device_id,
            'device_time', device_time, 'changed_at', changed_at) FROM report WHERE id = p.id) END AS data,
       ST_AsGeoJSON(p.geom, 5)::jsonb AS geometry
FROM page p ORDER BY p.seq"""


def changes(conn: psycopg.Connection, bbox: Bbox, cursor: str | None, limit: int) -> dict:
    with conn.transaction(), conn.cursor(row_factory=dict_row) as cur:
        # One frozen view of the database, so the page and the "newest number" agree with each other.
        cur.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY")
        epoch = cur.execute("SELECT epoch FROM server").fetchone()["epoch"]
        since = _open_cursor(cursor, epoch, bbox)
        w, s, e, n = bbox
        rows = cur.execute(CHANGES, {"w": w, "s": s, "e": e, "n": n, "since": since, "limit": limit + 1}).fetchall()
        newest = cur.execute("""SELECT greatest((SELECT max(seq) FROM fire), (SELECT max(seq) FROM report), 0) AS seq,
                                       now() AS now""").fetchone()
    more = len(rows) > limit
    rows = rows[:limit]
    seq = rows[-1]["seq"] if more else max(newest["seq"], since)
    # A row appears once per page, in its newest state, so the three lists can be stored in any order.
    out = {"fires": [], "reports": [], "removed": []}
    for r in rows:
        if not r["gone"]:
            out[r["kind"] + "s"].append({"id": r["id"], "geometry": r["geometry"], **r["data"]})
        elif since:  # an empty phone has nothing to remove
            out["removed"].append({"kind": r["kind"], "id": r["id"]})
    return {**out, "cursor": f"{epoch.hex}.{_area_tag(bbox)}.{seq}", "more": more, "server_time": newest["now"]}


# ---------- push ----------
class Op(BaseModel):
    """One thing a person did on a phone, possibly hours ago without signal."""
    model_config = ConfigDict(extra="forbid")
    op_id: UUID
    report_id: UUID
    device_time: AwareDatetime


class Create(Op):
    type: Literal["create"]
    note: str = Field(min_length=1, max_length=2000)
    status: Literal["open", "closed"] = "open"
    lon: float = Field(ge=-180, le=180, allow_inf_nan=False)
    lat: float = Field(ge=-90, le=90, allow_inf_nan=False)


class Edit(Op):
    type: Literal["edit"]
    base_version: int = Field(ge=1)  # the version the person was looking at
    note: str = Field(min_length=1, max_length=2000)
    status: Literal["open", "closed"]


class Delete(Op):
    type: Literal["delete"]
    base_version: int = Field(ge=1)


KINDS = {"create": Create, "edit": Edit, "delete": Delete}


def parse(raw: object) -> Op | str:
    """The checked action, or a sentence saying what is wrong with it."""
    kind = KINDS.get(raw.get("type")) if isinstance(raw, dict) and isinstance(raw.get("type"), str) else None
    if not kind:
        return "type must be create, edit or delete"
    try:
        op = kind.model_validate(raw)
    except ValidationError as e:
        return "; ".join(f"{'.'.join(map(str, x['loc']))}: {x['msg']}" for x in e.errors())
    if "\x00" in getattr(op, "note", ""):
        return "note: contains a character that cannot be stored"
    return op


def _current(conn, report_id: UUID) -> dict | None:
    with conn.cursor(row_factory=dict_row) as cur:
        return cur.execute("SELECT version, note, status, deleted, device_id FROM report WHERE id = %s FOR UPDATE",
                           (report_id,)).fetchone()


def apply_op(conn: psycopg.Connection, device_id: str, raw: object) -> dict:
    """Decide one action in one transaction. The answer is stored with the change, so a resend gets the same answer.

    applied   the change is in
    conflict  someone else changed the report first; "current" is what the server has
    retry     an earlier action for this report has not arrived yet; send it again later
    rejected  it can never be accepted; show it to the person
    """
    op = parse(raw)
    if isinstance(op, str):
        op_id = raw.get("op_id") if isinstance(raw, dict) else None
        return {"op_id": op_id if isinstance(op_id, str) else None, "result": "rejected", "reason": op}
    body = op.model_dump(mode="json") | {"device_id": device_id}
    with conn.transaction():
        # Two copies of one action can arrive together. The second waits here until the first is decided.
        conn.execute("SELECT pg_advisory_xact_lock(hashtextextended(%s, 0))", (str(op.op_id),))
        seen = conn.execute("SELECT body, result FROM applied_op WHERE op_id = %s", (op.op_id,)).fetchone()
        if seen:
            if seen[0] != body:
                return {"op_id": str(op.op_id), "result": "rejected", "reason": "this op_id was used for something else"}
            return seen[1]
        answer = _decide(conn, op, device_id)
        answer = {"op_id": str(op.op_id), "report_id": str(op.report_id), **answer}
        if answer["result"] != "retry":
            conn.execute("INSERT INTO applied_op (op_id, report_id, body, result) VALUES (%s, %s, %s, %s)",
                         (op.op_id, op.report_id, Jsonb(body), Jsonb(answer)))
        return answer


def _decide(conn, op: Op, device_id: str) -> dict:
    if isinstance(op, Create):
        made = conn.execute("""
            INSERT INTO report (id, version, note, status, device_id, device_time, geom)
            VALUES (%s, 1, %s, %s, %s, %s, ST_SetSRID(ST_MakePoint(%s, %s), 4326)) ON CONFLICT (id) DO NOTHING""",
            (op.report_id, op.note, op.status, device_id, op.device_time, op.lon, op.lat)).rowcount
        return {"result": "applied", "version": 1} if made else {"result": "conflict", "current": _current(conn, op.report_id)}

    now = _current(conn, op.report_id)
    if now is None or op.base_version > now["version"]:
        return {"result": "retry", "reason": "an earlier action for this report has not arrived"}
    if now["deleted"] or op.base_version < now["version"]:
        return {"result": "conflict", "current": now}
    if isinstance(op, Edit):
        conn.execute("UPDATE report SET version = version + 1, note = %s, status = %s, device_id = %s, device_time = %s"
                     " WHERE id = %s", (op.note, op.status, device_id, op.device_time, op.report_id))
    else:
        conn.execute("UPDATE report SET version = version + 1, deleted = true, device_id = %s, device_time = %s"
                     " WHERE id = %s", (device_id, op.device_time, op.report_id))
    return {"result": "applied", "version": op.base_version + 1}


# ---------- one fire, with everything the sources said ----------
def fire_detail(conn: psycopg.Connection, fire_id: UUID) -> dict | None:
    with conn.transaction(), conn.cursor(row_factory=dict_row) as cur:
        cur.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY")
        fire = cur.execute("SELECT id, name, started_on, started_at, acres, county, damage, satellite, needs_review,"
                           " ST_AsGeoJSON(reported_location, 5)::jsonb AS reported_location, deleted, changed_at FROM fire WHERE id = %s", (fire_id,)).fetchone()
        if not fire:
            return None
        facts = cur.execute("""
            SELECT x.field, x.value, x.chosen, x.reason, s.source, s.method, s.reported_at, r.fetched_at, r.url
            FROM fire_fact x JOIN source_record s ON s.id = x.record_id JOIN raw_file r ON r.id = s.raw_file_id
            WHERE x.fire_id = %s ORDER BY x.field, x.chosen DESC, s.source, s.reported_at""", (fire_id,)).fetchall()
        questions = cur.execute("""
            SELECT DISTINCT d.a_source, d.a_key, d.b_source, d.b_key, d.reason, d.evidence FROM match_decision d
            JOIN fire_member m ON m.fire_id = %s AND ((m.source, m.source_key) = (d.a_source, d.a_key)
                                                   OR (m.source, m.source_key) = (d.b_source, d.b_key))
            WHERE d.verdict = 'review'""", (fire_id,)).fetchall()
    return fire | {"facts": facts, "needs_a_person": questions}


def outlines(conn: psycopg.Connection, fire_id: UUID) -> list[dict] | None:
    """How the fire grew, seen from aircraft, oldest first. None if there is no such fire.

    The aircraft layer also repeats agency outlines (WFIGS, NIFC) stamped with their last edit, months later in some cases.
    Those are left out: they would show the fire at a size on a day when nobody saw it.
    """
    with conn.transaction(), conn.cursor(row_factory=dict_row) as cur:
        cur.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY")
        if not cur.execute("SELECT 1 FROM fire WHERE id = %s", (fire_id,)).fetchone():
            return None
        return cur.execute("""
            SELECT s.reported_at AS seen_at, s.acres, s.original->>'source' AS source,
                   ST_AsGeoJSON(ST_Transform(ST_SimplifyPreserveTopology(ST_Transform(s.geom, 3310), 10), 4326), 5)::jsonb
                       AS geometry
            FROM fire_member m JOIN source_record s ON (s.source, s.source_key) = (m.source, m.source_key) AND s.is_current
            WHERE m.fire_id = %s AND m.source = 'air' AND s.reported_at IS NOT NULL
              AND s.original->>'source' NOT IN ('WFIGS', 'NIFC') AND s.original->>'type' = 'Heat Perimeter'
            ORDER BY s.reported_at, s.id""", (fire_id,)).fetchall()
