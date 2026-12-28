"""What is happening now: official weather warnings and current fires, published as the document "now".

    uv run python -m fireledger.live                # once
    uv run python -m fireledger.live --every 300    # again and again

Phones ask only this server, never the agencies. Each phone gets every warning and works out by itself which ones cover its
saved places, so nobody's home is ever sent anywhere. If one feed fails, its last answer stays, with the time it was checked.
"""
import argparse
import json
import re
import sys
import time
from datetime import datetime, timezone
from functools import cache

import psycopg
import requests

from fireledger import db, risk, wire

ALERTS = "https://api.weather.gov/alerts/active"
_GIS = "https://services3.arcgis.com/T4QMspbfLg3qTGWY/arcgis/rest/services"
FIRES = f"{_GIS}/WFIGS_Incident_Locations_Current/FeatureServer/0/query"
OUTLINES = f"{_GIS}/WFIGS_Interagency_Perimeters_Current/FeatureServer/0/query"
COUNTY = "006037"  # Los Angeles County, as the National Weather Service writes it
BOX = "-119,32.7,-117.6,34.9"  # the same area the phones follow
# Only what matters for fire. Floods and surf are left out on purpose, and the app says so.
EVENTS = {"Red Flag Warning", "Fire Weather Watch", "Extreme Fire Danger", "Fire Warning", "Evacuation Immediate", "High Wind Warning",
          "High Wind Watch", "Extreme Wind Warning", "Wind Advisory", "Dense Smoke Advisory", "Air Quality Alert", "Extreme Heat Warning"}
# Dispatch computers send every call to the federal feed: "LAC-468325", no size, often never closed. A call is not a confirmed fire.
CALL = re.compile(r"[A-Z]{2,5}[- ]?\d+")


def _json(url: str, params: dict | None = None) -> dict:
    # The weather service refuses requests that do not say which program is asking.
    r = requests.get(url, params=params, timeout=30, headers={"User-Agent": "fire-ledger-demo"})
    r.raise_for_status()
    body = r.json()
    if "error" in body:  # ArcGIS reports errors with HTTP 200
        raise requests.RequestException(str(body["error"]))
    return body


@cache
def zone(url: str) -> str | None:
    """The shape of a warning zone. Zones change about once a year, so one download per run of the program is enough."""
    shape = _json(url).get("geometry")
    return json.dumps(shape) if shape else None


def _join(conn: psycopg.Connection, shapes: list[str]) -> dict:
    return conn.execute("""SELECT ST_AsGeoJSON(ST_SimplifyPreserveTopology(
        ST_CollectionExtract(ST_Union(ST_MakeValid(ST_GeomFromGeoJSON(s))), 3), 0.001), 4)::jsonb FROM unnest(%s::text[]) s""", (shapes,)).fetchone()[0]


def warnings(conn: psycopg.Connection) -> list[dict]:
    found = []
    for f in _json(ALERTS, {"area": "CA"})["features"]:
        p = f["properties"]
        if p["event"] not in EVENTS or p["status"] != "Actual" or p["messageType"] == "Cancel" or COUNTY not in p["geocode"].get("SAME", []):
            continue
        try:
            shapes = [json.dumps(f["geometry"])] if f["geometry"] else [zone(u) for u in p["affectedZones"]]
        except requests.RequestException:
            shapes = [None]
        # One missing zone would make "you are outside" a lie, so then the whole shape counts as unknown.
        found.append({"id": p["id"], "event": p["event"], "headline": p["headline"] or p["event"], "area": p["areaDesc"], "severity": p["severity"],
                      "starts_at": p["onset"] or p["effective"], "ends_at": p["ends"] or p["expires"], "advice": p["instruction"],
                      "geometry": _join(conn, shapes) if shapes and all(shapes) else None})
    return sorted(found, key=lambda w: (w["starts_at"], w["id"]))


def _when(ms: int | None) -> datetime | None:
    return None if ms is None else datetime.fromtimestamp(ms / 1000, timezone.utc)


def fires() -> list[dict]:
    area = {"geometry": BOX, "geometryType": "esriGeometryEnvelope", "inSR": 4326, "outSR": 4326, "resultRecordCount": 2000, "f": "geojson"}
    drawn = {}
    for f in _json(OUTLINES, area | {"where": "1=1", "outFields": "attr_IrwinID,poly_GISAcres", "maxAllowableOffset": 0.0002, "geometryPrecision": 5})["features"]:
        if f["geometry"] and f["properties"]["attr_IrwinID"]:
            drawn[f["properties"]["attr_IrwinID"].strip("{}").lower()] = (f["geometry"], f["properties"]["poly_GISAcres"])
    found = []
    fields = "IrwinID,IncidentName,IncidentSize,PercentContained,FireDiscoveryDateTime,ModifiedOnDateTime_dt"
    where = "IncidentTypeCategory='WF' AND FireOutDateTime IS NULL AND IrwinID IS NOT NULL"
    for f in _json(FIRES, area | {"where": where, "outFields": fields})["features"]:
        p, key = f["properties"], f["properties"]["IrwinID"].strip("{}").lower()
        outline, mapped = drawn.get(key, (None, None))
        acres = p["IncidentSize"] if p["IncidentSize"] is not None else mapped
        name = (p["IncidentName"] or "").strip() or "No name"
        found.append({"id": key, "name": name, "acres": acres, "contained_percent": p["PercentContained"],
                      "started_at": _when(p["FireDiscoveryDateTime"]), "updated_at": _when(p["ModifiedOnDateTime_dt"]),
                      "confirmed": bool(acres or outline or not (name == "No name" or CALL.fullmatch(name))),
                      "geometry": f["geometry"], "outline": outline})
    return sorted(found, key=lambda f: (not f["confirmed"], -(f["acres"] or 0), f["id"]))


def check(conn: psycopg.Connection) -> list[str]:
    """Ask both feeds and publish. Returns what went wrong."""
    row = conn.execute("SELECT body FROM published WHERE name = 'now'").fetchone()
    now = json.loads(row[0]) if row else {"warnings_checked_at": None, "warnings": [], "fires_checked_at": None, "fires": []}
    problems = []
    for part, ask in (("warnings", lambda: warnings(conn)), ("fires", fires)):
        try:
            now |= {part: ask(), f"{part}_checked_at": datetime.now(timezone.utc)}
        except (requests.RequestException, KeyError, ValueError) as e:  # no answer, or an answer in a new shape
            problems.append(f"{part}: {type(e).__name__}: {e}")
    risk.publish(conn, {"now": wire.Now.model_validate(now)})
    return problems


def main() -> None:
    args = argparse.ArgumentParser(description="Publish current warnings and fires")
    args.add_argument("--every", type=int, metavar="SECONDS", help="keep going, with this pause (60 or more)")
    every = args.parse_args().every
    if every is not None and every < 60:
        args.error("--every must be 60 or more: these are free public services")
    while True:
        problems = []
        try:
            with db.connect() as conn:
                db.create_schema(conn)
                problems = check(conn)
                now = json.loads(conn.execute("SELECT body FROM published WHERE name = 'now'").fetchone()[0])
            confirmed = sum(f["confirmed"] for f in now["fires"])
            print(f"{len(now['warnings'])} warnings, {confirmed} confirmed fires, {len(now['fires']) - confirmed} dispatch calls", flush=True)
        except psycopg.OperationalError as e:
            problems.append(f"database: {e}")
        for p in problems:
            print(p, file=sys.stderr, flush=True)
        if every is None:
            sys.exit(bool(problems))
        time.sleep(every)


if __name__ == "__main__":
    main()
