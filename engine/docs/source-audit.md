# Source audit: CrossOver 26.3.0 source drop

What the engine is built from, what CodeWeavers changed in Wine, what the drop
leaves out, and what that means for distribution. Claims are either cited or
reproducible against the extracted tree at `sources/crossover-26.3.0/`.

## 1. Acquisition and integrity

| field | value |
| --- | --- |
| URL | `https://media.codeweavers.com/pub/crossover/source/crossover-sources-26.3.0.tar.gz` |
| size | 149 054 023 bytes, 50 394 entries, 832 MB extracted |
| `last-modified` | Tue, 21 Jul 2026 14:56:58 GMT |
| SHA-256 | `ac99c8ca4b3848f3e81784135f023df266b61c2345726ea55a50b3e030dd6872` |

Recorded in `checksums/manifest.json` and checked by `make verify-source`.

CodeWeavers publishes no signature or checksum next to this tarball.
Authenticity rests on TLS to `media.codeweavers.com` and on the pinned
SHA-256. A re-download that does not match is rejected.

## 2. Archive contents

One top-level `sources/` directory (extracted with `--strip-components=1`)
holding 16 component trees and nothing else: no README, licence, build script,
patch series or configure record.

| component | version | evidence |
| --- | --- | --- |
| wine | 11.0 | `wine/VERSION` |
| vkd3d | 1.18 | `vkd3d/configure.ac:2` |
| dxvk | 1.10.3 | `dxvk/RELEASE` |
| moltenvk | 1.2.10 | `moltenvk/MoltenVK/include/MoltenVK/mvk_private_api.h` |
| gstreamer | 1.24.4 | `gstreamer/meson.build:2` |
| glib | 2.78.0 | `glib/meson.build:2` |
| gnutls | 3.8.3 (with gmp, nettle) | `gnutls/gnutls/configure.ac:24` |
| freetype | 2.13.x | `freetype/include/freetype/freetype.h` |
| cabextract, busybox, ghostscript, po4a, pyxdg, htmltextview, makedep, android | | not engine inputs |

DXVK 1.10.3 is years behind upstream 2.x, which needs Vulkan 1.3 features
MoltenVK does not expose. CrossOver ships the same generation.

## 3. What CodeWeavers changed in Wine

Compared against upstream `wine-11.0.tar.xz` (SHA-256
`c07a6857933c1fc60dff5448d79f39c92481c1e9db5aa628db9d0358446e0701`): 204
files modified, 17 added, none removed (about +15 900 / -900 lines). The tree
is complete; `wine/libs/` carries all bundled PE dependencies and `wine/tools/`
is intact.

Added files:

| file(s) | purpose |
| --- | --- |
| `server/msync.{c,h}`, `dlls/ntdll/unix/msync.{c,h}` | Mach-semaphore sync backend for macOS |
| `dlls/winemac.drv/d3dmetal.c`, `d3dmetal_objc.{h,m}` | hook shim that Apple's D3DMetal (and DXMT) binds against; not D3DMetal itself |
| `dlls/winemac.drv/cocoa_icon_utils.{h,m}`, `opengl_bcdec.h` | icon extraction; BC texture decode |
| `dlls/winecoreaudio.drv/authorization.m`, `coreaudio_cocoa.h` | microphone permission prompt |
| `dlls/winebus.sys/bus_xbox360.c` | Xbox 360 controller backend |
| `programs/winemenubuilder/cxmenu.{c,h}` | CrossOver menu integration |
| `dlls/actxprxy/actxprxy_mshtml.idl`, `include/ctffunc.idl` | IDL backports |

Some changes carry a `CrossOver Hack <bug-id>` marker; most do not, so the diff
is the authoritative record.

What this repository changes back is in `patches/`, applied by
`scripts/lib/apply-wine-patches.sh` to a git-ignored copy. Two patches remove
product identity: `wine-11.0-drop-hardcoded-username.patch` (hack 12735, which
forced the Windows user name to `crossover`) and
`wine-11.0-gamebeyond-html-identity.patch` (the "CrossOver HTML engine"
label). Neither changes provenance: this drop is still what the engine is
built from, and `MANIFEST.json` says so.

## 4. What the drop does not contain

CrossOver 26.3 as a product ships more than the source drop. For comparison,
its renderer payloads (versions as reported by the installed payloads):

| slot | version | covers |
| --- | --- | --- |
| d3dmetal | `D3DMetal.framework` 3.0 | 64-bit D3D11/12; Apple-proprietary |
| dxmt | `v0.74` | D3D10/11, both bitnesses; MIT, not in the drop |
| dxvk | 1.10.x | D3D9-11, both bitnesses; in the drop |

This repository pins DXMT at `v0.81` and fetches it from upstream. From v0.81
DXMT is LGPL-2.1-or-later; releases up to v0.80 were MIT.

Not redistributable, and never shipped or copied by this project:

- Apple's `D3DMetal.framework` and `libd3dshared.dylib` (Game Porting
  Toolkit). The drop contains only the `d3dmetal.c` shim.
- CodeWeavers' product code: the `cx*` tools, bottle templates and management,
  the application-compatibility data, `CrossOver.conf`, the GUI.

Free software the product ships but the drop omits (DXMT, LGPL-2.1-or-later
from v0.81 and MIT before; the rest permissively licensed): DXMT, SDL2, FAudio, libffi, PCRE2, libxml2/libxslt, Little CMS,
LLVM, and the prebuilt wine-gecko and wine-mono runtimes. Where the engine
needs one, it is pinned and fetched from upstream (`checksums/deps.json`).

## 5. Buildability gaps

Found by building. None is a licence problem.

| component | gap | what the build does |
| --- | --- | --- |
| `gnutls/nettle` | no top-level `Makefile.in` | builds upstream GNU nettle 3.10; a recursive diff shows no file with differing content, upstream only adds generated files |
| `freetype/subprojects/dlg` | empty submodule; the autotools build fails | builds FreeType with meson, which needs dlg only for debug logging |
| `glib/subprojects/gvdb` | empty submodule | supplies the exact commit `gvdb.wrap` names, as a pinned tarball |
| `moltenvk` | glslang and cereal are cloned at build time, not shipped | fetches the exact revisions `MoltenVK/ExternalRevisions/` names, pinned |
| `vkd3d` (standalone) | `--without-metal` aborts configure | lets the probe run and asserts Metal stayed disabled |

The standalone `vkd3d/` tree and Wine's bundled `wine/libs/vkd3d/` both say
1.18 but are different snapshots. The engine ships Wine's bundled copy.

## 6. Distribution obligations

The drop carries the source for every copyleft component CrossOver lists
(Wine, vkd3d, GnuTLS, GStreamer, GLib, GMP, nettle, cabextract, Ghostscript,
po4a, busybox and others); the components it omits are all permissive.

What binds this project when it distributes the engine:

1. **LGPL components** (Wine, vkd3d, GnuTLS, GStreamer, GLib, GMP, nettle):
   offer the corresponding source, including our modifications, on the same
   terms and through the same channel as the binary. Every release does this
   with its `-corresponding-source.tar.xz` asset.
2. **GPL programs** (cabextract, Ghostscript, po4a, busybox) are not shipped.
   None is needed by the engine, and shipping one would add its own source
   obligation. They stay in the git-ignored `sources/` tree only.
3. **Licence files** are kept verbatim: `sources/` must never be pruned of
   them, and every artifact carries them in `licenses/`.
4. **No CrossOver product file and no D3DMetal** may be tracked or shipped.
   `make test`, `make verify-artifact` and `make package` enforce this.

This is not legal advice.
