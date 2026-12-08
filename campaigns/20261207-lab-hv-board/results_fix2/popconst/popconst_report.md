# TMR-D population constant-net classifier report (e358b9f7d -> 84321ae0e)

This is report-only: no population is changed.  “Excluded” means a dut_columns routing bit classified in an injectable plane by e358b9f7d but outside the injectable planes by 84321ae0e.  “Const-touching rows with subclass refinement” are rows whose classification detail changes after hierarchical `*/<const0|1>` objects are ignored but which remain in the same injectable plane.

| mode | excluded bits | old plane/class distribution | const-touching rows with subclass refinement |
|---|---:|---|---:|
| CV | 0 | {} | 13514 |
| LR | 5816 | {('shared', 'shared.routing.mixed'): 5816} | 1680 |
| LV | 0 | {} | 8138 |
| HR | 7776 | {('shared', 'shared.routing.mixed'): 7776} | 2228 |
| HV | 0 | {} | 12074 |

Interpretation: the 84321ae0e hierarchical-constant correction removes no bits in CV/LV/HV, but removes 5,816 LR bits and 7,776 HR bits that e358b9f7d had over-classified as `shared.routing.mixed`; in every excluded case the new class is `board.routing.ctrl_io` because no real non-constant DUT object remains.  In CV/LV/HV the same constant nets still carry real stage-alias objects (often `ZERO`/`xlnx_opt*`), so they remain in the population and only their stage/subclass detail is refined.
