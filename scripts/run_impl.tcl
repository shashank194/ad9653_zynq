#------------------------------------------------------------------------------
# run_impl.tcl - Vivado 2023.1 / 2023.2
#
# Synthesises and implements the Zynq system (scripts/create_zynq_bd.tcl) and
# writes the reports used in docs/.  No bitstream is written: the pinout and
# the PS configuration are examples.
#
#   vivado -mode batch -source scripts/run_impl.tcl
#------------------------------------------------------------------------------
set script_dir [file dirname [file normalize [info script]]]
set root       [file dirname $script_dir]
source [file join $script_dir release.tcl]
set projects [adc_projects $root]
set output [adc_output $root]
set rpt        $output/reports
file mkdir $rpt

#   vivado -mode batch -source scripts/run_impl.tcl -tclargs <implementation strategy>
#   Default strategy: Performance_ExplorePostRoutePhysOpt (the Vivado default
#   strategy left the 150 MHz AXI DMA clock 0.094 ns short on this -1 device).
set strategy Performance_ExplorePostRoutePhysOpt
if {$argc > 0} { set strategy [lindex $argv 0] }

adc_open $root ad9653_zynq $output

set synth [get_runs synth_1]
if {[get_property PROGRESS $synth] != "100%" || [get_property NEEDS_REFRESH $synth]} {
    # Out-of-context IP runs that did not finish are started again
    foreach run [get_runs -filter {IS_SYNTHESIS == 1}] {
        if {[get_property PROGRESS $run] != "100%"} {
            reset_run $run
        }
    }
    launch_runs synth_1 -jobs 3
    wait_on_run synth_1
}
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "synthesis failed"
}

# Runs every implementation step of the strategy (no bitstream).  A run that
# was interrupted is continued from its last completed step.
set impl [get_runs impl_1]
if {[get_property strategy $impl] ne $strategy || [get_property NEEDS_REFRESH $impl]} {
    set_property strategy $strategy $impl
    reset_run impl_1
}
if {[get_property PROGRESS $impl] != "100%"} {
    launch_runs impl_1 -jobs 3
    wait_on_run impl_1
}
if {[string match "*ERROR*" [get_property STATUS $impl]]} {
    error "implementation failed: [get_property STATUS $impl]"
}
puts "IMPL_STATUS [get_property STATUS $impl]"

open_run impl_1

report_utilization                                   -file $rpt/utilization.rpt
report_utilization -hierarchical -hierarchical_depth 3 -file $rpt/utilization_hier.rpt
report_clock_utilization                             -file $rpt/clock_utilization.rpt
report_clocks                                        -file $rpt/clocks.rpt
report_timing_summary -delay_type min_max -max_paths 10 -report_unconstrained \
                                                     -file $rpt/timing_summary.rpt
report_timing -from [get_ports {fco_p d0_p[*] d1_p[*]}] -delay_type max -max_paths 4 \
                                                     -file $rpt/lvds_input_setup.rpt
report_timing -from [get_ports {fco_p d0_p[*] d1_p[*]}] -delay_type min -max_paths 4 \
                                                     -file $rpt/lvds_input_hold.rpt
report_pulse_width -file $rpt/pulse_width.rpt
report_cdc                                           -file $rpt/cdc.rpt
report_drc                                           -file $rpt/drc.rpt
report_methodology                                   -file $rpt/methodology.rpt
report_power                                         -file $rpt/power.rpt
report_io                                            -file $rpt/io.rpt

set summary [open $rpt/summary.txt w]
puts $summary "STRATEGY [get_property strategy [get_runs impl_1]]"
puts $summary "WNS  [get_property STATS.WNS [get_runs impl_1]]"
puts $summary "TNS  [get_property STATS.TNS [get_runs impl_1]]"
puts $summary "WHS  [get_property STATS.WHS [get_runs impl_1]]"
puts $summary "THS  [get_property STATS.THS [get_runs impl_1]]"
puts $summary "TPWS [get_property STATS.TPWS [get_runs impl_1]]"
close $summary

puts "IMPL_DONE"
