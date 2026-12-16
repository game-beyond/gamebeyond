# App integration

What a caller (GameBeyond) can rely on from a packaged engine, and what it has
to do in return. `make verify-artifact` enforces the layout and
`make renderer-gate` proves the renderer claims.

Paths are relative to `gamebeyond-engine-<VERSION>/`.

## Layout

| path | contents |
| --- | --- |
| `MANIFEST.json` | engine version, Wine version, the source drop (URL and SHA-256), component and renderer versions, licences |
| `bin/wine`, `bin/wineserver` | the engine: x86_64, ad-hoc signed, relocatable |
| `bin/engine-env.sh` | sourced before every `bin/wine` call; see below |
| `bin/engine-renderer.sh` | the supported way to select a renderer |
| `share/gamebeyond/renderers/renderers.json` | renderer capability descriptor |
| `share/gamebeyond/renderers/<id>/<arch>/*.dll` | a renderer's PE payload, with `SHA256SUMS` and `LICENSE` |
| `lib/wine/{i386,x86_64}-windows`, `lib/wine/x86_64-unix` | new-WoW64 module tree (no `i386-unix`) |
| `lib/`, `share/vulkan/icd.d/` | host libraries, the Vulkan loader and the MoltenVK driver |
| `licenses/` | verbatim licence of every shipped component |

## Launch environment

```sh
. "$ENGINE/bin/engine-env.sh"
export WINEPREFIX=…
export WINEDLLOVERRIDES="…${renderer_overrides:+;$renderer_overrides}"
unset WINEARCH                  # new WoW64 reads the prefix's own marker
"$ENGINE/bin/wine" …
```

`bin/engine-env.sh` sets `DYLD_LIBRARY_PATH`, `VK_DRIVER_FILES`,
`GST_PLUGIN_SYSTEM_PATH`, `CX_LIBVULKAN` and `CX_ACTIVE_GRAPHICS_BACKEND` from
the artifact's own location, and `WINEUSERNAME=gamebeyond`, so every prefix's
profile is `C:\users\gamebeyond`. It overrides nothing the caller already set.
Source it before every `bin/wine` call, not only the first.

Do not set `CX_ACTIVE_GRAPHICS_BACKEND` to the selected renderer. It is a gate,
not a renderer name: `CX_LIBVULKAN` is honoured only while it reads
`wined3d`, and any other value hides MoltenVK from DXVK and vkd3d. The
descriptor's `env_contract` says the same thing machine-readably.

## Renderers

Read `renderers.json`; do not hardcode the list. Each renderer has a `kind`
(`builtin` or `payload`) and per-API cells with `status` `supported` or
`unavailable`. Every unavailable cell has a `reason` written for a person.
Some supported cells carry `known_issues`, a caveat rather than a block.
`dll_overrides` names exactly the DLLs a payload cell installs.

| renderer | APIs | 32-bit | 64-bit |
| --- | --- | --- | --- |
| WineD3D (builtin, default for D3D9-11) | D3D9, D3D10, D3D11 | yes | yes |
| DXVK 1.10.3 (payload) | D3D9, D3D10, D3D11 | yes | yes |
| vkd3d 1.18 (builtin, default for D3D12) | D3D12 | no, none exists | yes |
| DXMT v0.81 (payload) | D3D10, D3D11 | yes | yes |

Select with the tool, which writes only inside the prefix:

```sh
bin/engine-renderer.sh list [--json]
bin/engine-renderer.sh install --api d3d11 --renderer dxvk --prefix "$WINEPREFIX"
bin/engine-renderer.sh status  --prefix "$WINEPREFIX" [--json]
bin/engine-renderer.sh remove  --prefix "$WINEPREFIX" [--api d3d11]
bin/engine-renderer.sh reset   --prefix "$WINEPREFIX"
```

The tool needs only what macOS ships: `jq`, `shasum`, `awk` and `/usr/bin/perl`
(for its lock and for fsync). It uses `/usr/bin/jq`, which macOS 15 and later
ship, and falls back to a `jq` on `PATH`; GameBeyond itself calls
`/usr/bin/jq`, so the app needs macOS 15. No Python.

