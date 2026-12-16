# build_x16.tcl -- non-project Vivado build of board top 2 (the X16 machine).  argv: <repo root> <out prefix>
set root  [lindex $argv 0]
set out   [lindex $argv 1]
set_param general.maxThreads [expr {[info exists ::env(VIVADO_THREADS)] ? $::env(VIVADO_THREADS) : 4}]
set part xc7k325tffg676-1

foreach f [lsort [glob $root/vera/rtl/*.v $root/vera/rtl/*/*.v]] { read_verilog $f }
foreach f [lsort [glob $root/cpu/kdyke65c02/*.v]] { read_verilog $f }
read_verilog [list $root/sys/x16_sys.v $root/sys/x16_vera_adapter.v $root/sys/x16_ym.v \
    $root/sys/x16_audio_mix.v $root/sys/x16_ym_fir_rom.v $root/sys/x16_i2c_slave.v $root/sys/x16_smc.v $root/sys/x16_rtc.v \
    $root/sys/third_party/ikaopm/IKAOPM.v]
foreach f [lsort [glob $root/sys/third_party/ikaopm/IKAOPM_modules/*.v]] { read_verilog $f }
read_verilog [list $root/k325t/rtl/x16_board.v $root/k325t/rtl/x16_mailbox.v $root/k325t/rtl/audio_48k.v $root/k325t/rtl/x16_hdmi_fir_rom.v \
    $root/k325t/rtl/linux_fb_x16.v $root/k325t/rtl/bt656_video.v $root/k325t/rtl/x16_limiter.v $root/k325t/rtl/x16_audio_out.v \
    $root/k325t/rtl/k325t_x16_top.v]
read_vhdl -vhdl2008 $root/sys/third_party/via6522/iecdrv_via6522.vhd
read_vhdl [list $root/k325t/vhdl/types_pkg.vhdl $root/k325t/vhdl/hdmi_tx_encoder.vhdl \
    $root/k325t/vhdl/vga_to_hdmi.vhdl $root/k325t/vhdl/serialiser_10to1_selectio.vhdl \
    $root/k325t/vhdl/rk_bridge.vhdl $root/k325t/vhdl/rk_iprog.vhdl $root/k325t/vhdl/sd_emu.vhdl \
    $root/k325t/rtl/rk_bridge_x16.vhdl $root/k325t/rtl/sd_emu_x16.vhdl $root/k325t/rtl/hdmi_out_m1.vhdl]
read_xdc $root/k325t/xdc/k325t_x16_radxacm3.xdc
# X16_LINUX_FB=1: the Linux picture (linux_fb_x16, BT.656 input, 512 KB banked RAM) as up to t3h;
# default: no picture, 1 MB banked RAM
set lfb [expr {[info exists ::env(X16_LINUX_FB)] && $::env(X16_LINUX_FB) eq "1"}]
if {$lfb} { read_xdc $root/k325t/xdc/k325t_x16_radxacm3_linuxfb.xdc }

# X16_CPU816=1: both CPUs (65C02 and 65C816, cpu/p65c816) with the module-set select; X16_TURBO=1: the switchable
# CPU speed.  Either adds the CONFIG mailbox command (X16_CONFIG).  Without them: the default design, unchanged.
set c816 [expr {[info exists ::env(X16_CPU816)] && $::env(X16_CPU816) eq "1"}]
set turbo [expr {[info exists ::env(X16_TURBO)] && $::env(X16_TURBO) eq "1"}]
set odefs {}
if {$c816} {
    read_vhdl [list $root/cpu/p65c816/P65816_pkg.vhd $root/cpu/p65c816/AddrGen.vhd $root/cpu/p65c816/BCDAdder.vhd \
        $root/cpu/p65c816/AddSubBCD.vhd $root/cpu/p65c816/ALU.vhd $root/cpu/p65c816/MCode.vhd $root/cpu/p65c816/P65C816.vhd]
    lappend odefs -verilog_define X16_CPU816=1
}
# X16_TURBO_K=4 / 5: clkf 64 / 80 MHz (top speed 32 / 40 MHz); default 3 (48 MHz, top 24 MHz)
set tk [expr {[info exists ::env(X16_TURBO_K)] ? $::env(X16_TURBO_K) : "3"}]
if {$turbo && ($tk eq "4" || $tk eq "5")} { lappend odefs -verilog_define X16_TURBO_K=$tk -verilog_define X16_TURBO_K$tk=1 }
# X16_TURBO_OC=<speed value>: that speed and the ones above are labelled overclock steps (STATUS 141 b3)
if {$turbo && [info exists ::env(X16_TURBO_OC)]} { lappend odefs -verilog_define X16_TURBO_OC=$::env(X16_TURBO_OC) }
# X16_TURBO_OC816=1: every turbo step of the 65C816 is a labelled overclock (the combined 80 MHz build)
if {$turbo && [info exists ::env(X16_TURBO_OC816)] && $::env(X16_TURBO_OC816) eq "1"} { lappend odefs -verilog_define X16_TURBO_OC816=1 }
if {$turbo} {
    lappend odefs -verilog_define X16_TURBO=1
    read_verilog $root/sys/x16_turbo_core.v
    read_xdc $root/k325t/xdc/k325t_x16_radxacm3_turbo.xdc
}
if {$c816 || $turbo} { lappend odefs -verilog_define X16_CONFIG=1 }

synth_design -top k325t_x16_top -part $part -include_dirs [list $root/cpu/kdyke65c02 $root/vera/rtl] \
    -verilog_define CMOS=1 {*}[expr {$lfb ? {-verilog_define X16_LINUX_FB=1} : {}}] {*}[expr {[info exists ::env(X16_SYS_PADS_NV)] ? {-verilog_define X16_SYS_PADS_NV=1} : {}}] {*}$odefs
report_utilization -file ${out}_util_synth.rpt
# X16_IMPL=explore: Explore directives (more margin on the bridge clock, longer run)
set expl [expr {[info exists ::env(X16_IMPL)] && $::env(X16_IMPL) eq "explore"}]
opt_design {*}[expr {$expl ? {-directive Explore} : {}}]
# X16_PLACE=<directive>: placer directive override (t3f: chosen per clkbr margin)
set pdir [expr {[info exists ::env(X16_PLACE)] ? $::env(X16_PLACE) : ($expl ? "Explore" : "")}]
place_design {*}[expr {$pdir ne "" ? [list -directive $pdir] : {}}]
phys_opt_design {*}[expr {$expl ? {-directive AggressiveExplore} : {}}]
route_design {*}[expr {$expl ? {-directive Explore} : {}}]
if {$expl} { phys_opt_design -directive AggressiveExplore }
report_utilization -file ${out}_util.rpt
report_utilization -hierarchical -hierarchical_depth 3 -file ${out}_util_hier.rpt
report_timing_summary -max_paths 10 -report_unconstrained -file ${out}_timing.rpt
report_clock_interaction -file ${out}_clock_interaction.rpt
report_cdc -file ${out}_cdc.rpt
report_drc -file ${out}_drc.rpt
report_io -file ${out}_io.rpt
write_bitstream -force ${out}.bit
