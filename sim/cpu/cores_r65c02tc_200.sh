# R65C02_TC rev 200
D=${R65C02TC200_SRC:?set R65C02TC200_SRC to the rev 2.00 VHDL of the OpenCores cpu65c02_true_cycle project}
STD=08; OPTS="-fsynopsys -frelaxed"
# The sources select "entity r65c02_tc.<unit>" inside entity r65c02_tc, which GHDL resolves to the entity, not the
# library; the copy compiled here only rewrites those selected names to "work." (no functional change).
mkdir -p src_r65; for f in regbank_axy reg_pc reg_sp fsm_intnmi fsm_execution_unit core r65c02_tc; do sed 's/entity r65c02_tc\./entity work./I' $D/$f.vhd > src_r65/$f.vhd; done
PRE_BUILD="ghdl -a --std=08 -fsynopsys -frelaxed --work=r65c02_tc src_r65/regbank_axy.vhd src_r65/reg_pc.vhd src_r65/reg_sp.vhd src_r65/fsm_intnmi.vhd src_r65/fsm_execution_unit.vhd src_r65/core.vhd src_r65/r65c02_tc.vhd"
FILES="$HERE/wrap/r65c02tc_wrap.vhd"
