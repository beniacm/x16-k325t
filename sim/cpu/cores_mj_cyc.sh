# MJoergen/65c02 (65c02_cyc)
D=${MJ65C02_CYC_SRC:?set MJ65C02_CYC_SRC to the src/ directory of the cycle-exact variant of https://github.com/MJoergen/65c02}
STD=08; OPTS="-frelaxed"
FILES="$D/fmt.vhd $D/debug.vhd $D/control/microcode_65c02.vhd $D/control/microcode_6502.vhd $D/control/control.vhd $D/datapath/alu.vhd $D/datapath/ar.vhd $D/datapath/hi.vhd $D/datapath/lo.vhd $D/datapath/pc.vhd $D/datapath/sp.vhd $D/datapath/sr.vhd $D/datapath/xr.vhd $D/datapath/yr.vhd $D/datapath/zp.vhd $D/datapath/mr.vhd $D/datapath/datapath.vhd $D/cpu_65c02.vhd $HERE/wrap/mj65c02_wrap.vhd"
