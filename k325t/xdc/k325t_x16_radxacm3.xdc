## k325t_x16_radxacm3.xdc -- board top 2 (the X16 machine), QMTech XC7K325T CM4 carrier with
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
create_generated_clock -name clkbr  [get_pins mmcm_br/CLKOUT0]
create_generated_clock -name clk100 [get_pins mmcm/CLKOUT4]

## rk_bridge front end (clkbr) meets everything else only through its own synchronisers, dual-clock
## RAMs (SD read cache, write buffer) and quasi-static / toggle-handshaked registers (as in the MEGA65
## build); the CORE_PUT mailbox is a dual-clock RAM with toggle-synchronised slot state; the STATUS
## diagnostics are display values; IPROG = toggle + stable address, 3-FF synchroniser (clk25).
set_clock_groups -asynchronous -group [get_clocks clkbr] -group [get_clocks {clk16 clk25 clk250 clk100}]
## The BT.656 pins of the Radxa CM3 (the module's picture; pins as the MEGA65 top's radxacm3-bus.xdc):
## inputs in every build, no pull (a module in the old one-HDMI mode drives them; in its own-HDMI mode
## they are GPIO inputs with pull-down there).  Used only with X16_LINUX_FB=1
## (k325t_x16_radxacm3_linuxfb.xdc: the bt_clk clock and its BUFG); otherwise they have no load.
set_property -dict {PACKAGE_PIN C12 IOSTANDARD LVCMOS33 PULLTYPE NONE} [get_ports bt_clk]
set_property -dict {PACKAGE_PIN A13 IOSTANDARD LVCMOS33 PULLTYPE NONE} [get_ports {bt_d[0]}]
set_property -dict {PACKAGE_PIN B15 IOSTANDARD LVCMOS33 PULLTYPE NONE} [get_ports {bt_d[1]}]
set_property -dict {PACKAGE_PIN B9  IOSTANDARD LVCMOS33 PULLTYPE NONE} [get_ports {bt_d[2]}]
set_property -dict {PACKAGE_PIN A8  IOSTANDARD LVCMOS33 PULLTYPE NONE} [get_ports {bt_d[3]}]
set_property -dict {PACKAGE_PIN A9  IOSTANDARD LVCMOS33 PULLTYPE NONE} [get_ports {bt_d[4]}]
set_property -dict {PACKAGE_PIN B14 IOSTANDARD LVCMOS33 PULLTYPE NONE} [get_ports {bt_d[5]}]
set_property -dict {PACKAGE_PIN A14 IOSTANDARD LVCMOS33 PULLTYPE NONE} [get_ports {bt_d[6]}]
set_property -dict {PACKAGE_PIN E18 IOSTANDARD LVCMOS33 PULLTYPE NONE} [get_ports {bt_d[7]}]
set_false_path -from [get_ports {bt_d[*]}]

## CPU side (clk16) <-> VERA (clk25): asynchronous by design (vera_cpu_port), bounded, data path only:
##  - strobe levels -> VERA's 3-FF synchroniser (ASYNC_REG); held address / data >= 62.5 ns before use
##  - VERA read mux -> vera_cpu_port.rd_sample (ASYNC_REG), the CPU's sample of the data bus
##  - YM2151 samples clk16 -> clk25: toggle + held pair (x16_audio_mix), VERA IRQ clk25 -> clk16: 2 FF
set_max_delay -datapath_only -from [get_clocks clk16] -to [get_clocks clk25] 20.000
set_max_delay -datapath_only -from [get_clocks clk25] -to [get_clocks clk16] 20.000
## Consecutive accesses (65C816 16-bit load / store, 125 ns apart): VERA copies the address <= 120 ns + this delay after
## the strobe's clk16 edge and the next access changes it 125 ns after that edge, so the strobe path must stay below 5 ns
## (doc/vera_port.md, "Back-to-back accesses").
set_max_delay -datapath_only -from [get_cells board/sys/vera/port/bus_read_reg] -to [get_cells {board/sys/vera/vera/bus_read_r_reg[0]}] 4.000
set_max_delay -datapath_only -from [get_cells board/sys/vera/port/bus_write_reg] -to [get_cells {board/sys/vera/vera/bus_write_r_reg[0]}] 4.000
## SD emulator (clk100) <-> VERA's SPI (clk25): related clocks (100 = 4 x 25, same MMCM), timed normally.
## Bridge ctrl (cpuclk = clk100 side of the bridge) -> clk16: static levels, 2-FF per bit
set_max_delay -datapath_only -from [get_clocks clk100] -to [get_clocks clk16] 20.000
set_max_delay -datapath_only -from [get_clocks clk16] -to [get_clocks clk100] 20.000

## Asynchronous inputs (synchronised in RTL) and slow outputs
set_false_path -from [get_ports {reset_button rk_sck rk_cs_n rk_mosi}]
set_false_path -to   [get_ports rk_miso]
set_false_path -to   [get_ports {led[*]}]

## Configuration flash (S25FL128L, the FPGA's configuration pins; CCLK via STARTUPE2): the module's
## pass-through (rk_bridge 0x50, x1 SPI at clkbr / 6), as in the MEGA65 core.  The engine samples MISO
## and changes its outputs in the middle of 6-clock bit cells: no I/O timing to constrain.
set_property -dict {PACKAGE_PIN B24 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {qspi_db[0]}]
set_property -dict {PACKAGE_PIN A25 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {qspi_db[1]}]
set_property -dict {PACKAGE_PIN B22 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {qspi_db[2]}]
set_property -dict {PACKAGE_PIN A22 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {qspi_db[3]}]
set_property -dict {PACKAGE_PIN C23 IOSTANDARD LVCMOS33}             [get_ports qspi_csn]
set_false_path -to   [get_ports {qspi_csn qspi_db[*]}]
set_false_path -from [get_ports {qspi_db[*]}]
