"""The data of the public web page in `site/`: fires only, read once from a running API.

    uv run python -m fireledger.export_site

It never copies reports, device ids or the live feed. Those belong to the people who wrote them, and a stored
copy of a live warning would be wrong by the time somebody reads it.
"""
import json
from pathlib import Path

import httpx2 as httpx

AREA = "-119,33.6,-117.6,34.9"  # Los Angeles County and its edges
SITE = Path(__file__).parents[2] / "site" / "data"


def simpler(geometry: dict, digits: int = 4) -> dict:
    """Outlines rounded to about 10 m, without the points that fall together."""
    def walk(part):
        if isinstance(part[0], (int, float)):
            return [round(part[0], digits), round(part[1], digits)]
        done = [walk(p) for p in part]
        if isinstance(done[0][0], float):
            done = [p for i, p in enumerate(done) if i == 0 or p != done[i - 1]]
        return done
    return geometry | {"coordinates": walk(geometry["coordinates"])}


def export(api: str = "http://127.0.0.1:8010", out: Path = SITE) -> int:
    out.mkdir(parents=True, exist_ok=True)
    fires, flights = [], {}
    with httpx.Client(base_url=api, timeout=60) as http:
        def ask(path: str, **query):
            answer = http.get(path, params=query)
            answer.raise_for_status()
            return answer.json()

        listed, page = [], {"more": True, "cursor": None}
        while page["more"]:
            page = ask("/v1/changes", bbox=AREA, limit=1000, **({"cursor": page["cursor"]} if page["cursor"] else {}))
            listed += page["fires"]
        for fire in listed:
            found = ask(f"/v1/fires/{fire['id']}")
            where = fire.get("geometry") or fire.get("reported_location")
            fires.append({k: found.get(k) for k in ("id", "name", "started_on", "acres", "county", "damage", "satellite", "needs_review")}
                         | {"geometry": simpler(where) if where else None,
                            "facts": [{k: f[k] for k in ("field", "value", "chosen", "reason", "source", "method", "reported_at")}
                                      for f in found["facts"] if f["field"] != "geom"]})
            seen = ask(f"/v1/fires/{fire['id']}/outlines")["outlines"]
            if len(seen) > 1:
                flights[fire["id"]] = [s | {"geometry": simpler(s["geometry"])} for s in seen]
        runs = [{k: r[k] for k in ("fire_id", "name", "start", "hours", "runs", "nearly_all_ha", "half_ha", "warnings")}
                | {"outlines": [o | {"geometry": simpler(o["geometry"])} for o in r["outlines"]]} for r in ask("/v1/spread")["runs"]]
    for name, body in (("fires", fires), ("flights", flights), ("runs", runs)):
        (out / f"{name}.json").write_text(json.dumps(body, separators=(",", ":"), ensure_ascii=False))
    return len(fires)


if __name__ == "__main__":
    print(f"{export()} fires written to {SITE}")
