"""The import from firerisk-la and the two documents it feeds, with a made-up 2-square county."""
import copy
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient

from fireledger import risk
from fireledger.api import create_app

HOURS = ["2025-01-07T08:00:00+00:00", "2025-01-07T09:00:00+00:00"]


def cell(i, west):
    ring = [[west, 34.0], [west, 34.01], [west + 0.01, 34.01], [west + 0.01, 34.0], [west, 34.0]]
    return {"id": i, "geometry": {"type": "Polygon", "coordinates": [ring]}}


SQUARES = {"features": [cell(1, -118.5), cell(2, -118.49)]}


def weather():
    def layer(name):
        return {"name": name, "unit": "u", "label": name, "meaning": "made up", "source": "test", "cells": [1, 2], "point": [0, 1],
                "times_utc": HOURS, "issued_utc": ["2025-01-06T18:00:00+00:00", None], "values": [[1.0, 2.0], [None, 0.0]]}
    return {n: layer(n) for n in risk.VARIABLES} | {"wind_from_deg": [[0.0, 90.0], [None, 180.0]]}


def spread(status=200):
    ring = [[-118.5, 34.0], [-118.5, 34.01], [-118.49, 34.01], [-118.5, 34.0]]
    answer = {"start": HOURS[0], "hours": 1, "runs": 10, "forecast_issued": ["2025-01-06T18:00:00+00:00"], "warnings": ["w"],
              "area_ha": {"nearly_all": [1.0], "half": [2.0]},
              "features": [{"properties": {"kind": k, "hour": 1}, "geometry": {"type": "Polygon", "coordinates": [ring]}}
                           for k in ("half", "reached")]}
    return {"fire_id": str(uuid4()), "name": "Ridge", "ask": {"lon": -118.5, "lat": 34.0}, "status": status,
            "answer": answer if status == 200 else {"detail": "Cannot run: that spot is urban"}}


def checks():
    score = {"label": "Index", "top_5pct_all_days": 0.5, "within_day_auc_small_days": 0.4, "within_day_auc_big_days": 0.7, "n_small_days": 47, "n_big_days": 6}
    return {"ranking": {"big_day_squares": 10, "targets": {"y_new_ignition": {"positives": 3, "top_2_days_share": 0.6, "scores": {"ffwi_max": score, "p_ensemble": score}}}},
            "spread": {"windows": [{"window": "ridge-1", "hours": 12, "model_iou": 0.2, "ring_iou": 0.1, "seen_ha": 9.0, "model_ha": 3.0, "urban_gap": {"urban_91_pct": 25.0}}],
                       "reliability": {"aoi_5km": [{"n": 5, "mean_pred": 0.9, "obs_rate": 0.1}, {"n": 0, "mean_pred": None, "obs_rate": None}]}},
            "wind-bias": {"by_wind_speed": [{"regime": "strong (>=8 m/s)", "n_obs": 4, "obs_mean_ms": 10.0, "hrrr_mean_ms": 7.0}]},
            "snpp-drill": {"full_year_2025": {"total_detections": 10, "no_snpp_detections": 7}},
            "town": {"1": "wui_interface"}, "days": 75,
            "tests": [{"date": "2025-01-08", "values": {"1": 0.05, "2": 0.0009}, "observed_cells": [2, 99]}]}


@pytest.fixture
def api(conn, database):
    with TestClient(create_app(database)) as client:
        yield client


def test_neighbours_share_corners_and_missing_stays_null():
    grid = risk.build_grid(SQUARES, weather())
    assert len(grid.corners) == 2 * 6  # two squares side by side have 6 different corners, not 8
    rebuilt = [[grid.corners[2 * c:2 * c + 2] for c in grid.cell_corners[4 * i:4 * i + 4]] for i in range(2)]
    assert rebuilt == [f["geometry"]["coordinates"][0][:4] for f in SQUARES["features"]]
    assert grid.layers[0].values[1] == [None, 0.0]
    assert grid.issued[1] is None


def test_layers_that_do_not_line_up_are_refused():
    bad = copy.deepcopy(weather())
    bad["rh"]["point"] = [1, 0]
    with pytest.raises(ValueError, match="rh"):
        risk.build_grid(SQUARES, bad)


