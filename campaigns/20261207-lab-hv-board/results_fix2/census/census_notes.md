# F8h — LR/HR TMR-D census notes

## Evidence used

- Per-mode target census summaries (`census_tmrd/targets/census_summary.json`) in the immutable run directories.
- Classifier comparison `fix2/popconst/popconst_report.md` and `popconst_summary.json`, comparing e358b9f7d with 84321ae0e on the exact `census_bits.tsv.gz` rows.
- The X1Y6 constant-net lists (`census_tmrd/x1y6_const_bits.tsv`) and their hit counts in `census_summary.json`.

## Why LR/HR have only 30 X1Y6 constant-list hits

Observed list sizes and injection-plane hits:

| mode | X1Y6 const list bits | hits in pre-exclusion injectable population |
|---|---:|---:|
| CV | 778 | 778 |
| LR | 906 | 30 |
| LV | 916 | 916 |
| HR | 794 | 30 |
| HV | 778 | 778 |

This is not a contradiction and not evidence that the LR/HR lists are wrong.  The X1Y6 list is a geometric/constant-net list: bits in observer X1Y6 columns whose objects include the observer constant pseudo-net and whose other objects are POWER/GROUND nets.  The later 84321ae0e population classifier independently removes hierarchical constant-net rows when no real non-constant DUT object remains.

For LR/HR, most of those rows are exactly in that situation: e358b9f7d had over-classified them as `shared.routing.mixed`, while 84321ae0e classifies them as `board.routing.ctrl_io`.  Therefore they are already absent from the injectable population before the explicit X1Y6 exclusion list is applied.  Only 30 overlapping rows remain as explicit hits.  In CV/LV/HV, the corresponding rows retain real stage-alias objects (commonly `ZERO` / `xlnx_opt*`) in addition to the constant pseudo-net, so they still classify into injectable planes; consequently all or nearly all X1Y6 rows still have to be explicitly excluded and the hit count is 778/916/778.

The numerical link is direct:

- LR: 5,816 rows move from `shared.routing.mixed` to `board.routing.ctrl_io`; only 30 of the 906 X1Y6 rows remain as population hits.
- HR: 7,776 rows move from `shared.routing.mixed` to `board.routing.ctrl_io`; only 30 of the 794 X1Y6 rows remain as population hits.
- CV/LV/HV: zero rows leave the population through this rule; only their subclass/stage detail is refined.

## Why LR/HR shared planes are smaller

Current shared-plane bit counts:

| mode | shared bits in census_summary |
|---|---:|
| CV | 13,734 |
| LR | 1,793 |
| LV | 8,258 |
| HR | 2,488 |
| HV | 12,307 |

Adding back exactly the bits reclassified from shared to board by the constant-net correction gives the counterfactual old-rule shared-plane scale:

- LR: 1,793 + 5,816 = 7,609;
- HR: 2,488 + 7,776 = 10,264.

Those values are in the same rough 8k–14k range as CV/LV/HV.  Thus the small LR/HR shared planes are a consequence of the corrected constant-net classification, not a missing census region or an unexplained population leak.  The remaining small differences are mode-placement/routing dependent.

## Population integrity consequence

The classification correction is report-only in this repair task: populations and drawn targets are not retroactively changed.  The important interpretation is that the anomalous LR/HR shared-plane sizes and low X1Y6 hit counts have a common, evidenced cause.  No additional hidden exclusion mechanism is needed to explain them.
