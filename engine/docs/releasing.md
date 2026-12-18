# Releasing the engine

How to cut a GameBeyond Engine release. The version is the tracked `VERSION`
file; the tag is `engine-v<VERSION>`, in the GameBeyond repository whose
`engine/` folder this is.

## What a release is

Two assets plus their checksums, always published together (the LGPL requires
the source to be offered on the same terms and through the same channel as the
binary):

| asset | contents |
| --- | --- |
| `gamebeyond-engine-<VERSION>.tar.xz` | the engine; unpacks to one directory, `gamebeyond-engine-<VERSION>/` (`bin/`, `lib/`, `licenses/`, `share/`, `MANIFEST.json`) |
| `gamebeyond-engine-<VERSION>.tar.xz.sha256` | `shasum -a 256` line: `<hex>  gamebeyond-engine-<VERSION>.tar.xz` |
| `gamebeyond-engine-<VERSION>-corresponding-source.tar.xz` | `SOURCES.md`, `THIRD-PARTY-LICENSES`, `upstream/` (every pinned source tarball), `our-source/` (`git archive` of `engine/` at the commit that built it) |
| `gamebeyond-engine-<VERSION>-corresponding-source.tar.xz.sha256` | same format |

GitHub release assets must each be under 2 GB; xz brings the 1.1 GB tree well
under that.

## Steps

0. **Check every component upstream.** For each row, look up the latest
   release where the table says, and either update its pin or record
   "checked, staying on <pin> because <reason>" in the last-check list below,
   which each release replaces. Pins live in `checksums/deps.json` (`downloads`,
   `from_source_drop`) and `checksums/manifest.json` (the CrossOver drop).

   | component | pinned | where to look |
   | --- | --- | --- |
   | CrossOver source drop | 26.3.0 | media.codeweavers.com/pub/crossover/source/ |
   | Wine (in the drop) | 11.0 | gitlab.winehq.org/wine/wine tags |
   | MoltenVK (in the drop) | 1.2.10 + CrossOver changes | github.com/KhronosGroup/MoltenVK releases; CrossOver adds geometry shader emulation, transform feedback and the features DXVK needs, so compare those too |
   | SPIRV-Cross (in MoltenVK) | d52dc12 | github.com/KhronosGroup/SPIRV-Cross commits; check our patch is merged in the revision a new MoltenVK pins |
   | DXVK (in the drop) | 1.10.3 | github.com/doitsujin/dxvk releases; 2.x needs Vulkan 1.3 features MoltenVK must report |
   | vkd3d (in the drop) | 1.18 | gitlab.winehq.org/wine/vkd3d tags |
   | GStreamer (in the drop) | 1.24.4 | gstreamer.freedesktop.org/releases |
   | GLib (in the drop) | 2.78.0 | download.gnome.org/sources/glib |
   | GnuTLS (in the drop) | 3.8.3 | gnutls.org |
   | FreeType (in the drop) | 2.13.x | download.savannah.gnu.org/releases/freetype |
   | GMP (in the drop) | 6.3.0 | gmplib.org |
   | DXMT | v0.81 | github.com/3Shain/dxmt releases (with its LLVM 15.0.7 and DirectX headers pins) |
   | Vulkan headers and loader | vulkan-sdk-1.4.357.0 | github.com/KhronosGroup/Vulkan-Loader tags |
   | SDL2 | 2.32.10 | github.com/libsdl-org/SDL releases (2.x line) |
   | libusb | 1.0.28 | github.com/libusb/libusb releases |
   | nettle | 3.10 | ftp.gnu.org/gnu/nettle |
   | libffi | 3.4.8 | github.com/libffi/libffi releases |
   | PCRE2 | 10.42 | github.com/PCRE2Project/pcre2 releases |
   | proxy-libintl, gvdb | 0.4, 0854af0 | github.com/frida/proxy-libintl tags, gitlab.gnome.org/GNOME/gvdb |
   | MoltenVK's glslang and cereal | per the drop's `ExternalRevisions` | follow whatever MoltenVK version is pinned |
   | build-only: llvm-mingw, glslangValidator | 20260826, 11.7.0 | github.com/mstorsjo/llvm-mingw releases, github.com/KhronosGroup/glslang releases |

   Last check, for 1.0.0-beta.5 (2026-12-18). This release fixes one bug, so
   everything not current stays until an update gets its own rebuild and test
   pass; GnuTLS (security fixes) comes first next time.

   * CrossOver drop: checked, newest unknown (the listing refuses access), staying on 26.3.0, the audited drop Wine and the drop components come from.
   * Wine: 11.0 is the latest stable (12.0 is at rc2).
   * MoltenVK: checked 1.4.2, staying on 1.2.10 with our patches because 1.4.2 lacks CrossOver's geometry shader emulation, transform feedback and forced features: DXVK 1.10.3 cannot create a device on it, and its SPIRV-Cross predates the aliased-sampler fix.
   * SPIRV-Cross: staying on d52dc12 with our patch; it follows MoltenVK.
   * DXVK: checked 3.2.1, staying on 1.10.3 because 2.x and later need Vulkan 1.3 features MoltenVK 1.2.10 does not report.
   * vkd3d: checked 2.2, staying on 1.18, Wine 11.0's own; a move needs a D3D12 test pass.
   * GStreamer 1.28.10, GLib 2.90.2, GnuTLS 3.8.14, FreeType 2.15.0: checked, staying on the drop's 1.24.4, 2.78.0, 3.8.3, 2.13.x, which Wine 11.0 was built and tested against.
   * GMP 6.3.0, DXMT v0.81, SDL 2.32.10 (latest 2.x): current.
   * Vulkan headers and loader 1.4.370.0, libusb 1.0.30, libffi 3.8.3, PCRE2 10.50, proxy-libintl 0.5, gvdb main: checked, staying; nothing in this fix needs them.
   * nettle 4.0: checked, staying on 3.10 because GnuTLS 3.8 builds against the 3.x API.
   * llvm-mingw 20261215, glslang 16.7.0: checked, staying; build-only, and a new compiler changes every PE byte for no fix.
   * LLVM 15.0.7: pinned by DXMT v0.81.

