# GameBeyondEngine

The Wine runtime behind [GameBeyond](https://github.com/game-beyond/gamebeyond),
a free macOS app that plays Windows games on Apple silicon
([website](https://game-beyond.github.io/gamebeyond/)). It is Wine 11.0, built
entirely from source: CodeWeavers' published LGPL CrossOver 26.3.0 source
drop, plus the patches in `patches/`, plus DXVK, vkd3d, DXMT and MoltenVK for
Direct3D 9-12 over Vulkan and Metal. The Unix side is x86_64 and runs under
Rosetta 2.

Players do not need this folder: GameBeyond downloads the engine release
it is pinned to and checks its SHA-256. This folder exists so that every
binary the app runs can be rebuilt and audited from pinned, hash-checked
sources.

## What is not inside

No CrossOver product binaries, helpers, bottle templates or compatibility
data, and no copy of Apple's D3DMetal. The build, packaging and `make test`
all scan for those and refuse to proceed if one appears. The engine can load a
D3DMetal copy the user supplies; see
[`docs/app-integration.md`](docs/app-integration.md).

## Releases

Each release is the git tag `engine-v<VERSION>` (currently `1.0.0-beta.5`) on
GameBeyond's [releases page](https://github.com/game-beyond/gamebeyond/releases),
with four assets:

| asset | contents |
| --- | --- |
| `gamebeyond-engine-<VERSION>.tar.xz` | the engine; unpacks to `gamebeyond-engine-<VERSION>/` |
| `gamebeyond-engine-<VERSION>-corresponding-source.tar.xz` | every pinned upstream source tarball, this folder at the commit that built it, `SOURCES.md` and `THIRD-PARTY-LICENSES` |
| `*.sha256` for each | `shasum -a 256 -c` format |

To check a release: verify the `.sha256`, then read the engine's
`MANIFEST.json`, which records the source drop's SHA-256 and every component
version. The source bundle is enough to rebuild the engine offline
([`docs/building.md`](docs/building.md)). Binaries are ad-hoc signed, not
notarised; see [`docs/releasing.md`](docs/releasing.md#signing).

## What is inside

| component | version | source |
| --- | --- | --- |
| Wine | 11.0 | CrossOver 26.3.0 source drop, plus `patches/` |
| DXVK (D3D9-11 over Vulkan) | 1.10.3 | source drop |
| vkd3d (D3D12, Wine's builtin) | 1.18 | source drop |
| MoltenVK (Vulkan over Metal) | 1.2.10 | source drop |
| DXMT (D3D10/11 over Metal) | v0.81 | upstream release, with LLVM 15.0.7 |
| GStreamer, GLib, GnuTLS, FreeType | 1.24.4, 2.78.0, 3.8.3, 2.13.x | source drop |
| Vulkan loader and headers | SDK 1.4.357.0 | Khronos release |
| SDL2, libusb, nettle | 2.32.10, 1.0.28, 3.10 | upstream releases |

Every download is pinned by URL, size and SHA-256 in `checksums/` and checked
before use. [`docs/source-audit.md`](docs/source-audit.md) records what the
CodeWeavers drop contains, what CodeWeavers changed in Wine, and what the
drop omits.

The Wine patches make the prefix user `gamebeyond` instead of the drop's
hardcoded `crossover`, drop the CrossOver label from Wine's HTML engine, let
the engine load a user-supplied D3DMetal, let the app add command-line
switches to named programs, and fix a few runtime bugs. The
DXMT and GLib patches and one DXVK patch are build fixes. The MoltenVK patch
stops two descriptor sets sharing Metal argument buffer memory after a pool
reset (Direct3D 9 objects flickered), the other DXVK patch sizes descriptor
pools so they fill up by sets, and the SPIRV-Cross one (inside MoltenVK) is an
upstream fix backported. Most patch files open with what they change and why.

## Building

Needs an Apple silicon Mac with Rosetta 2, Xcode Command Line Tools, Homebrew
build tools (`meson ninja cmake bison flex pkgconf automake libtool`) and
about 40 GB free. DXMT also needs Xcode's Metal Toolchain. `make check-host`
reports what is missing and installs nothing.

```sh
make check-host
./scripts/verify-source.sh --extract    # after fetching the source drop, see docs/building.md
make deps build-dxvk build-llvm15 configure-wine build-wine build-dxmt build-wine
make verify-artifact
```

A first run takes about an hour; Wine itself takes about 12 minutes. The
result is `artifacts/gamebeyond-engine-<VERSION>/`, relocatable and
self-contained. Nothing is installed system-wide. Full procedure, including a
rebuild from a release's source bundle: [`docs/building.md`](docs/building.md).

## Testing

```sh
make test               # static self-test: syntax, architectures, contamination; no prefix, no window
make verify-artifact    # linkage, signatures, licences, relocation of the built engine
make smoke-test         # boots a scratch prefix, runs 32- and 64-bit test programs, opens a window
make renderer-gate      # proves every declared renderer actually loads (creates scratch prefixes)
make d3d9-samplers      # D3D9 texture sampling read back on wined3d and DXVK (scratch prefix)
```

`make help` lists every target. The `gpu-bench` and `vkd3d-*` targets and
`scripts/nfsmw-gate.sh` (no make target) are measurement tools, not part of a normal build.

`tests/audio/` is a manual check that a running Windows program survives its sound
output disappearing (AirPods put away): build both programs as their headers say, start
`./vanishing-output`, then `wine audioprobe.exe` in a scratch prefix, press Enter in the
first to remove the device and in the second to probe again; every call should return
`00000000`. `./vanishing-output --remove` destroys a device a crashed run left behind.

## Releasing

`make package` writes the four release assets to `.build/dist/`. The steps
are in [`docs/releasing.md`](docs/releasing.md).

## Using the engine

Source `bin/engine-env.sh`, set `WINEPREFIX`, run `bin/wine`. Renderers are
selected per prefix with `bin/engine-renderer.sh`, which reads the descriptor
in `share/gamebeyond/renderers/renderers.json`. Details:
[`docs/app-integration.md`](docs/app-integration.md).

## Licences

The engine is Wine (LGPL-2.1-or-later) plus libraries under their own terms
(mostly LGPL; MIT, BSD, zlib and Apache-2.0 for the rest). Every shipped
component's licence text is in the engine's `licenses/` directory and, in the
source bundle, in `THIRD-PARTY-LICENSES`.

This folder's own files (scripts, tests, documentation and the Wine
patches) are Copyright (c) 2026 Vaidas Bagdonas and licensed
LGPL-2.1-or-later; see `LICENSE`. A patch to another project
(DXVK, DXMT, GLib, SPIRV-Cross) is under that project's licence.

## Documentation

| file | for |
| --- | --- |
| [`docs/building.md`](docs/building.md) | building from source, and rebuilding from a release's source bundle |
| [`docs/releasing.md`](docs/releasing.md) | cutting a release |
| [`docs/app-integration.md`](docs/app-integration.md) | the artifact's layout, environment and renderer interface |
| [`docs/source-audit.md`](docs/source-audit.md) | provenance of the CrossOver 26.3.0 source drop |
| [`docs/wine-configure.md`](docs/wine-configure.md) | Wine's configure result (generated by `make config-summary`) |
