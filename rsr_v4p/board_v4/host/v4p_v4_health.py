#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Board health check for RSR-v4P v4 (USR_ACCESS c5e94004, PING version 5).

Drives the exact clock-accurate clean Python reference model (rsr_v4p/model/rsr4p_v2_ref.py —
proven cycle-identical to v4 in clean operation by tb_rsr_v4p_v4) through the same 11 full-image
runs as v4p_v2_health.py / rsr_health_v32.py and checks every output word, exact clock stamp,
RSR_STAT counters (mask, pos, roving, cmp, mis, notready, alarm, nevents), UDP vs UART byte
equality, SEM 'S', STATUS, and PING.
"""
from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import struct
import sys
from datetime import datetime, timezone
from pathlib import Path

V4P_ROOT = Path(__file__).resolve().parents[2]
V32S_HOST = Path("/home/xdu/l/cordic_seu_work/20261123-lab-rsr-v32s/src/host")
sys.path.insert(0, str(V4P_ROOT / "model"))
sys.path.insert(0, str(V32S_HOST))

import rsr4p_v2_ref as M                           # noqa: E402
from cseu import proto as P                        # noqa: E402
from cseu import stim as S                         # noqa: E402
import cseu_rsr_v32 as R                           # noqa: E402

DRAIN = S.LATENCY + 8          # 23 (> max v4P latency 15)
DWELL = 16                     # RSR_CFG dwell=16 -> 256 samples per off-duty position
EVN = R.EV_MAX
RSR_SENT_CMD = 0x16
B = lambda *st: sum(1 << j for j in st)  # noqa: E731

RUNS = [
    ("run_en0",         (0, True, None),      1),
    ("run_en1",         (1, True, None),      1),
    ("run_en1_m3",      None,                 S.SLOW_M),
    ("run_mask5",       (1, True, B(5)),      1),
    ("run_mask0",       (1, True, B(0)),      1),
    ("run_mask12",      (1, True, B(12)),     1),
    ("run_mask0_12",    (1, True, B(0, 12)),  1),
    ("run_mask0_12_m3", None,                 S.SLOW_M),
    ("run_mask3_9",     (1, True, B(3, 9)),   1),
    ("run_mask3_6_9",   (1, True, B(3, 6, 9)), 1),
    ("run_recover",     (1, True, None),      1),
]

SCEN = {
    "run_en0":         (13, 16, False),
    "run_en1":         (12, 15, True),
    "run_en1_m3":      (12, 15, True),
    "run_mask5":       (11, 14, True),
    "run_mask0":       (11, 14, True),
    "run_mask12":      (11, 14, True),
    "run_mask0_12":    (10, 13, True),
    "run_mask0_12_m3": (10, 13, True),
    "run_mask3_9":     (10, 13, True),
    "run_mask3_6_9":   (10, 13, False),
    "run_recover":     (12, 15, True),
}


def stimulus():
    words, _where = S.layout()
    codes = [w & 0xFFF for w in words if (w >> 12) & 1]
    return words, codes


def n_rule(en: int, mask: int) -> int:
    k = bin(mask).count("1")
    if not en:
        return 13
    return 12 - k if k <= 2 else 13 - k


def settle_rb(r: M.Rsr4Pv2) -> None:
    """Between UART RSR_CFG and RUN, free-running sysclk settles the 13-stage rb chain."""
    for j in range(1, M.NST):
        r.rb_r[j] = min(M.popc(r.mask & ((1 << j) - 1)), r.nopt - 1)


def model_runs(words):
    ref = M.REF
    r, en, exp = None, 0, {}
    for tag, cfg, m in RUNS:
        if cfg is not None:
            en, clear, fmask = cfg
            if clear:
                r = M.Rsr4Pv2(r_max=2, stop_at_rmax=0, flush=16, drain=16, sweeps=1, ndec=2, dwell_fixed=0)
            if fmask is not None:
                r.step(0, 0, en=en, dwell=DWELL, force_load=1, force_mask=fmask, ce=0)
                settle_rb(r)
        slot, left, drain_left, step = 0, len(words), DRAIN, 0
        outs, launches = [], []
        notready, cmp_cnt, mis_cnt, n_in = 0, 0, 0, 0
        while True:
            in_stim = left > 0
            last = (not in_stim) and drain_left == 0
            w = words[slot] if in_stim else 0
            valid = 1 if (in_stim and bool((w >> 12) & 1)) else 0
            ready = r.ready(en)
            acc = 1 if (valid and ready) else 0
            out_prev = (r.valid_q, r.sin_q)
            r.step(valid, (w & 0xFFF) if valid else 0, en=en, dwell=DWELL, ce=1)
            if acc:
                launches.append(step)
            if out_prev[0]:
                outs.append((step + 1, out_prev[1]))
            if not ready:
                notready += 1
            if en and r.roving and r.ready(en):
                cmp_cnt += 1
            if r.mis_out_r or r.mis_ap_r or r.mis_ac_r or r.mis_top_r:
                mis_cnt += 1
            n_in += 1 if (valid and ready) else 0
            if in_stim and (ready or not valid):
                slot += 1
                left -= 1
            elif not in_stim and drain_left:
                drain_left -= 1
            step += 1
            if last:
                break
        lat = sorted({o[0] - s for o, s in zip(outs, launches)}) if len(launches) == len(outs) else None
        pipe_empty = all(s[4] == 0 for s in r.R) and (r.valid_q == 0)
        exp[tag] = dict(
            pipe_empty=pipe_empty, m=m, steps=step, outs=outs,
            n_in=n_in, n_launch=len(launches), cmp=cmp_cnt, mis=mis_cnt,
            notready=notready, events=[], mask=r.mask, pos=r.p,
            roving=bool(r.roving), alarm=bool(r.alarm),
            n_active=n_rule(en, r.mask), en=en, latencies=lat,
        )
    return exp, ref


def check_model(exp, ref, codes):
    probs = []
    for tag, cfg, _m in RUNS:
        e = exp[tag]
        na, lat, rov = SCEN[tag]
        if not e["pipe_empty"]:
            probs.append(f"{tag}: model pipeline not empty")
        if e["latencies"] != [lat]:
            probs.append(f"{tag}: model latencies {e['latencies']}, want [{lat}]")
        if e["n_active"] != na:
            probs.append(f"{tag}: model n_active {e['n_active']}, want {na}")
        if [v for _s, v in e["outs"]] != [ref[na][c] for c in codes]:
            probs.append(f"{tag}: model outputs differ from REF[{na}]")
        if e["mis"] or e["alarm"]:
            probs.append(f"{tag}: model not clean (mis={e['mis']}, alarm={e['alarm']})")
        if cfg is not None and cfg[2] is not None and e["mask"] != cfg[2]:
            probs.append(f"{tag}: model mask {e['mask']:04x} != forced {cfg[2]:04x}")
        exp_rov_eff = bool(e["en"] and e["roving"])
        if exp_rov_eff != rov or (rov and e["cmp"] <= 0) or (not rov and e["cmp"]):
            probs.append(f"{tag}: rov_eff={exp_rov_eff} cmp={e['cmp']} want rov={rov}")
        if e["n_launch"] != len(codes) or len(e["outs"]) != len(codes) or e["n_in"] != len(codes):
            probs.append(f"{tag}: launches={e['n_launch']} outs={len(e['outs'])} n_in={e['n_in']} valid={len(codes)}")
    return probs


def read_out(b, n_out, udp_addrs, tag_id, check_both=False):
    if not udp_addrs:
        return b.read_out_raw(0, n_out), None
    from cseu import udp as U
    raw, st = U.udp_read_out(b, 0, n_out, tag_id, udp_addrs[0], udp_addrs[1])
    info = {k: st.get(k) for k in ("resends", "rdout_fallback_words", "primary_missing_words")}
    if check_both:
        uart_raw = b.read_out_raw(0, n_out)
        info["udp_uart_equal"] = (raw == uart_raw)
    return raw, info


def one(b, words, codes, exp, ref, rec, udp_iface=""):
    fails = []
    udp_addrs = None
    if udp_iface:
        from cseu import udp as U
        udp_addrs = U.iface_addrs(udp_iface)

    def need(cond, msg):
        if not cond:
            fails.append(msg)

    ping = b.check_ping()
    rec["ping"] = ping
    need(ping["iterations"] == 13 and ping["out_width"] == 12 and ping["latency"] == R.LATENCY
         and ping["clk_mhz"] == 100, f"ping params {ping}")

    b.load_stim(words)
    crc = b.crc_stim(0, len(words))
    need(crc == P.crc_words16(words), f"stim crc {crc:08x} != host {P.crc_words16(words):08x}")
    spot = b.call(P.req_rd_stim(100, 8)).payload
    need(list(struct.unpack("<8H", spot)) == words[100:108], "rd_stim spot check")

    raws = {}
    for idx, (tag, cfg, m) in enumerate(RUNS, 1):
        e = exp[tag]
        if cfg is not None:
            en, clear, fmask = cfg
            b.rsr_cfg(en, DWELL, clear=clear)
            if fmask is not None:
                b.rsr_cfg(en, DWELL, force_load=True, force_mask=fmask)
        s = b.run(0, len(words), 0, m, DRAIN)
        n_out = len(e["outs"])
        raw, uinfo = read_out(b, n_out, udp_addrs, idx, check_both=(idx == 1 and bool(udp_addrs)))
        outs = P.parse_out_words(raw)
        st = b.rsr_stat()
        evs = b.rsr_ev(0, min(EVN, st["nevents"])) if st["nevents"] else []
        raws[tag] = raw
        gev = [(x["stamp"], x["type"], x["stage"], x["cand"]) for x in evs]
        rec[tag] = {
            "summary": s, "stat": st, "events": gev[:16], "n_out": len(outs), "udp": uinfo,
            "model": {k: v for k, v in e.items() if k != "outs"},
        }
        if uinfo and "udp_uart_equal" in uinfo:
            need(uinfo["udp_uart_equal"], f"{tag}: UDP vs UART output mismatch!")
        need(s["n_in"] == e["n_in"] and s["n_out"] == n_out and s["out_words"] == n_out,
             f"{tag} counts n_in {s['n_in']}/{e['n_in']} n_out {s['n_out']}/{n_out} words {s['out_words']}")
        need(s["ce_count"] == e["steps"], f"{tag} ce_count {s['ce_count']} != model {e['steps']}")
        need(s["mismatch"] == 0 and s["lat_err"] == 0 and s["underflow"] == 0
             and not s["fifo_ovf"] and not s["out_ovf"], f"{tag} summary {s}")
        if m > 1:
            need(s["clk_count"] >= m * (len(words) + DRAIN), f"{tag} clk_count {s['clk_count']}")
        want = [(stp & 0xFFFFF, v) for stp, v in e["outs"]]
        need(outs == want,
             f"{tag}: {sum(1 for a, c in zip(outs, want) if a != c) + abs(len(outs) - len(want))}/{n_out} words differ from model")
        na = SCEN[tag][0]
        need([v for _s, v in outs] == [ref[na][c] for c in codes], f"{tag}: outputs differ from REF[{na}]")
        for k in ("mask", "pos", "roving", "cmp", "mis", "notready", "alarm"):
            need(st[k] == e[k], f"{tag} RSR_STAT {k} {st[k]!r} != model {e[k]!r}")
        need(st["nevents"] == 0 and gev == [], f"{tag} unexpected events {gev[:6]}")
        need(not st["ev_ovf"] and not st["evq_ovf"] and st["src"] == 0, f"{tag} flags/src {st}")
        need(all(outs[i][0] < outs[i + 1][0] for i in range(len(outs) - 1)), f"{tag} stamps not increasing")
    rec["raw_runs"] = raws

    rep = b.xfer(P.frame(RSR_SENT_CMD))
    rec["rsr_sent_nak"] = rep.nak
    need(rep.nak == (RSR_SENT_CMD, "unknown command"), f"RSR_SENT NAK {rep.nak!r}")
    sem_s = b.sem("S").payload.decode("ascii", "replace")
    rec["sem_S"] = sem_s
    need("SC" in sem_s, f"sem S status {sem_s!r}")
    stt = b.status().status()
    rec["status"] = stt
    need(not stt.get("uncorrectable"), "status uncorrectable set")
    need(b.check_ping() == ping, "ping after runs differs")
    return fails


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--port")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--udp", default="", help="UDP interface (e.g. enp4s0); empty = UART RD_OUT")
    ap.add_argument("--expect-usr", help="USR_ACCESS of the build, 8 hex digits")
    ap.add_argument("--expect-dna", default="", help="DNA_PORT value (15 hex digits)")
    ap.add_argument("--out")
    ap.add_argument("--repeat", type=int, default=1)
    ap.add_argument("--model", action="store_true")
    a = ap.parse_args(argv)

    words, codes = stimulus()
    exp, ref = model_runs(words)
    mprobs = check_model(exp, ref, codes)
    if a.model:
        for tag, e in exp.items():
            print(f"V4P4_HEALTH model {tag:<15s} m={e['m']} steps={e['steps']:5d} n_in={e['n_in']:5d} "
                  f"outs={len(e['outs']):5d} cmp={e['cmp']:5d} mis={e['mis']} nr={e['notready']:3d} "
                  f"mask={e['mask']:04x} pos={e['pos']:2d} rov={int(e['roving'])} alm={int(e['alarm'])} "
                  f"REF[{e['n_active']}] lat={e['latencies']}")
        print("V4P4_HEALTH model " + ("ok" if not mprobs else "PROBLEM: " + "; ".join(mprobs)))
        return 0 if not mprobs else 1

    if not (a.port and a.expect_usr and a.out):
        ap.error("--port, --expect-usr, and --out are required for a board run")
    if mprobs:
        print("V4P4_HEALTH FAIL model: " + "; ".join(mprobs))
        return 1

    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    stim_sha = hashlib.sha256("".join(f"{w:04x}\n" for w in words).encode("ascii")).hexdigest()
    log = []
    b = R.RsrBoardV31(a.port, a.baud, log=log.append)
    all_ok = True
    try:
        for i in range(a.repeat):
            rec = {
                "i": i, "ts": datetime.now(timezone.utc).isoformat(timespec="seconds"),
                "stim_sha256": stim_sha, "n_slots": len(words), "n_valid": len(codes),
                "r_max": 2, "dwell": DWELL, "drain": DRAIN, "udp": a.udp or None,
            }
            try:
                fails = one(b, words, codes, exp, ref, rec, udp_iface=a.udp)
            except Exception as exc:
                fails = [f"exception {exc!r}"]
            if rec.get("ping", {}).get("usr_access") != a.expect_usr.lower():
                fails.append(f"USR_ACCESS {rec.get('ping', {}).get('usr_access')} != {a.expect_usr}")
            if a.expect_dna and rec.get("ping", {}).get("dna") != a.expect_dna.lower():
                fails.append(f"DNA {rec.get('ping', {}).get('dna')} != {a.expect_dna}")
            raws = rec.pop("raw_runs", None)
            if raws:
                with gzip.GzipFile(out / f"v4p4_health_{i}_out.bin.gz", "wb", mtime=0) as gz:
                    for tag, _c, _m in RUNS:
                        if tag in raws:
                            gz.write(raws[tag])
            rec["fails"] = fails
            (out / f"v4p4_health_{i}.json").write_text(json.dumps(rec, indent=1, default=str), encoding="utf-8")
            print(f"V4P4_HEALTH {i} {'PASS' if not fails else 'FAIL'} "
                  f"usr={rec.get('ping', {}).get('usr_access')} dna={rec.get('ping', {}).get('dna')} "
                  f"{'; '.join(fails)}", flush=True)
            all_ok = all_ok and not fails
    finally:
        b.close()
        (out / "v4p4_health_xfer_log.json").write_text(json.dumps(log, indent=1, default=str), encoding="utf-8")
    print("V4P4_HEALTH " + ("PASS" if all_ok else "FAIL"))
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
