"""How often is the matching rule right? Two tests, both with their sample size."""
import csv
import math
from collections import Counter

from fireledger import db, match
from fireledger.sample import OUT


def interval(k: int, n: int) -> str:
    """95% Wilson interval: what the true rate could be, given how few pairs were checked."""
    if not n:
        return "no pairs"
    z, p = 1.96, k / n
    mid, half = p + z * z / (2 * n), z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n))
    return f"{k}/{n} = {p:.1%} (95% interval {(mid - half) / (1 + z * z / n):.0%} to {(mid + half) / (1 + z * z / n):.0%})"


def score(rows: list[tuple[str, str]]) -> dict:
    """rows are (truth, verdict)."""
    n = Counter(rows)
    said_same = n["same", "same"] + n["separate", "same"]
    truly_same = n["same", "same"] + n["same", "review"] + n["same", "separate"]
    return {"merged correctly": interval(n["same", "same"], said_same),
            "true pairs merged automatically": interval(n["same", "same"], truly_same),
            "true pairs merged or sent to review": interval(n["same", "same"] + n["same", "review"], truly_same),
            "sent to review": n["same", "review"] + n["separate", "review"], "pairs": len(rows)}


def main() -> None:
    with db.connect() as conn, conn.transaction():
        pairs = match.candidate_pairs(conn)

    print("1. WFIGS against FRAP, official ids hidden from the rule and then used as the truth")
    both = [p for p in pairs if (p.a_source, p.b_source) == ("wfigs", "frap") and p.same_irwin is not None]
    rows = [("same" if p.same_irwin else "separate", match.decide(p, use_ids=False)[0]) for p in both]
    for k, v in score(rows).items():
        print(f"   {k}: {v}")
    print("   merged although the ids differ:", [(p.a_name, p.b_name, f"{p.km:.1f} km", p.days) for p, r in zip(both, rows)
                                                if r == ("separate", "same")])

    print("2. CAL FIRE against WFIGS and FRAP, labelled by hand")
    by_key = {(p.a_source, p.a_key, p.b_source, p.b_key): p for p in pairs}
    with OUT.open(newline="") as f:
        labels = list(csv.DictReader(f))
    known = [r for r in labels if r["label"] != "unsure"]
    print(f"   labelled {len(labels)}, unsure and left out {len(labels) - len(known)},"
          f" confirmed by a person {sum(bool(r['confirmed_by']) for r in labels)}")
    rows, weight = [], Counter()
    checked = Counter(r["stratum"] for r in known)
    for r in known:
        verdict = match.decide(by_key[r["a_source"], r["a_key"], r["b_source"], r["b_key"]])[0]
        rows.append((r["label"], verdict))
        weight[r["label"], verdict] += int(r["stratum_size"]) / checked[r["stratum"]]
    for k, v in score(rows).items():
        print(f"   {k}: {v}")
    # The sample over-represents hard pairs. Weighting each group back to its real size gives the overall rate.
    true = sum(v for (label, _), v in weight.items() if label == "same")
    print(f"   weighted to all {sum(weight.values()):.0f} pairs: {weight['same', 'same'] / true:.1%} of true pairs merged"
          f" automatically, {weight['same', 'separate'] / true:.1%} missed silently")


if __name__ == "__main__":
    main()
