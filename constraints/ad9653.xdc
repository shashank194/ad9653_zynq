#------------------------------------------------------------------------------
# ad9653.xdc - AD9653 LVDS interface, XC7Z020-1CLG400, Vivado 2023.1
#
# Applies to ad9653_axis_master wherever it sits in the hierarchy (standalone
# top or the Zynq block design); top-level ports must be named dco_p/n,
# fco_p/n, d0_p/n[3:0], d1_p/n[3:0].
#
# THE PIN LOCATIONS ARE AN EXAMPLE.  They are legal for the device (all ten
# pairs in bank 35, DCO on an MRCC pair) but they are not taken from a board.
# Replace them with the pins of the real PCB.
#------------------------------------------------------------------------------

#------------------------------------------------------------------------------
# 1. Pins - bank 35 (HR bank, VCCO = 2.5 V so that DIFF_TERM can be used)
#    BUFIO and BUFR reach one bank / clock region only: DCO, FCO and all eight
#    data pairs must stay in the same bank, DCO on an MRCC or SRCC pair.
#------------------------------------------------------------------------------
set_property PACKAGE_PIN K17 [get_ports dco_p]     ;# IO_L12P_T1_MRCC_35
set_property PACKAGE_PIN K18 [get_ports dco_n]     ;# IO_L12N_T1_MRCC_35
set_property PACKAGE_PIN L16 [get_ports fco_p]     ;# IO_L11P_T1_SRCC_35
set_property PACKAGE_PIN L17 [get_ports fco_n]     ;# IO_L11N_T1_SRCC_35

set_property PACKAGE_PIN M19 [get_ports {d0_p[0]}] ;# D0A  IO_L7P_T1_35
set_property PACKAGE_PIN M20 [get_ports {d0_n[0]}]
set_property PACKAGE_PIN M17 [get_ports {d1_p[0]}] ;# D1A  IO_L8P_T1_35
set_property PACKAGE_PIN M18 [get_ports {d1_n[0]}]
set_property PACKAGE_PIN L19 [get_ports {d0_p[1]}] ;# D0B  IO_L9P_T1_35
set_property PACKAGE_PIN L20 [get_ports {d0_n[1]}]
set_property PACKAGE_PIN K19 [get_ports {d1_p[1]}] ;# D1B  IO_L10P_T1_35
set_property PACKAGE_PIN J19 [get_ports {d1_n[1]}]
set_property PACKAGE_PIN H16 [get_ports {d0_p[2]}] ;# D0C  IO_L13P_T2_MRCC_35
set_property PACKAGE_PIN H17 [get_ports {d0_n[2]}]
set_property PACKAGE_PIN J18 [get_ports {d1_p[2]}] ;# D1C  IO_L14P_T2_SRCC_35
set_property PACKAGE_PIN H18 [get_ports {d1_n[2]}]
set_property PACKAGE_PIN F19 [get_ports {d0_p[3]}] ;# D0D  IO_L15P_T2_35
set_property PACKAGE_PIN F20 [get_ports {d0_n[3]}]
set_property PACKAGE_PIN G17 [get_ports {d1_p[3]}] ;# D1D  IO_L16P_T2_35
set_property PACKAGE_PIN G18 [get_ports {d1_n[3]}]

set lvds_ports [get_ports {dco_p dco_n fco_p fco_n d0_p[*] d0_n[*] d1_p[*] d1_n[*]}]
set_property IOSTANDARD LVDS_25 $lvds_ports
set_property DIFF_TERM TRUE    $lvds_ports

#------------------------------------------------------------------------------
# 2. Clocks.  DCO = 4 x fs = 500 MHz at 125 MSPS; adc_clk = DCO / 4 (BUFR).
#------------------------------------------------------------------------------
create_clock -name adc_dco -period 2.000 -waveform {0.000 1.000} [get_ports dco_p]

