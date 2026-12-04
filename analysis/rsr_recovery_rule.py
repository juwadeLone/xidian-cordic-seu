# -*- coding: utf-8 -*-
"""Apply the recovery rule to the RSR fault-injection records and reproduce the RSR single- and two-upset numbers.

    python rsr_recovery_rule.py <records dir> [<out dir>]

<records dir> is either the results directory of campaign 20261130-lab-rsr-v4p4 (files at their original paths, see
LAYOUT) or a directory holding the four files directly; each must be byte-identical to the lab copy (SHA256):
    shots.jsonl.gz      single upsets (phase A): one JSON record per shot, with runs A and B
    phase_b_pool.tsv    pairing pool: the single upsets eligible as members of a pair
    phase_b_pairs.tsv   the 800 injected pairs, with their mechanism cell
    trials.jsonl.gz     two upsets (phase B): one JSON record per pair, the second upset in steps[1]
Only the Python standard library is used.  <out dir> (default: the current directory) receives three tables.

Recovery rule.  An RSR shot passes when
  (i)  no wrong output word leaves the kernel later than WIN = 17 enabled clocks (3 for the update of the eviction
       mask and the pointer, plus the 14-clock latency) after its last data-path action (eviction, rollback, or
       alarm halt), and a shot with no action has no wrong word at all;
  (ii) the final 8,192 outputs of run B equal the bit-exact model with the final number of active iterations.
The `label` field of the records applies (ii) only.  This script applies (i) on top of it: a shot labeled N, T, or A
that violates (i) becomes a failure, with alarm (F_alarm) if run B ends with the alarm raised, else silent (F_silent).

Clock of a wrong word.  The records give each data-path action as a clock stamp and each wrong word as its index in
the output stream.  The clock of output index i is estimated as
    i + LAT + PAUSE * (i // 256) + EVP * (number of actions before it),
with LAT = 13, PAUSE = 17 (DRAIN 16 + 1 per pointer move, every 256 samples), and EVP = 19 (DRAIN 16 + 3 per eviction
or rollback); the board's counter of paused clocks confirms the pause schedule.

Two upsets.  The single upsets that fail (i) belong to the single-upset term, so they leave the pairing pool, and the
pairs that contain one of them are not counted in the pair term.  Cell weights w_c are recomputed exactly over the
remaining pool (all pairs of pool members in different configuration frames), and
    p_hat = sum_c w_c * (failures_c / pairs_c),    u = 1 - (1 - q)^2 + (1 - q)^2 * p_hat.
"""
import csv
import gzip
import hashlib
import io
import itertools
import json
import sys
from collections import Counter
from pathlib import Path

ACT = {1, 4, 5, 6}  # data-path actions among the event types: 1 eviction, 4 span alarm, 5 rmax alarm or rollback, 6 ndec alarm
LAT, PAUSE, EVP, WIN = 13, 17, 19, 17
CELLS = ["AA", "AT", "AN", "TT-near", "TT-far", "TN", "NN"]
SHA256 = {  # lab copies the published files must equal
    "shots.jsonl.gz": "b8066f6c962df05540ee0931a5fb9fb82c57db0faa9eeaebb759a4997e80c281",
    "phase_b_pool.tsv": "37a972f7543ae375fd9e591131f9be69e47a6e0d5a9b5db5794f2d3bfdc74270",
    "phase_b_pairs.tsv": "261aaa7180c219be893976dd8596a7f35590251215d270304852ab21a7abe239",
    "trials.jsonl.gz": "17002641747959fb3298ce9508c8d1cfdb47d67284b9b58e6caea76dafd008c4",
}


LAYOUT = {  # where each file sits under the campaign's results directory
    "shots.jsonl.gz": "paper_data_20261130/item2_phase_a_final/shots.jsonl.gz",
    "phase_b_pool.tsv": "phase_b_800_final/pairs/phase_b_pool.tsv",
    "phase_b_pairs.tsv": "phase_b_800_final/pairs/phase_b_pairs.tsv",
    "trials.jsonl.gz": "phase_b_800_final/run/trials.jsonl.gz",
}


