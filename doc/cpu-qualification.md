# 65C02 core qualification (milestone 0)

The selection of the 65C02 core (simulation).  Labels: **[measured: run]**, **[src: file]**
(read in source / document), **[est]** (estimate).

## Result

Recommended core: **kdyke/65xx `cpu6502` built with `CMOS`** (Verilog, MIT, Kenneth C. Dyke), our copy in
`cpu/kdyke65c02/` with the changes listed in `cpu/kdyke65c02/CHANGES.md`.

After the changes it passes final state, cycle count and per-cycle bus trace on **249 of 254** opcodes of the
SingleStepTests `wdc65c02` set (10,000 cases each, 2.54 M cases), with **0** final-state failures, **0** reads of
an address the W65C02S does not touch, **0** write differences, all 23 directed tests and both Klaus Dormann
functional tests **[measured: sim/cpu, `sim/cpu/run_all.sh 10000 <tag> ours` and the directed / functional-test
runs of the same bench]**.  The 5 remaining
opcodes are entries where the vectors themselves are disputed (below).  Unmodified it passed 134/254.

## The references

**SingleStepTests/65x02 `wdc65c02/v1`** (MIT, (c) 2024 Thomas Harte et al.; downloaded and converted to 146 MB of binary vectors in
`$CPUQUAL/vectors/` by `sim/cpu/tools/fetch_sst.sh`, not in git).  256 files, 10,000 random cases each; `cb.json` (WAI) and `db.json` (STP)
are empty: "STP and WAI are omitted here as they're incompatible with this style of testing" [src: README].
Each case: initial registers + RAM, final registers + RAM, and `[address, value, read/write]` for every cycle.
- Proves: per opcode, the result (A X Y S P PC, memory), the cycle count including page-cross, branch and decimal
  extra cycles, and the address/direction/data of every cycle including dummy reads and RMW double reads; the
  undefined opcodes' lengths and cycle counts (e.g. `$E2` 2 bytes / 2 cycles, `$x3`/`$xB` 1 byte / 1 cycle).
  Random operands include invalid BCD, so decimal N/V/Z/C and A are covered far beyond the valid-BCD tests.
- Does not prove: interrupts (IRQ/NMI sampling, the 7-cycle sequence for hardware interrupts), reset, RDY,
  WAI, STP, SO, instruction sequences (only one instruction per case), the opcode fetch's SYNC.
- The vectors come from an emulator "that conforms to all available documentation", not from silicon
  [src: README].  Known disputes [src: GitHub issues of the repo]: #12 `$5C` measured as 8 cycles on a W65C02S
  (vectors: 4); #19 `$DC`/`$FC` last read (vectors re-read PC+2, the issue says the absolute address); #7 STZ cases
  cannot see a missing write when RAM is already 0 (our bench compares the write cycle itself, so it does).
  Also the decimal `ADC #`/`SBC #` extra cycle reads the constant addresses $007F/$0000 in the vectors, which
  looks like generator state, not a property of the chip [measured: `tools/vec_cycaddr.py`].

**Klaus Dormann 6502/65C02 functional tests** (GPL-3.0 per `license.txt`; prebuilt `bin_files/*.bin` used as
data).  `6502_functional_test` (success trap $3469) and `65C02_extended_opcodes_test` (success $24F1, assembled
with `wdc_op = 1` = WAI/STP not tested, `rkwl_wdc_op = 1` = BBR/BBS/RMB/SMB fully tested).
- Proves: every documented instruction's function and flags, undefined opcodes as NOPs of the right length,
  decimal mode for valid BCD.  Does not prove: any cycle count or bus activity, invalid-BCD decimal results,
  V in decimal mode ("V flag is ignored"), interrupts, WAI/STP.

**Directed tests** (`sim/cpu/directed.c`, ours), expectations from the W65C02S data sheet (WDC, 2022-04-08,
the WDC W65C02S data sheet) and, where the data sheet is silent, the NMOS 6502 rules (marked):
reset (vector, D=0/I=1, no writes), IRQ entry (7 cycles, PC pushed, P pushed with B=0, D cleared and I set in
the handler), IRQ and NMI polling point (line low by the penultimate cycle = taken after this instruction;
NMOS rule, assumed for the WDC part), NMI edge sensitivity, WAI with I=1 (continues without vectoring) and I=0
(vectors, pushes PC+1), STP (no IRQ/NMI wake, reset restarts), RDY in a read cycle, a write cycle and the read
cycle before a write (data sheet: RDY stops all cycles), the X16 ROM's 65C816 probe `CLC; .byte $E2,$03`
(carry must stay 0), BRK with an NMI edge during it (data sheet table 7-1: BRK executes, then the interrupt).

## The bench (`sim/cpu/`)

