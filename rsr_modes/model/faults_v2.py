"""The 12 self-test cases of rsr_v4p/model/rsr4p_v2_ref.py (_run_fault_self_tests), as factories.

Bodies copied unchanged from rsr4p_v2_ref.py lines 500-586; each factory returns a fresh fault_fn (f_two_seq
keeps a cycle counter).  They act on the stage-input tuples (x, y, z, f, v), the signatures, the stage outputs
after the adder (post_rot) and the comparator outputs, so they apply to every mode of rsr_modes_ref unchanged.
CASES = (name, factory, cycles, v2 expected mask or None, v2 expected alarm)."""
from __future__ import annotations


def mk_clean():
    return None


def mk_in01_st8():
    def f(ctx):
        byp = ctx["byp"]
        if not ((byp >> 8) & 1):
            x, y, z, n, v = ctx["a_in"][9]
            ctx["a_in"][9] = (x, y ^ (1 << 16), z, n, v)
            if (byp >> 9) & 1:
                x, y, z, n, v = ctx["a_in"][10]
                ctx["a_in"][10] = (x, y ^ (1 << 16), z, n, v)
    return f


def mk_in12_st2():
    def f(ctx):
        byp = ctx["byp"]
        if not ((byp >> 2) & 1) and ((byp >> 3) & 1):
            x, y, z, n, v = ctx["a_in"][4]
            ctx["a_in"][4] = (x, y, z ^ (1 << 12), n, v)
            if (byp >> 4) & 1:
                x, y, z, n, v = ctx["a_in"][5]
                ctx["a_in"][5] = (x, y, z ^ (1 << 12), n, v)
    return f


def mk_in123_st2():
    def f(ctx):
        byp = ctx["byp"]
        if not ((byp >> 2) & 1) and ((byp >> 3) & 1):
            x, y, z, n, v = ctx["a_in"][4]
            ctx["a_in"][4] = (x, y, z ^ (1 << 12), n, v)
            if (byp >> 4) & 1:
                x, y, z, n, v = ctx["a_in"][5]
                ctx["a_in"][5] = (x, y, z ^ (1 << 12), n, v)
                if (byp >> 5) & 1:
                    x, y, z, n, v = ctx["a_in"][6]
                    ctx["a_in"][6] = (x, y, z ^ (1 << 12), n, v)
    return f


def mk_st12_in0():
    def f(ctx):
        if not ((ctx["byp"] >> 11) & 1):
            x, y, z, n, v = ctx["a_in"][12]
            ctx["a_in"][12] = (x, y ^ (1 << 14), z, n, v)
    return f


def mk_st12_in1():
    def f(ctx):
        if ((ctx["byp"] >> 11) & 1) and not ((ctx["byp"] >> 10) & 1):
            x, y, z, n, v = ctx["a_in"][12]
            ctx["a_in"][12] = (x ^ (1 << 15), y, z, n, v)
    return f


def mk_st12_postmux():
    def f(ctx):
        x, y, z, n, v = ctx["a_in"][12]
        ctx["a_in"][12] = (x, y ^ (1 << 12), z, n, v)
    return f


def mk_st6_burst():
    def f(ctx):
        def post_rot(R_next):
            x, y, z, n, v = R_next[7]
            R_next[7] = (x, y, z ^ (0x3F << 12), n, v)
        ctx["post_rot"] = post_rot
    return f


def mk_sq_out11():
    def f(ctx):
        ctx["sq_out"][11] ^= 0x1
    return f


def mk_sa5():
    def f(ctx):
        def post_sa(sa, va):
            sa[5] ^= 0x4
        ctx["post_sa"] = post_sa
    return f


def mk_cmp_stuck():
    def f(ctx):
        ctx["post_cmp"] = lambda mo, ma, mc, mt: (1, ma, mc, mt)
    return f


def mk_two_seq():
    t_box = [0]

    def f(ctx):
        t_box[0] += 1
        byp = ctx["byp"]
        if not ((byp >> 3) & 1):
            x, y, z, n, v = ctx["a_in"][4]
            ctx["a_in"][4] = (x ^ (1 << 14), y, z, n, v)
            if (byp >> 4) & 1:
                x, y, z, n, v = ctx["a_in"][5]
                ctx["a_in"][5] = (x ^ (1 << 14), y, z, n, v)
        if t_box[0] >= 12000 and ((byp >> 11) & 1) and not ((byp >> 10) & 1):
            x, y, z, n, v = ctx["a_in"][12]
            ctx["a_in"][12] = (x, y ^ (1 << 11), z, n, v)
    return f


CASES = (
    ("1. Clean roving (no fault)", mk_clean, 6000, 0, 0),
    ("2. Mech-A1: R[9]->{st9.in0,st10.in1} (870)", mk_in01_st8, 24000, 1 << 8, 0),
    ("3. Mech-A2: R[3]->{st4.in1,st5.in2} (949)", mk_in12_st2, 24000, (1 << 4) | (1 << 5), 0),
    ("4. Mech-A3: R[3]->{in1,in2,in3} -> safe A", mk_in123_st2, 36000, (1 << 4) | (1 << 5), 1),
    ("5. Mech-C1: st[12].in0 MUX fault (818)", mk_st12_in0, 24000, 1 << 11, 0),
    ("6. Mech-C2: st[12].in1 MUX fault (290/620)", mk_st12_in1, 24000, 1 << 12, 0),
    ("7. Mech-C3: st[12] post-MUX rollback", mk_st12_postmux, 24000, 1 << 12, 0),
    ("8. Mech-SIG0: st[6] 6-bit carry burst (331)", mk_st6_burst, 24000, 1 << 6, 0),
    ("9. Observer sq_out[11] fault", mk_sq_out11, 24000, 1 << 11, 0),
    ("10. Observer sa[5] fault", mk_sa5, 24000, 1 << 5, 0),
    ("11. Global comparator stuck-1 -> NDEC alarm", mk_cmp_stuck, 24000, 0, 1),
    ("12. Sequential 2-fault (st3 trunk + st12.in1)", mk_two_seq, 40000, (1 << 3) | (1 << 12), 0),
)
