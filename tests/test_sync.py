import threading
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient

from fireledger import db, sync
from fireledger.api import create_app

HERE, ELSEWHERE = "-119,34,-118,35", "-122,37,-121,38"
BOX = (-119.0, 34.0, -118.0, 35.0)


@pytest.fixture
def api(conn, database):
    with TestClient(create_app(database)) as client:
        yield client


def create(note="smoke", **kw):
    return {"type": "create", "op_id": str(uuid4()), "report_id": str(uuid4()), "note": note, "lon": -118.5, "lat": 34.1,
            "device_time": "2026-12-27T10:00:00Z"} | kw


def edit(report_id, base, note, **kw):
    return {"type": "edit", "op_id": str(uuid4()), "report_id": report_id, "base_version": base, "note": note,
            "status": "open", "device_time": "2026-12-27T10:05:00Z"} | kw


def push(api, *ops, device="phone-1"):
    r = api.post("/v1/ops", json={"device_id": device, "ops": list(ops)})
    assert r.status_code == 200, r.text
    return r.json()["results"]


def pull(api, cursor=None, bbox=HERE, limit=200):
    r = api.get("/v1/changes", params={"bbox": bbox, "limit": limit} | ({"cursor": cursor} if cursor else {}))
    assert r.status_code == 200, r.text
    return r.json()


def add_fire(conn, name="Ridge", lon=-118.5, lat=34.1):
    fire_id = uuid4()
    conn.execute("""INSERT INTO fire (id, name, damage, satellite, needs_review, geom)
                    VALUES (%s, %s, '{}', '{}', false, ST_SetSRID(ST_MakePoint(%s, %s), 4326))""", (fire_id, name, lon, lat))
    return fire_id


def test_a_resend_gets_the_same_answer_and_makes_no_second_report(api, conn):
    op = create()
    assert push(api, op) == push(api, op) == push(api, op)
    assert conn.execute("SELECT count(*) FROM report").fetchone() == (1,)


def test_the_same_action_sent_twice_at_once_is_stored_once(api, conn, database):
    op, out = create(), []

    def send():
        with db.connect(database) as c:
            out.append(sync.apply_op(c, "phone-1", op))
    threads = [threading.Thread(target=send) for _ in range(8)]
    [t.start() for t in threads], [t.join() for t in threads]
    assert len(out) == 8 and all(o == out[0] for o in out) and out[0]["result"] == "applied"
    assert conn.execute("SELECT count(*) FROM report").fetchone() == (1,)


def test_an_op_id_cannot_be_reused_for_other_text(api):
    op = create()
    push(api, op)
    assert push(api, op | {"note": "other"})[0]["result"] == "rejected"


def test_second_editor_gets_a_conflict_and_both_texts_are_kept(api, conn):
    made = create()
    push(api, made)
    first, second = edit(made["report_id"], 1, "from A"), edit(made["report_id"], 1, "from B")
    assert push(api, first)[0]["version"] == 2
    [answer] = push(api, second, device="phone-2")
    assert answer["result"] == "conflict" and answer["current"]["note"] == "from A"
    assert conn.execute("SELECT note FROM report").fetchone() == ("from A",)
    assert conn.execute("SELECT body->>'note' FROM applied_op WHERE op_id = %s", (second["op_id"],)).fetchone() == ("from B",)
    assert push(api, edit(made["report_id"], 2, "B again"), device="phone-2")[0]["version"] == 3


def test_actions_out_of_order_wait_for_the_earlier_one(api):
    made = create()
    one, two = edit(made["report_id"], 1, "one"), edit(made["report_id"], 2, "two")
    assert push(api, two, one)[0]["result"] == "retry"
    assert [r["result"] for r in push(api, made, two, one, two)] == ["applied", "retry", "applied", "applied"]


def test_editing_a_deleted_report_is_a_conflict(api):
    made = create()
    push(api, made, {"type": "delete", "op_id": str(uuid4()), "report_id": made["report_id"], "base_version": 1,
                     "device_time": "2026-12-27T10:06:00Z"})
    assert push(api, edit(made["report_id"], 1, "late"))[0]["result"] == "conflict"


@pytest.mark.parametrize("bad", [
    {"lat": 340}, {"lon": None}, {"note": ""}, {"note": "a\x00b"}, {"type": "explode"}, {"type": []}, {"op_id": "x"},
    {"device_time": "2026-12-27T10:00:00"}, {"extra": 1}])
def test_one_bad_action_does_not_block_the_next(api, bad):
    results = push(api, create() | bad, create())
    assert [r["result"] for r in results] == ["rejected", "applied"]


