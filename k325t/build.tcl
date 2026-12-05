# build.tcl -- non-project Vivado build of the milestone-1 bitstream (run by build.sh in a
# scratch directory that holds m1_program.hex).  argv: <repo root> <output prefix>
set root  [lindex $argv 0]
set out   [lindex $argv 1]
set_param general.maxThreads [expr {[info exists ::env(VIVADO_THREADS)] ? $::env(VIVADO_THREADS) : 4}]
set part xc7k325tffg676-1

foreach f [lsort [glob $root/vera/rtl/*.v $root/vera/rtl/*/*.v]] { read_verilog $f }
read_verilog [list $root/k325t/rtl/m1_core.v $root/k325t/rtl/m1_system.v $root/k325t/rtl/k325t_top.v]
read_vhdl [list $root/k325t/vhdl/types_pkg.vhdl $root/k325t/vhdl/hdmi_tx_encoder.vhdl \
          $root/k325t/vhdl/vga_to_hdmi.vhdl $root/k325t/vhdl/serialiser_10to1_selectio.vhdl \
          $root/k325t/vhdl/rk_bridge.vhdl $root/k325t/vhdl/rk_iprog.vhdl \
          $root/k325t/rtl/rk_bridge_m1.vhdl $root/k325t/rtl/hdmi_out_m1.vhdl]
read_xdc $root/k325t/xdc/k325t_m1_radxacm3.xdc

synth_design -top k325t_top -part $part
report_utilization -file ${out}_util_synth.rpt
opt_design
place_design
phys_opt_design
route_design
report_utilization -file ${out}_util.rpt
report_utilization -hierarchical -hierarchical_depth 3 -file ${out}_util_hier.rpt
report_timing_summary -max_paths 10 -report_unconstrained -file ${out}_timing.rpt
report_clock_interaction -file ${out}_clock_interaction.rpt
report_cdc -file ${out}_cdc.rpt
report_drc -file ${out}_drc.rpt
write_bitstream -force ${out}.bit
