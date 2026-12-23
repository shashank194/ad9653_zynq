#------------------------------------------------------------------------------
# run_sim.tcl - Vivado 2023.1 / 2023.2, batch behavioural simulation of tb_ad9653_axis
#
#   vivado -mode batch -source scripts/run_sim.tcl -tclargs <bitwise_mode> <fifo_depth> <t_sample_ns> <sys_clk_ns>
#
#   bitwise_mode 0 | 1, fifo_depth 1024 | 2048 | 4096,
#   t_sample_ns 8.0 (125 MSPS) .. 50.0 (20 MSPS), sys_clk_ns 4.0 (250 MHz) .. 7.0 (142.9 MHz)
#   The consumer clock must be faster than the sample rate for the no-overflow tests.
#
# The project must exist (scripts/create_project.tcl).  The FIFO IP is
# re-customised when the requested depth differs from the generated one.
#------------------------------------------------------------------------------
set script_dir [file dirname [file normalize [info script]]]
set root       [file dirname $script_dir]
source [file join $script_dir release.tcl]
set projects [adc_projects $root]
set output [adc_output $root]

set bitwise_mode 0
set fifo_depth   1024
if {$argc > 0} { set bitwise_mode [lindex $argv 0] }
if {$argc > 1} { set fifo_depth   [lindex $argv 1] }
set t_sample 8.0
if {$argc > 2} { set t_sample     [lindex $argv 2] }
set sys_clk 6.667
if {$argc > 3} { set sys_clk      [lindex $argv 3] }

adc_open $root ad9653_axis $output

set fifo [get_ips axis_data_fifo_0]
if {[get_property CONFIG.FIFO_DEPTH $fifo] != $fifo_depth} {
    set_property CONFIG.FIFO_DEPTH $fifo_depth $fifo
    generate_target all $fifo
}

set_property generic [list BITWISE_MODE=$bitwise_mode FIFO_DEPTH=$fifo_depth \
    T_SAMPLE_NS=$t_sample SYS_CLK_NS=$sys_clk] [get_filesets sim_1]
set_property top tb_ad9653_axis [get_filesets sim_1]
set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
update_compile_order -fileset sim_1

launch_simulation -simset sim_1 -mode behavioral
close_sim -quiet

set sim_log $projects/ad9653_axis/ad9653_axis.sim/sim_1/behav/xsim/simulate.log
set rate [expr {int(round(1000.0 / $t_sample))}]
set sys_mhz [expr {int(round(1000.0 / $sys_clk))}]
set log_name system_sim_mode${bitwise_mode}_fifo${fifo_depth}_${rate}msps_sys${sys_mhz}mhz.log
file copy -force $sim_log $output/$log_name
puts "SIM_DONE $log_name"
