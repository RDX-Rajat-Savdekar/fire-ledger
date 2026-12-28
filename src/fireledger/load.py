"""Load saved snapshots into source_record. Running it again adds nothing."""
import hashlib
import json
from pathlib import Path

import psycopg
from psycopg.types.json import Jsonb

from fireledger import adapters, db, fetch

# Renumbered or re-exported by the publisher without the record changing.
VOLATILE = {"OBJECTID"}


def content_hash(row: adapters.Row) -> str:
    attrs = {k: v for k, v in row.original.items() if k not in VOLATILE and not (row.source == "wfigs" and k == "GlobalID")}
    return hashlib.sha256(json.dumps([attrs, row.geometry], sort_keys=True).encode()).hexdigest()


def load_snapshot(conn: psycopg.Connection, folder: Path) -> dict:
    """One snapshot is one transaction, and it is the full truth of its dataset at that time."""
    manifest = json.loads((folder / "manifest.json").read_text())
    dataset, source = manifest["dataset"], manifest["dataset"].split("-")[0]
    origin = manifest.get("origin", [{}] * len(manifest["files"]))
    good, bad = {}, {}
    with conn.transaction():
        for file, came_from in zip(manifest["files"], origin):
            path = folder / file["name"]
            body = path.read_bytes()
            if hashlib.sha256(body).hexdigest() != file["sha256"]:
                raise RuntimeError(f"{path} changed after it was downloaded")
            stored = f"{dataset}/{folder.name}/{file['name']}"
            file_id = conn.execute(
                """INSERT INTO raw_file (source, path, url, fetched_at, sha256) VALUES (%s, %s, %s, %s, %s)
                   ON CONFLICT (path) DO UPDATE SET path = EXCLUDED.path RETURNING id""",
                (source, stored, came_from.get("url", manifest["url"]),
                 came_from.get("fetched_at", manifest["fetched_at"]), file["sha256"])).fetchone()[0]
            for row in adapters.read(dataset, body):
                (bad if row.problem else good)[row.key] = (file_id, row)

        conn.execute("""CREATE TEMP TABLE incoming (LIKE source_record INCLUDING DEFAULTS) ON COMMIT DROP;
                        ALTER TABLE incoming DROP COLUMN id, DROP COLUMN geom, DROP COLUMN geom_repaired,
                                             DROP COLUMN is_current, ADD COLUMN geojson text""")
        cols = ("source, source_key, content_hash, raw_file_id, name, started_at, started_on, acres, incident_id,"
                " irwin_id, county, reported_at, method, original")
        with conn.cursor().copy(f"COPY incoming ({cols}, dataset, geojson) FROM STDIN") as copy:
            for file_id, r in good.values():
                copy.write_row((r.source, r.key, content_hash(r), file_id, r.name, r.started_at, r.started_on, r.acres,
                                r.incident_id, r.irwin_id, r.county, r.reported_at, r.method, Jsonb(r.original),
                                dataset, json.dumps(r.geometry) if r.geometry else None))
        added = conn.execute(f"""
            INSERT INTO source_record ({cols}, dataset, geom, geom_repaired, is_current)
            SELECT {cols}, dataset, ST_MakeValid(g), NOT ST_IsValid(g), false
            FROM incoming, LATERAL (SELECT ST_SetSRID(ST_GeomFromGeoJSON(geojson), 4326) AS g) x
            ON CONFLICT (source, source_key, content_hash) DO UPDATE SET  -- same evidence, perhaps a better adapter
                (name, started_at, started_on, acres, incident_id, irwin_id, county, reported_at, method) =
                (EXCLUDED.name, EXCLUDED.started_at, EXCLUDED.started_on, EXCLUDED.acres, EXCLUDED.incident_id,
                 EXCLUDED.irwin_id, EXCLUDED.county, EXCLUDED.reported_at, EXCLUDED.method)
            RETURNING (xmax = 0) AS is_new""").fetchall()
        # Current = in this snapshot. A record the publisher removed stays stored but stops counting.
        retired = conn.execute("""
            UPDATE source_record s SET is_current = false
            WHERE s.dataset = %s AND s.is_current AND NOT EXISTS (
                SELECT FROM incoming i WHERE (i.source, i.source_key, i.content_hash) =
                                             (s.source, s.source_key, s.content_hash))""", (dataset,)).rowcount
        conn.execute("""
            UPDATE source_record s SET is_current = true FROM incoming i
            WHERE NOT s.is_current AND (i.source, i.source_key, i.content_hash) =
                                       (s.source, s.source_key, s.content_hash)""")
        for file_id, r in bad.values():
            conn.execute("INSERT INTO quarantine VALUES (%s, %s, %s, %s) ON CONFLICT DO NOTHING",
                         (file_id, r.key, r.problem, Jsonb(r.original)))
    return {"dataset": dataset, "rows": len(good), "added": sum(new for (new,) in added), "retired": retired, "quarantined": len(bad)}


def load_all(conn: psycopg.Connection, root: Path = fetch.RAW) -> list[dict]:
    out = []
    for dataset in sorted(p.name for p in root.iterdir() if p.is_dir()):
        if dataset.split("-")[0] not in adapters.ADAPTERS:  # raw files another importer reads
            print(f"{dataset}: not a fire record source, left alone")
            continue
        done = {r[0] for r in conn.execute("SELECT split_part(path, '/', 2) FROM raw_file WHERE path LIKE %s",
                                           (dataset + "/%",))}
        folders = fetch.snapshots(dataset, root)
        # Older snapshots already loaded are skipped, so history is never replayed over newer truth.
        for folder in [f for f in folders if f.name not in done] or folders[-1:]:
            out.append(load_snapshot(conn, folder))
    return out


def main() -> None:
    with db.connect() as conn:
        db.create_schema(conn)
        for r in load_all(conn):
            print("{dataset}: {rows} rows, {added} added, {retired} retired, {quarantined} quarantined".format(**r))


if __name__ == "__main__":
    main()
