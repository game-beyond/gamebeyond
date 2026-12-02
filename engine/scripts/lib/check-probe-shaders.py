#!/usr/bin/env python3
"""Static check of tests/pe/gfxshaders.h. Needs no engine and runs no code.

Asserts, from the repository alone:
  * the header records the SHA-256 of the HLSL file actually checked in;
  * every byte array matches the digest recorded beside it;
  * every array is a plausible shader image for its model -- SM4 and SM5 blobs
    begin with the DXBC container magic, SM3 blobs with a d3dbc version token;
  * the ps variant tables reference arrays that exist, one per iteration count.

That is what makes the checked-in bytecode auditable rather than opaque: a
tampered or hand-edited array fails here without anyone having to build Wine.

    check-probe-shaders.py [<repo root>]
"""
import hashlib
import pathlib
import re
import sys

FAIL = []


def bad(msg):
    FAIL.append(msg)


def main():
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
    header = root / "tests/pe/gfxshaders.h"
    hlsl = root / "tests/pe/gfxworkload.hlsl"
    if not header.is_file():
        sys.exit("check-probe-shaders: %s is missing" % header)
    if not hlsl.is_file():
        sys.exit("check-probe-shaders: %s is missing" % hlsl)

    text = header.read_text()

    recorded = re.search(r'#define GBE_SHADER_HLSL_SHA256 "([0-9a-f]{64})"', text)
    actual = hashlib.sha256(hlsl.read_bytes()).hexdigest()
    if not recorded:
        bad("no GBE_SHADER_HLSL_SHA256 in the header")
    elif recorded.group(1) != actual:
        bad("header was generated from different HLSL: records %s, file is %s"
            % (recorded.group(1)[:16], actual[:16]))

    arrays = {}
    pattern = re.compile(
        r"/\* (\w+): (\d+) bytes, sha256 ([0-9a-f]{64}) \*/\s*"
        r"static const unsigned char \1\[\] = \{(.*?)\};", re.S)
    for name, size, digest, body in pattern.findall(text):
        data = bytes(int(b, 16) for b in re.findall(r"0x([0-9a-f]{2})", body))
        arrays[name] = data
        if len(data) != int(size):
            bad("%s: %d bytes, header says %s" % (name, len(data), size))
        got = hashlib.sha256(data).hexdigest()
        if got != digest:
            bad("%s: sha256 %s, header records %s" % (name, got[:16], digest[:16]))
        if "_sm4" in name or "_sm5" in name:
            if data[:4] != b"DXBC":
                bad("%s: not a DXBC container (starts %r)" % (name, data[:4]))
        elif "_sm3" in name:
            # d3dbc version token: minor, major, 0xfffe (vs) or 0xffff (ps)
            if len(data) < 4 or data[2:4] not in (b"\xfe\xff", b"\xff\xff"):
                bad("%s: not a d3dbc image (starts %r)" % (name, data[:4]))
        else:
            bad("%s: array name says none of sm3, sm4 or sm5" % name)

    if not arrays:
        bad("the header contains no bytecode arrays")
    for required in ("gbe_vs_sm3", "gbe_vs_sm4", "gbe_vs_sm5"):
        if required not in arrays:
            bad("%s is missing" % required)

    iters_line = re.search(r'#define GBE_PS_ITERS_LIST "([\d,]+)"', text)
    if not iters_line:
        bad("no GBE_PS_ITERS_LIST in the header")
    else:
        want = [int(n) for n in iters_line.group(1).split(",")]
        count = re.search(r"#define GBE_PS_VARIANT_COUNT (\d+)", text)
        if not count or int(count.group(1)) != len(want):
            bad("GBE_PS_VARIANT_COUNT disagrees with GBE_PS_ITERS_LIST")
        for model in ("sm3", "sm4", "sm5"):
            table = re.search(r"gbe_ps_%s\[\] = \{(.*?)\};" % model, text, re.S)
            if not table:
                bad("no gbe_ps_%s variant table" % model)
                continue
            listed = [int(n) for n in re.findall(r"\{\s*(\d+),", table.group(1))]
            if listed != want:
                bad("gbe_ps_%s lists %s, expected %s" % (model, listed, want))
            for n in want:
                if "gbe_ps_%s_i%d" % (model, n) not in arrays:
                    bad("gbe_ps_%s_i%d array is missing" % (model, n))

    if FAIL:
        for message in FAIL:
            print("  FAIL %s" % message)
        sys.exit(1)
    print("  ok   gfxshaders.h: %d bytecode arrays, all digests and container "
          "magics match, HLSL sha256 current" % len(arrays))


if __name__ == "__main__":
    main()
