#!/usr/bin/env python3
import json
from pathlib import Path

WORK=Path('/home/xdu/l/cordic_seu_work/20261207-modes-board-fix/work')
OUT=WORK/'fix2/rescore'
MODES=['cv','lr','lv','hr','hv']

def load_old(ml):
    if ml!='hv':
        d=json.loads((WORK/ml.upper()/f'{ml}_paper_stats.json').read_text())
        return d['rsr'], d['tmrd'], str(WORK/ml.upper()/f'{ml}_paper_stats.json')
    rr=json.loads((WORK/'hv_fix/rescore_cr/hv_rescore_cr.json').read_text())['rsr_cr_full']
    tt=json.loads((WORK/'hv_fix/tmrd_new_stats.json').read_text())
    return rr, tt, 'hv_fix/rescore_cr/hv_rescore_cr.json::rsr_cr_full + hv_fix/tmrd_new_stats.json'

def pct(x): return '—' if x is None else f'{100*x:.6f}%'
def num(x):
    if x is None: return '—'
    if isinstance(x,float): return f'{x:.6g}'
    return str(x)
def recn(r):
    x=r.get('recovery_transient',{}).get('last_wrong_clks',{})
    return x.get('n'),x.get('p50')
def tolrow(r,E):
    x=r.get('tolerance_curve',{}).get(str(E),{})
    return x.get('count'),x.get('rate')

