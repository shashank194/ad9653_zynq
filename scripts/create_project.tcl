#------------------------------------------------------------------------------
# create_project.tcl - Vivado 2023.1 / 2023.2
#
# Creates the RTL project for ad9653_axis_top (XC7Z020-1CLG400), generates the
# AXI4-Stream Data FIFO IP and sets up the simulation fileset.
#
#   vivado -mode batch -source scripts/create_project.tcl -tclargs 4096
#
# Argument: FIFO depth, 1024 / 2048 / 4096 (default 4096).
#------------------------------------------------------------------------------
set script_dir [file dirname [file normalize [info script]]]
set root       [file dirname $script_dir]
source [file join $script_dir release.tcl]
set projects [adc_projects $root]
set output [adc_output $root]

set fifo_depth 4096
if {$argc > 0} {
    set fifo_depth [lindex $argv 0]
}
if {[lsearch -exact {1024 2048 4096} $fifo_depth] < 0} {
    error "FIFO depth must be 1024, 2048 or 4096"
}

set proj_name ad9653_axis
set proj_dir  $projects/$proj_name

if {[file exists $proj_dir]} {
    error "Directory already exists: $proj_dir. Use the GUI launcher to reopen, or back it up and move it before recreating."
}
if {![llength [get_parts -quiet xc7z020clg400-1]]} {
    error "Zynq-7000 device support is required."
}
create_project $proj_name $proj_dir -part xc7z020clg400-1
adc_catalog $proj_name
set_property target_language Verilog [current_project]
set_property simulator_language Mixed [current_project]

# Synthesizable sources
add_files -norecurse [glob $root/rtl/*.v]

# Simulation-only sources
add_files -fileset sim_1 -norecurse [list \
    $root/sim/ad9653_model.v \
    $root/sim/tb_ad9653_axis.v ]

# Constraints
add_files -fileset constrs_1 -norecurse $root/constraints/ad9653.xdc

# AXI4-Stream Data FIFO: 64-bit data, TKEEP, TLAST, 2-bit TUSER, independent
# clocks (slave side adc_clk, master side sys_clk)
create_ip -name axis_data_fifo -vendor xilinx.com -library ip -version 2.0 \
    -module_name axis_data_fifo_0

set_property -dict [list \
    CONFIG.TDATA_NUM_BYTES        {8} \
    CONFIG.TUSER_WIDTH            {2} \
    CONFIG.TID_WIDTH              {0} \
    CONFIG.TDEST_WIDTH            {0} \
    CONFIG.HAS_TSTRB              {0} \
    CONFIG.HAS_TKEEP              {1} \
    CONFIG.HAS_TLAST              {1} \
    CONFIG.FIFO_DEPTH             $fifo_depth \
    CONFIG.FIFO_MODE              {1} \
    CONFIG.IS_ACLK_ASYNC          {1} \
    CONFIG.SYNCHRONIZATION_STAGES {3} \
    CONFIG.FIFO_MEMORY_TYPE       {auto} \
    CONFIG.HAS_RD_DATA_COUNT      {1} \
    CONFIG.HAS_WR_DATA_COUNT      {0} \
    CONFIG.ENABLE_ECC             {0} \
] [get_ips axis_data_fifo_0]

generate_target all [get_ips axis_data_fifo_0]

set_property top ad9653_axis_top [current_fileset]
set_property top tb_ad9653_axis  [get_filesets sim_1]
set_property generic [list BITWISE_MODE=0 FIFO_DEPTH=$fifo_depth T_SAMPLE_NS=8.0 SYS_CLK_NS=7.0] [get_filesets sim_1]
set_property -name {xsim.simulate.runtime} -value {0ns} -objects [get_filesets sim_1]

update_compile_order -fileset sources_1
update_compile_order -fileset sim_1

# Record what the IP really looks like in this Vivado version
set report [open $output/axis_data_fifo_0_config.txt w]
puts $report "axis_data_fifo_0  ([get_property IPDEF [get_ips axis_data_fifo_0]])"
foreach prop [lsort [list_property [get_ips axis_data_fifo_0] CONFIG.*]] {
    puts $report [format "%-40s %s" $prop [get_property $prop [get_ips axis_data_fifo_0]]]
}
close $report

puts "PROJECT_CREATED $proj_dir/$proj_name.xpr  FIFO depth $fifo_depth"