create_generated_clock -name adc_clk -divide_by 4 \
    -source [get_pins -hierarchical -filter {NAME =~ *u_bufr_dco/I}] \
    [get_pins -hierarchical -filter {NAME =~ *u_bufr_dco/O}]

# +/-50 ps of DCO jitter and duty-cycle error assumed (datasheet gives none)
set_input_jitter adc_dco 0.050

#------------------------------------------------------------------------------
# 3. Input delays: centre-aligned, double data rate, source synchronous.
#    AD9653 datasheet Table 6: tDATA and tFRAME = tSAMPLE/16 +/- 300 ps.
#    At 125 MSPS tSAMPLE/16 = 500 ps and a bit lasts 1000 ps, so data is
#    guaranteed stable only from 200 ps before to 200 ps after each DCO edge.
#    Add the PCB lane-to-DCO skew to board_skew.
#------------------------------------------------------------------------------
set dco_half_period 1.000
set data_valid_before 0.200
set data_valid_after  0.200
set board_skew        0.000

set adc_inputs [get_ports {fco_p fco_n d0_p[*] d0_n[*] d1_p[*] d1_n[*]}]

set_input_delay -clock adc_dco -max [expr {$dco_half_period - $data_valid_before + $board_skew}] $adc_inputs
set_input_delay -clock adc_dco -min [expr {$data_valid_after - $board_skew}]                      $adc_inputs
set_input_delay -clock adc_dco -max [expr {$dco_half_period - $data_valid_before + $board_skew}] $adc_inputs -clock_fall -add_delay
set_input_delay -clock adc_dco -min [expr {$data_valid_after - $board_skew}]                      $adc_inputs -clock_fall -add_delay

#------------------------------------------------------------------------------
# 4. Clock-domain crossings inside ad9653_axis_master / ad9653_status_sync.
#    The AXI4-Stream Data FIFO brings its own (XPM) constraints.
#------------------------------------------------------------------------------
# First flop of every two-flop synchroniser
set_false_path -to [get_cells -hierarchical -filter {NAME =~ *enable_sync_reg[0]}]
set_false_path -to [get_cells -hierarchical -filter {NAME =~ *u_lvds_rx/toggle_sync_reg[0]}]
set_false_path -to [get_cells -hierarchical -filter {NAME =~ *u_lvds_rx/rdy_sync_reg[0]}]
set_false_path -to [get_cells -hierarchical -filter {NAME =~ *u_lvds_rx/rdy_ref_sync_reg[0]}]
set_false_path -to [get_cells -hierarchical -filter {NAME =~ *req_sync_reg[0]}]
set_false_path -to [get_cells -hierarchical -filter {NAME =~ *ack_sync_reg[0]}]
set_false_path -to [get_cells -hierarchical -filter {NAME =~ *aligned_sync_reg[0]}]
set_false_path -to [get_cells -hierarchical -filter {NAME =~ *lost_sync_reg[0]}]

# packet_len is written while the stream is disabled (quasi-static)
set_false_path -to [get_cells -hierarchical -filter {NAME =~ *packet_len_q_reg[*]}]

# Status snapshot: held stable by the request/acknowledge handshake
set_max_delay -datapath_only 6.000 \
    -from [get_cells -hierarchical -filter {NAME =~ *snap_hold_reg[*]}] \
    -to   [get_cells -hierarchical -filter {NAME =~ *_cnt_sys_reg[*]}]

# Asynchronous assertion of the reset synchronisers (release is synchronous)
set_false_path -to [get_pins -hierarchical -filter {NAME =~ *u_lvds_rx/ref_rst_sync_reg[*]/PRE}]
set_false_path -to [get_pins -hierarchical -filter {NAME =~ *u_lvds_rx/adc_rst_*_reg*/PRE || NAME =~ *u_lvds_rx/adc_rst_*_reg*/CLR}]
set_false_path -to [get_pins -hierarchical -filter {NAME =~ *u_lvds_rx/rx_rst_*_reg*/PRE || NAME =~ *u_lvds_rx/rx_rst_*_reg*/CLR}]