`bench.c` is a bus responder called once per CPU cycle (GHDL via VHPIDIRECT, Verilator via a C++ main); the
wrappers only map each core's pins.  Per SST case it injects `LDX #s-1 / TXS / LDA / LDX / LDY / PLP / JMP pc`
from an overlay, runs the instruction against the case's RAM until the next SYNC, then injects
`PHP / STA / STX / STY` whose bus writes reveal S, P, A, X, Y (final PC = address of that fetch).  No core
internals are read.  Verdicts per opcode, kept apart: **S** final state, **C** cycle count, **T** bus trace
(address, direction, write data of each cycle), plus **FR** "foreign read" (a read of an address the W65C02S
does not access in that instruction, i.e. one that could trigger read-sensitive I/O) and **WD** (write sequence
differs).
Failing control **[measured; the defect copy of the core is not in this repository]**: our core with three planted defects (EOR
computing OR; the abs,X fix-up address removed for `LDA abs,X`; `STA abs,Y` back to 4 cycles without page cross)
gives exactly: EOR opcodes 41 45 49 4D 51 52 55 59 5D state-fail in ~90 % of cases, BD trace/FR-fail in 4,941
cases (the page-crossing ones), 99 cycle-fail in 5,007 cases; nothing else changes.

## Candidates

| core | language / licence (own words) | last activity | SST all-three pass | S / C / T opcodes | directed (of 23) | notes |
|---|---|---|---|---|---|---|
| kdyke 65xx CMOS, **ours** | Verilog, MIT | 2019 code, pushed 2023 | **249/254** (10k) | 0 / 1 / 5 | **23** | 5 = 5C, DC, FC, ADC#/SBC# extra-cycle address (disputed vectors) |
| kdyke 65xx CMOS, unmodified | Verilog, MIT "Copyright (c) 2018 Kenneth C. Dyke" | | 134/254 (10k) | 10 / 56 / 90 | 19 | no WAI/STP, NMOS dummy addresses, BBR/BBS, RMW abs,X, stores, JMP(abs), SBC decimal, BRK $xxFE |
| R65C02_TC v1.53 (J. Gutschmidt) | VHDL, "GNU General Public License ... version 3 of the License, or any later version" | 2021-01 | 147/254 (10k) | 1 / 5 / 107 | 15 | S: BRK at $xxFE pushes the old PCH; C: ASL/ROL/LSR/ROR abs,X always 7, 5C; T: NMOS-style dummy addresses (51 opcodes read addresses the W65C02S does not), implied ops re-read PC instead of PC+1; IRQ/NMI polled one cycle late (taken at the fetch, so an IRQ asserted in an instruction's fetch cycle pre-empts it, one asserted in the last cycle does not wait); no WAI/STP |
| R65C02_TC v2.00 | VHDL, GPL-3.0-or-later | 2021-01 | 167/254 (1k) | 4 / 7 / 87 | 15 | ASL/ROL/LSR/ROR abs,X write 00 across a page; store-indexed cycles |
| R65C02_TC rev 1.5 (freecores mirror) | VHDL, GPL-3.0-or-later | 2013 | 5/254 (1k) | | | JMP abs across a page broken (fixed in 1.51): corrupts the bench's preamble in ~0.5 % of all cases |
| T65 (C64MEGA65 copy) mode 01 | VHDL, BSD-style (Wallner et al.) | 2022 | 108/254 (1k) | 103 / 101 / 77 | 15 | "65C02 and 65C816 modes are incomplete" [src: header]; no RMB/SMB/BBR/BBS/STZ..., RDY ignored in writes, NMI hijacks BRK |
| MJoergen/65c02 master and `mfj_cycle_accurate` | VHDL-2008, MIT | 2026-07 / 2026-04 | 44/254 (1k) | 18 / 154 / 162 | 12 | "not cycle exact" [src: README]; no WAI/STP; read strobe off in 908k of 8.8M cycles; writes during reset |
| hoglet67 verilog-6502 `cpu_65c02` (Arlet + Banks/Spittles) | Verilog, "Feel free to use this code in any project ... as long as you keep this message, and the copyright notice" | 2025-12 | not run to the end | | | no RMB/SMB/BBR/BBS/WAI/STP [src: README]; opcode prefetch into IRHOLD gives a different bus sequence (PHP: fetch, PC+1, PC+2, write, no re-fetch) [measured: trace] |
| MorrisMA M65C02 | Verilog, LGPL | 2016 | not run | | | pipelined, "executes many instructions in fewer cycles than the 65C02" [src: README] |
| spectrumero verilog-65C02 | Verilog (Arlet-derived) | 2022 | not run | | | "not cycle identical" [src: search summary of README] |

T65 also keeps D on IRQ entry and lets an NMI during BRK replace the BRK (NMOS behaviour).  MJoergen's RDY test
used its clock enable (it has no RDY pin).  Run logs: `$CPUQUAL/runs/` (not in git).

## Open points

- Disputed vector entries (5C, DC, FC, decimal immediate extra-cycle address) need a W65C02S on a logic analyser
  to settle; none is used by the X16 ROM or (per grep) by 2RX16.
- WAI wake-up latency (2 cycles from IRQB low to the next fetch, I=1) is a choice, unverified against silicon.
- Reset: 6 cycles from the first cycle with RESB high to the vector fetch; S is not preserved (W65C02S: S-3).
- The IRQ/NMI polling point follows the NMOS rule; the data sheet does not state it for the W65C02S.
- RDY now stops write cycles too; a held write is presented for several cycles, so the system must strobe
  I/O writes once (or stretch with the clock enable instead of RDY).
- The microcode is 2048 x 45 bits (3 x RAMB18) [est].
