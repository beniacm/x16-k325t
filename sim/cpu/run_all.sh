#!/bin/bash
# usage: run_all.sh <N cases per opcode> <tag> core...   (runs the cores one after the other)
N=$1; TAG=$2; shift 2
HERE=$(cd "$(dirname "$0")" && pwd)
CPUQUAL=${CPUQUAL:-$HERE/../out/cpuqual}      # work area (git-ignored)
R=$CPUQUAL/runs; mkdir -p "$R"
V=$CPUQUAL/vectors/wdc65c02   # made by tools/fetch_sst.sh
for c in "$@"; do
  case $c in hoglet|kdyke|ours|ours_*|defect|vcore_*) RUN=$HERE/run_vl.sh ;; *) RUN=$HERE/run_ghdl.sh ;; esac
  start=$(date +%s)
  $RUN $c $R/$c BENCH_VEC=$V BENCH_OPS=all BENCH_N=$N BENCH_EX=2 BENCH_OUT=$R/${c}_sst_$TAG.txt > $R/${c}_sst_$TAG.log 2>&1
  echo "$c done in $(( $(date +%s) - start )) s: $(grep SUMMARY $R/${c}_sst_$TAG.txt)"
done
