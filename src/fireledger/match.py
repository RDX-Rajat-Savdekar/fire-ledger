"""Decide whether two records describe the same fire: same, separate, or a person must look."""
import csv
import re
from dataclasses import dataclass
from pathlib import Path

import psycopg
from psycopg.rows import class_row
from rapidfuzz import fuzz

RULE_VERSION = 1
REVIEWS = Path(__file__).resolve().parents[2] / "reviews" / "decisions.csv"

NAME_STRONG = 0.85   # allows BOQUET for BOUQUET
CLOSE_KM = 5         # CAL FIRE's point is often a road junction near the fire, not the origin
TOUCHING_KM = 1
CLOSE_DAYS = 1       # some sources round the start to a UTC day, others to a local day
SEASON_DAYS = 90     # an aircraft may map a fire this long after it started
SIZE_RATIO = 1.25


@dataclass
class Pair:
    a_source: str
    a_key: str
    b_source: str
    b_key: str
    a_name: str | None
    b_name: str | None
    a_acres: float | None
    b_acres: float | None
    same_incident: bool | None
    same_irwin: bool | None
    days: int | None
    km: float


# Words that say what kind of record it is, or which unit helped, not which fire.
_NOISE = {"FIRE", "FIRES", "INC", "INCIDENT", "COMPLEX", "ASSIST", "MTZ"}


def name_words(name: str | None) -> list[str]:
    text = (name or "").upper()
    if "/" in text:  # MTZ/RRU/GOPHER, BDU/LAKE: the fire is the last part
        text = text.rsplit("/", 1)[1]
    words = re.sub(r"[^A-Z0-9 ]", " ", text).split()
    return [w for w in words if w not in _NOISE]


def compare_names(a: str | None, b: str | None) -> str:
    """strong, partial, different or missing. LILAC and LILAC 2 are only partial: numbers tell fires apart."""
    x, y = name_words(a), name_words(b)
    if not x or not y:
        return "missing"
    likeness = fuzz.ratio(" ".join(x), " ".join(y)) / 100
    same_numbers = {w for w in x if w.isdigit()} == {w for w in y if w.isdigit()}
    if likeness >= NAME_STRONG and same_numbers:
        return "strong"
    if set(x) <= set(y) or set(y) <= set(x) or likeness >= 0.7:
        return "partial"
    return "different"


def decide(p: Pair, use_ids: bool = True) -> tuple[str, str]:
    """Return (verdict, reason). use_ids=False hides the official ids, to measure the rest of the rule."""
    names = compare_names(p.a_name, p.b_name)
    if p.b_source == "air":
        on_time = p.days is not None and -1 <= p.days <= SEASON_DAYS
        near_time = on_time
    else:
        on_time = p.days is not None and abs(p.days) <= CLOSE_DAYS
        near_time = p.days is not None and abs(p.days) <= 3
    similar_size = bool(p.a_acres and p.b_acres) and max(p.a_acres, p.b_acres) <= SIZE_RATIO * min(p.a_acres, p.b_acres)

    if use_ids and (p.same_irwin or p.same_incident):
        which = "IRWIN id" if p.same_irwin else "incident number"
        # Some "flights" are agency outlines whose date is the last edit, months later. With an id that is fine.
        wrong_time = p.days is not None and (p.days < -1 if p.b_source == "air" else not near_time)
        if p.km > CLOSE_KM or wrong_time:
            return "review", f"same {which}, but {p.km:.0f} km and {p.days} days apart"
        # IRWIN ids are unique across agencies. Local numbers get mistyped, so they also need a similar name.
        if not p.same_irwin and names == "different":
            return "review", f"same {which}, but the names differ"
        return "same", f"same {which}, place and time agree"

    if names == "strong" and on_time and p.km <= CLOSE_KM:
        return "same", "same name, place and time"
    if names == "strong" and near_time:
        return "review", f"same name, but {p.km:.0f} km and {p.days} days apart"
    if names == "partial" and near_time and p.km <= CLOSE_KM:
        return "review", "similar name, close in place and time"
    if on_time and p.km <= TOUCHING_KM and similar_size:
        return "review", "names do not match, but place, time and size do"
    if names == "missing" and on_time and p.km <= TOUCHING_KM:
        return "review", "no name, but place and time fit"
    return "separate", "name, place or time do not fit"


def candidate_pairs(conn: psycopg.Connection) -> list[Pair]:
    """Must run inside a transaction: the comparison tables last until it ends."""
    conn.execute((Path(__file__).parent / "pairs.sql").read_text())
    with conn.cursor(row_factory=class_row(Pair)) as cur:
        return cur.execute("SELECT a_source, a_key, b_source, b_key, a_name, b_name, a_acres, b_acres, same_incident,"
                           " same_irwin, days, km FROM pair ORDER BY 1, 2, 3, 4").fetchall()


def human_decisions(path: Path = REVIEWS) -> dict[tuple, tuple[str, str]]:
    """A person's answer beats the rule. It lives in a file under version control, so it can be read and undone."""
    if not path.exists():
        return {}
    with path.open(newline="") as f:
        rows = list(csv.DictReader(f))
    for r in rows:
        if r["verdict"] not in ("same", "separate"):
            raise ValueError(f"{path.name}: verdict must be same or separate, not {r['verdict']!r}")
    return {(r["a_source"], r["a_key"], r["b_source"], r["b_key"]):
            (r["verdict"], f"decided by {r['decided_by']} on {r['decided_on']}: {r['why']}") for r in rows}
