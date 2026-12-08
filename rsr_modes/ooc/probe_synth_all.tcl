# P3 pre-commit synth probe: elaborate+synthesize all 6 modes x {R,U} tops,
# synth_design only (no impl). Verifies RTL transform + bare -generic binding.
# Usage: vivado -mode batch -nojournal -log <log> -source probe_synth_all.tcl -tclargs <srcdir> <scratch>
lassign $argv srcdir scratch
set srcdir [file normalize $srcdir]
set scratch [file normalize $scratch]
file mkdir $scratch
cd $scratch
set_param general.maxThreads 14
set part xc7k325tffg900-2
read_verilog -sv \
    [file join $srcdir rsr_modes rtl cordic_rsr_modes.sv] \
    [file join $srcdir rsr_modes rtl cordic_unprot_modes.sv] \
    [file join $srcdir rsr_modes ooc modes_clean_wrappers.sv]
foreach top {cordic_rsr_modes_clean cordic_unprot_modes_clean} {
    foreach m {CR CV LR LV HR HV} {
        puts "PROBE_BEGIN top=$top mode=$m"
        synth_design -top $top -part $part -mode out_of_context -flatten_hierarchy rebuilt -generic MODE=$m
        puts "PROBE_END top=$top mode=$m"
    }
}
puts "PROBE_ALL_DONE"
