#!/usr/bin/env python3
"""v4P-v4 Phase A (single-fault) campaign statistics."""
import argparse, csv, json, math, os, sys
from collections import Counter, defaultdict

Z = 1.959963984540054  # 95% Wilson

# Baselines verified from disk: (label, F>0, n, F>32 or None)
BASELINES = [
    ("v4P-v2",   14, 1997, 6),
    ("v4P-v1",   28,  995, 14),
    ("RSR v3.2", 131, 4991, 39),
    ("Sc-D",     99, 4996, 31),
    ("TMR-D",   187, 4989, None),
    ("Tc2-D",     1, 4993, None),
]


def wilson(k, n, z=Z):
    if n == 0:
        return (0.0, 0.0, 0.0)
    p = k / n
    d = 1 + z * z / n
    c = p + z * z / (2 * n)
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n))
    return (p, max(0.0, (c - h) / d), min(1.0, (c + h) / d))


def _hypergeom_pmf(a, r1, c1, n):
    return math.comb(r1, a) * math.comb(n - r1, c1 - a) / math.comb(n, c1)


def fisher_exact_2x2(k1, n1, k2, n2):
    """Two-sided Fisher exact test (probability ordering), returns p-value."""
    r1, c1, n = n1, k1 + k2, n1 + n2
    lo = max(0, c1 - (n - r1))
    hi = min(r1, c1)
    p_obs = _hypergeom_pmf(k1, r1, c1, n)
    p = 0.0
    for a in range(lo, hi + 1):
        pa = _hypergeom_pmf(a, r1, c1, n)
        if pa <= p_obs * (1 + 1e-9):
            p += pa
    return min(1.0, p)


def read_tsv(path):
    with open(path, newline="") as f:
        return list(csv.DictReader(f, delimiter="\t"))


def parse_removed(s):
    s = (s or "").strip()
    if not s or s == "-":
        return []
    out = []
    for tok in s.replace(",", "+").split("+"):
        tok = tok.strip()
        if tok:
            out.append(int(tok))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--targets", required=True)
    ap.add_argument("--ebits", type=int, required=True)
    ap.add_argument("--write", action="store_true", help="write stats_a/stats.{json,md} under --out")
    a = ap.parse_args()

    classes = read_tsv(os.path.join(a.out, "v4ps_classes.tsv"))
    targets = {t["shot"]: t for t in read_tsv(a.targets)}

    rows = [c for c in classes if c.get("label")]
    n = len(rows)
    labels = Counter(r["label"] for r in rows)
    n_conf = sum(v for k, v in labels.items() if not k.startswith("U"))
    n_unconf = n - n_conf
    post_health = sum(1 for r in rows if r.get("post_health") == "1")
    reprog = sum(1 for r in rows if r.get("reprogram") == "1")

    f_rows = [r for r in rows if r["label"].startswith("F")]
    thr = {}
    for t in (0, 2, 32):
        k = sum(1 for r in f_rows if int(r["maxerr"]) > t)
        p, lo, hi = wilson(k, n_conf)
        thr[t] = dict(k=k, n=n_conf, rate=p, ci=[lo, hi],
                      xs=round(p * a.ebits), xs_ci=[round(lo * a.ebits), round(hi * a.ebits)])

    t_rows = [r for r in rows if r["label"] == "T"]
    t_nstage = Counter(len(parse_removed(r["removed"])) for r in t_rows)
    t_st12_iso_bad0 = sum(1 for r in t_rows if parse_removed(r["removed"]) == [12] and int(r["bad"]) == 0)
    a_rows = [r for r in rows if r["label"] == "A"]
    a_bad0 = sum(1 for r in a_rows if int(r["bad"]) == 0)

    by_class = defaultdict(Counter)
    by_group = defaultdict(Counter)
    for r in rows:
        bc = targets.get(r["shot"], {}).get("class", "?")
        by_class[bc][r["label"]] += 1
        by_group[r["group"]][r["label"]] += 1

    def f_of(ctr):
        return sum(v for k, v in ctr.items() if k.startswith("F"))

    fisher = {}
    k0 = thr[0]["k"]
    for name, bk, bn, bk32 in BASELINES:
        ent = {"gt0_p": fisher_exact_2x2(k0, n_conf, bk, bn)}
        if bk32 is not None:
            ent["gt32_p"] = fisher_exact_2x2(thr[32]["k"], n_conf, bk32, bn)
        fisher[name] = ent

    out = dict(
        n=n, n_confirmed=n_conf, n_unconfirmed=n_unconf,
        post_health=post_health, reprograms=reprog,
        labels=dict(labels), thresholds=thr,
        t_detail=dict(nstage=dict(t_nstage), st12_iso_bad0=t_st12_iso_bad0),
        a_bad0=a_bad0, a_total=len(a_rows),
        by_class={k: dict(v) for k, v in sorted(by_class.items())},
        by_group={k: dict(v) for k, v in sorted(by_group.items())},
        fisher=fisher, ebits=a.ebits,
        f_shots=[dict(shot=r["shot"], sem_n=r["sem_n"], group=r["group"],
                      maxerr=int(r["maxerr"]), bad=int(r["bad"]), bad32=int(r["bad32"]),
                      mis_A=int(r.get("mis_A") or 0), label=r["label"], alarm_why=r.get("alarm_why", "-"))
                 for r in sorted(f_rows, key=lambda r: -int(r["maxerr"]))],
    )

    L = []
    L.append(f"- confirmed {n_conf}/{n} (U={n_unconf}, post_health {post_health}/{n}, reprograms {reprog})")
    L.append(f"- labels: " + ", ".join(f"{k}={v}" for k, v in sorted(labels.items())))
    for t in (0, 2, 32):
        d = thr[t]
        L.append(f"- >{t} LSB: {d['k']}/{d['n']} = {d['rate']*100:.3f}% "
                 f"[{d['ci'][0]*100:.3f}%, {d['ci'][1]*100:.3f}%] | XS = {d['xs']:,} [{d['xs_ci'][0]:,}, {d['xs_ci'][1]:,}]")
    L.append(f"- T detail: nstage={dict(t_nstage)}, st12_iso_bad0={t_st12_iso_bad0}; A bad=0: {a_bad0}/{len(a_rows)}")
    L.append("- by bit class: " + "; ".join(
        f"{k} {f_of(v)}/{sum(v.values())} F" for k, v in sorted(by_class.items())))
    L.append("- by group: " + "; ".join(
        f"{k} {f_of(v)}/{sum(v.values())} F" for k, v in sorted(by_group.items())))
    for name, ent in fisher.items():
        s = f"vs {name}: p(>0)={ent['gt0_p']:.3g}"
        if "gt32_p" in ent:
            s += f", p(>32)={ent['gt32_p']:.3g}"
        L.append("- " + s)
    md = "\n".join(L)

    if a.write:
        d = os.path.join(a.out, "stats_a")
        os.makedirs(d, exist_ok=True)
        json.dump(out, open(os.path.join(d, "stats.json"), "w"), indent=1)
        open(os.path.join(d, "stats.md"), "w").write(md + "\n")
        print(f"wrote {d}/stats.json, stats.md")
    print(md)
    return 0


if __name__ == "__main__":
    sys.exit(main())