def read(d, name):
    p = d / name if (d / name).is_file() else d / LAYOUT[name]
    b = p.read_bytes()
    h = hashlib.sha256(b).hexdigest()
    print("input  %s  %s%s" % (h, name, "" if h == SHA256[name] else "  <-- differs from the lab copy"))
    if h != SHA256[name]:
        sys.exit("input %s is not the lab copy" % name)
    return b


def jsonl_gz(b):
    return [json.loads(x) for x in gzip.decompress(b).decode("utf-8").splitlines()]


def tsv(b):
    return list(csv.DictReader(io.StringIO(b.decode("utf-8")), delimiter="\t"))


def est(i, events):
    """Estimated clock of output index i in a run whose events are `events` ([clock, type, ...])."""
    t = i + LAT + PAUSE * (i // 256)
    for _ in range(3):
        k = sum(1 for e in events if e[1] in ACT and e[0] < t)
        t = i + LAT + PAUSE * (i // 256) + EVP * k
    return t


def clause_i(A, B):
    """Clause (i) on runs A and B of one injected state: ('pass' | 'late' | 'noaction' | 'wrongB', margin in clocks)."""
    acts = [("A", e) for e in A["events"] if e[1] in ACT] + [("B", e) for e in B["events"] if e[1] in ACT]
    if not acts:
        return ("noaction" if A["wrong"] or B["wrong"] else "pass"), None
    run, ev = acts[-1]
    X = A if run == "A" else B
    if run == "A" and B["wrong"]:
        return "wrongB", None
    if not X["wrong"]:
        return "pass", None
    m = ev[0] + WIN - est(X["last_wrong"], X["events"])
    return ("pass" if m >= 0 else "late"), m


def recovery_label(r):
    """Label of record r (a shot, or the second step of a pair) under the full recovery rule, and the clause-(i)
    verdict when it changes the label.  Failures and U keep their label (a U record may lack run B)."""
    label = r["label"]
    if label not in ("N", "T", "A"):
        return label, None
    v, m = clause_i(r["A"], r["B"])
    if v == "pass":
        return label, None
    return ("F_alarm" if r["B"]["stat"]["alarm"] else "F_silent"), (v, m)


def main():
    d = Path(sys.argv[1])
    out = Path(sys.argv[2]) if len(sys.argv) > 2 else Path(".")
    out.mkdir(parents=True, exist_ok=True)

    # ---------------------------------------------------------------- single upsets
    shots = [r for r in jsonl_gz(read(d, "shots.jsonl.gz")) if r.get("kind") == "shot"]
    assert len(shots) == 5000, len(shots)
    raw = Counter(r["label"] for r in shots)
    lab, moved = {}, []
    for r in shots:
        L, why = recovery_label(r)
        lab[r["shot"]] = L
        if why:
            moved.append((r["shot"], r["label"], L, why[0], why[1]))
    rec = Counter(lab.values())
    valid = len(shots) - rec["U"]
    f_raw = raw["F_alarm"] + raw["F_silent"]
    f_rec = rec["F_alarm"] + rec["F_silent"]
    q = f_rec / valid
    print()
    print("single upsets: %d shots, %d not counted (U), %d valid" % (len(shots), rec["U"], valid))
    print("  record labels, clause (ii) only: %s -> %d failures" % (dict(sorted(raw.items())), f_raw))
    print("  clause (i) changes %d shots:" % len(moved))
    for s, a, b, v, m in moved:
        print("    %s  %s -> %s  (%s%s)" % (s, a, b, v, "" if m is None else ", margin %d clocks" % m))
    print("  recovery rule: %s -> %d failures, q = %d / %d = %.3f %%" % (dict(sorted(rec.items())), f_rec, f_rec, valid,
                                                                      100 * q))
    with open(out / "rsr_clause_i_singles.tsv", "w", encoding="utf-8", newline="\n") as f:
        f.write("shot\trecord_label\trecovery_label\tclause_i\tmargin_clocks\n")
        for s, a, b, v, m in moved:
            f.write("%s\t%s\t%s\t%s\t%s\n" % (s, a, b, v, "-" if m is None else m))
    refail = {x[0] for x in moved}

    # ---------------------------------------------------------------- two upsets
    trials = {r["trial"]: r for r in jsonl_gz(read(d, "trials.jsonl.gz")) if r["kind"] == "trial"}
    pairs = tsv(read(d, "phase_b_pairs.tsv"))
    pool = tsv(read(d, "phase_b_pool.tsv"))
    assert len(trials) == 800 and {p["pair"] for p in pairs} == set(trials)
    its = lambda s: set() if s in ("-", "") else {int(x) for x in s.split("+")}  # noqa: E731

    def cell(a, b):
        k = "".join(sorted(a[1] + b[1]))
        if k in ("AA", "AT", "AN", "NN"):
            return k
        if k == "NT":
            return "TN"
        return "TT-near" if any(abs(x - y) <= 2 for x in a[3] for y in b[3]) else "TT-far"

    P = [(r["sem_n"], r["label"], r["frame"], its(r["iter"]), r["s_shot"]) for r in pool]
    P1 = [x for x in P if x[4] not in refail]
    cnt = Counter(cell(a, b) for a, b in itertools.combinations(P1, 2) if a[2] != b[2])
    tot = sum(cnt.values())
    w = {c: cnt[c] / tot for c in CELLS}
    keep = [p for p in pairs if p["first_s_shot"] not in refail and p["second_s_shot"] not in refail]
    dropped = [p for p in pairs if p not in keep]
    print()
    print("two upsets: %d pairs injected" % len(pairs))
    print("  pairing pool %d -> %d without the clause-(i) singles" % (len(P), len(P1)))
    print("  pairs counted %d (left out, single-upset term: %s)" % (len(keep), ", ".join(p["pair"] for p in dropped)))
    with open(out / "rsr_pairs_dropped.tsv", "w", encoding="utf-8", newline="\n") as f:
        f.write("pair\tcell\tfirst_s_shot\tsecond_s_shot\tclause_i_single\n")
        for p in dropped:
            f.write("%s\t%s\t%s\t%s\t%s\n" % (p["pair"], p["cell"], p["first_s_shot"], p["second_s_shot"],
                                              "+".join(x for x in (p["first_s_shot"], p["second_s_shot"]) if x in refail)))
    plab = {}
    for p in keep:
        plab[p["pair"]] = recovery_label(trials[p["pair"]]["steps"][1])[0]
    ph = 0.0
    print("  cell      w_c         pairs  failures (alarm/silent)  rate")
    with open(out / "rsr_two_upset_cells.tsv", "w", encoding="utf-8", newline="\n") as f:
        f.write("cell\tw_c\tpairs\tfailures\tF_alarm\tF_silent\trate\n")
        for c in CELLS:
            x = Counter(plab[p["pair"]] for p in keep if p["cell"] == c)
            n, k = sum(x.values()), x["F_alarm"] + x["F_silent"]
            ph += w[c] * k / n
            print("  %-8s  %.8f  %5d  %3d (%d/%d)  %18.2f %%" % (c, w[c], n, k, x["F_alarm"], x["F_silent"], 100 * k / n))
            f.write("%s\t%.8f\t%d\t%d\t%d\t%d\t%.6f\n" % (c, w[c], n, k, x["F_alarm"], x["F_silent"], k / n))
    u = 1 - (1 - q) ** 2 + (1 - q) ** 2 * ph
    pf = Counter(plab.values())
    print("  pair failures %d (%d alarm, %d silent)" % (pf["F_alarm"] + pf["F_silent"], pf["F_alarm"], pf["F_silent"]))
    print("  p_hat = %.4f %%, u = %.3f %% (single term %.3f %%, pair term %.3f %%)" % (
        100 * ph, 100 * u, 100 * (1 - (1 - q) ** 2), 100 * (1 - q) ** 2 * ph))

    # ---------------------------------------------------------------- the numbers stated in the article
    assert (valid, f_raw, f_rec, len(moved)) == (4994, 19, 24, 5), (valid, f_raw, f_rec, len(moved))
    assert (len(P), len(P1), len(keep)) == (4975, 4970, 797), (len(P), len(P1), len(keep))
    assert abs(u - 0.016762) < 2e-6, u
    print()
    print("RSR_RECOVERY_RULE OK: q = 24 / 4,994, 797 pairs, u = %.2f %%" % (100 * u))


if __name__ == "__main__":
    main()
