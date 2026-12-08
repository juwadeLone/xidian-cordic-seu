#!/usr/bin/env python3
"""Build temporary CR-full augmented HV RSR ledgers for offline rescoring.

This copies the exact augmentation logic of rsr_modes/board/host/rescore_hv_cr.py:
original immutable ledgers are read-only; only wrong_legal/last_wrong for the five
re-run verification targets are substituted from work/hv_fix/rerun_5.  The outputs
are new analysis inputs under work/fix2/rescore/hv_inputs, never replacements for
the original ledgers.
"""
import hashlib
import json
from pathlib import Path

ROOT = Path('/home/xdu/l/cordic_seu_work/20261207-modes-board-fix/work')
ORIG = Path('/home/xdu/JuWade_research/cordic_error/modes_board/runs/HV')
OUT = ROOT / 'fix2/rescore/hv_inputs'
OUT.mkdir(parents=True, exist_ok=True)

def load(p):
    return [json.loads(x) for x in Path(p).read_text(encoding='utf-8').splitlines() if x.strip()]

def sha(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()

rerun_a = {r['shot']: r for r in load(ROOT / 'hv_fix/rerun_5/phase_a/shots.jsonl')}
rerun_b = {r['trial']: r for r in load(ROOT / 'hv_fix/rerun_5/phase_b/trials.jsonl')}

src_a = ORIG / 'phase_a_rsr/shots.jsonl'
src_b = ORIG / 'phase_b_rsr/run/trials.jsonl'
out_a = OUT / 'rsr_phase_a_cr_full.jsonl'
out_b = OUT / 'rsr_phase_b_cr_full.jsonl'

used_a = []
recs_a = []
for r in load(src_a):
    rf = json.loads(json.dumps(r))
    if r['shot'] in rerun_a:
        rr = rerun_a[r['shot']]
        for tag in ('A', 'B'):
            if tag in rr and tag in rf:
                rf[tag]['wrong_legal'] = rr[tag]['wrong_legal']
                rf[tag]['last_wrong'] = rr[tag]['last_wrong']
        used_a.append(r['shot'])
    recs_a.append(rf)
out_a.write_text('\n'.join(json.dumps(r, separators=(',', ':')) for r in recs_a) + '\n', encoding='utf-8')

used_b = []
recs_b = []
for r in load(src_b):
    rf = json.loads(json.dumps(r))
    if r['trial'] in rerun_b:
        rr = rerun_b[r['trial']]
        for si in (0, 1):
            for tag in ('A', 'B'):
                rf['steps'][si][tag]['wrong_legal'] = rr['steps'][si][tag]['wrong_legal']
                rf['steps'][si][tag]['last_wrong'] = rr['steps'][si][tag]['last_wrong']
        used_b.append(r['trial'])
    recs_b.append(rf)
out_b.write_text('\n'.join(json.dumps(r, separators=(',', ':')) for r in recs_b) + '\n', encoding='utf-8')

prov = {
    'note': 'temporary offline analysis inputs; original ledgers untouched',
    'sources': {str(p): {'sha256': sha(p), 'bytes': Path(p).stat().st_size} for p in [
        src_a, src_b, ROOT / 'hv_fix/rerun_5/phase_a/shots.jsonl', ROOT / 'hv_fix/rerun_5/phase_b/trials.jsonl']},
    'outputs': {str(p): {'sha256': sha(p), 'bytes': p.stat().st_size} for p in [out_a, out_b]},
    'substituted_phase_a_shots': used_a,
    'substituted_phase_b_trials': used_b,
}
(OUT / 'PROVENANCE.json').write_text(json.dumps(prov, indent=2) + '\n', encoding='utf-8')
print('HV_AUGMENTED_INPUTS', out_a, out_b, 'used_a', used_a, 'used_b', used_b)
