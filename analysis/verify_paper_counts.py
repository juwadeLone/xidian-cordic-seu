#!/usr/bin/env python3
"""Independent condensed-ledger counts for the three kernel campaigns."""
import csv
import sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

def rows(path):
    with open(ROOT / path, newline='', encoding='utf-8') as f:
        return list(csv.DictReader(f, delimiter='\t'))

# TMR phase A: the campaign-level decision counts tc2a_03515 as U.
tmr = rows('campaigns/20261126-tc-a/results/A1/report/shot_table.tsv') + rows('campaigns/20261126-tc-a/results/A2/report/shot_table.tsv')
c = Counter(r['label'] for r in tmr)
extra_u = sum(1 for r in tmr if r['shot'] == 'tc2a_03515' and r['label'] != 'U')
u = c['U'] + extra_u
valid = len(tmr) - u
fail = c['F']
print(f'TMR single upsets: {valid} valid, {fail} failure (raw labels {dict(sorted(c.items()))}, scheme U += {extra_u})')
assert (valid, fail) == (4993, 1)

# TMR phase B.
pairs = rows('campaigns/20261126-tc-b/results/B1/report/pair_table.tsv') + rows('campaigns/20261126-tc-b/results/B2/report/pair_table.tsv')
print(f'TMR two upsets: {len(pairs)} pairs')
assert len(pairs) == 800

# Unprotected phase A.
u12 = rows('campaigns/20261202-u12-a/results/merged5000/shot_table.tsv')
c = Counter(r['label'] for r in u12)
valid = len(u12) - c['U']
print(f'Unprotected single upsets: {valid} valid, {c["F"]} failures (raw labels {dict(sorted(c.items()))})')
assert (valid, c['F']) == (4986, 964)

# RSR is checked by analysis/rsr_recovery_rule.py because criterion (i) is a reclassification rule.
print('PAPER_COUNTS OK: TMR 1 / 4,993 and 800 pairs; unprotected 964 / 4,986')
