# p65c816: provenance

- Source: https://github.com/MiSTer-devel/SNES_MiSTer, directory `rtl/65C816`, master at
  6c1177d04c225d028f4c5e2022ed0bdaacdb73ab (2026-12-15); the eight files are identical (after line-ending
  normalisation) to the ones at 3ac236af3013a4c96bdaf11b5a917a117f25dff6.  Fetched 2026-12-16.
- Licence: the repository's LICENSE (GPL-3.0), copied as `LICENSE.SNES_MiSTer`; the .vhd files carry no headers.
- Upstream file SHA-256 (as fetched, before our patches):
  AddrGen.vhd db4ecaee..., AddSubBCD.vhd 0a6fb52f..., ALU.vhd 1cb9406b..., BCDAdder.vhd 17883b5a...,
  MCode.vhd 340db351..., P65816_pkg.vhd f92db0e4..., P65C816.vhd 1485b14e..., 65C816.qip 433ef557....
- Our changes are in the files, each marked "x16-k325t patch NN", listed in `CHANGES.md`; `patches/` holds them as
  diffs against upstream (applied in order 01-06).
- Synthesis with GHDL (simulation netlists) needs `--latches`.
