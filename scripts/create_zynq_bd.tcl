#------------------------------------------------------------------------------
# create_zynq_bd.tcl - Vivado 2023.1 / 2023.2
#
# Builds the Zynq-7000 system around the AD9653 interface:
#
#   AD9653 -> ad9653_axis_master (RTL) -> AXI4-Stream Data FIFO -> AXI DMA (S2MM)
#          -> S_AXI_HP0 -> DDR3;  control and status over AXI4-Lite (AXI GPIO).
#
#   vivado -mode batch -source scripts/create_zynq_bd.tcl -tclargs <fifo_depth> <bitwise_mode>
#
# The PS is left at its generic defaults (no board preset): set the DDR part,
# MIO and UART of the real board before using the result in hardware.
#------------------------------------------------------------------------------
set script_dir [file dirname [file normalize [info script]]]
set root       [file dirname $script_dir]
source [file join $script_dir release.tcl]
set projects [adc_projects $root]
set output [adc_output $root]

set fifo_depth   4096
set bitwise_mode 0
if {$argc > 0} { set fifo_depth   [lindex $argv 0] }
if {$argc > 1} { set bitwise_mode [lindex $argv 1] }

if {$fifo_depth ni {1024 2048 4096} || $bitwise_mode ni {0 1}} {
    error "Expected FIFO depth 1024/2048/4096 and bitwise mode 0/1"
}
set proj_name ad9653_zynq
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
set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]

add_files -norecurse [list \
    $root/rtl/ad9653_lvds_rx.v \
    $root/rtl/ad9653_frame_align.v \
    $root/rtl/ad9653_bit_reorder.v \
    $root/rtl/axis_master_if.v \
    $root/rtl/ad9653_axis_master.v \
    $root/rtl/ad9653_status_sync.v ]
add_files -fileset constrs_1 -norecurse [list \
    $root/constraints/ad9653.xdc \
    $root/constraints/zynq_system.xdc ]
update_compile_order -fileset sources_1

create_bd_design system

#------------------------------------------------------------------------------
# Processing system: GP0 master, HP0 slave (64 bit), three fabric clocks, IRQ
#   FCLK_CLK0 100 MHz : AXI4-Lite, IDELAY tap control, status
#   FCLK_CLK1 142.857 MHz : FIFO master side, AXI DMA data path, S_AXI_HP0
#       (must be above the 125 MHz sample rate; 150 MHz missed timing by
#        0.06 ns inside the AXI DMA on this -1 device, see docs/reports_150mhz)
#   FCLK_CLK2 200 MHz : IDELAYCTRL reference
#------------------------------------------------------------------------------
set ps7 [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7 ps7]
set_property -dict [list \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100} \
    CONFIG.PCW_EN_CLK1_PORT             {1} \
    CONFIG.PCW_FPGA1_PERIPHERAL_FREQMHZ {142.857} \
    CONFIG.PCW_EN_CLK2_PORT             {1} \
    CONFIG.PCW_FPGA2_PERIPHERAL_FREQMHZ {200} \
    CONFIG.PCW_USE_M_AXI_GP0            {1} \
    CONFIG.PCW_USE_S_AXI_HP0            {1} \
    CONFIG.PCW_S_AXI_HP0_DATA_WIDTH     {64} \
    CONFIG.PCW_USE_FABRIC_INTERRUPT     {1} \
    CONFIG.PCW_IRQ_F2P_INTR             {1} \
] $ps7
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR" Master "Disable" Slave "Disable"} $ps7

#------------------------------------------------------------------------------
# ADC interface (RTL module references)
#------------------------------------------------------------------------------
set adc_if [create_bd_cell -type module -reference ad9653_axis_master adc_if]
set_property CONFIG.BITWISE_MODE $bitwise_mode $adc_if
set adc_status [create_bd_cell -type module -reference ad9653_status_sync adc_status]

foreach port {dco_p dco_n fco_p fco_n} {
    create_bd_port -dir I $port
    connect_bd_net [get_bd_ports $port] [get_bd_pins adc_if/$port]
}
foreach port {d0_p d0_n d1_p d1_n} {
    create_bd_port -dir I -from 3 -to 0 $port
    connect_bd_net [get_bd_ports $port] [get_bd_pins adc_if/$port]
}

