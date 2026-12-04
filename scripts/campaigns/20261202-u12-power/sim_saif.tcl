# Task 20261201-lab-power-v4tc2, step B: xsim batch script.  Runs the bench to the start of the statistics window,
# records the SAIF of everything under tb/u_dut for exactly the window, then lets the bench finish (its function
# check and PWRTB lines come after the window).  Times come from the environment, set by run_power.sh:
#   PW_T0_NS  window start = 10 * (11 + warm) ns      PW_TW_NS  window length = 10 * win ns
#   PW_SAIF   output SAIF path
set t0   $::env(PW_T0_NS)
set tw   $::env(PW_TW_NS)
set saif $::env(PW_SAIF)
puts "PWSIM run_to ${t0} ns window ${tw} ns saif $saif"
run ${t0} ns
open_saif $saif
log_saif [get_objects -r /tb/u_dut/*]
run ${tw} ns
close_saif
puts "PWSIM saif_closed at [current_time]"
run all
quit
