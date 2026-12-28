"""HTTP front of sync.py.

There is NO sign-in. device_id is whatever the caller says it is, and anyone who can reach the port can read and
change every report. compose.yaml therefore publishes the port on this computer only.
"""
import math
from contextlib import asynccontextmanager
from typing import Annotated
from uuid import UUID

from fastapi import Depends, FastAPI, HTTPException, Query, Request
from fastapi.middleware.gzip import GZipMiddleware
from psycopg_pool import ConnectionPool
from pydantic import BaseModel, Field

from fireledger import db, sync


class Push(BaseModel):
    device_id: str = Field(min_length=1, max_length=64, pattern=r"^[\w-]+$")
    # Loose on purpose: one bad action is answered "rejected" and must not block the others behind it.
    ops: list[dict] = Field(min_length=1, max_length=100)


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
        with ConnectionPool(url, min_size=2, max_size=10, kwargs={"autocommit": True},
                            check=ConnectionPool.check_connection) as pool:
            app.state.pool = pool
            yield

    app = FastAPI(title="fire-ledger", lifespan=life)
    app.add_middleware(GZipMiddleware, minimum_size=1000)

    def database(request: Request):
        with request.app.state.pool.connection() as conn:
            yield conn

    Conn = Annotated[object, Depends(database)]

    @app.get("/health")
    def health(conn: Conn):
        conn.execute("SELECT 1")
        return {"ok": True}

    @app.get("/v1/changes")
    def get_changes(conn: Conn, bbox: Annotated[sync.Bbox, Depends(area)], cursor: str | None = None,
                    limit: Annotated[int, Query(ge=1, le=1000)] = 200):
        try:
            return sync.changes(conn, bbox, cursor, limit)
        except sync.StartAgain as e:
            raise HTTPException(410, f"start again without a cursor: {e}") from None

    @app.post("/v1/ops")
    def post_ops(push: Push, conn: Conn):
        return {"results": [sync.apply_op(conn, push.device_id, op) for op in push.ops]}

    @app.get("/v1/fires/{fire_id}")
    def get_fire(fire_id: UUID, conn: Conn):
        fire = sync.fire_detail(conn, fire_id)
        if not fire:
            raise HTTPException(404, "no such fire")
        return fire

    return app
