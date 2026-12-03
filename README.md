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

GameBeyond plays Windows games on Apple silicon Macs. Add Steam, the Rockstar
Games Launcher or your own installer or game disc, and press Play. Each game
or launcher gets its own Windows environment, so one cannot break another.
The app updates itself.

**Beta.** Made by one developer and tested on one Mac. Some games will not
work.

## Get it

1. Download the latest `.dmg` from
   [Releases](https://github.com/game-beyond/gamebeyond/releases/latest).
2. Follow [INSTALL.md](INSTALL.md) to install it.
3. Follow [ADDING-GAMES.md](ADDING-GAMES.md) to add and play a game.

You need a Mac with an Apple chip (M1 or newer), macOS 26 or newer, Apple's
Rosetta and, for many recent games, Apple's D3DMetal (both free; the app shows
where to get them), and about 1.2 GB for GameBeyond itself; each launcher or
game then takes little more than its own files.

## What works

| | |
| --- | --- |
| Steam | Works. Used daily. |
| Rockstar Games Launcher | Works. Red Dead Redemption 2 plays with Apple's D3DMetal. |
| Your own installers and discs | Works. Old games use the **Older game (Windows XP)** switch; Need for Speed: Underground 2 plays from its disc. |
| Battle.net, Epic, GOG, EA, Ubisoft | Install, but barely tested. |
| Online games with strict anti-cheat | Will not work. Valorant, Call of Duty and the like need real Windows. |

Many recent games use DirectX 12. GameBeyond runs it on its own, but Apple's
D3DMetal is the path we use for them, and the only one with ray tracing and
DLSS. It is
Apple's software under Apple's own licence, so GameBeyond does not include it
and you add your own copy once
([INSTALL.md, step 3](INSTALL.md#3-add-apples-d3dmetal)). In our tests, which
run outside any game ([tests/graphics-probes](tests/graphics-probes)):

| | With D3DMetal | Without |
| --- | --- | --- |
| DirectX 12 | Works | Works |
| Ray tracing | Works | No |
| Games' DLSS option, done by Apple's MetalFX | Works | No |
| Frame generation | Accepted; the picture is not checked | No |
| HDR | Accepted; the picture is not checked (seen working in Red Dead Redemption 2) | No |

Some games offer DLSS only on NVIDIA cards, so a game may still grey it out.

Found a game that works, or one that does not? Open an
[issue](https://github.com/game-beyond/gamebeyond/issues/new/choose); both
kinds of report help.

## How it works

- `app/` is a native SwiftUI app. It calls `bin/gamebeyond`, a Bash command
  that does every Wine operation (`lib/` holds its parts), with a Swift helper
  for graphics choices (`gamebeyond renderer-tool`). The app updates itself
  with [Sparkle](https://sparkle-project.org); every update is signed.
- [`engine/`](engine) is GameBeyondEngine, the Wine build that runs the
  games. It is built from open source in this repository, released on its own
  `engine-v*` tags and never inside the app: the app downloads the release
  pinned in `lib/engine-release.sh` and checks its SHA-256. After an app update
  that pins another engine, the app offers it; new games use it, existing ones
  keep theirs until updated from their settings (with Go Back and Keep), and
  engines nothing uses are removed when the new one downloads.
- `compat/` holds small fixes that make the Steam and Rockstar launchers'
  sign-in windows work under Wine.
- Everything the app creates lives in
  `~/Library/Application Support/GameBeyond/`, or wherever `GAMEBEYOND_DATA`
  points.

## Building from source

You need macOS 26 and Swift 6.2 (Apple's Command Line Tools are enough; Xcode
is not required), and mingw-w64 (`brew install mingw-w64`), which
`app/bin/build-app` uses for the launcher shims. Rosetta 2 is needed to run
games. The first build needs network: SwiftPM fetches Sparkle as a prebuilt
binary.

```sh
./bin/gamebeyond doctor         # what is present and what is missing
./bin/gamebeyond engine-fetch   # download, check and stage the pinned engine
./app/bin/install-app           # build the app and link it into /Applications
```

To use an engine built from [`engine/`](engine) instead, build it as
[engine/README.md](engine/README.md) says; `install-app` stages that build when
it finds it. `./bin/gamebeyond` with no arguments lists every command. `./bin/check` runs
the tests, a shell syntax check and a rebuild; run it before committing.
`bin/release VERSION` builds the release disk image and prints the command
that publishes it.

## Licence

MIT, see [LICENSE](LICENSE), except [`engine/`](engine), which is
LGPL-2.1-or-later, see [engine/LICENSE](engine/LICENSE): a file is under the
nearest LICENSE in its folder or above. The app bundle holds the app's code
and [Sparkle](https://sparkle-project.org), which updates the app (MIT; its
notice ships in the bundle as `runtime/LICENSE.sparkle`). GameBeyondEngine is
LGPL-2.1-or-later Wine plus libraries under their own licences, each shipped
with its licence text, with the source published beside every engine release.
Apple's D3DMetal, game launchers and games are never shipped; they come from
their makers under their terms.

GameBeyond is an independent project, not affiliated with or endorsed by
Apple, Valve, Rockstar Games or any other company named here.
