"""A simulated phone: SQLite storage, an outbox, and the same sync steps a real app would take."""
import json
import sqlite3
from datetime import datetime, timezone
from uuid import uuid4

import requests

TABLES = """
CREATE TABLE IF NOT EXISTS meta (one INTEGER PRIMARY KEY CHECK (one = 1), cursor TEXT);
CREATE TABLE IF NOT EXISTS item (kind TEXT, id TEXT, version INTEGER, body TEXT, PRIMARY KEY (kind, id));
CREATE TABLE IF NOT EXISTS outbox (
    n INTEGER PRIMARY KEY AUTOINCREMENT, op_id TEXT UNIQUE, body TEXT, attempts INTEGER DEFAULT 0,
    state TEXT DEFAULT 'waiting',   -- waiting, then sent, conflict or rejected. Never deleted, so nothing vanishes.
    answer TEXT);
INSERT OR IGNORE INTO meta VALUES (1, NULL);
"""


class NoSignal(Exception):
    """The request failed and the phone cannot know whether the server did the work."""


class Phone:
    def __init__(self, path: str, server: str, name: str, bbox: str):
        self.server, self.name, self.bbox = server, name, bbox
        self.db = sqlite3.connect(path, isolation_level=None)
        self.db.executescript(TABLES)
        self.http = requests.Session()

    # ---------- works with no signal ----------
    def _queue(self, **op) -> dict:
        op = {"op_id": str(uuid4()), "device_time": datetime.now(timezone.utc).isoformat(), **op}
        self.db.execute("INSERT INTO outbox (op_id, body) VALUES (?, ?)", (op["op_id"], json.dumps(op)))
        return op

    def create(self, note: str, lon: float, lat: float) -> dict:
        return self._queue(type="create", report_id=str(uuid4()), note=note, lon=lon, lat=lat)

    def edit(self, report_id: str, base_version: int, note: str) -> dict:
        return self._queue(type="edit", report_id=report_id, base_version=base_version, note=note, status="open")

    def delete(self, report_id: str, base_version: int) -> dict:
        return self._queue(type="delete", report_id=report_id, base_version=base_version)

    def reports(self) -> dict[str, int]:
        return dict(self.db.execute("SELECT id, version FROM item WHERE kind = 'report'"))

    def waiting(self) -> int:
        return self.db.execute("SELECT count(*) FROM outbox WHERE state = 'waiting'").fetchone()[0]

    # ---------- needs signal ----------
    def _call(self, method: str, path: str, **kw) -> requests.Response:
        try:
            r = self.http.request(method, self.server + path, timeout=10, **kw)
        except requests.RequestException as e:
            raise NoSignal(str(e)) from None
        if r.status_code >= 500:
            raise NoSignal(f"server error {r.status_code}")
        return r

    def push(self, shuffle=None, size: int = 20) -> None:
        """Send waiting actions. Without an answer they stay waiting and go again, with the same ids."""
        rows = self.db.execute("SELECT op_id, body FROM outbox WHERE state = 'waiting' ORDER BY n LIMIT ?", (size,)).fetchall()
        if not rows:
            return
        if shuffle:
            shuffle(rows)
        self.db.executemany("UPDATE outbox SET attempts = attempts + 1 WHERE op_id = ?", [(i,) for i, _ in rows])
        r = self._call("POST", "/v1/ops", json={"device_id": self.name, "ops": [json.loads(b) for _, b in rows]})
        r.raise_for_status()
        for a in r.json()["results"]:
            state = {"applied": "sent", "conflict": "conflict", "rejected": "rejected"}.get(a["result"])
            if state:
                self.db.execute("UPDATE outbox SET state = ?, answer = ? WHERE op_id = ?", (state, json.dumps(a), a["op_id"]))

    def pull(self, limit: int = 200) -> None:
        more = True
        while more:
            cursor = self.db.execute("SELECT cursor FROM meta").fetchone()[0]
            r = self._call("GET", "/v1/changes", params={"bbox": self.bbox, "limit": limit, "cursor": cursor})
            if r.status_code == 410:  # the bookmark is no longer valid: forget what was pulled, keep the outbox
                self.db.executescript("BEGIN; DELETE FROM item; UPDATE meta SET cursor = NULL; COMMIT")
                continue
            r.raise_for_status()
            page = r.json()
            # Data and bookmark move together. A crash between them would skip or repeat a page.
            self.db.execute("BEGIN IMMEDIATE")
            for kind in ("fire", "report"):
                for i in page[kind + "s"]:
                    self.db.execute("INSERT OR REPLACE INTO item VALUES (?, ?, ?, ?)",
                                    (kind, i["id"], i.get("version"), json.dumps(i)))
            for i in page["removed"]:
                self.db.execute("DELETE FROM item WHERE kind = ? AND id = ?", (i["kind"], i["id"]))
            self.db.execute("UPDATE meta SET cursor = ?", (page["cursor"],))
            self.db.execute("COMMIT")
            more = page["more"]
