<p align="center">
  <img src="site/icon.png" alt="GameBeyond" width="128" height="128">
</p>

<h1 align="center">GameBeyond</h1>

<p align="center">
  Windows games on your Mac. Free and open source, for Apple silicon.<br>
  <a href="https://game-beyond.github.io/gamebeyond/">Website</a> ·
  <a href="https://github.com/game-beyond/gamebeyond/releases/latest">Download</a> ·
  <a href="INSTALL.md">Install guide</a> ·
  <a href="ADDING-GAMES.md">Adding games</a>
</p>

<p align="center">
  <img src="site/screenshot.png" alt="The GameBeyond window: Red Dead Redemption 2 ready to play, with the Rockstar and Steam launchers below" width="760">
</p>

GameBeyond plays Windows games on Apple silicon Macs. It installs a game
launcher (Steam, Rockstar, and others) or your own Windows installer or game
disc, and runs it through GameBeyondEngine, a Wine build made from open
source. Each game gets its own isolated Windows environment, so one game's
settings cannot break another.

**Status: beta.** It is built and tested by one person on one Mac. Expect rough
edges, and expect some games not to work.

## Download and install

Get the latest `GameBeyond-<version>.dmg` from
[Releases](https://github.com/game-beyond/gamebeyond/releases/latest), then:

- [INSTALL.md](INSTALL.md): first open (the beta is unsigned, so macOS asks
  you to click **Open Anyway** once), what the app downloads, adding Apple's
  D3DMetal, updating and removing.
- [ADDING-GAMES.md](ADDING-GAMES.md): adding a launcher or your own
  installer or disc, playing, moving a game to another disk, and what to do
  when a game goes wrong.

## Requirements

- A Mac with Apple silicon (M1 or newer)
- macOS 26 or newer
- Apple's Command Line Tools (free). The app offers to install them if they
  are missing.
- Rosetta 2, because Windows games are Intel code. If it is missing, install
  it with `softwareupdate --install-rosetta` in Terminal.
- About 3 GB for GameBeyond's own files after the first game, and about 2 GB
  for each launcher or game of your own on top of the games themselves. An
  environment is about 2.2 GB; on the Mac's own APFS disk much of it is shared
  with the engine copy, on another disk it is stored in full.

## What works

- **Steam**: used daily. Install Steam, sign in, install and play games from
  your library.
- **Rockstar Games Launcher and Red Dead Redemption 2**: works, with Apple's
  D3DMetal supplied by you (see below).
- **HDR** appears to work in Red Dead Redemption 2. DLSS (as Apple's MetalFX),
  ray tracing and frame generation are wired up through D3DMetal but untested.
- **Classic disc games**: add your own installer or disc image (`.iso`) with
  **Older game (Windows XP)** turned on, the **Classic (Windows XP)** profile.
  Need for Speed: Underground 2 installed from disc is the reference title.
- **Battle.net, Epic Games Store, GOG Galaxy, EA app, Ubisoft Connect**: can be
  installed, but are barely tested. Reports are welcome.

What will not work:

- Games with kernel-level anti-cheat (many competitive online shooters). Wine
  cannot run those drivers, and no setting changes that.
- Most recent DirectX 12 games without Apple's D3DMetal.

## Apple's D3DMetal, for DirectX 12 games

Most games from recent years use DirectX 12, which Apple's D3DMetal runs.
Apple's licence does not let GameBeyond include or download it, so you add
your own copy once; GameBeyond then uses it automatically.
[Step 3 of INSTALL.md](INSTALL.md#3-add-apples-d3dmetal) has the steps.

## Reporting problems

Open an [issue](https://github.com/game-beyond/gamebeyond/issues/new/choose)
with the game, the launcher, your Mac model and macOS version. A game
compatibility report, working or not, helps as much as a bug report.

## Where your games are stored

Everything GameBeyond creates lives in
`~/Library/Application Support/GameBeyond/`: one environment per game or
launcher under `Environments/`, the engine under `Engines/`, and your
D3DMetal copy under `D3DMetal/`. A game can be moved to another disk from the
app (right-click it, then **Move…**). Removing a game in the app deletes its
environment and everything installed in it, saves included.

---

# Building from source (for developers)

The repository holds two halves that change together: `bin/gamebeyond`, a Bash
command that does every Wine operation, and a native arm64 SwiftUI app in
`app/` that calls it. The engine itself is built in the separate
[gamebeyond-engine](https://github.com/game-beyond/gamebeyond-engine)
repository.

GameBeyondEngine is the only engine. It is APFS-cloned into every new
environment. An environment created by an older GameBeyond version is
recognised so it can be listed, stopped and removed; its own engine is never
run.

## Prerequisites

- Swift 6.2 with a macOS 26 SDK (the Command Line Tools are enough; Xcode is
  not needed)
- mingw-w64 (`x86_64-w64-mingw32-gcc`), to compile the launcher UI shims in
  `compat/`
- Rosetta 2
- A GameBeyondEngine artifact: the pinned release (`engine-fetch`), or one
  built locally in a sibling `../GameBeyondEngine` checkout

## Getting started

```sh
./bin/gamebeyond doctor    # what is present and what is missing
./bin/gamebeyond engine-fetch  # download and stage the pinned engine release
# or, with a local engine build:
./bin/gamebeyond engine-stage ../GameBeyondEngine/artifacts/gamebeyond-engine-1.0.0-beta.1
./bin/gamebeyond create    # build a fresh environment (Steam by default)
./bin/gamebeyond install   # install Steam inside it
./app/bin/install-app      # build the app and link it into /Applications
```

`app/bin/install-app` builds `app/build/GameBeyond.app`, links
`/Applications/GameBeyond.app` to it, and stages the engine artifact named by a
sibling `GameBeyondEngine` checkout's `VERSION` when one is built. `create`
refuses to make an environment while no engine is staged.

The built app carries the runtime in `Contents/Resources/runtime` (this
repository's `bin/`, `lib/` and `compat/`, plus the precompiled shims), so a
copied `GameBeyond.app` works on its own.

Before committing, run `./bin/check` (tests, shell syntax, rebuild). `./bin/dev`
rebuilds and relaunches the app.

## Documentation

[INSTALL.md](INSTALL.md) and [ADDING-GAMES.md](ADDING-GAMES.md) are the player
guides. `./bin/gamebeyond` with no arguments lists every command.

## Releases

The app and the engine are released separately, the engine first:

1. GameBeyondEngine publishes a GitHub release tagged `v<VERSION>` with the
   engine `.tar.xz`, its `.sha256` and the LGPL corresponding-source bundle
   (see the engine's
   [docs/releasing.md](https://github.com/game-beyond/gamebeyond-engine/blob/main/docs/releasing.md)).
2. `lib/engine-release.sh` here pins that version, its SHA-256 and its size.
   The app downloads and checks it on first run (`engine-fetch`); the engine
   is never inside the app.
3. `bin/release VERSION` builds `build/release/GameBeyond-VERSION.dmg` and its
   `.sha256`, and prints the `gh release create` to run. It never tags, pushes
   or publishes.

## Layout

- `bin/gamebeyond`: management command; source of truth for Wine operations
- `lib/`: the parts `bin/gamebeyond` sources (settings, launchers, renderers,
  graphics, D3DMetal, performance, disk locations)
- `app/`: the SwiftUI app (Swift package)
- `compat/`: Steam and Rockstar Social Club UI shims, and `steam.cfg`
- `profiles/`: per-game settings, recorded as games are tested (none yet)
- `tests/`: the test suite (`tests/run-tests.sh`)

Generated state lives outside the repository, in
`~/Library/Application Support/GameBeyond/` (see "Where your games are
stored"). Set `GAMEBEYOND_DATA` to put all of it elsewhere. Application Support
is used rather than `~/Documents` because macOS guards Documents (a permission
prompt for every new environment) and iCloud may sync or evict it, which
corrupts a Wine prefix.

## Commands

`./bin/gamebeyond` with no arguments prints the full usage. `GAMEBEYOND_ENV=ID`
selects which environment a command acts on; Steam is the default.

```sh
./bin/gamebeyond doctor              # check prerequisites (--json for the app)
./bin/gamebeyond create              # create and initialise the Steam environment
./bin/gamebeyond install             # install Steam inside it
./bin/gamebeyond clients             # list installable game clients
./bin/gamebeyond install-client epic # Epic, GOG, Battle.net, EA, Ubisoft, Rockstar
./bin/gamebeyond remove-client epic  # delete that client's environment
./bin/gamebeyond remove-env diablo-ii # delete any environment, including your own
./bin/gamebeyond environments        # id|name|running|icon|lastPlayed|playable per line
./bin/gamebeyond new-env "Diablo II" # an environment for your own installer
./bin/gamebeyond new-env NAME --profile winxp32 # Classic: 32-bit Windows XP
./bin/gamebeyond new-env "Diablo II" --in /Volumes/Games # kept on another disk
./bin/gamebeyond rename-env "Diablo 2" # change the name shown; the id stays
./bin/gamebeyond move-env /Volumes/Games # move its files; a link stays in place
./bin/gamebeyond run-installer PATH  # run any Windows installer, or an .iso
./bin/gamebeyond disc PATH           # remember/mount an image as CD/DVD drive D:
./bin/gamebeyond disc eject          # also mount, clear
./bin/gamebeyond program PATH        # what your own game launches: .exe, .bat, .cmd or .lnk
./bin/gamebeyond launch-arguments -windowed # arguments it starts with; none clears
./bin/gamebeyond launch              # start Steam
./bin/gamebeyond games               # list installed Steam games
./bin/gamebeyond play 620            # start a Steam game, launching Steam if needed
./bin/gamebeyond launch-options 620 -novid # options a Steam game starts with
./bin/gamebeyond play-title FOLDER   # start a Rockstar game through its launcher
./bin/gamebeyond stop                # stop the environment's games and Wine
./bin/gamebeyond status              # engine, install and process state
./bin/gamebeyond graphics dxvk       # auto, dxvk, dxmt or builtin
./bin/gamebeyond graphics dxvk --game 780310 # one Steam game on another renderer
./bin/gamebeyond renderers           # this environment's renderer options
./bin/gamebeyond renderer d3d11 dxvk # per-API renderer ("default" removes it)
./bin/gamebeyond d3dmetal on         # use your own D3DMetal copy
./bin/gamebeyond dlss on             # a game's DLSS as MetalFX (needs D3DMetal)
./bin/gamebeyond desktop 1920x1200   # resize the Wine desktop, or "off"
./bin/gamebeyond windows win7        # Windows version the environment reports
./bin/gamebeyond retina on           # draw at full Retina resolution
./bin/gamebeyond msync on            # Mach semaphore synchronisation
./bin/gamebeyond home-access off     # keep Windows out of your home folders
./bin/gamebeyond repair-ui           # reapply the Steam or Rockstar UI fix
./bin/gamebeyond component vcrun2005 # also vcrun2022, directx-legacy or corefonts
./bin/gamebeyond tool winecfg        # winecfg, controllers, taskmgr, etc.
./bin/gamebeyond logs                # recent wrapper logs
./bin/gamebeyond engine-fetch        # download, check and stage the pinned engine
./bin/gamebeyond engine-stage PATH   # stage a local engine build for new environments
```

Settings that change the prefix (renderer, graphics, Windows version, desktop
size and so on) need the environment stopped, and apply on the next launch.

`install` downloads Valve's Steam installer and opens it inside the
environment. Account login and Steam Guard stay interactive and are never
stored by GameBeyond.

## Game clients

`clients` lists the launchers GameBeyond can install; `install-client ID`
downloads that vendor's own installer at install time and runs it. Nothing is
redistributed. Each client gets its own environment at
`Environments/<id>.app`, so one client's renderer, redistributables and DLL
overrides cannot affect another's.

| id | client |
| --- | --- |
| `battlenet` | Battle.net |
| `ea` | EA app |
| `epic` | Epic Games Store |
| `gog` | GOG Galaxy |
| `rockstar` | Rockstar Games Launcher |
| `steam` | Steam |
| `ubisoft` | Ubisoft Connect |

Launcher repairs, which do not change the renderer games use:

- **Steam**: a compiled shim starts Valve's original helper (kept as
  `steamwebhelper_real.exe`) with `--disable-gpu --single-process`, and Steam
  runs inside a Wine virtual desktop so its login window cannot land
  off-screen.
- **Rockstar**: Social Club's Chromium build picks a broken GL route that
  leaves the sign-in window blank. GameBeyond disables that switch in the
  installed `libcef.dll` and starts the helper with an in-process ANGLE
  SwiftShader compositor. Original files are kept beside the repaired copies,
  and the repair is reapplied after a launcher update.
- **Battle.net**: starts the real client rather than the updater stub, with
  GPU acceleration off for its embedded browser.

Your own installers and disc images always get a new environment. A disc image
is remembered and mounted as drive `D:` before every launch; stopping ejects
it, and the next launch mounts it again.

## Graphics

The engine ships open-source renderers: DXVK and DXMT for Direct3D 9-11 (DXMT
has no Direct3D 9), vkd3d for Direct3D 12, and Wine's own WineD3D. Each
environment's options come from its own engine clone
(`bin/engine-renderer.sh`), never a hardcoded list. New environments start on
DXVK for Direct3D 9-11, which measured faster than WineD3D on every compared
case. Apple's D3DMetal is used only when the user supplies it.

## Compatibility profiles

New environments use the Modern profile, a 64-bit Windows 10.
`new-env NAME --profile winxp32`, the Classic (Windows XP) profile (the
**Older game (Windows XP)** switch in the app), makes a 32-bit-only Windows XP
environment instead, for older 32-bit Direct3D 9 games that crash in a 64-bit
one. A profile is fixed when the environment is created.

## CrossOver

CrossOver is not a dependency and nothing here drives it. The engine is built
from CodeWeavers' published LGPL Wine sources; no CrossOver product binaries
or data are used.

## Licence

MIT, see [LICENSE](LICENSE). The app bundle holds only this repository's
code. GameBeyondEngine is LGPL-2.1-or-later Wine plus libraries under their
own licences, each shipped with its licence text and its source published
with every engine release. Apple's D3DMetal, game launchers and games are
never shipped; they come from their makers under their terms.
