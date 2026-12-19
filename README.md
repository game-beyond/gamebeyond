<p align="center">
  <img src="site/icon.png" alt="GameBeyond" width="128" height="128">
</p>

<h1 align="center">GameBeyond</h1>

<p align="center">
  Windows games on your Mac. Free and open source, for Apple silicon.<br>
  <a href="https://game-beyond.github.io/">Website</a> ·
  <a href="https://github.com/game-beyond/gamebeyond/releases/latest">Download</a> ·
  <a href="INSTALL.md">Install guide</a> ·
  <a href="ADDING-GAMES.md">Adding games</a>
</p>

<p align="center">
  <img src="site/screenshot.png" alt="The GameBeyond window: Red Dead Redemption 2 ready to play, with the Rockstar and Steam launchers below" width="760">
</p>

GameBeyond runs Windows games on Apple silicon Macs. Add Steam, the Rockstar
Games Launcher or your own installer or disc, then press Play. Each game gets
its own Windows setup, so one cannot break another.

**Beta.** Made by one person and tested on one Mac. Some games will not work.

## Get it

You need an M1 Mac or newer with macOS 26 or newer, about 1.2 GB of space,
and Apple's Rosetta and D3DMetal. Both are free; the app's first-run steps get
them.

1. Download the `.dmg` from
   [Releases](https://github.com/game-beyond/gamebeyond/releases/latest).
2. Install it: [INSTALL.md](INSTALL.md).
3. Add a game: [ADDING-GAMES.md](ADDING-GAMES.md).

## What's new in beta 11

- Settings has its own page in the sidebar, beside Home and Add a Game,
  instead of sitting at the bottom of Home.
- Sidebar rows have one shape in every state: icon, name, one line of status
  and one control at the end (progress, Stop, or the options menu).

In beta 10:

- Launchers and tools written in .NET (WPF) open again: they stopped with
  "Invalid URI: The format of the URI could not be determined" as soon as
  they drew text. Windows programs now see the Mac's fonts as drive F:.

In beta 9:

- Direct3D 9 games on DXVK no longer flicker: objects could turn black, white
  or vanish for a single frame (seen in Dishonored). Needs the new engine:
  update it when offered.

In beta 8:

- Microsoft's DirectX setup, which many installers run at the end, no longer
  stops with "An internal system error occurred". Needs the new engine:
  update it when offered.
- A game installed by a repack no longer lands among GameBeyond's links to
  the installer's files, and a failed install says what happened and lets you
  choose the game's program.
- Windows programs get the same environment however GameBeyond was opened.
- A game added by name finds its cover when the store adds a subtitle.

In beta 7:

- Adding a game takes a couple of seconds, on another disk too. It took
  minutes there. The first one after an engine update still prepares a base.

In beta 6:

- An installer of your own can no longer delete your files on the Mac. One
  that cleaned up after a failed install deleted the download it was started
  from. Update the engine of each game or launcher when offered.
- Repack installers that stopped at 0.5% with the fans on now install.

In beta 5:

- A Steam game you uninstalled while it was set to DXVK or DXMT no longer
  affects your other Steam games. Restart Steam after updating.

In beta 4:

- The EA app can be added, and shows its sign-in window. EA games on Steam,
  which start through it, get the same fix.

In beta 3:

- A fix for older 32-bit games that crawled because of one outdated file.
  Batman: Arkham Asylum went from about 1 to 42 frames per second in its menu.
- Tomb Raider (2013) runs at a steady 60 frames per second without
  changing any setting.
- A game's card has a … button for its graphics and launch options.
- A new Windows engine. The app offers it for the games you already have, and
  you can go back.

Full notes are on [Releases](https://github.com/game-beyond/gamebeyond/releases).

## What works

| | |
| --- | --- |
| Steam | Works. Used daily. |
| Rockstar Games Launcher | Works. Red Dead Redemption 2 plays with Apple's D3DMetal. |
| Your own installers and discs | Works. Need for Speed: Underground 2 plays from its disc with the **Older game (Windows XP)** switch. |
| Battle.net, Epic, GOG | Install and sign in. Few games tried in them. |
| EA app | New. Mass Effect Legendary Edition starts through it from Steam. Other games not tried yet. |
| Ubisoft Connect | Not yet: its window stays blank. |
| Online games with strict anti-cheat | Will not work. Valorant, Call of Duty and the like need real Windows. |

GameBeyond uses Apple's D3DMetal by default for the most demanding games, and
it is the only path with ray tracing and DLSS. Older games use DXVK or DXMT,
which come with GameBeyond. You add D3DMetal yourself
([INSTALL.md, step 3](INSTALL.md#3-add-apples-d3dmetal)). Our
[graphics tests](tests/graphics-probes) run outside any game:

| | With D3DMetal | Without |
| --- | --- | --- |
| DirectX 12 | Works | Our test runs; most games need D3DMetal |
| Ray tracing | Works | No |
| Games' DLSS option, done by Apple's MetalFX | Works | No |
| Frame generation | Accepted; the picture is not checked | No |
| HDR | Accepted; the picture is not checked (seen working in Red Dead Redemption 2) | No |

Some games offer DLSS only on NVIDIA cards, so a game may still grey it out.

Tried a game? [Open an issue](https://github.com/game-beyond/gamebeyond/issues/new/choose)
whether it worked or not. Both help.

## Building from source

You need macOS 26, Swift 6.2 (Command Line Tools are enough) and mingw-w64
(`brew install mingw-w64`). The first build needs the network.

```sh
./bin/gamebeyond doctor         # what is present and what is missing
./bin/gamebeyond engine-fetch   # download the engine
./app/bin/install-app           # build the app and link it into /Applications
```

To build the engine yourself, see [engine/README.md](engine/README.md).
`./bin/gamebeyond` with no arguments lists every command. Run `./bin/check`
before committing.

## Licence

MIT, see [LICENSE](LICENSE), except [`engine/`](engine), which is
LGPL-2.1-or-later, see [engine/LICENSE](engine/LICENSE). Each file is under
the nearest LICENSE above it. The app includes
[Sparkle](https://sparkle-project.org) (MIT). The engine is Wine plus
libraries under their own licences; each release ships their licence texts
and its source. Apple's D3DMetal, launchers and games are never included; they
come from their makers under their terms.

GameBeyond is an independent project, not affiliated with or endorsed by
Apple, Valve, Rockstar Games or any other company named here.
