import csv

import pytest
from fastapi.testclient import TestClient

from conftest import air, calfire, frap, wfigs
from fireledger import load, match, merge, review, sample

REAL = match.human_decisions  # conftest replaces it, so that tests never read real answers
HEAD = ",".join(review.DECISION) + "\n"
DOUBT = {"a_source": "calfire", "a_key": "c1", "b_source": "frap", "b_key": "f1"}


@pytest.fixture
def files(tmp_path):
    folder = tmp_path / "answers"
    folder.mkdir()
    (folder / "d.csv").write_text(HEAD)
    with (folder / "l.csv").open("w", newline="") as f:
        w = csv.DictWriter(f, sample.COLUMNS)
        w.writeheader()
        w.writerow({**DOUBT, "stratum": "review", "stratum_size": 5, "label": "same", "draft": "same", "labelled_by": "Claude",
                    "record_a": "x", "record_b": "y", "km": "0.0", "days": "0"})
    return folder / "d.csv", folder / "l.csv"


@pytest.fixture
def page(database, conn, files):
    return TestClient(review.create_app(database, *files), base_url="http://127.0.0.1")


def build(conn, save, tmp_path, **rows):
    for source, r in rows.items():
        dataset = f"{source}-2026" if source == "air" else f"{source}-2025"
        load.load_snapshot(conn, save(dataset, r))
    return merge.merge(conn)


def test_an_answer_reaches_the_next_merge(page, conn, save, tmp_path, files, monkeypatch):
    first = build(conn, save, tmp_path, calfire=[calfire(name="Ridge Fire")], frap=[frap(name="RIDGE 2")])
    assert first["fires"] == 2
    [pair] = page.get("/api/decisions").json()
    assert pair["answer"] is None and "similar name" in pair["reason"]
    assert page.post("/api/decisions", json={**DOUBT, "verdict": "same", "who": "R", "why": "one, \"quoted\" reason"}).status_code == 200
    decisions = REAL(files[0])
    monkeypatch.setattr(match, "human_decisions", lambda: decisions)
    assert merge.merge(conn)["fires"] == 1
    [pair] = page.get("/api/decisions").json()  # still listed, so it can be taken back
    assert (pair["answer"], pair["who"], pair["why"]) == ("same", "R", 'one, "quoted" reason')
    page.post("/api/decisions", json={**DOUBT, "verdict": None, "who": "R"})
    assert files[0].read_text().splitlines() == [HEAD.strip()]


def test_the_draft_label_is_hidden_until_answered(page, files):
    [pair] = page.get("/api/labels").json()
    assert "same" not in str(pair) and pair["draft"] is None
    assert page.post("/api/labels", json={**DOUBT, "verdict": "separate", "who": "R"}).json() == {"answer": "separate", "draft": "same"}
    [row] = review.read(files[1])
    assert (row["label"], row["confirmed_by"], row["draft"]) == ("separate", "R", "same")
    page.post("/api/labels", json={**DOUBT, "verdict": None, "who": "R"})
    [row] = review.read(files[1])
    assert (row["label"], row["confirmed_by"]) == ("same", "")


def test_other_web_pages_cannot_write(page, files):
    good = '{"a_source":"calfire","a_key":"c1","b_source":"frap","b_key":"f1","verdict":"same","who":"R"}'
    assert page.post("/api/decisions", content=good, headers={"content-type": "text/plain"}).status_code in (415, 422)
    assert page.post("/api/decisions", content=good, headers={"content-type": "application/json", "host": "evil.test"}).status_code == 400
    assert page.post("/api/decisions", json={**DOUBT, "verdict": "same", "who": " "}).status_code == 422
    assert files[0].read_text() == HEAD


def test_records_for_the_map(page, conn, save, tmp_path):
    build(conn, save, tmp_path, calfire=[calfire()], frap=[frap()])
    a = page.get("/api/record", params={"source": "calfire", "key": "c1"}).json()
    assert a["started"] == "2025-01-07 18:18" and a["geometry"]["type"] == "Point"
    assert page.get("/api/record", params={"source": "frap", "key": "no"}).status_code == 404
    assert page.get("/").status_code == 200 and page.get("/web/review.js").status_code == 200


def says(monkeypatch, **answers):
    """a_key='c1', b=('frap', 'f1') -> verdict"""
    monkeypatch.setattr(match, "human_decisions", lambda: {k: (v, "decided by R on 2026-12-27: same name but no") for k, v in answers["pairs"].items()})


def test_separate_holds_even_when_a_third_record_matches_both(conn, save, tmp_path, monkeypatch):
    rows = dict(calfire=[calfire()], frap=[frap()], wfigs=[wfigs()])
    assert build(conn, save, tmp_path, **rows)["fires"] == 1
    says(monkeypatch, pairs={("calfire", "c1", "frap", "f1"): "separate"})
    assert merge.merge(conn)["fires"] == 2
    together = conn.execute("SELECT count(DISTINCT fire_id) FROM fire_member WHERE source IN ('calfire', 'frap')").fetchone()[0]
    assert together == 2


def test_a_person_places_a_flight_that_fits_two_fires(conn, save, tmp_path, monkeypatch):
    result = build(conn, save, tmp_path, calfire=[calfire("c1"), calfire("c2")], air=[air("x", "2025-01-08T06:00:00+00:00", 40.0, mission="CA-LAC-RIDGE-N42Z")])
    assert result["unplaced air"] == 1
    says(monkeypatch, pairs={("calfire", "c2", "air", "x"): "same"})
    merge.merge(conn)
    owner = conn.execute("""SELECT c.source_key FROM fire_member m JOIN fire_member c ON c.fire_id = m.fire_id AND c.source = 'calfire'
                            WHERE m.source = 'air'""").fetchall()
    assert owner == [("c2",)]


def test_a_decision_about_a_vanished_record_is_reported(conn, save, tmp_path, monkeypatch):
    says(monkeypatch, pairs={("calfire", "gone", "frap", "gone"): "same"})
    assert build(conn, save, tmp_path, calfire=[calfire()])["decisions without a pair"] == 1
