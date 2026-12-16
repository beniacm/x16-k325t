#!/bin/bash
# Criteria row S2: assemble dir/dir816.s, build tb_dir816 on the core (CONTROL= / TAG as build.sh), run.
set -e
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd)
OUTD=$ROOT/sim/out/cpu816/dir; mkdir -p "$OUTD"
cl65 -t none --cpu 65816 -C "$HERE/dir/dir816.cfg" -o "$OUTD/dir816" -l "$OUTD/dir816.lst" "$HERE/dir/dir816.s"
TAG=${TAG:-dir}; [ -n "$CONTROL" ] && TAG=dir_$(basename "$CONTROL" .patch)
BENCH=$HERE/tb_dir816.cpp PREFIX=Vp65c816_dir "$HERE/build.sh" "$TAG" > /dev/null
B=$ROOT/sim/out/cpu816/$TAG
"$B/obj/Vp65c816_dir" "$OUTD/dir816.b0" "$OUTD/dir816.b1"
