#!/usr/bin/env bash
# Compile the tests/pe graphics probes with the pinned llvm-mingw.
#
# Sourced, never executed. Two callers share it so a probe cannot be built one
# way for the benchmark matrix and another way for the renderer gate:
# scripts/gpu-bench.sh, which measures them, and scripts/renderer-gate.sh,
# which uses them as pass/fail evidence that a selected renderer loaded.

# probe_cc <pe-bin> <bits> -> the compiler driver for that bitness
probe_cc() {
  [ "$2" = 32 ] && printf '%s/i686-w64-mingw32-clang\n' "$1" \
                || printf '%s/x86_64-w64-mingw32-clang\n' "$1"
}

# probe_libs <api> -> the extra import libraries that api's probe links
probe_libs() {
  case "$1" in
    d3d10|d3d11) echo "-ldxgi -luuid" ;;
    d3d12)       echo "-ldxgi -ldxguid -luuid" ;;
    *)           echo "" ;;
  esac
}

# build_probe_pe <pe-bin> <src> <stage-inc> <out-dir> <api> <bits> <log>
#
# --no-insert-timestamp: a build that differs by the clock is not pinned, and
# these binaries are hashed into every run's evidence.
build_probe_pe() {
  local pe_bin=$1 src=$2 inc=$3 out=$4 api=$5 bits=$6 log=$7 cc
  cc=$(probe_cc "$pe_bin" "$bits")
  # shellcheck disable=SC2046  # probe_libs is our own fixed word list
  "$cc" -O2 -Wall -Wl,--no-insert-timestamp -I"$src" -I"$inc" \
      -o "$out/${api}probe$bits.exe" "$src/${api}probe.c" \
      -luser32 -lgdi32 -lpsapi $(probe_libs "$api") >"$log" 2>&1
}
