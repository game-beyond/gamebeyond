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

1. **Set the version.** Edit `VERSION`, commit. The artifact name, the
   manifest and the tag all follow it.

2. **Build** (host setup and details: [`building.md`](building.md)). DXVK and
   DXMT must be built before `build-wine`, which stages them into the artifact:

   ```sh
   make deps build-dxvk build-llvm15 build-dxmt configure-wine build-wine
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
