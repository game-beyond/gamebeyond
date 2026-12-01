# Installing GameBeyond

A step-by-step guide to installing the app. It takes about ten minutes, most
of it downloads. Once it is installed, [ADDING-GAMES.md](ADDING-GAMES.md)
covers adding and playing games.

## What you need

- A Mac with an Apple chip (M1 or newer). Intel Macs are not supported.
- macOS 26 or newer.
- About 3 GB free for GameBeyond's own files after your first game, plus about
  2 GB for each launcher or game of your own you add, plus the games
  themselves. Games can live on an external drive.
- Your own game accounts (Steam, Rockstar and so on) or your own game discs.
  GameBeyond contains no games.

## 1. Download and open

1. Download the latest `GameBeyond-<version>.dmg` from
   [Releases](https://github.com/game-beyond/gamebeyond/releases/latest).
2. Open it and drag **GameBeyond** into **Applications**.
3. Open GameBeyond from Applications. macOS will refuse the first time,
   because this beta is not signed with an Apple developer certificate.
4. Open **System Settings › Privacy & Security**, scroll down to the message
   about GameBeyond and click **Open Anyway**. You only do this once.

## 2. Let it fetch what it needs

GameBeyond shows a row at the top of Home for anything that is missing:

- **Windows engine** (about 230 MB): click **Download**. This is
  GameBeyondEngine, the open-source Wine build that runs Windows programs. It
  is downloaded once for every game, and checked against a checksum built
  into the app before it is used.
- **Apple's Command Line Tools** (free, from Apple): click **Install**, follow
  Apple's installer, then click **Check Again**.
- **Rosetta** (free, from Apple): if the bar at the bottom says "Rosetta is
  missing", open Terminal and run `softwareupdate --install-rosetta`. Windows
  games are Intel programs and Rosetta is what lets an Apple chip run them.

## 3. Add Apple's D3DMetal

Many games from recent years use DirectX 12, and Apple's D3DMetal is what runs
them. It is Apple's software under Apple's own licence, so GameBeyond neither
includes nor downloads it, and you add your own copy once:

1. Sign in at [developer.apple.com/download](https://developer.apple.com/download/)
   (a free Apple account is enough) and download the Game Porting Toolkit's
   **Evaluation environment for Windows games**.
2. Open it and copy the contents of its `redist/lib` folder to
   `~/Library/Application Support/GameBeyond/D3DMetal/<version>/`, where
   `<version>` is its version number, for example `3.0`. Afterwards
   `<version>/external/libd3dshared.dylib` and `<version>/wine/` should exist.
   In Finder, **Go › Go to Folder…** opens the `~/Library/...` path.

Once the folder is there, GameBeyond uses D3DMetal automatically for every
game added from then on. For a game added earlier, choose **Apple D3DMetal**
in its **Graphics** setting.

If you only play older games, you can skip this step.

That is the app installed. Next: [add a game](ADDING-GAMES.md).

## Updating

Download the new version and replace GameBeyond in Applications. Your games,
saves and settings are not inside the app and stay as they are.

## Removing

1. In GameBeyond, right-click each game or launcher and choose **Remove…**.
   That deletes its Windows files, the games installed in it and their saves.
   For a game moved to another disk, connect that disk first, or its files
   there are left as they are.
2. Move GameBeyond from Applications to the Trash.
3. To delete what is left (the engine, downloaded installers, your D3DMetal
   copy), delete the folder `~/Library/Application Support/GameBeyond`.

## If something goes wrong

- **"GameBeyond can't be opened"**: see step 1.4, **Open Anyway**.
- **D3DMetal is not used**: check that `external/libd3dshared.dylib` and
  `wine/` sit directly inside the `<version>` folder, not one level deeper.
- **Anything else**: open an
  [issue](https://github.com/game-beyond/gamebeyond/issues/new/choose) with
  your Mac model and macOS version.

Problems with a game or launcher are covered in
[ADDING-GAMES.md](ADDING-GAMES.md#if-a-game-goes-wrong).
