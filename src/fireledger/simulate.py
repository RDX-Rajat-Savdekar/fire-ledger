"""Many phones, a bad network and a server that gets killed. Then check that nothing was lost or stored twice.

    uv run python -m fireledger.simulate --phones 12 --actions 60 --seed 1

Uses its own database, dropped at the end. Real processes and real sockets, no mocks:
phones -> a proxy that cuts connections -> uvicorn (killed with SIGKILL while phones are talking) -> PostGIS.
"""
import argparse
import json
import os
import random
import socket
import subprocess
import sys
import tempfile
import threading
import time
from collections import Counter
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from uuid import uuid4

import requests

from fireledger import db
from fireledger.phone import NoSignal, Phone

NAME = f"fireledger_sim_{os.getpid()}"  # runs side by side do not touch each other
SIM_URL = db.URL.rsplit("/", 1)[0] + "/" + NAME
AREAS = ("-119.0,33.5,-118.0,34.5", "-118.5,33.5,-117.5,34.5")  # two overlapping map areas


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Server:
    def __init__(self):
        self.port, self.process, self.kills = free_port(), None, 0

    def start(self):
        code = f"import uvicorn; from fireledger.api import create_app; uvicorn.run(create_app({SIM_URL!r}), port={self.port}, log_level='critical')"
        self.process = subprocess.Popen([sys.executable, "-c", code])
        for _ in range(200):
            try:
                if requests.get(f"http://127.0.0.1:{self.port}/health", timeout=1).ok:
                    return
            except requests.RequestException:
                time.sleep(0.05)
        raise RuntimeError("server did not start")

    def kill(self):
        self.process.kill()  # SIGKILL: no clean-up, like a power cut
        self.process.wait()
        self.kills += 1


def bad_network(server: Server, seed: int, faults: Counter, on: threading.Event) -> ThreadingHTTPServer:
    rng, lock = random.Random(seed), threading.Lock()

    class Proxy(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *a):
            pass

        def _forward(self, body):
            url = f"http://127.0.0.1:{server.port}{self.path}"
            return requests.request(self.command, url, data=body, headers={"Content-Type": "application/json"}, timeout=10)

        def _cut(self):
            self.close_connection = True
            self.connection.shutdown(socket.SHUT_RDWR)

        def handle_any(self):
            body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
            with lock:
                roll = rng.random() if on.is_set() else 1.0
            kind = ("cut before the server" if roll < 0.15 else "cut after the server committed" if roll < 0.30
                    else "delivered twice" if roll < 0.40 else None)
            try:
                if kind == "cut before the server":
                    self._count(kind)
                    return self._cut()
                answer = self._forward(body)
                if kind == "delivered twice":
                    self._count(kind)
                    answer = self._forward(body)
                if kind == "cut after the server committed":  # the answer is complete here, so the work is done
                    self._count(kind + (" (push)" if self.command == "POST" else " (pull)"))
                    return self._cut()
            except requests.RequestException:
                self._count("server was down")
                return self._cut()
            self.send_response(answer.status_code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(answer.content)))
            self.end_headers()
            self.wfile.write(answer.content)

        def _count(self, kind):
            with lock:
                faults[kind] += 1

        do_GET = do_POST = handle_any

    class Quiet(ThreadingHTTPServer):
        daemon_threads = True

        def handle_error(self, *a):  # the phone hung up; expected here
            pass

    proxy = Quiet(("127.0.0.1", 0), Proxy)
    threading.Thread(target=proxy.serve_forever, daemon=True).start()
    return proxy


