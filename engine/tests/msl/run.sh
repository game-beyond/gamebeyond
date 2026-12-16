#!/usr/bin/env bash
# Converts tests/msl/*.frag to MSL with the SPIRV-Cross the MoltenVK build
# compiled (.build/work/moltenvk-cli/spirv-cross-src, patches applied), the
# way MoltenVK does on Apple silicon, and requires Metal to compile each one.
#
# usage: tests/msl/run.sh      exit 0 all compile, 1 one does not, 3 cannot run
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)
spirv_cross="$root/.build/work/moltenvk-cli/spirv-cross-src"
glslang="$root/toolchains/glslang-11.7.0/bin/glslangValidator"

[ -f "$spirv_cross/spirv_msl.cpp" ] || { echo "MoltenVK is not built: make build-moltenvk"; exit 3; }
[ -x "$glslang" ] || { echo "glslangValidator is missing: make deps"; exit 3; }
t=$(mktemp -d); trap 'rm -rf -- "$t"' EXIT
printf 'kernel void k() {}\n' >"$t/probe.metal"
xcrun --sdk macosx metal -c "$t/probe.metal" -o "$t/probe.air" >/dev/null 2>&1 \
  || { echo "the Metal shader compiler cannot compile here"; exit 3; }

for f in spirv_cross spirv_parser spirv_cross_parsed_ir spirv_cfg spirv_glsl spirv_msl; do
  clang++ -std=c++17 -O1 -c "$spirv_cross/$f.cpp" -o "$t/$f.o" &
done
wait
clang++ -std=c++17 -O1 -I"$spirv_cross" "$here/to-msl.cpp" "$t"/*.o -o "$t/to-msl" \
  || { echo "the converter did not build"; exit 3; }

status=0
for shader in "$here"/*.frag; do
  name=$(basename "$shader" .frag)
  "$glslang" -V "$shader" -o "$t/$name.spv" >/dev/null || { echo "FAIL $name: glslang"; status=1; continue; }
  "$t/to-msl" "$t/$name.spv" >"$t/$name.metal" || { echo "FAIL $name: SPIRV-Cross"; status=1; continue; }
  if xcrun --sdk macosx metal -std=metal3.0 -c "$t/$name.metal" -o "$t/$name.air" 2>"$t/$name.err"; then
    echo "ok   $name"
  else
    echo "FAIL $name: $(grep -m1 error: "$t/$name.err")"; status=1
  fi
done
exit $status
