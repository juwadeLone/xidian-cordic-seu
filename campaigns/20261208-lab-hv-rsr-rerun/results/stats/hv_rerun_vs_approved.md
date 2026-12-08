# HV RSR rerun vs approved ledger comparison

- orientation: rows=approved final labels recomputed by modes_stats_paper.rsr_final_label; columns=rerun final labels recomputed by the same function
- common shots: 5000; same order: True
- approved labels: {'N': 3431, 'T': 1434, 'A': 110, 'F_alarm': 8, 'F_silent': 5, 'U': 12}
- rerun labels: {'N': 3423, 'T': 1442, 'A': 110, 'F_alarm': 8, 'F_silent': 5, 'U': 12}
- both-non-U agreement: 4980/4988 = 0.998396151
- all final-label differences: 8
- F/non-F differences: 0
- approved q: 0.260626% sigma 1249.707 (reference 0.2606%, 1249.7)
- rerun q: 0.260626% sigma 1249.707

## 6x6 contingency (rows approved, columns rerun)

| approved\rerun | N | T | A | F_alarm | F_silent | U |
|---|---|---|---|---|---|---|
| N | 3423 | 8 | 0 | 0 | 0 | 0 |
| T | 0 | 1434 | 0 | 0 | 0 | 0 |
| A | 0 | 0 | 110 | 0 | 0 | 0 |
| F_alarm | 0 | 0 | 0 | 8 | 0 | 0 |
| F_silent | 0 | 0 | 0 | 0 | 5 | 0 |
| U | 0 | 0 | 0 | 0 | 0 | 12 |

## F/non-F differing shots

none
