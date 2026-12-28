"""Live warnings and fires, from pretend feeds."""
import json

import pytest
import requests
from fastapi.testclient import TestClient

from fireledger import live
from fireledger.api import create_app

SQUARE = {"type": "Polygon", "coordinates": [[[-118.5, 34], [-118.4, 34], [-118.4, 34.1], [-118.5, 34.1], [-118.5, 34]]]}
NEXT = {"type": "Polygon", "coordinates": [[[-118.4, 34], [-118.3, 34], [-118.3, 34.1], [-118.4, 34.1], [-118.4, 34]]]}
ZONES = "https://api.weather.gov/zones/fire/"


def alert(event="Red Flag Warning", **more):
    return {"geometry": None, "properties": {
        "id": event, "event": event, "headline": None, "areaDesc": "Malibu Coast", "severity": "Severe", "status": "Actual", "messageType": "Alert",
        "geocode": {"SAME": ["006037"]}, "affectedZones": [ZONES + "A", ZONES + "B"], "onset": "2026-12-28T10:00:00-08:00",
        "effective": "2026-12-28T09:00:00-08:00", "ends": None, "expires": "2026-12-29T10:00:00-08:00", "instruction": None} | more}


def fire(n, name, size=None):
    return {"geometry": {"type": "Point", "coordinates": [-118.4, 34.1]}, "properties": {
        "IrwinID": f"{{0000000{n}-0000-0000-0000-00000000000A}}", "IncidentName": name, "IncidentSize": size, "PercentContained": None,
        "FireDiscoveryDateTime": 1798227788000, "ModifiedOnDateTime_dt": None}}


@pytest.fixture
def feeds(monkeypatch):
    """What each address answers. An exception is raised instead of returned."""
    answers = {live.ALERTS: {"features": [alert()]}, live.FIRES: {"features": []}, live.OUTLINES: {"features": []},
               ZONES + "A": {"geometry": SQUARE}, ZONES + "B": {"geometry": NEXT}}

    def answer(url, params=None):
        if isinstance(answers[url], Exception):
            raise answers[url]
        return answers[url]
    monkeypatch.setattr(live, "_json", answer)
    live.zone.cache_clear()
    return answers


def published(conn):
    return json.loads(conn.execute("SELECT body FROM published WHERE name = 'now'").fetchone()[0])


def test_a_warning_gets_the_joined_shape_of_its_zones(conn, feeds):
    [w] = live.warnings(conn)
    xs = {round(x, 3) for x, _ in w["geometry"]["coordinates"][0]}
    assert w["geometry"]["type"] == "Polygon" and (min(xs), max(xs)) == (-118.5, -118.3)
    assert (w["headline"], w["ends_at"]) == ("Red Flag Warning", "2026-12-29T10:00:00-08:00")  # no end given: when the message runs out


def test_only_real_fire_related_warnings_for_the_county(conn, feeds):
    feeds[live.ALERTS] = {"features": [alert("Flood Watch"), alert(status="Test"), alert(messageType="Cancel"),
                                       alert(geocode={"SAME": ["006015"]}), alert("High Wind Watch")]}
    assert [w["event"] for w in live.warnings(conn)] == ["High Wind Watch"]


@pytest.mark.parametrize("bad", [requests.ConnectionError("down"), {"geometry": None}])
def test_one_missing_zone_makes_the_shape_unknown_and_keeps_the_warning(conn, feeds, bad):
    feeds[ZONES + "B"] = bad
    [w] = live.warnings(conn)
    assert w["geometry"] is None and w["area"] == "Malibu Coast"


def test_a_dispatch_call_is_not_a_confirmed_fire(feeds):
    feeds[live.FIRES] = {"features": [fire(1, "LAC-468325"), fire(2, "Canyon"), fire(3, "LAC-468326", 12), fire(4, "LAC-468327"), fire(5, None)]}
    feeds[live.OUTLINES] = {"features": [{"geometry": SQUARE, "properties": {"attr_IrwinID": "{00000004-0000-0000-0000-00000000000a}", "poly_GISAcres": 30.5}}]}
    found = {f["id"][7]: f for f in live.fires()}
    assert {n for n, f in found.items() if f["confirmed"]} == {"2", "3", "4"}
    assert found["2"]["acres"] is None and found["4"]["acres"] == 30.5 and found["4"]["outline"] == SQUARE


def test_a_failing_feed_keeps_its_last_answer_and_time(conn, feeds, database):
    assert live.check(conn) == []
    before = published(conn)
    feeds[live.ALERTS] = requests.ConnectionError("down")
    feeds[live.FIRES] = {"features": [fire(2, "Canyon")]}
    [problem] = live.check(conn)
    after = published(conn)
    assert problem.startswith("warnings") and after["warnings"] == before["warnings"] != []
    assert after["warnings_checked_at"] == before["warnings_checked_at"] and len(after["fires"]) == 1
    with TestClient(create_app(database)) as api:
        assert api.get("/v1/now").json() == after


def test_a_first_failure_says_never_checked_not_no_warnings(conn, feeds):
    feeds[live.ALERTS] = {"features": [{"surprise": 1}]}
    assert len(live.check(conn)) == 1
    assert published(conn)["warnings_checked_at"] is None
