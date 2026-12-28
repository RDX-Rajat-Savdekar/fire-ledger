"""Tests use their own database on the same server, wiped before each test. No downloaded data is needed."""
import json
import os

import psycopg
import pytest

from fireledger import db, fetch, match

ADMIN = os.environ.get("DATABASE_URL", db.URL)
TEST_URL = ADMIN.rsplit("/", 1)[0] + "/fireledger_test"
TABLES = "raw_file, source_record, quarantine, fire, fire_fact, fire_member, match_decision, report, applied_op, published"


@pytest.fixture(scope="session")
def database():
    url = f"{TEST_URL}_{os.getpid()}"  # two test runs at once do not touch each other
    name = url.rsplit("/", 1)[1]
    with db.connect(ADMIN) as admin:
        admin.execute(f"CREATE DATABASE {name}")
    with db.connect(url) as conn:
        db.create_schema(conn)
    yield url
    with db.connect(ADMIN) as admin:
        admin.execute(f"DROP DATABASE {name} WITH (FORCE)")


@pytest.fixture
def conn(database, monkeypatch, tmp_path):
    monkeypatch.setattr(match, "human_decisions", lambda path=None: {})
    with db.connect(database) as c:
        c.execute(f"TRUNCATE {TABLES} CASCADE")
        yield c


@pytest.fixture
def save(tmp_path):
    """Save rows as a downloaded snapshot, the way fetch does."""
    def _save(dataset, rows):
        body = json.dumps(rows if dataset.startswith("calfire") else {"features": rows}).encode()
        return fetch.save(dataset, [body], {"url": "https://example.test/" + dataset}, tmp_path)
    return _save


# ---------- small made-up records near one hillside ----------
LON, LAT = -118.5, 34.1


def square(lon=LON, lat=LAT, size=0.02):
    return {"type": "Polygon", "coordinates": [[[lon, lat], [lon + size, lat], [lon + size, lat + size],
                                                [lon, lat + size], [lon, lat]]]}


def ms(iso):
    from datetime import datetime
    return int(datetime.fromisoformat(iso).timestamp() * 1000)


def calfire(key="c1", name="Ridge Fire", started="2025-01-08T02:18:00Z", acres=100.0, lon=LON, lat=LAT, **kw):
    return {"UniqueId": key, "Name": name, "Started": started, "Updated": "2025-02-01T00:00:00Z", "AcresBurned": acres,
            "Longitude": lon, "Latitude": lat, "County": "Los Angeles", "Type": "Wildfire", **kw}


def wfigs(n=1, name="RIDGE", started="2025-01-08T02:20:00+00:00", acres=101.0, number="2025-CALAC-000042", **kw):
    p = {"OBJECTID": n, "GlobalID": f"g{n}", "poly_IRWINID": f"{{0000000{n}-AAAA-4AAA-8AAA-000000000000}}",
         "attr_IncidentName": name, "attr_FireDiscoveryDateTime": ms(started), "poly_GISAcres": acres,
         "attr_IncidentSize": acres, "attr_UniqueFireIdentifier": number, "attr_POOCounty": "Los Angeles",
         "attr_InitialLongitude": LON - 0.3, "attr_InitialLatitude": LAT,
         "attr_ModifiedOnDateTime_dt": ms("2025-02-02T00:00:00+00:00")}
    return {"properties": p, "geometry": kw.get("geometry", square())}


def frap(key="f1", name="RIDGE", day="2025-01-08", acres=102.0, number="00000042", unit="LAC", irwin=None, **kw):
    p = {"OBJECTID": 1, "GlobalID": key, "YEAR_": 2025, "UNIT_ID": unit, "FIRE_NAME": name, "INC_NUM": number,
         "IRWINID": irwin, "ALARM_DATE": ms(day + "T00:00:00+00:00"), "GIS_ACRES": acres}
    return {"properties": p, "geometry": kw.get("geometry", square())}


def dins(key, damage="Destroyed (>50%)"):
    p = {"GLOBALID": key, "DAMAGE": damage, "INCIDENTNAME": "Ridge", "INCIDENTNUM": "CALAC 000042",
         "INCIDENTSTARTDATE": ms("2025-01-07T00:00:00+00:00"), "COUNTY": "Los Angeles"}
    return {"properties": p, "geometry": {"type": "Point", "coordinates": [LON + 0.01, LAT + 0.01]}}


def air(key, when, acres, mission="CA-LAC-RIGE-N42Z", source="FIRIS"):
    p = {"GlobalID": key, "source": source, "type": "Heat Perimeter", "poly_DateCurrent": ms(when), "mission": mission, "incident_name": None,
         "incident_number": None, "area_acres": acres}
    return {"properties": p, "geometry": square()}