#------------------------------------------------------------------------------
# AXI4-Stream Data FIFO: slave side on adc_clk, master side on FCLK_CLK1
#------------------------------------------------------------------------------
set fifo [create_bd_cell -type ip -vlnv xilinx.com:ip:axis_data_fifo adc_fifo]
set_property -dict [list \
    CONFIG.TDATA_NUM_BYTES        {8} \
    CONFIG.TUSER_WIDTH            {2} \
    CONFIG.HAS_TKEEP              {1} \
    CONFIG.HAS_TLAST              {1} \
    CONFIG.FIFO_DEPTH             $fifo_depth \
    CONFIG.FIFO_MODE              {1} \
    CONFIG.IS_ACLK_ASYNC          {1} \
    CONFIG.SYNCHRONIZATION_STAGES {3} \
    CONFIG.HAS_RD_DATA_COUNT      {1} \
] $fifo

#------------------------------------------------------------------------------
# AXI DMA: receive channel only, simple (register) mode, 64-bit stream and
# memory data, 26-bit length register (up to 64 MB per transfer)
#------------------------------------------------------------------------------
set dma [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_dma axi_dma_0]
set_property -dict [list \
    CONFIG.c_include_sg             {0} \
    CONFIG.c_include_mm2s           {0} \
    CONFIG.c_include_s2mm           {1} \
    CONFIG.c_sg_length_width        {26} \
    CONFIG.c_m_axi_s2mm_data_width  {64} \
    CONFIG.c_s_axis_s2mm_tdata_width {64} \
    CONFIG.c_s2mm_burst_size        {256} \
    CONFIG.c_addr_width             {32} \
] $dma

#------------------------------------------------------------------------------
# AXI GPIO: control, status, 3-wire SPI to the ADC
#   gpio_ctrl   ch1 [0] enable  [1] reset of the ADC interface (1 after power-up)
#                   [31:16] packet_len
#               ch2 [4:0] IDELAY tap  [13:5] IDELAY load, one bit per lane
#   gpio_status ch1 [31:0] overflow_cnt
#               ch2 [0] aligned [1] dco_lost [2] idelay_rdy [3] streaming
#                   [15:8] slip_cnt [31:16] frame_err_cnt
#   gpio_spi    [0] CSB [1] SCLK [2] SDIO (bit-banged by software)
#------------------------------------------------------------------------------
set gpio_ctrl [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio gpio_ctrl]
set_property -dict [list \
    CONFIG.C_ALL_OUTPUTS   {1} \
    CONFIG.C_GPIO_WIDTH    {32} \
    CONFIG.C_DOUT_DEFAULT  {0x00000002} \
    CONFIG.C_IS_DUAL       {1} \
    CONFIG.C_ALL_OUTPUTS_2 {1} \
    CONFIG.C_GPIO2_WIDTH   {14} \
] $gpio_ctrl

set gpio_status [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio gpio_status]
set_property -dict [list \
    CONFIG.C_ALL_INPUTS   {1} \
    CONFIG.C_GPIO_WIDTH   {32} \
    CONFIG.C_IS_DUAL      {1} \
    CONFIG.C_ALL_INPUTS_2 {1} \
    CONFIG.C_GPIO2_WIDTH  {32} \
] $gpio_status

set gpio_spi [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio gpio_spi]
set_property -dict [list CONFIG.C_GPIO_WIDTH {3}] $gpio_spi
make_bd_intf_pins_external -name adc_spi [get_bd_intf_pins gpio_spi/GPIO]

proc add_slice {name width from to} {
    set cell [create_bd_cell -type ip -vlnv xilinx.com:ip:xlslice $name]
    set_property -dict [list \
        CONFIG.DIN_WIDTH  $width \
        CONFIG.DIN_FROM   $from \
        CONFIG.DIN_TO     $to \
        CONFIG.DOUT_WIDTH [expr {$from - $to + 1}] \
    ] $cell
    return $cell
}
add_slice slice_enable     32 0  0
add_slice slice_reset      32 1  1
add_slice slice_packet_len 32 31 16
add_slice slice_dly_tap    14 4  0
add_slice slice_dly_ld     14 13 5

foreach slice {slice_enable slice_reset slice_packet_len} {
    connect_bd_net [get_bd_pins gpio_ctrl/gpio_io_o] [get_bd_pins $slice/Din]
}
foreach slice {slice_dly_tap slice_dly_ld} {
    connect_bd_net [get_bd_pins gpio_ctrl/gpio2_io_o] [get_bd_pins $slice/Din]
}
connect_bd_net [get_bd_pins slice_enable/Dout]     [get_bd_pins adc_if/enable]
connect_bd_net [get_bd_pins slice_reset/Dout]      [get_bd_pins adc_if/rst]
connect_bd_net [get_bd_pins slice_packet_len/Dout] [get_bd_pins adc_if/packet_len]
connect_bd_net [get_bd_pins slice_dly_tap/Dout]    [get_bd_pins adc_if/dly_tap]
connect_bd_net [get_bd_pins slice_dly_ld/Dout]     [get_bd_pins adc_if/dly_ld]

