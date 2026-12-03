# Installing GameBeyond

A step-by-step guide to installing the app. It takes about ten minutes, most
of it downloads. Once it is installed, [ADDING-GAMES.md](ADDING-GAMES.md)
covers adding and playing games.

## What you need

- A Mac with an Apple chip (M1 or newer). Intel Macs are not supported.
- macOS 26 or newer.
- About 1.2 GB free for GameBeyond itself (the engine), about 25 MB more for
  your first game's Windows files, and 15 to 45 MB for each further game on the
  same disk, plus the games themselves. Games can live on an external drive: the
  first game there costs about 1.2 GB and each further one about 15 MB, plus
  the game.
- Rosetta, and for many recent games D3DMetal; both free from Apple (steps 2
  and 3).
- Your own game accounts (Steam, Rockstar and so on) or your own game discs.
  GameBeyond contains no games.

Nothing else: no Homebrew, Python or Terminal.

## 1. Download and open

1. Download the latest `GameBeyond-<version>.dmg` from
   [Releases](https://github.com/game-beyond/gamebeyond/releases/latest).
2. Open it and drag **GameBeyond** into **Applications**.
3. Open GameBeyond from Applications. macOS will refuse the first time,
   because this beta is not signed with an Apple developer certificate.
4. Open **System Settings › Privacy & Security**, scroll down to the message
   about GameBeyond and click **Open Anyway**. You only do this once. Per
   Apple's guide, the button is available for about an hour after the first
   failed attempt to open the app, and it asks for your login password.

## 2. Let it fetch what it needs

GameBeyond shows a row at the top of Home for anything that is missing:

- **Windows engine** (a 228 MB download, about 1.2 GB on disk): click
  **Download**. This is GameBeyondEngine, the open-source Wine build that runs
  Windows programs. It is downloaded once for every game, and checked against
  a checksum built into the app before it is used.
- **Rosetta** (free, from Apple): click **Install**. Windows games are Intel
  programs, and Rosetta is what lets an Apple chip run them. Most Macs already
  have it.

## 3. Add Apple's D3DMetal

Many recent games use DirectX 12. GameBeyond runs it on its own, but Apple's
D3DMetal is the path we use for them, and the only one with ray tracing and
DLSS. It is Apple's software under Apple's own licence, so GameBeyond neither
includes nor downloads it, and you add your own copy once:

1. On GameBeyond's Home, under **Settings**, find **Apple's D3DMetal** and
   click **Get from Apple**. That opens Apple's direct download, which starts
   after you sign in (a free Apple account is enough): the Game Porting
   Toolkit's **Evaluation environment for Windows games**.
2. Back in GameBeyond, click **Add…** and choose what you downloaded. Either of
   Apple's two downloads works: the disk image or a folder. GameBeyond copies
   what it needs out of it.

GameBeyond then uses D3DMetal automatically for every game added from then
on. For a game added earlier, choose **Apple D3DMetal** in its **Graphics**
setting.

If you only play older games, you can skip this step.

That is the app installed. Next: [add a game](ADDING-GAMES.md).

## Updating

GameBeyond updates itself. It checks once a day, downloads a new version
quietly and installs it when you quit GameBeyond. Every update is signed, and
GameBeyond installs only one whose signature matches its own key. To look now,
choose **Check for Updates…** in the GameBeyond menu. If you choose **Install
and Relaunch** while a game, a launcher or a download is still running, the
relaunch waits until it has finished; quitting instead asks first, as it would
anyway.

To update by hand, download the new `.dmg` from
[Releases](https://github.com/game-beyond/gamebeyond/releases/latest) and
replace GameBeyond in Applications. Either way, your games, saves and settings
are not inside the app and stay as they are.

If a new version uses a different Windows engine, Home offers it with a
**Download** button. Games you add after that use the new engine; games you
already have keep the one they were made with until you click **Update…** in
their settings, with **Go Back…** if it does not help
([details](ADDING-GAMES.md#the-windows-engine)). Engines no game uses any more
are removed when the new one downloads.

## Removing

1. In GameBeyond, go to Home, then **Settings**, and click **Remove
   Everything…**. That deletes every game you added, the games installed in
   them and their saves, the engine, downloaded installers, downloads for
   Windows extras and your D3DMetal copy: everything in GameBeyond's folder,
   and its settings. Connect any disk you moved games to first; a game on a
   disk that is not connected is kept, and GameBeyond names it.
2. Move GameBeyond from Applications to the Trash.

macOS keeps small graphics shader caches of its own, which it clears itself.

If GameBeyond will not open, delete the folder
`~/Library/Application Support/GameBeyond` instead. Games you moved to another
disk are not in it; delete their folders on that disk too.

## If something goes wrong

- **"GameBeyond can't be opened"**: see step 1.4, **Open Anyway**.
- **D3DMetal will not add**: choose the disk image exactly as Apple's site
  gave it to you, or the folder it opens to.
- **Anything else**: open an
  [issue](https://github.com/game-beyond/gamebeyond/issues/new/choose) with
  your Mac model and macOS version.

Problems with a game or launcher are covered in
[ADDING-GAMES.md](ADDING-GAMES.md#if-a-game-goes-wrong).
