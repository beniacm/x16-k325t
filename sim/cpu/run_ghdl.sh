#!/bin/bash
# usage: run_ghdl.sh <core> <workdir> [env assignments for bench...]
# Builds libbench.so + the GHDL model for <core> in <workdir>, then runs it with nice -n 19.
set -e
CORE=$1; WD=$2; shift 2
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$WD"; cd "$WD"
DIRC=${DIRECTED_C:-$HERE/directed_stub.c}
gcc -O2 -shared -fPIC -o libbench.so "$HERE/bench.c" "$DIRC"
case $CORE in
  t65)
    S=${T65_SRC:?set T65_SRC to a directory with T65_Pack.vhd, T65_ALU.vhd, T65_MCode.vhd, T65.vhd (e.g. the t65 folder of a MiSTer C64 core)}
    FILES="$S/T65_Pack.vhd $S/T65_ALU.vhd $S/T65_MCode.vhd $S/T65.vhd $HERE/wrap/t65_wrap.vhd"
    STD=08; OPTS="-fsynopsys" ;;
  *) [ -f "$HERE/cores_$CORE.sh" ] && . "$HERE/cores_$CORE.sh" || { echo "unknown core $CORE"; exit 1; } ;;
esac
if [ ! -f .built ] || [ -n "$REBUILD" ]; then
  rm -f *.cf
  if [ -n "$PRE_BUILD" ]; then eval "$PRE_BUILD"; fi
  ghdl -a --std=$STD $OPTS --work=work $FILES "$HERE/tb_cpu.vhd"
  ghdl -e --std=$STD $OPTS tb_cpu
  touch .built
fi
exec env "$@" nice -n 19 ghdl -r --std=$STD $OPTS tb_cpu --ieee-asserts=disable-at-0 --assert-level=none
