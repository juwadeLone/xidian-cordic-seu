#!/usr/bin/env python3
"""Generate rsr_modes/sim/inj_cases.svh from campaigns/20261205-lab-rsr-modes/task/c_sample.tsv.

cls 0 (R0, TASK.md section 2.6): input-register stuck points, forced as constant
bit-selects on the R[0] bus wires (Rz[0][12] / Rx[0][12] / Ry[0][12] / Rn[0]).
Observed fact: in the first P2A_r2 trial run (06d73614d), a cls=0 whole-net
expression force on dut.Rx[0] followed by release dut.Rx[0] left dut.Rx[0]
stuck in the immediately following cls=1/cls=2 cases for CV/LR/LV/HV
(outcome=alarm, tail_bad=1998/4096 on CV); switching cls=0 to constant
bit-select forces on the R[0] bus wires plus defensive releases in
clear_faults() eliminated the contamination in 1fd9a7507 (and keeps
z0/x0/y0/neg0 plain regs).
cls 1 (CA) / cls 2 (CQ): the c_sample.tsv rows in file order per mode.
  CA -> dut.g_st[<stage>].u_st.d_<field>[<bit>]  (adder output, pre-register)
  CQ -> dut.R<field>[<stage+1>][<bit>]          (output register)

Every default: branch of inj_force / inj_release / inj_target_info is a
$fatal, so an out-of-range (cls, idx) can never silently pass.

Usage: python3 -I -B rsr_modes/sim/gen_inj_cases.py [--check]
  default : rewrite inj_cases.svh
  --check : byte-compare the generated content with inj_cases.svh;
            print GEN_INJ_CASES CHECK PASS or exit 1.
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TSV = ROOT / "campaigns/20261205-lab-rsr-modes/task/c_sample.tsv"
OUT = ROOT / "rsr_modes/sim/inj_cases.svh"

FATAL = '$fatal(1, "inj: invalid mode=%0s cls=%0d idx=%0d", MODE, cls, idx);'

# R0 stuck points per TASK.md 2.6: (register, bit, stuck value); idx = list order.
# z0/x0/y0 are 18/19-bit regs; neg0 is 1 bit.  Forces are constant bit-selects
# on the corresponding R[0] bus wire (Rn[0] is forced whole, it is 1 bit).
R0_ORDER = ("CR", "HR", "CV", "LV", "HV", "LR")
R0 = {
    "CR": [("z0", 12, 0), ("z0", 12, 1), ("neg0", None, 0), ("neg0", None, 1)],
    "HR": [("z0", 12, 0), ("z0", 12, 1)],
    "CV": [("x0", 12, 0), ("x0", 12, 1), ("y0", 12, 0), ("y0", 12, 1)],
    "LV": [("x0", 12, 0), ("x0", 12, 1), ("y0", 12, 0), ("y0", 12, 1)],
    "HV": [("x0", 12, 0), ("x0", 12, 1), ("y0", 12, 0), ("y0", 12, 1)],
    "LR": [("x0", 12, 0), ("x0", 12, 1), ("y0", 12, 0), ("y0", 12, 1),
           ("z0", 12, 0), ("z0", 12, 1)],
}

# R[0] bus wire name per register; cls-0 force/release/target path is a constant
# bit-select on that wire (see module docstring for the observed P2A_r2
# cls=0 -> cls=1/cls=2 contamination).
R0_BUS = {"z0": "Rz", "x0": "Rx", "y0": "Ry", "neg0": "Rn"}

RF = {"x": "x", "y": "y", "z": "z"}
RB = {"x": "Rx", "y": "Ry", "z": "Rz"}


def r0_path(reg, bit):
    if reg == "neg0":
        return "dut.Rn[0]"
    return "dut.%s[0][%d]" % (R0_BUS[reg], bit)


def r0_force(reg, bit, val):
    return "force %s = 1'b%d;" % (r0_path(reg, bit), val)


def r0_release(reg, bit):
    return "release %s;" % r0_path(reg, bit)


def r0_target(reg, bit):
    return r0_path(reg, bit)


def load_c_rows():
    """c_sample.tsv -> {mode: [(stage, field, bit, c), ...]} in file order."""
    rows = {}
    order = []
    lines = TSV.read_text(encoding="ascii").splitlines()
    for ln in lines[1:]:
        if not ln.strip():
            continue
        f = ln.split("\t")
        mode, stage, field, bit, c = f[0], int(f[1]), f[2], int(f[3]), int(f[4])
        if mode not in rows:
            rows[mode] = []
            order.append(mode)
        rows[mode].append((stage, field, bit, c))
    return order, rows


def emit_mode_cases(mode_list, bodies):
    """Emit `case (MODE)` arms.  bodies[mode] = list of per-idx statement lists."""
    out = []
    for mode in mode_list:
        out.append('                "%s": case (idx)' % mode)
        for i, stmts in enumerate(bodies[mode]):
            if len(stmts) == 1:
                out.append("                    %d: %s" % (i, stmts[0]))
            else:
                out.append("                    %d: begin %s end" % (i, " ".join(stmts)))
        out.append("                    default: %s endcase" % FATAL)
    out.append("                default: %s endcase" % FATAL)
    return out


def emit_task(name, args, cls_blocks):
    """cls_blocks: list of (cls_id, mode_list, bodies) in cls order 0,1,2."""
    out = ["task %s(%s);" % (name, args), "    begin", "        case (cls)"]
    for cid, mode_list, bodies in cls_blocks:
        out.append("            %d: begin case (MODE)" % cid)
        out.extend(emit_mode_cases(mode_list, bodies))
        out.append("            end")
    out.append("            default: %s" % FATAL)
    out.append("        endcase")
    out.append("    end")
    out.append("endtask")
    return out


def c_bodies(rows, cls):
    """Per-mode per-idx statement lists for cls 1 (CA) or 2 (CQ)."""
    bodies = {}
    for mode, rws in rows.items():
        bodies[mode] = []
        for (stage, field, bit, c) in rws:
            if cls == 1:
                path = "dut.g_st[%d].u_st.d_%s[%d]" % (stage, field, bit)
            else:
                path = "dut.%s[%d][%d]" % (RB[field], stage + 1, bit)
            bodies[mode].append(["force %s = 1'b%d;" % (path, c)])
    return bodies


def c_release_bodies(rows, cls):
    bodies = {}
    for mode, rws in rows.items():
        bodies[mode] = []
        for (stage, field, bit, c) in rws:
            if cls == 1:
                path = "dut.g_st[%d].u_st.d_%s[%d]" % (stage, field, bit)
            else:
                path = "dut.%s[%d][%d]" % (RB[field], stage + 1, bit)
            bodies[mode].append(["release %s;" % path])
    return bodies


def c_info_bodies(rows, cls):
    bodies = {}
    for mode, rws in rows.items():
        bodies[mode] = []
        for (stage, field, bit, c) in rws:
            if cls == 1:
                path = "dut.g_st[%d].u_st.d_%s[%d]" % (stage, field, bit)
            else:
                path = "dut.%s[%d][%d]" % (RB[field], stage + 1, bit)
            bodies[mode].append(['target = "%s";' % path, "stuck_val = %d;" % c])
    return bodies


def r0_bodies(which):
    """which: 'force' | 'release' | 'info'."""
    bodies = {}
    for mode in R0_ORDER:
        bodies[mode] = []
        for (reg, bit, val) in R0[mode]:
            if which == "force":
                bodies[mode].append([r0_force(reg, bit, val)])
            elif which == "release":
                bodies[mode].append([r0_release(reg, bit)])
            else:
                bodies[mode].append(['target = "%s";' % r0_target(reg, bit),
                                      "stuck_val = %d;" % val])
    return bodies


def generate():
    c_order, c_rows = load_c_rows()
    L = []
    A = L.append
    A("// Generated by rsr_modes/sim/gen_inj_cases.py from")
    A("// campaigns/20261205-lab-rsr-modes/task/c_sample.tsv (fixed, seed 20261205).")
    A("// cls: 0=R0 register stuck, 1=CA adder-output stuck, 2=CQ register-output stuck.")
    A("// Do not edit by hand; regenerate: python3 -I -B rsr_modes/sim/gen_inj_cases.py")
    A("function integer inj_r0_count();")
    A("    begin case (MODE)")
    for mode in R0_ORDER:
        A('        "%s": inj_r0_count = %d;' % (mode, len(R0[mode])))
    A("        default: inj_r0_count = 0; endcase end")
    A("endfunction")
    A("function integer inj_c_rows();")
    A("    begin case (MODE)")
    for mode in c_order:
        A('        "%s": inj_c_rows = %d;' % (mode, len(c_rows[mode])))
    A("        default: inj_c_rows = 0; endcase end")
    A("endfunction")

    # inj_force
    L.extend(emit_task("inj_force", "input integer cls, input integer idx", [
        (0, R0_ORDER, r0_bodies("force")),
        (1, c_order, c_bodies(c_rows, 1)),
        (2, c_order, c_bodies(c_rows, 2)),
    ]))
    L.append("")

    # inj_release
    L.extend(emit_task("inj_release", "input integer cls, input integer idx", [
        (0, R0_ORDER, r0_bodies("release")),
        (1, c_order, c_release_bodies(c_rows, 1)),
        (2, c_order, c_release_bodies(c_rows, 2)),
    ]))
    L.append("")

    # inj_target_info
    L.extend(emit_task("inj_target_info",
                       "input integer cls, input integer idx, output string target, output integer stuck_val",
                       [
                           (0, R0_ORDER, r0_bodies("info")),
                           (1, c_order, c_info_bodies(c_rows, 1)),
                           (2, c_order, c_info_bodies(c_rows, 2)),
                       ]))
    return "\n".join(L) + "\n"


def main():
    text = generate()
    if "--check" in sys.argv[1:]:
        cur = OUT.read_bytes() if OUT.exists() else b""
        if cur == text.encode("ascii"):
            print("GEN_INJ_CASES CHECK PASS")
            return
        print("GEN_INJ_CASES CHECK FAIL: %s differs; run without --check to regenerate"
              % OUT.name)
        sys.exit(1)
    OUT.write_bytes(text.encode("ascii"))
    print("GEN_INJ_CASES wrote %s (%d bytes)" % (OUT, len(text.encode("ascii"))))


if __name__ == "__main__":
    main()
