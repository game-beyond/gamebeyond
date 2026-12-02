#!/usr/bin/env python3
"""Turns the blobs shadergen.exe produced into tests/pe/gfxshaders.h.

Called only by scripts/gen-probe-shaders.sh. Every blob is emitted as readable
hex next to its own SHA-256 and byte count, so the checked-in header can be
re-derived and re-checked without running anything: see
scripts/lib/check-probe-shaders.py.

    emit-probe-shaders.py <blobdir> <gfxworkload.hlsl> <compiler-id> <engine-id> > gfxshaders.h
"""
import hashlib
import pathlib
import re
import sys


def cstr(s):
    """C string literal: the compiler identity is a DOS path, so its
    backslashes have to survive the C preprocessor intact."""
    return '"%s"' % s.replace("\\", "\\\\").replace('"', '\\"')


def blob(path):
    data = path.read_bytes()
    return data, hashlib.sha256(data).hexdigest()


def emit_array(name, data, digest):
    print(f"/* {name}: {len(data)} bytes, sha256 {digest} */")
    print(f"static const unsigned char {name}[] = {{")
    for i in range(0, len(data), 12):
        row = ", ".join(f"0x{b:02x}" for b in data[i:i + 12])
        print(f"  {row},")
    print("};")
    print(f'#define {name.upper()}_SHA256 "{digest}"')
    print()


def main():
    blobdir, hlsl, compiler_id, engine_id = (
        pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3], sys.argv[4])

    hlsl_sha = hashlib.sha256(hlsl.read_bytes()).hexdigest()
    iters = sorted(int(p.stem.split("_i")[1]) for p in blobdir.glob("ps_sm3_i*.bin"))
    if not iters:
        sys.exit("emit-probe-shaders: no ps_sm3 blobs in %s" % blobdir)

    print("/* GENERATED FILE -- do not edit by hand.")
    print(" *")
    print(" * Regenerate:  scripts/gen-probe-shaders.sh")
    print(" * Verify:      scripts/gen-probe-shaders.sh --check   (recompiles and diffs)")
    print(" *              scripts/lib/check-probe-shaders.py     (static, no engine needed)")
    print(" *")
    print(" * Source:      tests/pe/gfxworkload.hlsl")
    print(f" * Compiler:    {compiler_id}")
    print(f" * Engine:      {engine_id}")
    print(" *")
    print(" * The probes must not compile a shader inside a timed section, so the")
    print(" * bytecode lives here instead. It is not opaque: the HLSL beside it is the")
    print(" * whole input, the generator is one script, and every blob carries its own")
    print(" * SHA-256 so a regeneration can be diffed byte for byte.")
    print(" */")
    print("#ifndef GBE_GFXSHADERS_H")
    print("#define GBE_GFXSHADERS_H")
    print()
    print(f'#define GBE_SHADER_HLSL_SHA256 "{hlsl_sha}"')
    print(f"#define GBE_SHADER_COMPILER    {cstr(compiler_id)}")
    print(f"#define GBE_SHADER_ENGINE      {cstr(engine_id)}")
    print()

    for name in ("vs_sm3", "vs_sm4", "vs_sm5"):
        data, digest = blob(blobdir / f"{name}.bin")
        emit_array(f"gbe_{name}", data, digest)

    for model in ("sm3", "sm4", "sm5"):
        for n in iters:
            data, digest = blob(blobdir / f"ps_{model}_i{n}.bin")
            emit_array(f"gbe_ps_{model}_i{n}", data, digest)

    print("typedef struct {")
    print("  int iters;")
    print("  const unsigned char *code;")
    print("  unsigned int size;")
    print("  const char *sha256;")
    print("} gbe_ps_variant;")
    print()
    for model in ("sm3", "sm4", "sm5"):
        print(f"static const gbe_ps_variant gbe_ps_{model}[] = {{")
        for n in iters:
            sym = f"gbe_ps_{model}_i{n}"
            print(f"  {{ {n:>3}, {sym}, (unsigned int)sizeof({sym}), {sym.upper()}_SHA256 }},")
        print("};")
        print()
    print(f"#define GBE_PS_VARIANT_COUNT {len(iters)}")
    print(f'#define GBE_PS_ITERS_LIST "{",".join(str(n) for n in iters)}"')
    print()
    print("/* Nearest supported iteration count, so a caller asking for an unbuilt one")
    print(" * gets a stated substitution rather than a silent no-op. */")
    print("static const gbe_ps_variant *gbe_ps_pick(const gbe_ps_variant *table, int want) {")
    print("  int i, best = 0;")
    print("  for (i = 1; i < GBE_PS_VARIANT_COUNT; i++) {")
    print("    int da = table[best].iters - want, db = table[i].iters - want;")
    print("    if (da < 0) da = -da;")
    print("    if (db < 0) db = -db;")
    print("    if (db < da) best = i;")
    print("  }")
    print("  return &table[best];")
    print("}")
    print()
    print("#endif")


if __name__ == "__main__":
    main()
