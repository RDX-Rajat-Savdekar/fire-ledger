"""Draw a fixed random sample of CAL FIRE pairs for labelling by hand, without showing the rule's answer.

CAL FIRE is the source with no shared id, so these pairs cannot be checked automatically.
"""
import csv
import random
from collections import defaultdict
from pathlib import Path

from fireledger import db, match

OUT = Path(__file__).resolve().parents[2] / "reviews" / "labelled_pairs.csv"
SIZES = {"same": 45, "review": 30, "separate, near": 30, "separate, far": 15}
COLUMNS = ["a_source", "a_key", "b_source", "b_key", "stratum", "stratum_size", "label", "labelled_by", "confirmed_by", "note",
           "record_a", "record_b", "km", "days", "draft"]


def stratum(p: match.Pair) -> str:
    verdict = match.decide(p)[0]
    if verdict != "separate":
        return verdict
    hard = match.compare_names(p.a_name, p.b_name) != "different" or (p.km <= match.CLOSE_KM and abs(p.days or 0) <= 1)
    return "separate, near" if hard else "separate, far"


def describe(name, acres) -> str:
    return f"{name}, {'size not reported' if acres is None else f'{acres:g} acres'}"


def main() -> None:
    if OUT.exists():
        raise SystemExit(f"{OUT} exists; labels are never overwritten")
    with db.connect() as conn, conn.transaction():
        pairs = [p for p in match.candidate_pairs(conn) if p.a_source == "calfire" and p.b_source in ("wfigs", "frap")]
    strata = defaultdict(list)
    for p in pairs:
        strata[stratum(p)].append(p)
    rng = random.Random(20250107)
    picked = [(p, name, len(strata[name])) for name, n in SIZES.items()
              for p in rng.sample(strata[name], min(n, len(strata[name])))]
    rng.shuffle(picked)
    with OUT.open("w", newline="") as f:
        w = csv.writer(f)
        w.writerow(COLUMNS)
        for p, name, size in picked:
            w.writerow([p.a_source, p.a_key, p.b_source, p.b_key, name, size, "", "", "", "",
                        describe(p.a_name, p.a_acres), describe(p.b_name, p.b_acres), f"{p.km:.1f}", p.days, ""])


if __name__ == "__main__":
    main()
