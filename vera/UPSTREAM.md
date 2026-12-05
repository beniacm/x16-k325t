# Upstream of `vera/`

- Repository: https://github.com/X16Community/vera-module (MIT licence, (c) 2022 Frank van den Hoef, see `LICENSE`)
- Tag v48.0.1, commit `6e8bea68a5a04687149e27b1b7b3726fb01405f4` (2025-01-06, "Merge pull request #32 from jburks/r47_p1")
- Imported: every `.v` file of `fpga/source/` except `sim/`, `audio/sim/`, `spi/sim/` and `generated/`
  (Lattice Radiant IP for the palette and sprite RAM), plus `palette_ram.mem` and `LICENSE`.
- The first commit of `vera/rtl/` is the unmodified upstream copy; every later change is a port change and is
  listed in `doc/vera_port.md`.
- The upstream README asks that its project's logo not be used when the module is used with other projects; this
  repository contains no logo and uses none.
