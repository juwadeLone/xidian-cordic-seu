"""P2 vector/scenario generator for the six-mode RSR kernel.

Clean .vec scenarios keep the v4 step protocol (rsr_v4p/sim/gen_vectors_v2.py s1/s2/s3)
but take inputs from rsr_modes/model/vectors/<mode>_vectors.txt and expected outputs from
rsr_modes/model/rsr_modes_ref.RsrModes.  Row format (21 fields):
  ce iv x y z fl fm clr rdy v q0 q1 msk pos cpos rov alarm why coll mis idx
Self-check (prints, does not modify inputs):
  * CR .vec rows equal rsr_v4p/sim/vectors_v2/*.vec after dropping the added fields;
  * converted input/reference files are byte-identical to rsr_modes/model/vectors/ files.
No host paths: everything is relative to this repository root.
"""
from __future__ import annotations

import hashlib
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "rsr_modes" / "model"))
import rsr_modes_ref as m  # noqa: E402

MODEL_VEC = ROOT / "rsr_modes" / "model" / "vectors"
V4_VEC = ROOT / "rsr_v4p" / "sim" / "vectors_v2"
OUT = ROOT / "rsr_modes" / "sim" / "vectors_modes"
OUT.mkdir(parents=True, exist_ok=True)

REF_NS = (13, 12, 11, 10)
SCENARIOS = ("clean_roving", "static_en0", "forceload_ce")


def load_vectors(path: Path):
    vec = []
    for line in path.read_text(encoding="ascii").splitlines():
        if not line.strip():
            continue
        x, y, z = (int(t, 16) for t in line.split())
        vec.append((x, y, z))
    return vec


def copy_model_files(mode: str, tag: str):
    """Copy <tag>_vectors.txt and <tag>_ref_<n>.hex verbatim; return written names."""
    names = []
    src = MODEL_VEC / f"{tag}_vectors.txt"
    dst = OUT / f"{tag}_in.txt"
    dst.write_bytes(src.read_bytes())
    names.append(dst.name)
    for n in REF_NS:
        src = MODEL_VEC / f"{tag}_ref_{n}.hex"
        dst = OUT / f"{tag}_ref_{n}.hex"
        dst.write_bytes(src.read_bytes())
        names.append(dst.name)
        vals = [[int(t, 16) for t in ln.split()] for ln in src.read_text().splitlines() if ln.strip()]
        q = OUT / f"{tag}_refq_{n}.hex"
        with open(q, "w", encoding="ascii", newline="\n") as f:
            for row in vals:
                q0 = row[0] if len(row) > 0 else 0
                q1 = row[1] if len(row) > 1 else 0
                f.write(f"{q0 & 0xFFF:03x} {q1 & 0xFFF:03x}\n")
        names.append(q.name)
    return names, src, dst


def scenario_steps(name: str, n: int):
    """Return list of (ce, iv, fl, fm, clr, idx).  k rules are exactly gen_vectors_v2.py."""
    steps = []
    if name == "clean_roving":
        for k in range(2500):
            steps.append((1, 1, 0, 0, 0, (k * 17 + 3) % n))
    elif name == "static_en0":
        for k in range(600):
            iv = 1 if (k % 3 != 0) else 0
            steps.append((1, iv, 0, 0, 0, (k * 31) % n))
    elif name == "forceload_ce":
        masks = [0x0000, 0x1800, 0x0003, 0x1001, 0x0150]
        k = 0
        for fm in masks:
            steps.append((1, 0, 1, fm, 0, 0))
            for j in range(320):
                ce = 1 if (j % 3 != 1) else 0
                iv = 1 if (j % 5 != 0) else 0
                steps.append((ce, iv, 0, 0, 0, (k * 23 + 7) % n))
                k += 1
        steps.append((1, 0, 0, 0, 1, 0))
        for j in range(300):
            steps.append((1, 1, 0, 0, 0, (k * 13) % n))
            k += 1
    else:
        raise ValueError(name)
    return steps


