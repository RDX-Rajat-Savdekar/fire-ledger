"""One small function per source: turn its row into the shared shape, or say why it cannot be used.

Rules: UTC inside, a Los Angeles day for "which day", acres, longitude/latitude. A missing value stays None.
The original attributes travel along untouched, because a mapping is an opinion and the raw value is evidence.
"""
import csv
import io
import json
import re
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta, timezone
from zoneinfo import ZoneInfo

LA = ZoneInfo("America/Los_Angeles")
CALIFORNIA = (-125.0, 32.0, -114.0, 42.5)  # west, south, east, north, with a small margin


@dataclass
class Row:
    source: str
    key: str
    original: dict
    geometry: dict | None = None
    name: str | None = None
    started_at: datetime | None = None
    started_on: date | None = None
    acres: float | None = None
    incident_id: str | None = None
    irwin_id: str | None = None
    county: str | None = None
    reported_at: datetime | None = None
    method: str | None = None
    problem: str | None = field(default=None)  # set: goes to quarantine with this reason


def from_ms(ms: float | None) -> datetime | None:
    return None if ms is None else datetime(1970, 1, 1, tzinfo=timezone.utc) + timedelta(milliseconds=ms)


def from_iso(text: str | None) -> datetime | None:
    return datetime.fromisoformat(text) if text else None


def la_day(t: datetime | None) -> date | None:
    return t.astimezone(LA).date() if t else None


def positive(value) -> float | None:
    """These feeds use 0 for "no size yet". A burned area of exactly zero is not a measurement."""
    return float(value) if value else None


def text(value: str | None) -> str | None:
    return " ".join(value.split()) or None if value else None


def incident_id(year: int | None, unit_and_number: str | None) -> str | None:
    """'CALAC 009087', '2025-CALAC-009087' and 'CALAC' + '00009087' all become '2025-CALAC-9087'."""
    m = re.fullmatch(r"(?:(\d{4})-)?([A-Z]{2}[A-Z0-9]{3})[ -]?0*(\d+)", (unit_and_number or "").strip().upper())
    if not m or not (m[1] or year):
        return None
    return f"{m[1] or year}-{m[2]}-{m[3]}"


def irwin(value: str | None) -> str | None:
    m = re.search(r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}", (value or "").lower())
    return m[0] if m else None


def outside_california(lon: float, lat: float) -> bool:
    w, s, e, n = CALIFORNIA
    return not (w <= lon <= e and s <= lat <= n)


def calfire(r: dict) -> Row:
    start = from_iso(r["Started"])
    row = Row("calfire", r["UniqueId"], r, {"type": "Point", "coordinates": [r["Longitude"], r["Latitude"]]},
              text(r["Name"]), start, la_day(start), positive(r["AcresBurned"]), county=text(r["County"]),
              reported_at=from_iso(r["Updated"]), method="agency report")
    if r["Type"] not in ("Wildfire", "Fire"):
        row.problem = f"not a wildfire: {r['Type']}"
    elif outside_california(r["Longitude"], r["Latitude"]):
        row.problem = "position outside California"
    return row


def frap(f: dict) -> Row:
    p = f["properties"]
    # ALARM_DATE is a calendar day stored as midnight UTC. Converting it to Los Angeles time would move it a day back.
    return Row("frap", p["GlobalID"], p, f["geometry"], text(p["FIRE_NAME"]), None, from_ms(p["ALARM_DATE"]).date(),
               positive(p["GIS_ACRES"]), incident_id(p["YEAR_"], f"CA{p['UNIT_ID']}{p['INC_NUM']}"),
               irwin(p["IRWINID"]), method="final mapped perimeter")


def wfigs(f: dict) -> Row:
    p = f["properties"]
    start = from_ms(p["attr_FireDiscoveryDateTime"])
    mapped = positive(p["poly_GISAcres"])
    # The layer's own GlobalID changes when it is republished. The IRWIN id does not.
    return Row("wfigs", irwin(p["poly_IRWINID"]), p, f["geometry"], text(p["attr_IncidentName"]), start, la_day(start),
               mapped or positive(p["attr_IncidentSize"]), incident_id(None, p["attr_UniqueFireIdentifier"]),
               irwin(p["poly_IRWINID"]), text(p["attr_POOCounty"]), from_ms(p["attr_ModifiedOnDateTime_dt"]),
               "mapped perimeter" if mapped else "agency report")


def air(f: dict) -> Row:
    p = f["properties"]
    flown = from_ms(p["poly_DateCurrent"])
    name = text(p["incident_name"])
    if not name:  # flights are filed as state-unit-fire-aircraft, for example CA-RRU-CRESTMORE-N42Z
        m = re.fullmatch(r"CA-[A-Z]+-(.+)-N\w+", p["mission"].strip(), re.IGNORECASE)
        name = text(m[1]) if m else None
    # started_at stays empty: a flight says when the fire was seen, not when it began.
    return Row("air", p["GlobalID"], p, f["geometry"], name, None, None, positive(p["area_acres"]),
               incident_id(None, p["incident_number"]), irwin(p["incident_number"]),
               reported_at=flown, method=f"aircraft perimeter ({p['source']})")


def dins(f: dict) -> Row:
    p = f["properties"]
    day = from_ms(p["INCIDENTSTARTDATE"]).date()
    return Row("dins", p["GLOBALID"], p, f["geometry"], text(p["INCIDENTNAME"]), None, day, None,
               incident_id(day.year, p["INCIDENTNUM"]), county=text(p["COUNTY"]), method="building inspection")


def viirs(r: dict) -> Row:
    seen = datetime.strptime(r["acq_date"] + r["acq_time"].zfill(4), "%Y-%m-%d%H%M").replace(tzinfo=timezone.utc)
    key = "/".join((r["satellite"], r["acq_date"], r["acq_time"].zfill(4), r["latitude"], r["longitude"]))
    return Row("viirs", key, r, {"type": "Point", "coordinates": [float(r["longitude"]), float(r["latitude"])]},
               reported_at=seen, method="satellite detection")


ADAPTERS = {"calfire": calfire, "frap": frap, "wfigs": wfigs, "air": air, "dins": dins, "viirs": viirs}


def read(dataset: str, body: bytes) -> list[Row]:
    source = dataset.split("-")[0]
    if source == "viirs":
        rows = list(csv.DictReader(io.StringIO(body.decode())))
    else:
        rows = json.loads(body)
        rows = rows if isinstance(rows, list) else rows["features"]
    return [ADAPTERS[source](r) for r in rows]
