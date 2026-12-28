"""A page for settling doubtful pairs by eye: python -m fireledger.review, then open http://127.0.0.1:8011

Kept apart from api.py on purpose. It writes files in this repository, so it only ever listens on this computer.
Answers go to reviews/decisions.csv (used by the next merge) and reviews/labelled_pairs.csv (used by evaluate).
"""
import csv
import os
import threading
from datetime import date
from pathlib import Path
from typing import Annotated, Literal

import uvicorn
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, StringConstraints
from psycopg.rows import dict_row
from starlette.middleware.trustedhost import TrustedHostMiddleware

from fireledger import db, match, sample

WEB = Path(__file__).parent / "web"
PORT = 8011
KEY = ("a_source", "a_key", "b_source", "b_key")
DECISION = [*KEY, "verdict", "decided_by", "decided_on", "why"]
Line = StringConstraints(strip_whitespace=True, max_length=300, pattern=r"^[^\r\n]*$")

RECORD = """
    SELECT s.name, s.acres, s.incident_id, s.county, s.reported_at, s.method,
           coalesce(to_char(s.started_at AT TIME ZONE 'America/Los_Angeles', 'YYYY-MM-DD HH24:MI'), s.started_on::text) AS started,
           coalesce(s.original->>'Location', s.original->>'mission') AS place, s.original->>'Url' AS url,
           ST_AsGeoJSON(ST_Transform(ST_SimplifyPreserveTopology(ST_Transform(s.geom, 3310), 10), 4326), 5)::jsonb AS geometry
    FROM source_record s WHERE s.source = %s AND s.source_key = %s AND s.is_current"""
# One incident, not one building: exact homes are not needed to decide, so they are not shown.
INSPECTED = """
    SELECT min(name) AS name, NULL AS acres, min(incident_id) AS incident_id, min(county) AS county, NULL AS reported_at,
           count(*) || ' inspected buildings' AS method, min(started_on)::text AS started, NULL AS place, NULL AS url,
           ST_AsGeoJSON(ST_ConvexHull(ST_Collect(geom)), 4)::jsonb AS geometry
    FROM source_record WHERE source = %s AND coalesce(incident_id, '') || '|' || name = %s AND is_current
    HAVING count(*) > 0"""


class Answer(BaseModel):
    a_source: str
    a_key: str
    b_source: str
    b_key: str
    verdict: Literal["same", "separate", "unsure"] | None  # null takes the answer back
    who: Annotated[str, Line, StringConstraints(min_length=1, max_length=40)]
    why: Annotated[str, Line] = ""


def read(path: Path) -> list[dict]:
    with path.open(newline="") as f:
        return list(csv.DictReader(f))


def write(path: Path, columns: list[str], rows: list[dict]) -> None:
    """Whole file or nothing: a crash half way must not lose earlier answers."""
    part = path.with_suffix(".part")
    with part.open("w", newline="") as f:
        w = csv.DictWriter(f, columns)
        w.writeheader()
        w.writerows(rows)
        f.flush()
        os.fsync(f.fileno())
    part.replace(path)


def key(r) -> tuple:
    return tuple(r[k] for k in KEY)


def create_app(url: str = db.URL, decisions: Path = match.REVIEWS, labels: Path = sample.OUT) -> FastAPI:
    app = FastAPI(title="fire-ledger review", docs_url=None, redoc_url=None)
    # Another web page open in this browser must not be able to write here: only our own address is served, and
    # only JSON is accepted, which a page from elsewhere cannot send without asking first.
    app.add_middleware(TrustedHostMiddleware, allowed_hosts=["127.0.0.1", "localhost"])
    one_at_a_time = threading.Lock()

    def json_only(request: Request):
        if request.headers.get("content-type", "").split(";")[0] != "application/json":
            raise HTTPException(415, "JSON only")

    @app.get("/api/decisions")
    def doubtful() -> list[dict]:
        done = {key(r): r for r in read(decisions)}
        with db.connect(url) as conn, conn.cursor(row_factory=dict_row) as cur:
            pairs = cur.execute("""
                SELECT a_source, a_key, b_source, b_key, verdict, reason, evidence FROM match_decision
                WHERE verdict = 'review' OR reason LIKE 'decided by %'
                -- Two agencies first: that changes how many fires there are. Flights and inspections only hang on to one.
                ORDER BY b_source IN ('air', 'dins'), a_source, b_source, a_key, b_key""").fetchall()
        for p in pairs:
            mine = done.get(key(p))
            p.update(answer=mine and mine["verdict"], who=mine and mine["decided_by"], why=mine and mine["why"])
        return pairs

    @app.get("/api/labels")
    def to_label() -> list[dict]:
        """The earlier draft stays hidden until a person has answered, so that it cannot steer them."""
        out = []
        for r in read(labels):
            known = bool(r["confirmed_by"])
            out.append({**{k: r[k] for k in KEY}, "evidence": {"names": [r["record_a"], r["record_b"]], "km": float(r["km"]),
                        "days": int(r["days"]) if r["days"] else None}, "reason": None, "answer": r["label"] if known else None,
                        "who": r["confirmed_by"] or None, "why": r["note"] if known else None,
                        "draft": r["draft"] if known else None})
        return out

    @app.get("/api/record")
    def record(source: str, key: str) -> dict:
        with db.connect(url) as conn, conn.cursor(row_factory=dict_row) as cur:
            found = cur.execute(INSPECTED if source == "dins" else RECORD, (source, key)).fetchone()
        if not found:
            raise HTTPException(404, "no such record")
        return found

    @app.post("/api/decisions")
    def decide(answer: Answer, request: Request) -> dict:
        json_only(request)
        if answer.verdict == "unsure":
            raise HTTPException(422, "leave a doubtful pair open instead")
        mine = answer.model_dump()
        with one_at_a_time:
            rows = [r for r in read(decisions) if key(r) != key(mine)]
            if answer.verdict:
                rows.append({**{k: mine[k] for k in KEY}, "verdict": answer.verdict, "decided_by": answer.who,
                             "decided_on": date.today().isoformat(), "why": answer.why or "no reason given"})
            write(decisions, DECISION, rows)
        return {"answer": answer.verdict}

    @app.post("/api/labels")
    def label(answer: Answer, request: Request) -> dict:
        json_only(request)
        with one_at_a_time:
            rows = read(labels)
            row = next((r for r in rows if key(r) == key(answer.model_dump())), None)
            if row is None:
                raise HTTPException(404, "not one of the sampled pairs")
            # Taking an answer back restores the draft, unconfirmed.
            row.update(label=answer.verdict or row["draft"], confirmed_by=answer.who if answer.verdict else "")
            if answer.why:
                row["note"] = answer.why
            write(labels, sample.COLUMNS, rows)
        return {"answer": answer.verdict, "draft": row["draft"] if answer.verdict else None}

    @app.get("/")
    def page():
        return FileResponse(WEB / "review.html")

    app.mount("/web", StaticFiles(directory=WEB))
    return app


if __name__ == "__main__":
    print(f"open http://127.0.0.1:{PORT}")
    uvicorn.run(create_app(), host="127.0.0.1", port=PORT, log_level="warning")