def dump_scenario(mode: str, name: str, vecs, en: int, dwell: int):
    dut = m.RsrModes(mode, r_max=2, stop_at_rmax=0, flush=16, drain=16, sweeps=1,
                     ndec=2, dwell_fixed=0)
    path = OUT / f"{mode}_{name}.vec"
    n = len(vecs)
    with open(path, "w", encoding="ascii", newline="\n") as f:
        for (ce, iv, fl, fm, clr, idx) in scenario_steps(name, n):
            x, y, z = vecs[idx]
            rdy_pre = dut.ready(en)
            v, outs = dut.step(iv, (x, y, z), en=en, dwell=dwell, clear=clr,
                               force_load=fl, force_mask=fm, ce=ce)
            if not isinstance(outs, tuple):
                outs = (outs,)
            q0 = outs[0] if len(outs) > 0 else 0
            q1 = outs[1] if len(outs) > 1 else 0
            mis_any = 1 if (dut.mis_out_r or dut.mis_ap_r or dut.mis_ac_r or dut.mis_top_r) else 0
            f.write(
                f"{ce} {iv} {x:03x} {y:03x} {z:03x} {fl} {fm:04x} {clr} "
                f"{rdy_pre} {v} {q0 & 0xFFF:03x} {q1 & 0xFFF:03x} {dut.mask:04x} "
                f"{dut.p:x} {dut.c_r:x} {dut.roving} {dut.alarm} {dut.alarm_why:x} "
                f"{dut.coll} {mis_any} {idx}\n"
            )
    return path


def cr_vec_matches(mode_vec_path: Path, v4_path: Path):
    """Compare a generated CR .vec to the v4 .vec after removing added fields."""
    a = [ln.split() for ln in mode_vec_path.read_text().splitlines() if ln.strip()]
    b = [ln.split() for ln in v4_path.read_text().splitlines() if ln.strip()]
    if len(a) != len(b):
        return False, f"line count {len(a)} != {len(b)}"
    for i, (ra, rb) in enumerate(zip(a, b)):
        # new: ce iv x y z fl fm clr rdy v q0 q1 msk pos cpos rov alm why col mis idx
        # old: ce iv ph     fl fm clr rdy v sin    msk pos cpos rov alm why col mis
        conv = [ra[0], ra[1], ra[4], ra[5], ra[6], ra[7], ra[8], ra[9], ra[10],
                ra[12], ra[13], ra[14], ra[15], ra[16], ra[17], ra[18], ra[19]]
        if conv != rb:
            return False, f"line {i}: {conv} != {rb}"
    return True, "ok"


def sha256(path: Path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    manifest = []
    checks = []
    for mode in m.MODE_ORDER:
        vecs = load_vectors(MODEL_VEC / f"{mode}_vectors.txt")
        for name, en, dwell in (("clean_roving", 1, 2), ("static_en0", 0, 2), ("forceload_ce", 1, 2)):
            p = dump_scenario(mode, name, vecs, en, dwell)
            manifest.append((p.name, sha256(p)))
        if mode == "CR":
            for name in SCENARIOS:
                ok, msg = cr_vec_matches(OUT / f"CR_{name}.vec", V4_VEC / f"{name}.vec")
                checks.append((f"CR_{name}.vec_vs_v4", ok, msg))
        # input/reference conversion (verbatim copies; checked below)
        tags = [mode] + ([mode + "OOR"] if mode in ("CV", "LV", "HV") else [])
        for tag in tags:
            names, _, _ = copy_model_files(mode, tag)
            manifest.extend((nm, sha256(OUT / nm)) for nm in names)
            for nm in names:
                if "_refq_" in nm:
                    src_ref = MODEL_VEC / nm.replace("_refq_", "_ref_")
                    got = [[int(t, 16) for t in ln.split()] for ln in (OUT / nm).read_text().splitlines() if ln.strip()]
                    exp = [[int(t, 16) for t in ln.split()] for ln in src_ref.read_text().splitlines() if ln.strip()]
                    ok = all((g[0] == (e[0] if e else 0)) and (g[1] == (e[1] if len(e) > 1 else 0))
                             for g, e in zip(got, exp)) and len(got) == len(exp)
                    checks.append((f"copy_{nm}", ok, "values-identical" if ok else "DIFF"))
                else:
                    model_nm = nm.replace("_in.txt", "_vectors.txt") if nm.endswith("_in.txt") else nm
                    ok = (OUT / nm).read_bytes() == (MODEL_VEC / model_nm).read_bytes()
                    checks.append((f"copy_{nm}", ok, "byte-identical" if ok else "DIFF"))

    man = "".join(f"{h}  {nm}\n" for nm, h in sorted(manifest))
    (OUT / "MANIFEST.sha256").write_text(man, encoding="ascii", newline="\n")

    print("GEN_VECTORS_MODES generated", len(manifest), "files in", OUT)
    bad = 0
    for name, ok, msg in checks:
        print(f"SELFCHECK {'PASS' if ok else 'FAIL'} {name} {msg}")
        bad += 0 if ok else 1
    if bad:
        print(f"GEN_VECTORS_MODES SELF_CHECK FAIL bad={bad}")
        raise SystemExit(1)
    print("GEN_VECTORS_MODES SELF_CHECK PASS")


if __name__ == "__main__":
    main()
