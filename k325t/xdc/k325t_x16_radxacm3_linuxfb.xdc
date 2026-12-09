## k325t_x16_radxacm3_linuxfb.xdc -- the Linux picture's input clock (only with X16_LINUX_FB=1; read
## after k325t_x16_radxacm3.xdc by k325t/build_x16.tcl, which places the BT.656 pins in every build).
## bt_clk meets the rest only through linux_fb_x16's dual-clock buffer (written in bt_clk, read in
## clk25: a picture, tearing allowed) and its quasi-static diag / select bits (2-FF synchronised).
create_clock -period 18.518 -name bt_clk [get_ports bt_clk]
set_property CLOCK_DEDICATED_ROUTE FALSE [get_nets -of_objects [get_pins btclk_bufg/I]]
set_clock_groups -asynchronous -group [get_clocks bt_clk] -group [get_clocks {clk16 clk25 clk250 clk100 clkbr}]
