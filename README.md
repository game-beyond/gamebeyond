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
3 GB for the first game's Windows files and about 2 GB for each launcher or
game of your own after that, plus the games themselves.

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
([INSTALL.md, step 3](INSTALL.md#3-add-apples-d3dmetal)). DLSS (as Apple's
MetalFX), ray tracing and frame generation are switched on through it but
have not been tried in a game yet.

Found a game that works, or one that does not? Open an
[issue](https://github.com/game-beyond/gamebeyond/issues/new/choose); both
kinds of report help.

## Tip the developer

GameBeyond is free and stays free. If it gave you a good evening, you can
[sponsor its developer](https://github.com/sponsors/Gyvastis). A tip supports
the time spent on GameBeyond's own open-source code; it buys nothing, and
comes with no support or feature promises.

## How it works

- `app/` is a native SwiftUI app. It calls `bin/gamebeyond`, a Bash command
  that does every Wine operation (`lib/` holds its parts).
- [GameBeyondEngine](https://github.com/game-beyond/gamebeyond-engine) is the
  Wine build that runs the games. It is built from open source in its own
  repository and is never inside the app: the app downloads the release
  pinned in `lib/engine-release.sh` on first run and checks its SHA-256.
- `compat/` holds small fixes that make the Steam and Rockstar launchers'
  sign-in windows work under Wine.
- Everything the app creates lives in
  `~/Library/Application Support/GameBeyond/`, or wherever `GAMEBEYOND_DATA`
  points.

## Building from source

You need Swift 6.2 with a macOS 26 SDK (Apple's Command Line Tools are
enough), mingw-w64 (`x86_64-w64-mingw32-gcc`) and Rosetta 2.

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

MIT, see [LICENSE](LICENSE). The app bundle holds only this repository's
code. GameBeyondEngine is LGPL-2.1-or-later Wine plus libraries under their
own licences, each shipped with its licence text, with the source published
beside every engine release. Apple's D3DMetal, game launchers and games are
never shipped; they come from their makers under their terms.

GameBeyond is an independent project, not affiliated with or endorsed by
Apple, Valve, Rockstar Games or any other company named here.
