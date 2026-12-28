import json

import pytest
from conftest import air, calfire, dins, frap, square, wfigs

from fireledger import fetch, load, match, merge


def fires(conn):
    return conn.execute("SELECT id, name, acres, needs_review, damage, deleted, seq FROM fire ORDER BY name, id").fetchall()


def run(conn, root):
    load.load_all(conn, root)
    return merge.merge(conn)


def test_saving_the_same_download_twice_keeps_one_copy(save, tmp_path):
    assert save("calfire-2025", [calfire()])
    assert save("calfire-2025", [calfire()]) is None
    assert len(fetch.snapshots("calfire-2025", tmp_path)) == 1


def test_a_download_without_a_manifest_is_ignored(save, tmp_path):
    folder = save("calfire-2025", [calfire()])
    (folder / "manifest.json").unlink()
    assert fetch.snapshots("calfire-2025", tmp_path) == []


def test_a_changed_raw_file_is_refused(conn, save, tmp_path):
    folder = save("calfire-2025", [calfire()])
    (folder / "page-000.json").write_text(json.dumps([calfire(acres=5.0)]))
    with pytest.raises(RuntimeError, match="changed after it was downloaded"):
        load.load_all(conn, tmp_path)


def test_three_sources_become_one_fire_and_the_losers_are_kept(conn, save, tmp_path):
    save("calfire-2025", [calfire()])
    save("wfigs-2025", [wfigs()])
    save("frap-2025", [frap()])
    save("dins-2025", [dins("d1"), dins("d2"), dins("d3", "No Damage")])
    run(conn, tmp_path)
    [(fire_id, name, acres, review, damage, *_)] = fires(conn)
    assert (name, acres, review) == ("Ridge Fire", 102.0, False)
    assert damage == {"checked": True, "buildings": {"Destroyed (>50%)": 2, "No Damage": 1}}
    facts = conn.execute("""SELECT s.source, x.value, x.chosen FROM fire_fact x JOIN source_record s ON s.id = x.record_id
                            WHERE x.field = 'acres' ORDER BY 1""").fetchall()
    assert facts == [("calfire", "100.0", False), ("frap", "102.0", True), ("wfigs", "101.0", False)]


def test_running_again_changes_nothing(conn, save, tmp_path):
    save("calfire-2025", [calfire()])
    save("wfigs-2025", [wfigs()])
    run(conn, tmp_path)
    before = fires(conn), conn.execute("SELECT count(*) FROM source_record").fetchone()
    assert run(conn, tmp_path)["written"] == 0
    assert (fires(conn), conn.execute("SELECT count(*) FROM source_record").fetchone()) == before


def test_no_inspection_is_unknown_not_zero(conn, save, tmp_path):
    save("calfire-2025", [calfire(acres=0.0)])
    run(conn, tmp_path)
    [(_, _, acres, _, damage, *_)] = fires(conn)
    assert acres is None and damage == {"checked": False}


def test_doubtful_pair_stays_two_fires_and_both_are_marked(conn, save, tmp_path):
    save("calfire-2025", [calfire(name="Ridge Fire")])
    save("wfigs-2025", [wfigs(name="RIDGE 2")])
    run(conn, tmp_path)
    assert [(f[1], f[3]) for f in fires(conn)] == [("RIDGE 2", True), ("Ridge Fire", True)]


def test_a_person_can_settle_it(conn, save, tmp_path, monkeypatch):
    save("calfire-2025", [calfire(name="Ridge Fire")])
    save("wfigs-2025", [wfigs(name="RIDGE 2")])
    key = ("calfire", "c1", "wfigs", "00000001-aaaa-4aaa-8aaa-000000000000")
    monkeypatch.setattr(match, "human_decisions", lambda: {key: ("same", "decided by R on 2026-12-27: same place")})
    run(conn, tmp_path)
    assert [(f[1], f[3]) for f in fires(conn)] == [("Ridge Fire", False)]


def test_two_records_of_one_source_never_share_a_fire(conn, save, tmp_path):
    save("calfire-2025", [calfire("c1"), calfire("c2", lon=-118.49)])
    save("wfigs-2025", [wfigs()])
    run(conn, tmp_path)
    assert len(fires(conn)) == 2 and all(f[3] for f in fires(conn))


def test_a_removed_record_becomes_a_tombstone_and_can_return(conn, save, tmp_path):
    save("calfire-2025", [calfire("c1"), calfire("c2", name="Canyon Fire", lon=-119.5)])
    run(conn, tmp_path)
    first = {f[1]: f for f in fires(conn)}
    save("calfire-2025", [calfire("c1")])
    assert run(conn, tmp_path)["removed"] == 1
    second = {f[1]: f for f in fires(conn)}
    assert second["Canyon Fire"][5] and second["Canyon Fire"][6] > first["Canyon Fire"][6]
    assert second["Ridge Fire"] == first["Ridge Fire"]
    save("calfire-2025", [calfire("c1"), calfire("c2", name="Canyon Fire", lon=-119.5)])
    run(conn, tmp_path)
    third = {f[1]: f for f in fires(conn)}
    assert third["Canyon Fire"][0] == first["Canyon Fire"][0] and not third["Canyon Fire"][5]


def test_a_fire_keeps_its_id_when_a_better_source_arrives(conn, save, tmp_path):
    save("wfigs-2025", [wfigs()])
    run(conn, tmp_path)
    [before] = fires(conn)
    save("calfire-2025", [calfire()])
    run(conn, tmp_path)
    [after] = fires(conn)
    assert before[0] == after[0] and after[1] == "Ridge Fire"


def test_misspelled_flight_joins_and_a_broken_outline_is_repaired(conn, save, tmp_path):
    bow = {"type": "Polygon", "coordinates": [[[-118.5, 34.1], [-118.48, 34.12], [-118.48, 34.1], [-118.5, 34.12], [-118.5, 34.1]]]}
    save("wfigs-2025", [wfigs(geometry=bow)])
    save("air-2026", [air("a1", "2025-01-08T06:00:00+00:00", 40.0), air("a2", "2025-01-08T09:00:00+00:00", 90.0)])
    run(conn, tmp_path)
    assert len(fires(conn)) == 1
    assert conn.execute("SELECT count(*) FROM fire_member WHERE source = 'air'").fetchone() == (2,)
    assert conn.execute("SELECT geom_repaired FROM source_record WHERE source = 'wfigs'").fetchone() == (True,)


def test_files_of_another_importer_are_left_alone(conn, save, tmp_path):
    save("calfire-2025", [calfire()])
    (tmp_path / "firerisk" / "x").mkdir(parents=True)
    (tmp_path / "firerisk" / "x" / "manifest.json").write_text("{}")
    assert [r["dataset"] for r in load.load_all(conn, tmp_path)] == ["calfire-2025"]