def test_a_fire_that_cannot_be_simulated_is_listed_with_the_reason():
    runs = risk.build_spread([spread(), spread(422)])
    assert len(runs.runs) == 1 and runs.runs[0].nearly_all_ha == [1.0]
    assert runs.not_simulated[0].reason == "that spot is urban"


def test_checks_follow_the_order_of_the_squares_and_keep_missing_missing():
    got = risk.build_checks(checks(), [2, 1])
    assert got.town_edge == [None, 1]
    assert (got.test_days[0].classes, got.test_days[0].burned) == ([0, 4], [0])  # square 99 is outside the county
    assert [r.trained for r in got.rankings] == [False, True]
    assert (got.spread[0].town_share, len(got.reliability)) == (0.25, 1)


def test_nothing_imported_is_a_clear_404(api):
    assert api.get("/v1/risk").status_code == api.get("/v1/spread").status_code == api.get("/v1/checks").status_code == 404


def test_a_phone_downloads_a_document_once(api, conn):
    documents = {"risk": risk.build_grid(SQUARES, weather()), "spread": risk.build_spread([spread()])}
    assert risk.publish(conn, documents) == {"risk": True, "spread": True}
    assert risk.publish(conn, documents) == {"risk": False, "spread": False}
    first = api.get("/v1/risk")
    assert first.json()["times"][0] == "2025-01-07T08:00:00Z"
    for known in (first.headers["etag"], "W/" + first.headers["etag"]):
        again = api.get("/v1/risk", headers={"If-None-Match": known})
        assert (again.status_code, again.content) == (304, b"")
    changed = weather()
    changed["rh"]["values"][0][0] = 9.0
    risk.publish(conn, {"risk": risk.build_grid(SQUARES, changed)})
    assert api.get("/v1/risk", headers={"If-None-Match": first.headers["etag"]}).status_code == 200


def test_the_schema_describes_both_documents(api):
    paths = api.get("/openapi.json").json()["paths"]
    for path in ("/v1/risk", "/v1/spread", "/v1/checks"):
        assert "$ref" in paths[path]["get"]["responses"]["200"]["content"]["application/json"]["schema"]


def test_import_reads_a_server_and_asks_only_for_fires_with_a_start(conn, save, tmp_path, monkeypatch):
    from conftest import calfire
    from fireledger import load, merge
    save("calfire-2025", [calfire(started="2025-01-07T08:10:00Z"), calfire("c2", "Later Fire", "2025-03-01T00:00:00Z")])
    load.load_all(conn, tmp_path), merge.merge(conn)
    asked = []

    class Answer:
        def __init__(self, body): self.body, self.status_code = body, 200
        def raise_for_status(self): pass
        def json(self): return self.body

    def get(self, url, timeout):
        path = url.removeprefix("http://fr")
        if path.startswith("/scorecard/"):
            return Answer(checks()[path.split("/")[2]])
        if path.startswith("/wui/"):
            return Answer({"values": checks()["town"]})
        if path.startswith("/predictions/"):
            return Answer({"n_dates": 75} if path.endswith("models") else checks()["tests"][0])
        if path.startswith("/hourly?"):
            return Answer(weather()[path.split("=")[1]])
        if path.startswith("/hourly/cells/"):
            return Answer({"wind_from_deg": [float(path[-1]), None]})
        return Answer(SQUARES)

    def post(self, url, json, timeout):
        asked.append(json)
        return Answer(spread()["answer"])

    monkeypatch.setattr("requests.Session.get", get)
    monkeypatch.setattr("requests.Session.post", post)
    import json
    _, hourly, runs, proof = map(json.loads, risk.download("http://fr", conn))
    assert hourly["wind_from_deg"] == [[1.0, 2.0], [None, None]]  # hour first, then point
    assert [r["name"] for r in runs] == ["Ridge Fire"]
    assert risk.build_checks(proof, [1, 2]).days == 75
    assert (asked[0]["lon"], asked[0]["lat"], asked[0]["hours"]) == (-118.5, 34.1, 1)
