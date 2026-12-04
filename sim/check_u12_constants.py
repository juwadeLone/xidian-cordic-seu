"""Constants of the unprotected 12-stage baseline (gate G1, scheme docs/protection_prestudy/12级无防护基线方案_v0.md).

  python sim/check_u12_constants.py <repo>

Checks that the cordic_sin_pipe parameter list of rtl/dut/cordic_sin_u12.sv is verbatim the one of
rtl/tmr/cordic_sin_tmr12_tc2.sv minus the TMR-only parameters (REGISTER_VOTERS, TRIM_VOTERS), and that
X0 / ATAN equal model/cordic/spec.py for Params(iterations=12, xy_width=19, z_guard=6, out_width=12,
amp_minus1=True), with Z_W and ROUND_SHIFT as derived there.  Last line "U12_CONSTANTS ok" or
"U12_CONSTANTS FAIL <reasons>"; exit 0 / 1.
"""
import re
import sys
from pathlib import Path


def params(text):
    """(module, name -> literal) of the parameter list of the one instance in the wrapper (u_*)."""
    m = re.search(r"(\w+)\s*#\((.*?)\)\s*u_\w+\s*\(", text, re.S)
    if not m:
        raise SystemExit("U12_CONSTANTS FAIL no parameterised instance")
    return m.group(1), dict(re.findall(r"\.(\w+)\(([^()]*)\)", m.group(2)))


def main(argv):
    repo = Path(argv[1]).resolve()
    sys.path.insert(0, str(repo / "model"))
    from cordic.spec import Params, constants  # noqa: E402
    um, u = params((repo / "rtl/dut/cordic_sin_u12.sv").read_text(encoding="utf-8"))
    tm, t = params((repo / "rtl/tmr/cordic_sin_tmr12_tc2.sv").read_text(encoding="utf-8"))
    fails = []
    print("U12_CONSTANTS instances u12 %s tc2 %s" % (um, tm))
    if um != "cordic_sin_pipe":
        fails.append("u12_not_cordic_sin_pipe")
    tt = {k: v for k, v in t.items() if k not in ("REGISTER_VOTERS", "TRIM_VOTERS")}
    print("U12_CONSTANTS u12 %s" % " ".join("%s=%s" % kv for kv in sorted(u.items())))
    print("U12_CONSTANTS tc2 %s" % " ".join("%s=%s" % kv for kv in sorted(tt.items())))
    if u != tt:
        fails.append("u12_vs_tc2")
    p = Params(iterations=12, xy_width=19, z_guard=6, out_width=12, amp_minus1=True)
    x0, atan, src = constants(p)
    zw = p.z_width
    packed = 0
    for i, a in enumerate(atan):
        packed |= a << (zw * i)
    want = {"PHASE_W": "12", "ITER": "12", "XY_W": "19", "Z_W": str(zw), "OUT_W": "12",
            "ROUND_SHIFT": str(p.round_shift), "X0": "19'h%x" % x0, "ATAN": "%d'h%x" % (zw * 12, packed)}
    print("U12_CONSTANTS spec %s (%s)" % (" ".join("%s=%s" % kv for kv in sorted(want.items())), src))
    for k, v in want.items():
        if u.get(k, "").lower() != v.lower():
            fails.append("spec_%s" % k)
    if set(u) != set(want):
        fails.append("param_names")
    print("U12_CONSTANTS %s" % ("ok" if not fails else "FAIL " + ",".join(fails)))
    return 0 if not fails else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
