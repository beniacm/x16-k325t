#!/usr/bin/env python3
"""Summarize bench.c SST reports: python3 -I summarize.py report.txt [report2.txt ...]
Prints per core: opcodes passing all three comparisons, and the failing opcodes with
mnemonic, failure kinds (S = final state, C = cycle count, T = bus trace) and counts."""
import sys, re

M = ("BRK ORA(zp,X) NOP#2 NOP1 TSBzp ORAzp ASLzp RMB0 PHP ORA# ASLA NOP1 TSBabs ORAabs ASLabs BBR0 "
     "BPL ORA(zp),Y ORA(zp) NOP1 TRBzp ORAzp,X ASLzp,X RMB1 CLC ORAabs,Y INCA NOP1 TRBabs ORAabs,X ASLabs,X BBR1 "
     "JSR AND(zp,X) NOP#2 NOP1 BITzp ANDzp ROLzp RMB2 PLP AND# ROLA NOP1 BITabs ANDabs ROLabs BBR2 "
     "BMI AND(zp),Y AND(zp) NOP1 BITzp,X ANDzp,X ROLzp,X RMB3 SEC ANDabs,Y DECA NOP1 BITabs,X ANDabs,X ROLabs,X BBR3 "
     "RTI EOR(zp,X) NOP#2 NOP1 NOPzp(44) EORzp LSRzp RMB4 PHA EOR# LSRA NOP1 JMPabs EORabs LSRabs BBR4 "
     "BVC EOR(zp),Y EOR(zp) NOP1 NOPzp,X EORzp,X LSRzp,X RMB5 CLI EORabs,Y PHY NOP1 NOP(5C) EORabs,X LSRabs,X BBR5 "
     "RTS ADC(zp,X) NOP#2 NOP1 STZzp ADCzp RORzp RMB6 PLA ADC# RORA NOP1 JMP(abs) ADCabs RORabs BBR6 "
     "BVS ADC(zp),Y ADC(zp) NOP1 STZzp,X ADCzp,X RORzp,X RMB7 SEI ADCabs,Y PLY NOP1 JMP(abs,X) ADCabs,X RORabs,X BBR7 "
     "BRA STA(zp,X) NOP#2 NOP1 STYzp STAzp STXzp SMB0 DEY BIT# TXA NOP1 STYabs STAabs STXabs BBS0 "
     "BCC STA(zp),Y STA(zp) NOP1 STYzp,X STAzp,X STXzp,Y SMB1 TYA STAabs,Y TXS NOP1 STZabs STAabs,X STZabs,X BBS1 "
     "LDY# LDA(zp,X) LDX# NOP1 LDYzp LDAzp LDXzp SMB2 TAY LDA# TAX NOP1 LDYabs LDAabs LDXabs BBS2 "
     "BCS LDA(zp),Y LDA(zp) NOP1 LDYzp,X LDAzp,X LDXzp,Y SMB3 CLV LDAabs,Y TSX NOP1 LDYabs,X LDAabs,X LDXabs,Y BBS3 "
     "CPY# CMP(zp,X) NOP#2 NOP1 CPYzp CMPzp DECzp SMB4 INY CMP# DEX WAI CPYabs CMPabs DECabs BBS4 "
     "BNE CMP(zp),Y CMP(zp) NOP1 NOPzp,X CMPzp,X DECzp,X SMB5 CLD CMPabs,Y PHX STP NOPabs CMPabs,X DECabs,X BBS5 "
     "CPX# SBC(zp,X) NOP#2 NOP1 CPXzp SBCzp INCzp SMB6 INX SBC# NOP(EA) NOP1 CPXabs SBCabs INCabs BBS6 "
     "BEQ SBC(zp),Y SBC(zp) NOP1 NOPzp,X SBCzp,X INCzp,X SMB7 SED SBCabs,Y PLX NOP1 NOPabs SBCabs,X INCabs,X BBS7").split()
assert len(M) == 256, len(M)

for fn in sys.argv[1:]:
    ops = {}
    summ = ''
    for line in open(fn):
        m = re.match(r'OP (\w\w) cases (\d+) state_fail (\d+) cycle_fail (\d+) trace_fail (\d+) any_fail (\d+) timeouts (\d+) preamble_fail (\d+)(?: foreign_read (\d+) write_diff (\d+))?', line)
        if m:
            ops[int(m.group(1), 16)] = tuple(int(x) if x is not None else -1 for x in m.groups()[1:])
        if line.startswith('SUMMARY'): summ = line.strip()
    passing = [o for o, v in ops.items() if v[4] == 0 and v[0] > 0]
    print(f"== {fn}\n   {summ}\n   opcodes with vectors {len(ops)}, passing all three: {len(passing)}")
    fails = [(o, v) for o, v in sorted(ops.items()) if v[4] > 0]
    for o, v in fails:
        kinds = ''.join(k for k, n in zip('SCT', v[1:4]) if n)
        extra = f" foreign_read {v[7]:>5} write_diff {v[8]:>5}" if len(v) > 7 and v[7] >= 0 else ''
        print(f"   {o:02x} {M[o]:<12} {kinds:<3} S{v[1]:>5} C{v[2]:>5} T{v[3]:>5} /{v[0]}" + extra + (f" timeouts {v[5]}" if v[5] else ''))