set pad [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant status_pad]
set_property -dict [list CONFIG.CONST_WIDTH {4} CONFIG.CONST_VAL {0}] $pad

set status_cat [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconcat status_concat]
set_property CONFIG.NUM_PORTS {7} $status_cat
connect_bd_net [get_bd_pins adc_status/aligned_sys]       [get_bd_pins status_concat/In0]
connect_bd_net [get_bd_pins adc_status/dco_lost_sys]      [get_bd_pins status_concat/In1]
connect_bd_net [get_bd_pins adc_if/idelay_rdy]            [get_bd_pins status_concat/In2]
connect_bd_net [get_bd_pins adc_if/streaming]             [get_bd_pins status_concat/In3]
connect_bd_net [get_bd_pins status_pad/dout]              [get_bd_pins status_concat/In4]
connect_bd_net [get_bd_pins adc_status/slip_cnt_sys]      [get_bd_pins status_concat/In5]
connect_bd_net [get_bd_pins adc_status/frame_err_cnt_sys] [get_bd_pins status_concat/In6]
connect_bd_net [get_bd_pins adc_status/overflow_cnt_sys]  [get_bd_pins gpio_status/gpio_io_i]
connect_bd_net [get_bd_pins status_concat/dout]           [get_bd_pins gpio_status/gpio2_io_i]

#------------------------------------------------------------------------------
# Resets
#------------------------------------------------------------------------------
set rst_100 [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset rst_100]
set rst_150 [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset rst_150]
connect_bd_net [get_bd_pins ps7/FCLK_RESET0_N] \
    [get_bd_pins rst_100/ext_reset_in] [get_bd_pins rst_150/ext_reset_in]

#------------------------------------------------------------------------------
# AXI4-Lite: GP0 -> interconnect -> DMA registers and the three GPIOs
#------------------------------------------------------------------------------
# SmartConnect replaces AXI Interconnect on 2026.1. GP0 and all four
# register interfaces still use one 100 MHz clock and a common reset.
set ctrl_fabric [expr {[adc_release] eq "2026.1" ? "smartconnect" : "axi_interconnect"}]
set ic [create_bd_cell -type ip -vlnv xilinx.com:ip:$ctrl_fabric axi_lite_ic]
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {4}] $ic
connect_bd_intf_net [get_bd_intf_pins ps7/M_AXI_GP0]        [get_bd_intf_pins axi_lite_ic/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_lite_ic/M00_AXI]  [get_bd_intf_pins axi_dma_0/S_AXI_LITE]
connect_bd_intf_net [get_bd_intf_pins axi_lite_ic/M01_AXI]  [get_bd_intf_pins gpio_ctrl/S_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_lite_ic/M02_AXI]  [get_bd_intf_pins gpio_status/S_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_lite_ic/M03_AXI]  [get_bd_intf_pins gpio_spi/S_AXI]

#------------------------------------------------------------------------------
# Data path: ADC -> FIFO -> DMA -> HP0
#------------------------------------------------------------------------------
connect_bd_intf_net [get_bd_intf_pins adc_if/m_axis]        [get_bd_intf_pins adc_fifo/S_AXIS]
connect_bd_intf_net [get_bd_intf_pins adc_fifo/M_AXIS]      [get_bd_intf_pins axi_dma_0/S_AXIS_S2MM]

set sc [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect axi_hp_sc]
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {1}] $sc
connect_bd_intf_net [get_bd_intf_pins axi_dma_0/M_AXI_S2MM] [get_bd_intf_pins axi_hp_sc/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_hp_sc/M00_AXI]    [get_bd_intf_pins ps7/S_AXI_HP0]

#------------------------------------------------------------------------------
# Clocks
#------------------------------------------------------------------------------
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] \
    [get_bd_pins ps7/M_AXI_GP0_ACLK] \
    [get_bd_pins rst_100/slowest_sync_clk] \
    [get_bd_pins axi_dma_0/s_axi_lite_aclk] \
    [get_bd_pins gpio_ctrl/s_axi_aclk] \
    [get_bd_pins gpio_status/s_axi_aclk] \
    [get_bd_pins gpio_spi/s_axi_aclk] \
    [get_bd_pins adc_if/dly_clk] \
    [get_bd_pins adc_status/sys_clk]