`install`, `remove` and `reset` print on stdout indented notes, then
`WINEDLLOVERRIDES=<fragment>` for the API asked for (for `remove` without
`--api`, D3D11's default), then one `WINEDLLOVERRIDES_<api>=<fragment>` line
for every API whose selection the command changed, empty when that API is now
builtin. For example, with nothing selected before:

```
$ bin/engine-renderer.sh install --api d3d11 --renderer dxvk --prefix "$WINEPREFIX"
  d3d11 32-bit → dxvk: 3 DLLs into drive_c/windows/syswow64
  d3d11 64-bit → dxvk: 3 DLLs into drive_c/windows/system32
  d3d10 → dxvk as well: it shares DLLs with d3d11
WINEDLLOVERRIDES=d3d11,d3d10core,dxgi=n
WINEDLLOVERRIDES_d3d11=d3d11,d3d10core,dxgi=n
WINEDLLOVERRIDES_d3d10=d3d10,d3d10_1,d3d10core,d3d11,dxgi=n
```

Warnings and errors go to stderr. Join a fragment to the existing
`WINEDLLOVERRIDES` with `;`; without it Wine keeps loading its builtin. A
caller that remembers each API's fragment should take them from the
`WINEDLLOVERRIDES_<api>=` lines. `status --json` re-hashes installed files.

D3D10 and D3D11 share DLLs, so they are never on different renderers: a
change to one changes the other in the same step. Installing a renderer for
one also moves the other to it, and is refused, changing nothing, if that
renderer cannot serve the other while the other is selected. Selecting a
builtin renderer for one, or removing it, does the same to the other.

`install` backs up what it displaces and records a receipt in
`<prefix>/.gamebeyond-renderer.json`; `remove` restores it. The receipt is
`{"schema": 2, "entries": [...]}`; each entry has `renderer`, `api`, `bits`,
`kind` and `files`, and each file `bits`, `path` (relative to the prefix, so a
copied or moved prefix acts on its own files), `dll`, `sha256` and
`displaced`. Anything else (another schema, more than one JSON document, a
different shape) is refused by every command with a message naming `reset`.
`reset` puts every `*.dll.gbe-displaced` backup back over its DLL, deletes
every system DLL without a backup that is one of this engine's payloads,
removes the receipt and lists what it did; then choose the graphics setting
again. Callers read only `.entries[].api` and `.entries[].renderer`.

`install`, `remove` and `reset` take a lock in the prefix
(`.gamebeyond-renderer.lock`, a regular file), so two at once run one after
the other; a dead process never holds it, and `status` does not take it.
`install` and `remove` are all-or-nothing against failures and INT, TERM or
HUP: they exit non-zero, print no `WINEDLLOVERRIDES=` line and leave the
prefix as it was, previous selection included. New files are fsynced before
they are renamed into place (a plain fsync, not `F_FULLFSYNC`; the renames
themselves are not synced). A run killed outright (SIGKILL) or a power loss is
not undone: the prefix may be mixed, with `status` reporting the affected
APIs unverified, until the user chooses the graphics setting again. The next
`install`, `remove` or `reset` first puts back any DLL the killed run had moved
aside and deletes its temporary files, so no system DLL stays missing.

The tool also handles the two
things a caller tends to get wrong: under new WoW64, 64-bit modules go to
`system32` and 32-bit to `syswow64` (a 32-bit-only prefix uses `system32`),
and DXVK's D3D10 cell also needs `d3d11`, `d3d10core` and `dxgi`.

`make renderer-gate` runs every supported cell in a scratch prefix and
requires the probe's success code, Wine's own `native`/`builtin` load verdict
for each DLL, and the prefix back byte-for-byte after removal. It proves
device creation and shading, not that any particular game plays.

### User-supplied D3DMetal

Apple's D3DMetal cannot ship in the engine, but the engine can load a copy the
user supplies: the `redist/lib` folder of Apple's "Evaluation environment for
Windows games" (4.0 beta 3 and 4 tested). Nothing is installed into the prefix or
the engine; the launcher exports, for every process:

| variable | value |
| --- | --- |
| `GAMEBEYOND_DLLPATH_FIRST` | `<redist>/lib/wine`, searched for builtins before the engine's own `lib/wine` (`patches/wine-11.0-dllpath-first.patch`) |
| `CX_APPLEGPTK_LIBD3DSHARED_PATH` | `<redist>/lib/external/libd3dshared.dylib` |
| `CX_ACTIVE_GRAPHICS_BACKEND` | `d3dmetal` |
| `D3DM_SUPPORT_DXR` | `1` |
| `GAMEBEYOND_DLLPATH_FIRST_EXCLUDE` | optional: colon-separated program file names that keep the engine's builtins; programs they start still get D3DMetal |

The `d3dmetal` backend keeps `CX_LIBVULKAN`
(`patches/wine-11.0-libvulkan-metal-backend.patch`), so Vulkan-based
renderers still find MoltenVK. D3DMetal then serves Direct3D 10, 11 and 12 for
the whole prefix; remove payload renderers selected with
`engine-renderer.sh` first, or they override it.

## Command-line switches for named programs

Some launchers start an embedded Chromium themselves, so nothing can pass it
switches. `GAMEBEYOND_APPEND_SWITCHES` appends them whenever a Windows
process starts a program of that file name (any case):

```sh
export GAMEBEYOND_APPEND_SWITCHES='UplayWebCore.exe=--use-gl=swiftshader;EADesktop.exe=--in-process-gpu'
```

Entries are separated by `;`, the name from its switches by the first `=`.
It applies to every start of the program, the one `bin/wine` starts included
(`patches/wine-11.0-append-switches.patch`).

## What the app owns

- Persisting the renderer choice per prefix and re-applying it after an engine
  upgrade.
- Prefix profiles (for example the 32-bit Windows XP prefix that
  `scripts/create-prefix.sh --profile winxp32` creates).
- `dxvk.conf` content; DXVK reads `DXVK_CONFIG_FILE`, which the engine does
  not set.
