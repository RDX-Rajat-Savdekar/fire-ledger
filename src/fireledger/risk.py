"""Copy finished results from a running firerisk-la server, so that phones need only this server.

    uv run python -m fireledger.risk http://127.0.0.1:8000

firerisk-la is needed while this runs and never when a phone asks. The answers are kept unchanged in data/raw/firerisk,
then two documents are built from them: the weather grid and the fire spread runs. Running it again replaces both at once.
"""
import hashlib
import json
import sys
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
from pathlib import Path

import psycopg
import requests
from pydantic import BaseModel

from fireledger import db, fetch, wire

VARIABLES = ("ffwi", "gust_ms", "wind_ms", "rh", "temp_c")
MAX_HOURS = 12  # the simulator's own limit

# Fires with a start time and a reported starting point; the point comes from CAL FIRE, the only source that has one.
FIRES = """
SELECT f.id, f.name, f.started_at, ST_X(s.geom), ST_Y(s.geom) FROM fire f
JOIN fire_member m ON m.fire_id = f.id AND m.source = 'calfire'
JOIN source_record s ON (s.source, s.source_key) = (m.source, m.source_key) AND s.is_current
WHERE NOT f.deleted AND f.county LIKE '%%Los Angeles%%' AND GeometryType(s.geom) = 'POINT'
  AND f.started_at >= %s AND f.started_at < %s ORDER BY f.started_at"""


def download(server: str, conn: psycopg.Connection) -> list[bytes]:
    """Three pages: the squares, the hourly weather, the spread runs."""
    http = requests.Session()

    def get(path: str) -> dict:
        r = http.get(server + path, timeout=60)
        r.raise_for_status()
        return r.json()

    hourly = {name: get(f"/hourly?variable={name}") for name in VARIABLES}
    first = hourly["ffwi"]
    squares = get(f"/cells?layer=elev_mean_m&date={first['times_utc'][0][:10]}")
    # Wind direction is served per square. One square per forecast point is enough: they share its values.
    one_cell = dict(zip(first["point"], first["cells"]))
    with ThreadPoolExecutor(8) as pool:
        found = pool.map(lambda p: get(f"/hourly/cells/{one_cell[p]}")["wind_from_deg"], range(len(one_cell)))
        hourly["wind_from_deg"] = [list(hour) for hour in zip(*found, strict=True)]

    begin, last = (datetime.fromisoformat(first["times_utc"][i]) for i in (0, -1))
    spread = []
    for fire_id, name, start, lon, lat in conn.execute(FIRES, (begin, last)).fetchall():
        # Each clock hour the run touches needs its own forecast hour.
        hours = min(MAX_HOURS, (last + timedelta(hours=1) - start) // timedelta(hours=1))
        ask = {"lon": lon, "lat": lat, "start": start.isoformat(), "hours": max(hours, 1)}
        r = http.post(server + "/spread", json=ask, timeout=300)
        if r.status_code != 422:  # 422 is an answer: this fire cannot be simulated, and why
            r.raise_for_status()
        spread.append({"fire_id": str(fire_id), "name": name, "ask": ask, "status": r.status_code, "answer": r.json()})
    return [json.dumps(page).encode() for page in (squares, hourly, spread)]


def build_grid(squares: dict, hourly: dict) -> wire.RiskGrid:
    first = hourly["ffwi"]
    for name in VARIABLES:  # one list of squares and hours must fit every layer
        if any(hourly[name][k] != first[k] for k in ("cells", "point", "times_utc", "issued_utc")):
            raise ValueError(f"{name}: squares or hours differ from the other layers")
    rings = {f["id"]: f["geometry"]["coordinates"][0][:4] for f in squares["features"]}
    places, corners = {}, []  # neighbours share corners, so each corner is sent once
    for cell in first["cells"]:
        corners += [places.setdefault(tuple(c), len(places)) for c in rings[cell]]
    keep = ("name", "unit", "label", "meaning", "values")
    wind = {"name": "wind_from_deg", "unit": "degrees", "label": "Wind from", "values": hourly["wind_from_deg"],
            "meaning": "Compass direction the wind comes from; 0 is true north"}
    return wire.RiskGrid(
        source=first["source"], times=first["times_utc"], issued=first["issued_utc"],
        corners=[v for place in places for v in place], cell_ids=first["cells"], cell_corners=corners,
        cell_points=first["point"], layers=[{k: hourly[n][k] for k in keep} for n in VARIABLES] + [wind])


def build_spread(spread: list[dict]) -> wire.SpreadRuns:
    runs, refused = [], []
    for s in spread:
        who, a = {"fire_id": s["fire_id"], "name": s["name"]}, s["answer"]
        if s["status"] != 200:
            refused.append(who | {"reason": str(a["detail"]).removeprefix("Cannot run: ")})
            continue
        runs.append(who | {
            "start": a["start"], "lon": s["ask"]["lon"], "lat": s["ask"]["lat"], "hours": a["hours"], "runs": a["runs"],
            "issued": a["forecast_issued"], "nearly_all_ha": a["area_ha"]["nearly_all"], "half_ha": a["area_ha"]["half"],
            "warnings": a["warnings"],
            "outlines": [f["properties"] | {"geometry": f["geometry"]} for f in a["features"]]})
    return wire.SpreadRuns(source="firerisk-la simulator (pyretechnics), hourly HRRR forecast wind", runs=runs, not_simulated=refused)


def publish(conn: psycopg.Connection, documents: dict[str, BaseModel]) -> dict[str, bool]:
    """Store all documents or none. Says which ones changed."""
    changed = {}
    with conn.transaction():
        for name, document in documents.items():
            body = document.model_dump_json()
            etag = f'"{hashlib.sha256(body.encode()).hexdigest()[:16]}"'
            changed[name] = conn.execute("""
                INSERT INTO published (name, etag, body) VALUES (%s, %s, %s)
                ON CONFLICT (name) DO UPDATE SET etag = excluded.etag, body = excluded.body, imported_at = now()
                WHERE published.etag <> excluded.etag""", (name, etag, body)).rowcount == 1
    return changed


def main(server: str = "http://127.0.0.1:8000", root: Path = fetch.RAW) -> None:
    with db.connect() as conn:
        db.create_schema(conn)
        pages = download(server.rstrip("/"), conn)
        folder = fetch.save("firerisk", pages, {"url": server}, root)
        squares, hourly, spread = map(json.loads, pages)
        documents = {"risk": build_grid(squares, hourly), "spread": build_spread(spread)}
        for name, changed in publish(conn, documents).items():
            print(f"{name}: {'stored' if changed else 'unchanged'}")
    grid, runs = documents["risk"], documents["spread"]
    print(f"{len(grid.cell_ids):,} squares, {len(grid.times)} hours, {len(runs.runs)} fires simulated, "
          f"{len(runs.not_simulated)} refused. Raw answers: {folder or 'unchanged, nothing written'}")


if __name__ == "__main__":
    main(*sys.argv[1:])
