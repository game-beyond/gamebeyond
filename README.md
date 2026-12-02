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
gets its own separate Windows, so one cannot break another.

**Beta.** Made by one developer and tested on one Mac. Some games will not
work.

## Get it

1. Download the latest `.dmg` from
   [Releases](https://github.com/game-beyond/gamebeyond/releases/latest).
2. Follow [INSTALL.md](INSTALL.md) to install it.
3. Follow [ADDING-GAMES.md](ADDING-GAMES.md) to add and play a game.

You need a Mac with an Apple chip (M1 or newer), macOS 26 or newer, about
1.2 GB for GameBeyond itself; each launcher or game then takes little more than
its own files.

## What works

| | |
| --- | --- |
| Steam | Works. Used daily. |
| Rockstar Games Launcher | Works. Red Dead Redemption 2 plays with Apple's D3DMetal; HDR looks right. |
| Your own installers and discs | Works. Old games use the **Older game (Windows XP)** switch; Need for Speed: Underground 2 plays from its disc. |
| Battle.net, Epic, GOG, EA, Ubisoft | Install, but barely tested. |
| Online games with strict anti-cheat | Will not work. Valorant, Call of Duty and the like need real Windows. |

Many games from recent years use DirectX 12 and need Apple's D3DMetal. It is
Apple's software under Apple's own licence, so GameBeyond does not include it
and you add your own copy once
([INSTALL.md, step 3](INSTALL.md#3-add-apples-d3dmetal)). Through it, ray tracing and DLSS (as Apple's MetalFX) work in our tests, HDR
is accepted by the system and looks right in Red Dead Redemption 2, and frame
generation produces in-between frames but is unchecked in a game. The tests
run outside any game: see [tests/graphics-probes](tests/graphics-probes).

Found a game that works, or one that does not? Open an
[issue](https://github.com/game-beyond/gamebeyond/issues/new/choose); both
kinds of report help.

## How it works

- `app/` is a native SwiftUI app. It calls `bin/gamebeyond`, a Bash command
  that does every Wine operation (`lib/` holds its parts).
- [`engine/`](engine) is GameBeyondEngine, the Wine build that runs the
  games. It is built from open source, released on its own `engine-v*` tags
  and never inside the app: the app downloads the release
  pinned in `lib/engine-release.sh` on first run and checks its SHA-256.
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

`./bin/gamebeyond` with no arguments lists every command. `./bin/check` runs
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
