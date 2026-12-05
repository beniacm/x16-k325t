# kdyke65c02: changes against upstream kdyke/65xx 857d362

All changes are for the CMOS (65C02) build (`-DCMOS=1`) unless stated; every edited spot carries an
`x16-k325t:` comment.  Reference: SingleStepTests 65x02 `wdc65c02` per-cycle vectors (2,540,000 cases, 254
opcodes; WAI/STP have none), the W65C02S data sheet (WDC, 2022-04-08) and the directed tests in
`sim/cpu/directed.c`.  Bench: `sim/cpu/run_all.sh 10000 <tag> ours`.

| # | file | change | why (evidence) |
|---|---|---|---|
| 1 | 6502_timing.v | predecode `always @(ir_next)` -> `always @(*)` | the 1-cycle-NOP flag used `active` (SYNC) outside the sensitivity list; in simulation the NOP took 2 cycles when its opcode equalled the previous bus byte (vectors: 30 opcodes, 0.3-0.6 % of cases).  Synthesis was not affected. |
| 2 | 6502_timing.v | `$CB`/`$DB` excluded from the 1-cycle and 2-cycle predecode | they are WAI/STP on the W65C02S, not NOPs |
| 3 | 6502_top.v | branch-to-self `$finish` only with `KDYKE_HALT_ON_SELF_BRANCH` | the simulation-only halt stopped any run of real code containing `JMP *` |
| 4 | 6502_top.v | `ready_i = ready` (was `ready \| write_next`) for CMOS | the W65C02S RDY stops read and write cycles (data sheet 3.10, table 7-1); the old term let the read cycle before a write run on (directed test "rdy in the read before a write") |
| 5 | 6502_reg.v | 65C02 decimal SBC adjust on the whole byte (borrow from the low nibble propagates) | B. Clark, "Decimal Mode", 6502.org, appendix A; vectors: 3-4 % of SBC cases had a wrong A for invalid BCD operands |
| 6 | 6502_mux.v, 6502_top.v | DB_PCH sources PCHS (PCH incl. the carry of this cycle's PC increment) | BRK at $xxFE pushed the old PCH (vectors: 42 of 10,000 BRK cases) |
| 7 | 6502_inc.vh, 6502_ucode.v | BBR/BBS: second read of the zero-page byte (rows 3..6) | 5 cycles (+1 taken, +1 page cross) as the vectors and the data sheet table; was 4/5/6 |
| 8 | 6502_inc.vh, 6502_timing.v, 6502_ucode.v | new tnext code `TSK` (skip one state if ALU carry is 0); ASL/ROL/LSR/ROR abs,X use it | 6 cycles without page cross, 7 with (data sheet table 7-1 "RMW absolute indexed in same page: six cycles"); INC/DEC abs,X stay at 7 as in the vectors |
| 9 | 6502_inc.vh, 6502_ucode.v | new store macros: STA abs,X / STA abs,Y / STZ abs,X always 5 cycles, STA (zp),Y always 6 | vectors (and the NMOS rule); the core used the 4/5-cycle read form.  Also fixes STZ abs,X writing to page $00 when a page was crossed (the high byte was taken from the zeroed data bus). |
| 10 | 6502_inc.vh, 6502_ucode.v | JMP (abs) 6 cycles: ptr, {ptr_hi, ptr_lo+1} without carry, carried ptr+1 | data sheet table 7-1 ("one additional cycle"), vectors incl. the $xxFF pointer case |
| 11 | 6502_inc.vh | zp,X / zp,Y dummy cycle reads 00:zp (was PC+2) | vectors |
| 12 | 6502_inc.vh, 6502_ucode.v | NOP $44 = zp read, $54/$D4/$F4 = zp,X read (dummy 00:zp, then 00:zp+X) | vectors |
| 13 | 6502_inc.vh, 6502_ucode.v, 6502_top.v | microcode field `DUMMY_BITS` (2 bits, microcode now 45 bits wide) + an address override register: a cycle the microcode marks as a 65C02 dummy cycle shows the W65C02S address on the bus (repeat of the previous address, PC-1, or repeat if D=1) while the AB register keeps the NMOS-style effective-address work.  Used for: abs,X/abs,Y reads with page cross, indexed stores, RMW abs,X, (zp),Y (PC-1 = zero-page operand byte), JMP (abs,X) (PC-1 = low operand byte), BBR/BBS taken across a page, the decimal ADC/SBC extra cycle (operand address re-read). | data sheet table 7-1 ("extra read of last instruction byte" instead of the invalid address); vectors.  This removes every read of an address the W65C02S does not touch, which matters on the X16 because VERA DATA0/1, the VERA SPI data register and the VIA flag registers have read side effects. |
| 14 | 6502_inc.vh, 6502_ucode.v, 6502_timing.v, 6502_top.v | WAI and STP implemented: T2 = dummy read of PC+1 and wait state; WAI leaves it on IRQB low (any I flag) or a pending NMI edge, STP only by reset; then T0 (PC+1 again) and the next fetch.  With I=1 the IRQ does not vector, with I=0 or NMI the normal interrupt sequence follows and pushes PC+1. | data sheet 1.1/3.10; directed tests "wai, I=1", "wai, I=0", "stp".  The wake-up latency (2 cycles from IRQB low to the next opcode fetch) is a design choice: the data sheet has no cycle table for WAI. |
| 15 | 6502_top.v | A register load gated with `ready_i` | X, Y, S, P, IR and AB already were; with RDY (or a clock enable on `ready`) low the A load repeated every held cycle |
| 16 | 6502_timing.v, 6502_top.v | interrupt_control gets `ready`; IRQ/NMI sampling, `intg`, `nmig` and `resp` advance only with ready | found in the system simulation (milestone 2): with each 8 MHz cycle two clk16 long (ready = clock enable), `intg` rose in the middle of T0 and its `pc_hold` cancelled T0's PC increment, so an IRQ during `LDA #imm` pushed the operand address and the ROM crashed on return.  Directed test "irq, RDY every 2nd clk" (8 cases) fails unmodified, passes now |
| 17 | 6502_top.v | new output `vector_pull` (W65C02S VPB, active high): a read of $FFFA-$FFFF in the vector cycles (T6, T0) of the BRK / interrupt / reset sequence | the X16 clears its ROM bank register on VPB (official emulator `vp6502()`); without it an IRQ taken while ROM banks 1-6 are mapped fetched their $AAAA filler as the vector (found booting ROM R49 in the system simulation) |

| 18 | 6502_ucode.v, 6502_top.v | `microcode` gets `reset`: `mc_out` loads the reset sequence's first word (IR $00, T2) during reset (commit a28b3e1, by the board-top helper) | with `ready` low during reset (x16_sys stops the CPU clock enable while it resets the machine) `mc_out` kept the interrupted instruction's word; after the release T2 -> T0 cleared `resp` and the sequence ran as a BRK through FFFE (found on the board: `m65ctl reset` landed in the monitor) |
| 19 | 6502_top.v, 6502_timing.v | reset clears `write` (RESB forces RWB high) and a latched NMI edge (`nmig`) | the same pattern as 18 for the bus direction: with `ready` low during reset, a write cycle held when the reset came completed after the release, one cycle before the reset sequence (directed test "reset+RDY low at loop cycle N", 52 cases: unpatched 14 fail, after 18 alone 5 fail - the write cycles of STA, INC, PHA, JSR - after 19 all pass) |

State reviewed for the same pattern (ready-gated, not reset): `intp` (IRQ sample; masked by I=1 after the
reset sequence), `nmil` (edge detector history), the datapath registers A/X/Y/S/PC/AB/ALU latches (rewritten by
the reset sequence; the first cycles after release read the stale address as dummy reads, as a real 65C02's
reset sequence reads arbitrary addresses), `dum_addr` (its `dum_active` is reset).  WAI / STP live in T2 of the
timing register, which reset sets.

Not changed (vectors disagree, but the vectors themselves are disputed or look like generator artefacts):
- `$5C`: 8 cycles here (and per a W65C02S hardware measurement in SingleStepTests/65x02 issue #12); the vectors say 4.
- `$DC`/`$FC`: the 4th cycle; vectors re-read PC+2, issue #19 claims the absolute address is read.
- decimal `ADC #`/`SBC #`: the extra cycle re-reads the operand byte here; the vectors read the constant
  addresses $007F (ADC) and $0000 (SBC).
- Reset: S is not preserved through reset (the W65C02S leaves S - 3); the sequence is 6 cycles from the first
  cycle with RESB high to the vector fetch here; the data sheet says "seven clock cycles" without defining
  where counting starts.
