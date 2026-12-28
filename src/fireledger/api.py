"""HTTP front of sync.py.

There is NO sign-in. device_id is whatever the caller says it is, and anyone who can reach the port can read and
change every report. compose.yaml therefore publishes the port on this computer only.
"""
import math
from contextlib import asynccontextmanager
from typing import Annotated
from uuid import UUID

from fastapi import Depends, FastAPI, Header, HTTPException, Query, Request, Response
from fastapi.middleware.gzip import GZipMiddleware
from psycopg_pool import ConnectionPool

from fireledger import db, sync, wire


def area(bbox: Annotated[str, Query(description="west,south,east,north in degrees", examples=["-119,33.6,-117.6,34.9"])]) -> sync.Bbox:
    try:
        w, s, e, n = (float(x) for x in bbox.split(","))
    except ValueError:
        raise HTTPException(422, "bbox must be west,south,east,north") from None
    if not (all(map(math.isfinite, (w, s, e, n))) and -180 <= w < e <= 180 and -90 <= s < n <= 90):
        raise HTTPException(422, "bbox must be west,south,east,north, with west < east and south < north")
    return w, s, e, n


def create_app(url: str = db.URL) -> FastAPI:
    @asynccontextmanager
    async def life(app: FastAPI):
        with db.connect(url) as conn:
            db.create_schema(conn)
        with ConnectionPool(url, min_size=2, max_size=10, kwargs=db.OPTIONS,
                            check=ConnectionPool.check_connection) as pool:
            app.state.pool = pool
            yield

    app = FastAPI(title="fire-ledger", lifespan=life)
    app.add_middleware(GZipMiddleware, minimum_size=1000)

    def database(request: Request):
        with request.app.state.pool.connection() as conn:
            yield conn

    Conn = Annotated[object, Depends(database)]

    @app.get("/health", operation_id="health")
    def health(conn: Conn):
        conn.execute("SELECT 1")
        return {"ok": True}

    @app.get("/v1/changes", operation_id="getChanges", response_model=wire.Changes, response_model_exclude_unset=True,
             responses={410: {"model": wire.Problem, "description": "Forget the cursor and start again. Keep the outbox."}})
    def get_changes(conn: Conn, bbox: Annotated[sync.Bbox, Depends(area)], cursor: str | None = None,
                    limit: Annotated[int, Query(ge=1, le=1000)] = 200):
        try:
            return sync.changes(conn, bbox, cursor, limit)
        except sync.StartAgain as e:
            raise HTTPException(410, f"start again without a cursor: {e}") from None

    @app.post("/v1/ops", operation_id="pushOps", response_model=wire.PushResult, response_model_exclude_unset=True)
    def post_ops(push: wire.Push, conn: Conn):
        return {"results": [sync.apply_op(conn, push.device_id, op) for op in push.ops]}

    @app.get("/v1/fires/{fire_id}/outlines", operation_id="getOutlines", response_model=wire.FlightOutlines,
             responses={404: {"model": wire.Problem, "description": "No such fire"}})
    def get_outlines(fire_id: UUID, conn: Conn):
        found = sync.outlines(conn, fire_id)
        if found is None:
            raise HTTPException(404, "no such fire")
        return {"fire_id": fire_id, "outlines": found}

    @app.get("/v1/fires/{fire_id}", operation_id="getFire", response_model=wire.FireDetail, response_model_exclude_unset=True,
             responses={404: {"model": wire.Problem, "description": "No such fire"}})
    def get_fire(fire_id: UUID, conn: Conn):
        fire = sync.fire_detail(conn, fire_id)
        if not fire:
            raise HTTPException(404, "no such fire")
        return fire

    def document(name: str, conn, known: str | None) -> Response:
        """A finished document as stored. A phone that already has this version gets 304 and no body."""
        row = conn.execute("SELECT etag FROM published WHERE name = %s", (name,)).fetchone()
        if not row:
            raise HTTPException(404, f"not imported yet: run python -m fireledger.{'live' if name == 'now' else 'risk'}")
        # A proxy or the compressor may turn "x" into W/"x"; both name the same content.
        if known and row[0] in (tag.strip().removeprefix("W/") for tag in known.split(",")):
            return Response(status_code=304, headers={"ETag": row[0]})
        etag, body = conn.execute("SELECT etag, body FROM published WHERE name = %s", (name,)).fetchone()
        return Response(body, media_type="application/json", headers={"ETag": etag, "Cache-Control": "no-cache"})

    documents = {304: {"description": "You already have this version"},
                 404: {"model": wire.Problem, "description": "Nothing imported yet"}}
    Known = Annotated[str | None, Header(alias="If-None-Match")]

    @app.get("/v1/risk", operation_id="getRisk", response_model=wire.RiskGrid, responses=documents)
    def get_risk(conn: Conn, known: Known = None):
        return document("risk", conn, known)

    @app.get("/v1/spread", operation_id="getSpread", response_model=wire.SpreadRuns, responses=documents)
    def get_spread(conn: Conn, known: Known = None):
        return document("spread", conn, known)

    @app.get("/v1/checks", operation_id="getChecks", response_model=wire.Checks, responses=documents)
    def get_checks(conn: Conn, known: Known = None):
        return document("checks", conn, known)

    @app.get("/v1/now", operation_id="getNow", response_model=wire.Now, responses=documents)
    def get_now(conn: Conn, known: Known = None):
        return document("now", conn, known)

    return app
