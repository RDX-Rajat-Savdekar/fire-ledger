"""Copy finished results from a running firerisk-la server, so that phones need only this server.

    uv run python -m fireledger.risk http://127.0.0.1:8000

firerisk-la is needed while this runs and never when a phone asks. The answers are kept unchanged in data/raw/firerisk,
then three documents are built from them: the weather grid, the fire spread runs and the checks of past forecasts. Running it again replaces both at once.
"""
import hashlib
import json
import sys
from bisect import bisect_right
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
from pathlib import Path

import psycopg
import requests
from pydantic import BaseModel

from fireledger import db, fetch, wire

VARIABLES = ("ffwi", "gust_ms", "wind_ms", "rh", "temp_c")
MAX_HOURS = 12  # the simulator's own limit
TEST_DAYS = ("2025-01-07", "2025-01-08", "2025-01-22", "2025-08-14")  # the four days with the most newly burning squares
CHANCE_LIMITS = (0.001, 0.005, 0.02, 0.05)
TOWN = {"wildland": 0, "wui_interface": 1, "urban_core": 2, "non_burnable": 3}

# Fires with a start time and a reported starting point; the point comes from CAL FIRE, the only source that has one.
FIRES = """
SELECT f.id, f.name, f.started_at, ST_X(s.geom), ST_Y(s.geom) FROM fire f
JOIN fire_member m ON m.fire_id = f.id AND m.source = 'calfire'
JOIN source_record s ON (s.source, s.source_key) = (m.source, m.source_key) AND s.is_current
WHERE NOT f.deleted AND f.county LIKE '%%Los Angeles%%' AND GeometryType(s.geom) = 'POINT'
  AND f.started_at >= %s AND f.started_at < %s ORDER BY f.started_at"""


def download(server: str, conn: psycopg.Connection) -> list[bytes]:
    """Four pages: the squares, the hourly weather, the spread runs, the checks of past forecasts."""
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
    return [json.dumps(page).encode() for page in (squares, hourly, spread, download_checks(get))]


def download_checks(get: Callable[[str], dict]) -> dict:
    checks = {name: get(f"/scorecard/{name}") for name in ("ranking", "spread", "wind-bias", "snpp-drill")}
    checks["town"] = get("/wui/cells?variable=wui_class")["values"]
    checks["days"] = get("/predictions/models")["n_dates"]
    checks["tests"] = [get(f"/predictions/map?date={day}&target=y_new_ignition&model=ensemble") for day in TEST_DAYS]
    return checks


def build_checks(checks: dict, cell_ids: list[int]) -> wire.Checks:
    """The numbers in ``checks``, in the order and size a phone needs."""
    rank, spread, sats = checks["ranking"]["targets"]["y_new_ignition"], checks["spread"], checks["snpp-drill"]["full_year_2025"]
    first, place = next(iter(rank["scores"].values())), {cell: i for i, cell in enumerate(cell_ids)}

    def band(chance: float | None) -> int | None:
        return None if chance is None else bisect_right(CHANCE_LIMITS, chance)

    return wire.Checks(
        source="firerisk-la: 2025 satellite detections, HRRR forecasts made the day before, 11 weather stations",
        days=checks["days"], burning=rank["positives"], two_day_share=rank["top_2_days_share"],
        big_day_squares=checks["ranking"]["big_day_squares"], small_days=first["n_small_days"], big_days=first["n_big_days"],
        rankings=[{"label": v["label"], "trained": k.startswith("p_"), "top_share": v["top_5pct_all_days"],
                   "small_days": v["within_day_auc_small_days"], "big_days": v["within_day_auc_big_days"]} for k, v in rank["scores"].items()],
        spread=[{"name": w["window"].replace("-", " ").capitalize(), "hours": w["hours"], "model_overlap": w["model_iou"], "ring_overlap": w["ring_iou"],
                 "seen_ha": w["seen_ha"], "model_ha": w["model_ha"],
                 "town_share": None if w["urban_gap"]["urban_91_pct"] is None else w["urban_gap"]["urban_91_pct"] / 100} for w in spread["windows"]],
        reliability=[{"said": b["mean_pred"], "burned": b["obs_rate"]} for b in spread["reliability"]["aoi_5km"] if b["n"]],
        wind=[{"label": r["regime"].split(" (")[0].capitalize(), "hours": r["n_obs"], "measured_ms": r["obs_mean_ms"], "forecast_ms": r["hrrr_mean_ms"]}
              for r in checks["wind-bias"]["by_wind_speed"]],
        detections=sats["total_detections"], detections_without_snpp=sats["no_snpp_detections"], cell_ids=cell_ids,
        town_edge=[TOWN.get(checks["town"].get(str(c))) for c in cell_ids],
        test_days=[{"day": t["date"], "classes": [band(t["values"].get(str(c))) for c in cell_ids],
                    "burned": sorted(place[c] for c in t["observed_cells"] if c in place)} for t in checks["tests"]])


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
        squares, hourly, spread, checks = map(json.loads, pages)
        documents = {"risk": build_grid(squares, hourly), "spread": build_spread(spread)}
        documents["checks"] = build_checks(checks, documents["risk"].cell_ids)
        for name, changed in publish(conn, documents).items():
            print(f"{name}: {'stored' if changed else 'unchanged'}")
    grid, runs = documents["risk"], documents["spread"]
    print(f"{len(grid.cell_ids):,} squares, {len(grid.times)} hours, {len(runs.runs)} fires simulated, "
          f"{len(runs.not_simulated)} refused. Raw answers: {folder or 'unchanged, nothing written'}")


if __name__ == "__main__":
    main(*sys.argv[1:])