summary={}
for ml in MODES:
    old_r,old_t,old_src=load_old(ml)
    new_r=json.loads((OUT/f'{ml}_rsr_stats_x.json').read_text())
    new_t=json.loads((OUT/f'{ml}_tmrd_stats_new.json').read_text())
    lines=[]
    lines.append(f'# {ml.upper()} offline rule-X rescore comparison\n')
    lines.append(f'Old source: `{old_src}`\n')
    lines.append(f'New RSR: `fix2/rescore/{ml}_rsr_stats_x.json`; new TMR-D: `fix2/rescore/{ml}_tmrd_stats_new.json`\n')
    lines.append('## RSR key numbers (old pre-rule-X CR baseline vs new rule X)\n')
    lines.append('| metric | old | new |\n|---|---:|---:|')
    rows=[
      ('valid',old_r.get('valid'),new_r.get('valid')),('U',old_r.get('U'),new_r.get('U')),('N',old_r.get('N'),new_r.get('N')),('T',old_r.get('T'),new_r.get('T')),('A',old_r.get('A'),new_r.get('A')),('F',old_r.get('F'),new_r.get('F')),
      ('q',pct(old_r.get('q')),pct(new_r.get('q'))),('sigma',num(old_r.get('sigma')),num(new_r.get('sigma'))),('q_with_hang',pct(old_r.get('q_with_hang')),pct(new_r.get('q_with_hang'))),
      ('phase-B p_hat',pct(old_r.get('phase_b',{}).get('p_hat')),pct(new_r.get('phase_b',{}).get('p_hat'))),('phase-B u',pct(old_r.get('phase_b',{}).get('u')),pct(new_r.get('phase_b',{}).get('u'))),
      ('two-eviction recovered T',old_r.get('phase_b',{}).get('recovered_2evict_T_total'),new_r.get('phase_b',{}).get('recovered_2evict_T_total')),
      ('throughput',pct(old_r.get('throughput',{}).get('effective_throughput')),pct(new_r.get('throughput',{}).get('effective_throughput'))),
    ]
    rn_o,rn_n=recn(old_r),recn(new_r)
    rows.append(('recovery transient n / p50 cycles',f'{rn_o[0]} / {rn_o[1]}',f'{rn_n[0]} / {rn_n[1]}'))
    for k,a,b in rows: lines.append(f'| {k} | {a} | {b} |')
    lines.append('\n## RSR tolerance rates (m >= E)\n')
    lines.append('| E | old count/rate | new count/rate |\n|---:|---:|---:|')
    for E in (1,2,3,4,8,16,32,64,128,256,512,1024):
        co,ro=tolrow(old_r,E); cn,rn=tolrow(new_r,E)
        lines.append(f'| {E} | {co} / {pct(ro)} | {cn} / {pct(rn)} |')
    lines.append('\n## TMR-D key numbers and tolerance (old vs new max_abs_lsb rule)\n')
    lines.append('| metric | old | new |\n|---|---:|---:|')
    for label,key in [('valid','valid'),('U','U'),('N','N'),('T','T'),('F','F')]:
        lines.append(f'| {label} | {old_t.get(key)} | {new_t.get(key)} |')
    for label in [('q','q'),('sigma','sigma')]:
        lines.append(f'| {label} | {pct(old_t.get(label)) if label=="q" else num(old_t.get(label))} | {pct(new_t.get(label)) if label=="q" else num(new_t.get(label))} |')
    lines.append(f"| phase-B p_hat | {pct(old_t.get('phase_b',{}).get('p_hat'))} | {pct(new_t.get('phase_b',{}).get('p_hat'))} |")
    lines.append(f"| phase-B u | {pct(old_t.get('phase_b',{}).get('u'))} | {pct(new_t.get('phase_b',{}).get('u'))} |")
    lines.append('\n| E | old count/rate | new count/rate |\n|---:|---:|---:|')
    for E in (1,2,3,4,8,16,32,64,128,256,512,1024):
        co,ro=tolrow(old_t,E); cn,rn=tolrow(new_t,E)
        lines.append(f'| {E} | {co} / {pct(ro)} | {cn} / {pct(rn)} |')
    (OUT/f'compare_{ml}.md').write_text('\n'.join(lines)+'\n')

    rc=new_r.get('clause_i_reclassified',[])
    rl=[f'# {ml.upper()} rule-X reclassification list\n',
        '| shot | sem_n | group | raw_label | pre-rule-X final | new final | runs violated | n_out A/B vs n_expected | clause_i | margin |',
        '|---|---|---|---|---|---|---|---|---|---:|']
    for x in rc:
        rl.append('| {shot} | {sem_n} | {group} | {raw_label} | {pre} | {final_label} | {runs} | A {noa}/{nea}; B {nob}/{neb} | {clause_i} | {margin} |'.format(
            shot=x.get('shot'),sem_n=x.get('sem_n'),group=x.get('group'),raw_label=x.get('raw_label'),pre=x.get('pre_rulex_final_label',''),final_label=x.get('final_label'),runs='+'.join(x.get('runs_violated',[])),noa=x.get('n_out_A'),nea=x.get('n_expected_A'),nob=x.get('n_out_B'),neb=x.get('n_expected_B'),clause_i=x.get('clause_i'),margin=x.get('margin')))
    if not rc: rl.append('| — | — | — | — | — | — | — | — | — | — |')
    (OUT/f'reclass_{ml}.md').write_text('\n'.join(rl)+'\n')
    summary[ml]={
      'rsr_old':{'q':old_r.get('q'),'sigma':old_r.get('sigma'),'p_hat':old_r.get('phase_b',{}).get('p_hat'),'u':old_r.get('phase_b',{}).get('u'),'recovery_n':rn_o[0],'recovery_p50':rn_o[1]},
      'rsr_new':{'q':new_r.get('q'),'sigma':new_r.get('sigma'),'p_hat':new_r.get('phase_b',{}).get('p_hat'),'u':new_r.get('phase_b',{}).get('u'),'recovery_n':rn_n[0],'recovery_p50':rn_n[1]},
      'tmrd_old':{'q':old_t.get('q'),'p_hat':old_t.get('phase_b',{}).get('p_hat'),'u':old_t.get('phase_b',{}).get('u'),'tol512':old_t.get('tolerance_curve',{}).get('512'),'tol1024':old_t.get('tolerance_curve',{}).get('1024')},
      'tmrd_new':{'q':new_t.get('q'),'p_hat':new_t.get('phase_b',{}).get('p_hat'),'u':new_t.get('phase_b',{}).get('u'),'tol512':new_t.get('tolerance_curve',{}).get('512'),'tol1024':new_t.get('tolerance_curve',{}).get('1024')},
      'reclassified':[x.get('shot') for x in rc],
    }
(OUT/'rescore_summary.json').write_text(json.dumps(summary,indent=2)+'\n')
print('COMPARE_WRITTEN',OUT)
for ml in MODES: print(ml,summary[ml])