connect_bd_net [get_bd_pins ps7/FCLK_CLK1] \
    [get_bd_pins ps7/S_AXI_HP0_ACLK] \
    [get_bd_pins rst_150/slowest_sync_clk] \
    [get_bd_pins axi_hp_sc/aclk] \
    [get_bd_pins axi_dma_0/m_axi_s2mm_aclk] \
    [get_bd_pins adc_fifo/m_axis_aclk]

connect_bd_net [get_bd_pins ps7/FCLK_CLK2] [get_bd_pins adc_if/ref_clk_200]

connect_bd_net [get_bd_pins adc_if/adc_clk] \
    [get_bd_pins adc_fifo/s_axis_aclk] \
    [get_bd_pins adc_status/adc_clk]
connect_bd_net [get_bd_pins adc_if/adc_aresetn] \
    [get_bd_pins adc_fifo/s_axis_aresetn] \
    [get_bd_pins adc_status/adc_aresetn]

connect_bd_net [get_bd_pins rst_100/peripheral_aresetn] \
    [get_bd_pins axi_dma_0/axi_resetn] \
    [get_bd_pins gpio_ctrl/s_axi_aresetn] \
    [get_bd_pins gpio_status/s_axi_aresetn] \
    [get_bd_pins gpio_spi/s_axi_aresetn]
if {$ctrl_fabric eq "smartconnect"} {
    connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins axi_lite_ic/aclk]
    connect_bd_net [get_bd_pins rst_100/interconnect_aresetn] [get_bd_pins axi_lite_ic/aresetn]
} else {
    connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins axi_lite_ic/ACLK]
    connect_bd_net [get_bd_pins rst_100/interconnect_aresetn] [get_bd_pins axi_lite_ic/ARESETN]
    foreach channel {S00 M00 M01 M02 M03} {
        connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins axi_lite_ic/${channel}_ACLK]
        connect_bd_net [get_bd_pins rst_100/peripheral_aresetn] [get_bd_pins axi_lite_ic/${channel}_ARESETN]
    }
}
connect_bd_net [get_bd_pins rst_150/interconnect_aresetn] [get_bd_pins axi_hp_sc/aresetn]

#------------------------------------------------------------------------------
# Status wiring and interrupt
#------------------------------------------------------------------------------
connect_bd_net [get_bd_pins adc_if/aligned]      [get_bd_pins adc_status/aligned]
connect_bd_net [get_bd_pins adc_if/frame_err]    [get_bd_pins adc_status/frame_err]
connect_bd_net [get_bd_pins adc_if/slip_cnt]     [get_bd_pins adc_status/slip_cnt]
connect_bd_net [get_bd_pins adc_if/overflow_cnt] [get_bd_pins adc_status/overflow_cnt]
connect_bd_net [get_bd_pins adc_if/dco_lost]     [get_bd_pins adc_status/dco_lost]
connect_bd_net [get_bd_pins axi_dma_0/s2mm_introut] [get_bd_pins ps7/IRQ_F2P]

# Preserve the software memory map regardless of catalog enumeration order.
if {[adc_release] eq "2026.1"} {
    foreach {reg offset} {
        axi_dma_0/S_AXI_LITE/Reg 0x40400000
        gpio_ctrl/S_AXI/Reg      0x41200000
        gpio_spi/S_AXI/Reg       0x41210000
        gpio_status/S_AXI/Reg    0x41220000
    } {
        assign_bd_address -offset $offset -range 64K -target_address_space [get_bd_addr_spaces ps7/Data] [get_bd_addr_segs $reg]
    }
}
assign_bd_address
validate_bd_design
save_bd_design

# Address map and block diagram for the documentation
set map [open $output/zynq_address_map.txt w]
foreach seg [get_bd_addr_segs -of_objects [get_bd_addr_spaces]] {
    puts $map [format "%-55s offset %s  range %s" $seg \
        [get_property OFFSET $seg] [get_property RANGE $seg]]
}
close $map

set bd_file [get_files system.bd]
make_wrapper -files $bd_file -top
add_files -norecurse $proj_dir/$proj_name.gen/sources_1/bd/system/hdl/system_wrapper.v
set_property top system_wrapper [current_fileset]
update_compile_order -fileset sources_1

puts "BD_CREATED $proj_dir/$proj_name.xpr  FIFO depth $fifo_depth  BITWISE_MODE $bitwise_mode"