def test_pull_returns_only_the_area_and_only_what_is_new(api, conn):
    add_fire(conn)
    add_fire(conn, "Far", -121.5, 37.5)
    first = pull(api)
    assert [i["name"] for i in first["items"]] == ["Ridge"]
    assert pull(api, first["cursor"])["items"] == []
    push(api, create("new"))
    assert [i["note"] for i in pull(api, first["cursor"])["items"]] == ["new"]
    assert [i["name"] for i in pull(api, bbox=ELSEWHERE)["items"]] == ["Far"]


def test_small_pages_add_up_to_everything(api, conn):
    ids = {str(add_fire(conn, f"F{i}")) for i in range(7)}
    got, cursor, more = [], None, True
    while more:
        page = pull(api, cursor, limit=3)
        got += [i["id"] for i in page["items"]]
        cursor, more = page["cursor"], page["more"]
    assert len(got) == 7 and set(got) == ids


def test_deleted_and_moved_away_rows_are_removed_from_the_phone(api, conn):
    gone, moved = add_fire(conn, "Gone"), add_fire(conn, "Moved")
    cursor = pull(api)["cursor"]
    conn.execute("UPDATE fire SET deleted = true WHERE id = %s", (gone,))
    conn.execute("UPDATE fire SET geom = ST_SetSRID(ST_MakePoint(-121.5, 37.5), 4326) WHERE id = %s", (moved,))
    conn.execute("UPDATE fire SET geom = ST_SetSRID(ST_MakePoint(-121.6, 37.6), 4326) WHERE id = %s", (moved,))
    assert {(i["id"], i["action"]) for i in pull(api, cursor)["items"]} == {(str(gone), "remove"), (str(moved), "remove")}
    assert pull(api)["items"] == []


def test_a_cursor_for_another_area_or_database_is_refused(api, conn):
    cursor = pull(api)["cursor"]
    for wrong, bbox in ((cursor, ELSEWHERE), ("0" * 32 + cursor[32:], HERE), ("junk", HERE)):
        assert api.get("/v1/changes", params={"bbox": bbox, "cursor": wrong}).status_code == 410


@pytest.mark.parametrize("bbox", ["1,2,3", "a,b,c,d", "10,0,-10,5", "nan,0,1,1", "0,0,0,0", "-200,0,1,1"])
def test_bad_area_is_refused(api, bbox):
    assert api.get("/v1/changes", params={"bbox": bbox}).status_code == 422


# ---------- the change that commits late ----------
def _late_commit(conn, database):
    """A takes its number first but commits last. Returns what a phone ends up with after B, then after A."""
    a = db.connect(database)
    a.execute("BEGIN")
    add_fire(a, "A")
    b = threading.Thread(target=lambda: _add(database, "B"))
    b.start()
    b.join(timeout=1)
    b_waited = b.is_alive()
    first = sync.changes(conn, BOX, None, 100)
    a.execute("COMMIT")
    a.close()
    b.join()
    second = sync.changes(conn, BOX, first["cursor"], 100)
    return b_waited, sorted(i["name"] for i in first["items"] + second["items"])


def _add(database, name):
    with db.connect(database) as c:
        add_fire(c, name)


def test_a_late_commit_is_never_skipped(conn, database):
    assert _late_commit(conn, database) == (True, ["A", "B"])


def test_without_the_lock_the_phone_would_lose_a_change(conn, database):
    """The control: the same story with the lock taken out really does lose A."""
    source = conn.execute("SELECT pg_get_functiondef('stamp_change'::regproc)").fetchone()[0]
    try:
        conn.execute(source.replace("PERFORM pg_advisory_xact_lock(7011);", ""))
        assert _late_commit(conn, database) == (False, ["B"])
    finally:
        conn.execute(source)


def test_fire_detail_shows_who_said_what(api, conn, save, tmp_path):
    from conftest import calfire, frap, wfigs
    from fireledger import load, merge
    save("calfire-2025", [calfire()]), save("wfigs-2025", [wfigs()]), save("frap-2025", [frap()])
    load.load_all(conn, tmp_path), merge.merge(conn)
    [fire] = pull(api)["items"]
    detail = api.get(f"/v1/fires/{fire['id']}").json()
    acres = [(f["source"], f["value"], f["chosen"]) for f in detail["facts"] if f["field"] == "acres"]
    assert acres == [("frap", "102.0", True), ("calfire", "100.0", False), ("wfigs", "101.0", False)]
    assert all(f["fetched_at"] and f["url"] for f in detail["facts"])
    assert api.get(f"/v1/fires/{uuid4()}").status_code == 404