def use_phone(path: str, url: str, name: str, bbox: str, actions: int, seed: int, crashes: Counter) -> None:
    """One person's day: write reports, change ones they can see, sync now and then, lose the app sometimes."""
    rng = random.Random(seed)
    phone = Phone(path, url, name, bbox)
    w, s, e, n = map(float, bbox.split(","))
    mine = {}  # report -> version expected once the outbox is through
    for i in range(actions):
        seen = {k: v for k, v in phone.reports().items() if k not in mine}
        roll = rng.random()
        if roll < 0.45 or not (mine or seen):
            op = phone.create(f"{name} report {i}", rng.uniform(w, e), rng.uniform(s, n))
            mine[op["report_id"]] = 1
        elif roll < 0.65 and mine:  # edit again before the first action was even sent
            r = rng.choice(sorted(mine))
            phone.edit(r, mine[r], f"{name} edit {i}")
            mine[r] += 1
        elif seen:  # someone else's report: this is where conflicts come from
            r = rng.choice(sorted(seen))
            if rng.random() < 0.85:
                phone.edit(r, seen[r], f"{name} edit {i}")
            else:
                phone.delete(r, seen[r])
        if rng.random() < 0.5:
            try:
                phone.push(shuffle=rng.shuffle)
                phone.pull(limit=rng.choice((3, 20, 200)))
            except NoSignal:
                pass
            mine = {}  # after a sync the phone goes by what the server says
        if rng.random() < 0.05:  # the app is killed and opened again
            phone.db.close()
            phone = Phone(path, url, name, bbox)
            crashes["phone app restarted"] += 1
        time.sleep(rng.uniform(0, 0.03))
    phone.db.close()


def update_fires(stop: threading.Event, seed: int, done: Counter) -> None:
    """The pipeline at work: transactions that take their change numbers early and commit late."""
    rng, ids = random.Random(seed), []
    with db.connect(SIM_URL) as conn:
        while not stop.is_set():
            with conn.transaction():
                for _ in range(3):
                    point = (rng.uniform(-119, -117.5), rng.uniform(33.5, 34.5))
                    if len(ids) < 10 or rng.random() < 0.4:
                        ids.append(uuid4())
                        conn.execute("""INSERT INTO fire (id, name, damage, satellite, needs_review, geom) VALUES
                            (%s, 'fire', '{"checked": false}', '{"checked": false}', false, ST_SetSRID(ST_MakePoint(%s, %s), 4326))""", (ids[-1], *point))
                    elif rng.random() < 0.7:  # a better outline moves it, perhaps out of a phone's area
                        conn.execute("UPDATE fire SET acres = %s, geom = ST_SetSRID(ST_MakePoint(%s, %s), 4326) WHERE id = %s",
                                     (rng.random(), *point, rng.choice(ids)))
                    else:
                        conn.execute("UPDATE fire SET deleted = true WHERE id = %s", (rng.choice(ids),))
                time.sleep(0.03)
            done["slow pipeline writes"] += 1
            stop.wait(0.05)


def run(phones: int = 12, actions: int = 60, seed: int = 1, kills: int = 3) -> dict:
    began = time.time()
    with db.connect() as admin:
        admin.execute(f"CREATE DATABASE {NAME}")
    faults, crashes, on = Counter(), Counter(), threading.Event()
    on.set()
    server = Server()
    server.start()
    proxy = bad_network(server, seed, faults, on)
    url = f"http://127.0.0.1:{proxy.server_port}"
    try:
        with tempfile.TemporaryDirectory() as folder:
            paths = [os.path.join(folder, f"phone{i}.sqlite") for i in range(phones)]
            errors = []

            def work(i):
                try:
                    use_phone(paths[i], url, f"phone-{i}", AREAS[i % 2], actions, seed * 1000 + i, crashes)
                except Exception as e:
                    errors.append(e)
            threads = [threading.Thread(target=work, args=(i,)) for i in range(phones)]
            stop = threading.Event()
            pipeline = threading.Thread(target=update_fires, args=(stop, seed, crashes))
            [t.start() for t in (*threads, pipeline)]
            for _ in range(kills):
                time.sleep(actions * 0.015 / (kills + 1) + 0.4)
                server.kill()
                time.sleep(0.2)
                server.start()
            [t.join() for t in threads]
            stop.set()
            pipeline.join()
            if errors:
                raise errors[0]

            on.clear()  # signal is back: everyone syncs until nothing is waiting, then once more to see the others
            everyone = [Phone(p, url, f"phone-{i}", AREAS[i % 2]) for i, p in enumerate(paths)]
            for _ in range(actions):
                for p in everyone:
                    p.push(size=100)
                if not any(p.waiting() for p in everyone):
                    break
            for p in everyone:
                p.pull()
            return check(everyone) | {"faults": dict(faults | crashes), "server killed": server.kills,
                                      "seconds": round(time.time() - began, 1)}
    finally:
        proxy.shutdown()
        server.process.kill()
        server.process.wait()
        with db.connect() as admin:
            admin.execute(f"DROP DATABASE IF EXISTS {NAME} WITH (FORCE)")


