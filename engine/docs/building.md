# Building the engine

How to build GameBeyondEngine from source, and how to rebuild a release from
its corresponding-source bundle.

## Host requirements

- Apple silicon Mac with Rosetta 2 (`softwareupdate --install-rosetta`). The
  engine's Unix side is x86_64, so build-time generators and configure probes
  run under Rosetta too.
- Xcode Command Line Tools (clang, macOS SDK).
- Homebrew, for build tools only: `meson ninja cmake bison flex pkgconf
  automake libtool`. Apple's bison 2.3 is too old; the scripts use Homebrew's.
- For DXMT: Xcode's Metal Toolchain
  (`xcodebuild -downloadComponent MetalToolchain`). Without it there is no
  DXMT renderer; everything else still builds.
- About 40 GB free disk.

`make check-host` reports all of this and installs nothing.

## Build

Every command here runs from the engine folder (`engine/` in the GameBeyond
repository).

```sh
# 1. the CrossOver 26.3.0 source drop (SHA-256 pinned in checksums/manifest.json)
mkdir -p .cache && curl -fL -o .cache/crossover-sources-26.3.0.tar.gz \
  https://media.codeweavers.com/pub/crossover/source/crossover-sources-26.3.0.tar.gz
./scripts/verify-source.sh --extract    # verifies, extracts to sources/crossover-26.3.0

# 2. dependencies, renderers, Wine
make deps               # x86_64 host libraries into .build/stage (about 30 min first time)
make build-dxvk         # DXVK 1.10.3, i386 and x86_64 PE
make build-llvm15       # LLVM 15.0.7, needed once, for DXMT
make configure-wine
make build-wine         # compiles Wine (about 12 min), packages artifacts/gamebeyond-engine-<VERSION>/
make build-dxmt         # DXMT v0.81; links against the Wine build tree
make build-wine         # again, to stage DXMT into the artifact

# 3. check
make verify-artifact
make test
```

DXVK and DXMT must be built before the `build-wine` that stages them into the
artifact; DXMT needs the Wine build tree, hence the second `build-wine`. Every step is idempotent; `make deps-list` and
`./scripts/setup-deps.sh --force <id>` show and rebuild single components.
Build trees live in the git-ignored `.build/`, downloads in `.cache/`, vendored
toolchains in `toolchains/`. Nothing is installed system-wide.

`build-wine` applies `patches/` to the extracted source drop before compiling
(`scripts/lib/apply-wine-patches.sh`) and refuses to compile if they are not
applied. `sources/` itself is git-ignored and treated as read-only input.
Patches apply in the order `WINE_PATCHES` lists them, and each one's state is
probed on its own, so two patches to the same file must not touch the same
lines (or each other's context): the earlier one would then read as neither
applied nor applicable.

## Rebuild from a release's source bundle

The `-corresponding-source.tar.xz` asset holds `our-source/` (the `engine/` folder
at the commit that built the release) and `upstream/` (every pinned source
tarball the shipped components came from).

```sh
tar -xJf gamebeyond-engine-<VERSION>-corresponding-source.tar.xz
cd gamebeyond-engine-<VERSION>-corresponding-source/our-source
mkdir -p .cache/deps
cp ../upstream/crossover-sources-26.3.0.tar.gz .cache/
cp ../upstream/* .cache/deps/            # the build looks for pinned files here first
./scripts/verify-source.sh --extract
```

Then run the build steps above from `make deps` on. Pinned files are taken
from `.cache/` and `.cache/deps/` when present and verified against
`checksums/`; only the build-only tools that are not part of the engine
(llvm-mingw, glslangValidator) are still fetched from the network.
`SOURCES.md` in the bundle lists each component with its upstream URL and
SHA-256.

To check a bundle is complete without building: `make package-verify` in a
checkout with an artifact verifies every pinned hash and writes nothing.

## Pinned toolchain

Pins live in `checksums/deps.json` (URL, size, SHA-256, and why each is not
taken from the source drop). `make deps` refuses to build from a mismatch.

| tool or dependency | version | notes |
| --- | --- | --- |
| llvm-mingw | 20260826 | PE cross-compiler for i386 and x86_64; Wine's configure names it (`--with-mingw=llvm-mingw`) |
| glslangValidator | 11.7.0 | build-only, generates DXVK's shader headers |
| LLVM | 15.0.7 | DXMT's `airconv` writes LLVM 15 bitcode; built x86_64 with no code-generation backend |
| Vulkan-Headers, Vulkan-Loader | SDK 1.4.357.0 | |
| SDL2, libusb | 2.32.10, 1.0.28 | not in the source drop |
| libffi, pcre2, proxy-libintl, gvdb | 3.4.8, 10.42, 0.4, `0854af0f` | GLib dependencies the drop references but does not carry |
| nettle | 3.10 | the drop's copy has no top-level `Makefile.in`; upstream 3.10 is the same sources |
| glslang, cereal for MoltenVK | `fa9c3deb`, `51cbda5f` | the exact revisions the drop's MoltenVK names |
| DXMT, DirectX-Headers | v0.81, `9df86f23` | not in the drop |

## Build rules worth knowing

- **x86_64 everywhere.** Every library linked into the engine is built
  x86_64 into `.build/stage`. `PKG_CONFIG_LIBDIR` points only there, so no
  arm64 Homebrew library can reach a link line. Wine is configured with
  `--host=x86_64-apple-darwin --build=x86_64-apple-darwin` so configure runs
  its probes under Rosetta instead of guessing, and with
  `--enable-archs=i386,x86_64` (new WoW64, no 32-bit Unix side). The audited
  result is [`wine-configure.md`](wine-configure.md).
- **MoltenVK is built from the source drop**, not taken from the Khronos
  prebuilt: CodeWeavers' copy enables `geometryShader`, which DXVK requires.
  `scripts/build-moltenvk.sh` compiles it with the Command Line Tools, no
  Xcode project.
- **llvm-mingw is not put on `PATH`.** Its plain `clang` targets Windows and
  breaks host links; the scripts link only the `*-w64-mingw32-*` drivers into
  `.build/pe-bin`.
- **Runtime lookups.** Wine `dlopen`s the Vulkan loader by bare name, and the
  loader only searches absolute system paths for the MoltenVK manifest, so
  `bin/engine-env.sh` sets `DYLD_LIBRARY_PATH` and `VK_DRIVER_FILES` from the
  artifact's own location.

## What `make verify-artifact` checks

Every Mach-O is x86_64 only and ad-hoc signed; every `otool -L` reference
resolves inside the tree or to a system framework; no path points at
Homebrew, `/usr/local` or a CrossOver install; no CrossOver product file or
D3DMetal is present; upstream licences are present; `MANIFEST.json` pins the
audited source SHA-256; and the whole tree is copied to a scratch directory
and run from there to prove it is relocatable.
