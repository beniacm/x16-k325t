## k325t_x16_radxacm3_turbo.xdc -- added to k325t_x16_radxacm3.xdc in builds with X16_TURBO=1: clk16 and clkf
## (3 x clk16) come from their own MMCM (mmcm16, VCO 1200 MHz); MMCM 1's CLKOUT0 (clk16 in the main file) has no
## load then.  clk16t and clkf are synchronous to each other (integer dividers of one VCO); towards the other
## clocks they get the main file's treatment of clk16.
create_generated_clock -name clk16t [get_pins mmcm16/CLKOUT0]
create_generated_clock -name clkf   [get_pins mmcm16/CLKOUT1]
set_clock_groups -asynchronous -group [get_clocks clkbr] -group [get_clocks {clk16t clkf}]
set_max_delay -datapath_only -from [get_clocks clk16t] -to [get_clocks clk25] 20.000
set_max_delay -datapath_only -from [get_clocks clk25] -to [get_clocks clk16t] 20.000
set_max_delay -datapath_only -from [get_clocks clk100] -to [get_clocks clk16t] 20.000
set_max_delay -datapath_only -from [get_clocks clk16t] -to [get_clocks clk100] 20.000