def check(phones: list[Phone]) -> dict:
    """Compare every phone with the database, action by action. Raises if anything is lost, doubled or different."""
    queued, states, resent = {}, Counter(), 0
    for p in phones:
        for op_id, body, state, attempts, answer in p.db.execute("SELECT op_id, body, state, attempts, answer FROM outbox"):
            assert state != "waiting", f"{op_id} never got an answer"
            queued[op_id] = (json.loads(body), state, json.loads(answer))
            states[state] += 1
            resent += attempts > 1
    with db.connect(SIM_URL) as conn:
        stored = {str(i): (b, r) for i, b, r in conn.execute("SELECT op_id, body, result FROM applied_op")}
        reports = {str(i): (v, note, gone) for i, v, note, gone in conn.execute("SELECT id, version, note, deleted FROM report")}
        in_area = {a: {(k, str(i)): v for k, i, v in conn.execute(
            """SELECT kind, id, v FROM (SELECT 'report' AS kind, id, version::float8 AS v, geom FROM report WHERE NOT deleted
                                        UNION ALL SELECT 'fire', id, acres, geom FROM fire WHERE NOT deleted) x
               WHERE ST_Intersects(geom, ST_MakeEnvelope(%s, %s, %s, %s, 4326))""",
            [float(x) for x in a.split(",")])} for a in AREAS}

    # Nothing lost: every queued action is on the server with its text, and the phone was told the true outcome.
    assert set(stored) == set(queued), "the server and the outboxes hold different actions"
    for op_id, (body, _, answer) in queued.items():
        assert stored[op_id][0].get("note") == body.get("note") and stored[op_id][1] == answer
    # Nothing doubled: versions count exactly the applied actions, and creates match reports one to one.
    applied = [b for b, state, _ in queued.values() if state == "sent"]
    assert {b["report_id"] for b in applied if b["type"] == "create"} == set(reports)
    per_report = Counter(b["report_id"] for b in applied)
    for report_id, (version, note, _) in reports.items():
        assert version == per_report[report_id], f"{report_id}: version {version}, {per_report[report_id]} actions"
        texts = [(a["version"], b["note"]) for b, s, a in queued.values()
                 if s == "sent" and b["report_id"] == report_id and "note" in b]
        assert note == max(texts)[1]
    # Everyone agrees: each phone holds exactly what the database holds for its area.
    for p in phones:
        held = {(k, i): json.loads(b)["version" if k == "report" else "acres"]
                for k, i, b in p.db.execute("SELECT kind, id, body FROM item")}
        assert held == in_area[p.bbox], f"{p.name} differs from the server"
    return {"phones": len(phones), "actions": len(queued), "outcomes": dict(states), "actions sent more than once": resent,
            "reports": len(reports), "lost": 0, "duplicated": 0, "phones equal to server": len(phones)}


def main() -> None:
    a = argparse.ArgumentParser()
    a.add_argument("--phones", type=int, default=12)
    a.add_argument("--actions", type=int, default=60)
    a.add_argument("--seed", type=int, default=1)
    print(json.dumps(run(**vars(a.parse_args())), indent=2))


if __name__ == "__main__":
    main()
