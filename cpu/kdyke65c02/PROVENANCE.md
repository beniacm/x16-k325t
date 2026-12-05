# kdyke65c02: provenance

- Source: https://github.com/kdyke/65xx, branch master, commit 857d362d13cb9721109837488f2f4c6f85158e42
  (2019-09-13, last push 2023-08-05), fetched 2026-12-04 as a shallow clone.
- Files imported unmodified in the first commit: 6502_alu.v 6502_inc.vh 6502_mux.v 6502_reg.v 6502_timing.v
  6502_top.v 6502_ucode.v README notes.md.  The upstream test benches (testbed.v, *_test.v) and Makefile are not
  imported.
- Licence: every source file carries the MIT licence text, "Copyright (c) 2018 Kenneth C. Dyke".  The repository
  has no separate LICENSE file.
- Build as a 65C02: define CMOS (Verilator/iverilog: -DCMOS=1).
- Every change made here is listed in CHANGES.md and marked in the source with "x16-k325t:".
