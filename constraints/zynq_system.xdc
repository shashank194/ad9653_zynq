#------------------------------------------------------------------------------
# zynq_system.xdc - pins of the Zynq block design that are not LVDS
#
# EXAMPLE LOCATIONS, bank 34 assumed at VCCO = 1.8 V so the AD9653 serial port
# (1.8 V logic) connects without level shifters.  adc_spi_tri_io is a 3-bit
# AXI GPIO used as a bit-banged 3-wire SPI.
#------------------------------------------------------------------------------
set_property PACKAGE_PIN T11 [get_ports {adc_spi_tri_io[0]}] ;# CSB   IO_L1P_T0_34
set_property PACKAGE_PIN T10 [get_ports {adc_spi_tri_io[1]}] ;# SCLK  IO_L1N_T0_34
set_property PACKAGE_PIN T12 [get_ports {adc_spi_tri_io[2]}] ;# SDIO  IO_L2P_T0_34
set_property IOSTANDARD LVCMOS18 [get_ports {adc_spi_tri_io[*]}]
set_property PULLUP TRUE [get_ports {adc_spi_tri_io[0]}]

# Slow, software-timed signals
set_false_path -to   [get_ports {adc_spi_tri_io[*]}]
set_false_path -from [get_ports {adc_spi_tri_io[*]}]
