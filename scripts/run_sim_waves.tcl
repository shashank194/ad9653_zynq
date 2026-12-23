#------------------------------------------------------------------------------
# run_sim_waves.tcl - Vivado 2023.1 / 2023.2
#
# Runs tb_ad9653_axis once more and records the signals shown in the waveform
# screenshots into build/waves/tb_ad9653_axis.wdb, with a wave configuration.
#
#   vivado -mode batch -source scripts/run_sim_waves.tcl -tclargs <bitwise_mode> <t_sample_ns> <tag>
#------------------------------------------------------------------------------
set script_dir [file dirname [file normalize [info script]]]
set root       [file dirname $script_dir]
source [file join $script_dir release.tcl]
set projects [adc_projects $root]
set output [adc_output $root]
set out        $output/waves
file mkdir $out

set bitwise_mode 0
if {$argc > 0} { set bitwise_mode [lindex $argv 0] }
set t_sample 8.0
if {$argc > 1} { set t_sample [lindex $argv 1] }
set tag 125msps
if {$argc > 2} { set tag [lindex $argv 2] }

adc_open $root ad9653_axis $output
set depth [get_property CONFIG.FIFO_DEPTH [get_ips axis_data_fifo_0]]
set_property generic [list BITWISE_MODE=$bitwise_mode FIFO_DEPTH=$depth T_SAMPLE_NS=$t_sample] [get_filesets sim_1]
set_property -name {xsim.simulate.runtime} -value {0ns} -objects [get_filesets sim_1]
set_property -name {xsim.simulate.wdb} -value $out/tb_ad9653_axis_$tag.wdb -objects [get_filesets sim_1]
update_compile_order -fileset sim_1
launch_simulation -simset sim_1 -mode behavioral

# Signal names are relative to the testbench scope: with generics applied the
# simulator names the top scope "tb_ad9653_axis(FIFO_DEPTH=...)".
set mst dut/u_master
set rx  $mst/u_lvds_rx

proc group {title signals} {
    add_wave_divider $title
    foreach sig $signals {
        if {[catch {add_wave -radix hex $sig} message]} {
            puts "WAVE_MISSING $sig : $message"
        }
    }
}

foreach wave [get_waves -quiet *] { remove_wave $wave }

group "AD9653 LVDS pins" [list dco_p fco_p d1_p d0_p {d1_p[0]} {d0_p[0]} adc/sample_bus]
group "Receiver clocks and resets" [list rst $rx/idelay_rdy adc_clk $rx/adc_rst $rx/rx_rst $rx/dco_lost]
group "Deserialised words" [list $rx/bitslip $rx/fco_word $rx/d1_word $rx/d0_word]
group "Frame alignment" [list $mst/u_frame_align/state $mst/u_frame_align/slip_cnt $mst/aligned $mst/frame_err]
group "Samples (adc_clk)" [list $mst/sample_valid $mst/samples]
group "AXI4-Stream master -> FIFO (adc_clk)" [list enable packet_len \
    dut/adc_tvalid dut/adc_tready dut/adc_tdata dut/adc_tlast \
    dut/adc_tkeep dut/adc_tuser $mst/overflow_cnt]
group "FIFO -> consumer (sys_clk)" [list sys_clk m_tvalid m_tready m_tdata \
    m_tlast m_tkeep m_tuser fifo_rd_count]
group "Channels at the output" [list out_ch_a out_ch_b out_ch_c out_ch_d]
group "Status (sys_clk)" [list aligned dco_lost slip_cnt frame_err_cnt overflow_cnt]

run all

save_wave_config $out/tb_ad9653_axis_$tag.wcfg
close_sim -quiet

file copy -force $projects/ad9653_axis/ad9653_axis.sim/sim_1/behav/xsim/simulate.log $out/simulate_$tag.log
set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
puts "WAVES_DONE"
