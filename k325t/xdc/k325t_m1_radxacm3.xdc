## k325t_m1_radxacm3.xdc -- milestone 1 (VERA alone on HDMI), QMTech XC7K325T CM4 carrier with
## a Radxa CM3.  Pins and configuration settings from the MEGA65 K325T port
## (https://github.com/beniacm/mega65-core-k325t-cm4 2d8929ec7: qmtech-k325t-cm4.xdc + qmtech-k325t-cm4-radxacm3-bus.xdc).
## Every pin not listed here is an input with a weak pull-up (UNUSEDPIN PULLUP, as in the
## MEGA65 build): this core drives no line of the CM4 bus except rk_miso (D14), as the MEGA65.

set_property CFGBVS                         VCCO    [current_design]
set_property CONFIG_VOLTAGE                 3.3     [current_design]
set_property BITSTREAM.CONFIG.UNUSEDPIN     PULLUP  [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH  4       [current_design]
set_property CONFIG_MODE                    SPIx4   [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE    50      [current_design]
set_property BITSTREAM.GENERAL.COMPRESS     TRUE    [current_design]
set_property BITSTREAM.CONFIG.CONFIGFALLBACK ENABLE [current_design]

## 50 MHz oscillator, SW3, LEDs
set_property -dict {PACKAGE_PIN F22 IOSTANDARD LVCMOS33} [get_ports clk_in]
create_clock -period 20.000 -name clk_in [get_ports clk_in]
set_property -dict {PACKAGE_PIN U26 IOSTANDARD LVCMOS33} [get_ports reset_button]
set_property -dict {PACKAGE_PIN R26 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN P26 IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN N26 IOSTANDARD LVCMOS33} [get_ports {led[2]}]

## J11: Sipeed DVI Pmod (green and clock pairs swapped on the board: inverted in RTL)
set_property -dict {PACKAGE_PIN C16 IOSTANDARD TMDS_33} [get_ports {tmds_data_p[2]}]
set_property -dict {PACKAGE_PIN B16 IOSTANDARD TMDS_33} [get_ports {tmds_data_n[2]}]
set_property -dict {PACKAGE_PIN B17 IOSTANDARD TMDS_33} [get_ports {tmds_data_p[1]}]
set_property -dict {PACKAGE_PIN A17 IOSTANDARD TMDS_33} [get_ports {tmds_data_n[1]}]
set_property -dict {PACKAGE_PIN A18 IOSTANDARD TMDS_33} [get_ports {tmds_data_p[0]}]
set_property -dict {PACKAGE_PIN A19 IOSTANDARD TMDS_33} [get_ports {tmds_data_n[0]}]
set_property -dict {PACKAGE_PIN B20 IOSTANDARD TMDS_33} [get_ports tmds_clk_p]
set_property -dict {PACKAGE_PIN A20 IOSTANDARD TMDS_33} [get_ports tmds_clk_n]

## Radxa CM3 service bridge, spi3-m0 (/dev/spidev3.0): CLK BCM11 D13, MOSI BCM10 C13, MISO BCM9 D14, CS BCM8 A12
set_property -dict {PACKAGE_PIN D13 IOSTANDARD LVCMOS33 PULLDOWN TRUE} [get_ports rk_sck]
set_property -dict {PACKAGE_PIN C13 IOSTANDARD LVCMOS33 PULLDOWN TRUE} [get_ports rk_mosi]
set_property -dict {PACKAGE_PIN A12 IOSTANDARD LVCMOS33 PULLUP TRUE}   [get_ports rk_cs_n]
set_property -dict {PACKAGE_PIN D14 IOSTANDARD LVCMOS33 DRIVE 8 SLEW FAST} [get_ports rk_miso]
set_property IOB TRUE [get_ports {rk_sck rk_mosi rk_cs_n rk_miso}]

## Clocks (one MMCM, VCO 1000 MHz)
create_generated_clock -name clk16  [get_pins mmcm/CLKOUT0]
create_generated_clock -name clk250 [get_pins mmcm/CLKOUT1]
create_generated_clock -name clk25  [get_pins mmcm/CLKOUT2]
create_generated_clock -name clkbr  [get_pins mmcm/CLKOUT3]

## rk_bridge (clkbr) meets the core (clk16) only through its own synchronisers / dual-clock RAM /
## quasi-static registers (as in the MEGA65 build: clock162 vs clock41).  Also asynchronous:
## the diagnostic STATUS inputs (clk16 / clk25 -> clkbr, static or counters read for display)
## and IPROG (toggle + address held stable, 3-flip-flop synchroniser in rk_iprog, clk25).
set_clock_groups -asynchronous -group [get_clocks clkbr] -group [get_clocks {clk16 clk25 clk250}]

## CPU side (clk16) <-> VERA (clk25).  Same MMCM, but every crossing is designed as asynchronous
## (as between the 65C02 and the VERA on the real machine); the default related-clock analysis
## would demand 2.5 ns (closest edge pair).  Bounded instead, data path only:
##  - bus_read / bus_write -> VERA's 3-flip-flop synchroniser (ASYNC_REG)          : 20 ns
##  - bus_rdaddr / bus_wraddr / bus_wrdata / bus_a -> VERA logic: captured at least 62.5 ns
##    before VERA can act on them (strobe start, or the falling strobe edge plus two clk25
##    synchroniser stages = 40 ns at least); 20 ns arrival leaves that margin       : 20 ns
##  - VERA registers -> read mux -> vera_cpu_port rd_sample (ASYNC_REG): the CPU samples the
##    data bus asynchronously at the end of PHI2, like the real 65C02                : 20 ns
set_max_delay -datapath_only -from [get_clocks clk16] -to [get_clocks clk25] 20.000
set_max_delay -datapath_only -from [get_clocks clk25] -to [get_clocks clk16] 20.000

## Asynchronous inputs (synchronised in RTL) and slow outputs
set_false_path -from [get_ports {reset_button rk_sck rk_cs_n rk_mosi}]
set_false_path -to   [get_ports rk_miso]
set_false_path -to   [get_ports {led[*]}]
