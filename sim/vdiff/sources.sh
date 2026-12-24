# Source lists for the differential test (sourced by build.sh).
# VERA_UPSTREAM: fpga/source of an unmodified checkout of X16Community/vera-module at ceb7c08 (v48.0.1 + PR #41;
#   at v48.0.1 the scripts with back-to-back accesses differ, doc/vera_port.md).
# YOSYS_SHARE:   share/yosys of an installed yosys (for the iCE40 primitive simulation models).
: "${VERA_UPSTREAM:?set VERA_UPSTREAM to fpga/source of a checkout of https://github.com/X16Community/vera-module at ceb7c08 (pull request 41)}"
: "${YOSYS_SHARE:=/opt/oss-cad-suite/share/yosys}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$ROOT/sim/out"
# graphics/composer.v is taken from $OUT/ref_fix/ (build.sh: upstream copy with the one
# simulation-race fix R1, doc/vera_port.md); every other reference file is used in place.
REF_SRCS="$(cd "$VERA_UPSTREAM" && find . -name '*.v' -not -path './sim/*' -not -path './generated/*' \
             -not -path './audio/sim/*' -not -path './spi/sim/*' -not -path './graphics/composer.v' | sort | sed "s|^\.|$VERA_UPSTREAM|")
  $OUT/ref_fix/composer.v
  $VERA_UPSTREAM/generated/palette_ram/rtl/palette_ram.v
  $VERA_UPSTREAM/generated/sprite_ram/rtl/sprite_ram.v
  $ROOT/sim/ref/ice40_prims.v
  $OUT/ice40_models.v"
PORT_RTL="${PORT_RTL:-$ROOT/vera/rtl}"
PORT_SRCS="$(find "$PORT_RTL" -name '*.v' | sort)"
