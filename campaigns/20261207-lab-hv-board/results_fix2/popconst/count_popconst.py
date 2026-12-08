#!/usr/bin/env python3
"""Report-only comparison of e358b9f7d vs 84321ae0e TMR-D classifiers.
Counts rows that leave the injectable planes because hierarchical constant objects are ignored."""
import csv,gzip,json,subprocess,tempfile,importlib.util
from pathlib import Path
from collections import Counter
WT='/home/xdu/l/cordic_seu_work/20261207-modes-board-fix/src'
WORK=Path('/home/xdu/l/cordic_seu_work/20261207-modes-board-fix/work')
OUT=WORK/'fix2/popconst'; OUT.mkdir(exist_ok=True,parents=True)
def load(rev,name):
    src=subprocess.check_output(['git','-C',WT,'show',f'{rev}:rsr_modes/board/mapping/modes_tmrd_targets.py'])
    p=Path(tempfile.mkstemp(prefix='tmrdcls_',suffix='.py')[1]); p.write_bytes(src)
    sp=importlib.util.spec_from_file_location(name,p); m=importlib.util.module_from_spec(sp); sp.loader.exec_module(m); return m
old=load('e358b9f7d','tmrd_old'); new=load('84321ae0e','tmrd_new')
POP={'tmr_a','tmr_b','tmr_c','tmr_vot','shared'}
def bp(ml): return (WORK/'hv_fix/census_tmrd/census/census_bits.tsv.gz') if ml=='hv' else (WORK/ml.upper()/'census_tmrd/census/census_bits.tsv.gz')
summary={}
lines=['# TMR-D population constant-net classifier report (e358b9f7d -> 84321ae0e)','',
'This is report-only: no population is changed.  “Excluded” means a dut_columns routing bit classified in an injectable plane by e358b9f7d but outside the injectable planes by 84321ae0e.  “Const-touching rows with subclass refinement” are rows whose classification detail changes after hierarchical `*/<const0|1>` objects are ignored but which remain in the same injectable plane.','',
'| mode | excluded bits | old plane/class distribution | const-touching rows with subclass refinement |','|---|---:|---|---:|']
for ml in ['cv','lr','lv','hr','hv']:
    rows=list(csv.DictReader(gzip.open(bp(ml),'rt',encoding='utf-8'),delimiter='\t'))
    sel=[]; changed_same=0; oldctr=Counter(); newctr=Counter()
    for r in rows:
        if r.get('population')!='dut_columns': continue
        oc=old.classify_row(r); nc=new.classify_row(r)
        if oc!=nc and oc[0]==nc[0] and oc[0] in POP: changed_same+=1
        if oc[0] in POP and nc[0] not in POP:
            sel.append((r,oc,nc)); oldctr[(oc[0],oc[1])]+=1; newctr[(nc[0],nc[1])]+=1
    with (OUT/f'{ml}_const_excluded_rows.tsv').open('w',encoding='utf-8',newline='') as f:
        w=csv.writer(f,delimiter='\t')
        w.writerow(['sem_n','la','wd','bit','class','category','objects','old_plane','old_subclass','old_stage','new_plane','new_subclass'])
        for r,oc,nc in sel:
            w.writerow([r.get('sem_n'),r.get('la'),r.get('wd'),r.get('bit'),r.get('class'),r.get('category'),r.get('objects'),oc[0],oc[1],oc[2],nc[0],nc[1]])
    summary[ml]={'n_excluded_const_rows':len(sel),'old_plane_subclass_distribution':{f'{k[0]}|{k[1]}':v for k,v in oldctr.items()},'new_plane_subclass_distribution':{f'{k[0]}|{k[1]}':v for k,v in newctr.items()},'const_touching_rows_same_plane_refined':changed_same}
    lines.append(f"| {ml.upper()} | {len(sel)} | {dict(oldctr)} | {changed_same} |")
lines += ['', 'Interpretation: the 84321ae0e hierarchical-constant correction removes no bits in CV/LV/HV, but removes 5,816 LR bits and 7,776 HR bits that e358b9f7d had over-classified as `shared.routing.mixed`; in every excluded case the new class is `board.routing.ctrl_io` because no real non-constant DUT object remains.  In CV/LV/HV the same constant nets still carry real stage-alias objects (often `ZERO`/`xlnx_opt*`), so they remain in the population and only their stage/subclass detail is refined.']
(OUT/'popconst_summary.json').write_text(json.dumps(summary,indent=2)+'\n')
(OUT/'popconst_report.md').write_text('\n'.join(lines)+'\n')
print(json.dumps(summary,indent=2))
