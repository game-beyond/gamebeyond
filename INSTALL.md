# Installing GameBeyond

This takes about ten minutes, mostly downloading. After that,
[ADDING-GAMES.md](ADDING-GAMES.md) shows how to add and play games.

## What you need

- A Mac with an Apple chip (M1 or newer). Intel Macs are not supported.
- macOS 26 or newer.
- About 1.2 GB free, plus room for your games. Games can live on an external
  drive.
- Apple's Rosetta and D3DMetal. Both are free; steps 2 and 3 get them.
- Your own game accounts or discs. GameBeyond contains no games.

You do not need Homebrew, Python or Terminal.

## 1. Download and open

1. Download `GameBeyond-<version>.dmg` from
   [Releases](https://github.com/game-beyond/gamebeyond/releases/latest).
2. Open it and drag **GameBeyond** into **Applications**.
3. Open GameBeyond. macOS refuses the first time, because this beta is not
   signed with an Apple developer certificate.
4. Open **System Settings › Privacy & Security**, scroll down to the message
   about GameBeyond and click **Open Anyway**. It asks for your login
   password. The button shows for about an hour after the first try, and you
   only need it once.

## 2. Let it fetch what it needs

Home shows a row for anything missing:

- **Windows engine**: click **Download**. This is the Wine build that runs
  Windows programs. One copy serves every game.
- **Rosetta**: click **Install**. It lets an Apple chip run Windows games,
  which are Intel programs. Most Macs already have it.

## 3. Add Apple's D3DMetal

D3DMetal is Apple's graphics layer for Windows games
([what it does](README.md#what-works)). It is Apple's software under Apple's
licence, so you download your own copy once:

1. On Home, under **Settings**, find **Apple's D3DMetal** and click **Get
   from Apple**. Sign in with a free Apple account, and the download starts:
   the Game Porting Toolkit's **Evaluation environment for Windows games**.
2. Back in GameBeyond, click **Add…** and choose the disk image or folder you
   downloaded.

Games you add from then on use D3DMetal. For a game added earlier, choose
**Apple D3DMetal** in its **Graphics** setting.

Next: [add a game](ADDING-GAMES.md).

## Updating

GameBeyond checks for updates once a day and installs them when you quit. To
check now, choose **Check for Updates…** in the GameBeyond menu, or replace the app with a newer `.dmg` from
[Releases](https://github.com/game-beyond/gamebeyond/releases/latest). Your
games, saves and settings are kept.

When an update brings a new Windows engine, Home offers to download it. New
games use it; your existing games keep theirs until you update them
([details](ADDING-GAMES.md#the-windows-engine)).

## Removing

1. Connect any disk you moved games to. A game on a disk that is not
   connected is kept, and GameBeyond tells you which.
2. On Home, under **Settings**, click **Remove Everything…**. This deletes
   all your games, their saves, the engine, downloads and your D3DMetal copy,
   along with GameBeyond's settings.
3. Move GameBeyond from Applications to the Trash.

If GameBeyond will not open, delete
`~/Library/Application Support/GameBeyond` instead, plus any game folders you
moved to another disk.

## If something goes wrong

- **"GameBeyond can't be opened"**: see step 1.4, **Open Anyway**.
- **D3DMetal will not add**: choose the disk image exactly as Apple gave it
  to you, or the folder it opens to.
- **Anything else**: open an
  [issue](https://github.com/game-beyond/gamebeyond/issues/new/choose) with
  your Mac model and macOS version.

For problems with a game, see
[ADDING-GAMES.md](ADDING-GAMES.md#if-a-game-goes-wrong).