1. **Set the version.** Edit `VERSION`, commit. The artifact name, the
   manifest and the tag all follow it.

2. **Build** (host setup and details: [`building.md`](building.md)). DXVK and
   DXMT must be built before the `build-wine` that stages them into the
   artifact, and DXMT links against the built Wine tree, so a fresh `.build`
   needs Wine twice (the second pass only restages):

   ```sh
   make deps build-dxvk build-llvm15 configure-wine build-wine build-dxmt build-wine
   ```

   `build-wine` packages the tree it just built from the working copy, so
   commit everything before building. `package.sh` archives `HEAD` as the
   source of record and warns if the working tree is dirty.

3. **Verify** the artifact and the repository:

   ```sh
   make verify-artifact     # linkage, signatures, contamination, relocation
   make test                # static self-test, no prefix, no window
   make smoke-test          # optional: boots a scratch prefix, opens a window
   ```

   With more than one tree under `artifacts/`, the scripts that take no
   argument use the one named by `VERSION` (`scripts/lib/pick-artifact.sh`),
   and stop if `VERSION` names none of them.

4. **Package and check the source bundle:**

   ```sh
   A=artifacts/gamebeyond-engine-$(cat VERSION)
   ./scripts/package.sh "$A" --verify-only   # every pinned hash, writes nothing
   ./scripts/package.sh "$A"                 # writes .build/dist/
   ```

   This takes a few minutes (xz of 1.1 GB) and refuses to write anything if a
   contamination or signature check fails.

5. **Check the checksums and the layout:**

   ```sh
   cd .build/dist
   shasum -a 256 -c *.sha256
   tar -tJf gamebeyond-engine-$(cat ../../VERSION).tar.xz | cut -d/ -f1 | sort -u
   ```

   The last line must print exactly `gamebeyond-engine-<VERSION>`.

6. **Tag and publish** (from `engine/`):

   ```sh
   V=$(cat VERSION)
   git tag "engine-v$V" && git push origin "engine-v$V"
   gh release create "engine-v$V" --prerelease --latest=false --title "GameBeyond Engine $V" \
     --notes "Wine 11.0 runtime for GameBeyond. Source: the corresponding-source asset." \
     .build/dist/gamebeyond-engine-$V.tar.xz \
     .build/dist/gamebeyond-engine-$V.tar.xz.sha256 \
     .build/dist/gamebeyond-engine-$V-corresponding-source.tar.xz \
     .build/dist/gamebeyond-engine-$V-corresponding-source.tar.xz.sha256
   ```

   `--latest=false` keeps the app release as the latest on the releases page.
   Drop `--prerelease` for a non-beta version. Tag the commit `package.sh`
   recorded in `our-source/`, so the tag and the source bundle agree.

## Signing

Every Mach-O is ad-hoc signed (`codesign -s -`, no Team ID, no hardened
runtime). That runs without Gatekeeper prompts as long as the downloaded
archive carries no `com.apple.quarantine` attribute: a non-sandboxed app that
downloads with `URLSession` or `curl` and unpacks with `tar` does not set one.
A browser download does, and macOS then blocks every binary in the tree;
`xattr -dr com.apple.quarantine <dir>` clears it.

Developer ID signing and notarisation are not done yet. They would need:

* a Developer ID Application certificate (paid Apple Developer account);
* re-signing every Mach-O with it, with the hardened runtime and the
  entitlements Wine needs: `com.apple.security.cs.allow-jit`,
  `allow-unsigned-executable-memory`, `disable-library-validation` and
  `allow-dyld-environment-variables` (`bin/engine-env.sh` sets
  `DYLD_LIBRARY_PATH`, which the hardened runtime otherwise strips);
* submitting a `.zip`, `.dmg` or `.pkg` (notarytool does not take `.tar.xz`)
  with `xcrun notarytool submit … --wait`. Loose Mach-O files and zips cannot
  be stapled, so a notarised tarball relies on Gatekeeper's online check.
