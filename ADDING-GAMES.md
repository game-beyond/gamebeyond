# Adding games

How to add and play games once GameBeyond is installed. If it is not yet,
start with [INSTALL.md](INSTALL.md).

Each launcher or game you add gets its own Windows environment, so one game's
settings cannot break another.

## Add a launcher

Click **Add a Game** and choose a launcher such as Steam or the Rockstar Games
Launcher. GameBeyond downloads the launcher from its maker and runs its normal
installer. Sign in with your own account and install games as you would on
Windows.

Steam is used daily. The Rockstar Games Launcher runs Red Dead Redemption 2
with Apple's D3DMetal. Battle.net, Epic Games Store, GOG Galaxy, EA app and
Ubisoft Connect can be installed but are barely tested.

## Add your own installer or disc image

Click **Add a Game** and choose **Installer** (an `.exe` or `.msi`) or **Disc
image** (an `.iso` or `.img`). Give the game a name, then click **Add and
Install**.

- Leave **Older game (Windows XP)** off for most games. That is the
  **Modern** profile, a 64-bit Windows 10.
- Turn it on for games from the Windows XP era that will not start in Modern,
  typically 32-bit DirectX 9 games. That is the **Classic (Windows XP)**
  profile. Need for Speed: Underground 2 installed from disc is the reference
  title.

The choice is fixed when the game is added. A disc image is mounted as drive
`D:` every time the game starts.

When the installer finishes, GameBeyond asks which program its **Play** button
should start. You can change it later under **Starts with** in the game's
settings, or with **Choose What Starts the Game** if you skipped it.

## Keep a game on another disk

To keep a game off your Mac's own disk, open the **New games are kept on**
menu at the bottom of the Add a Game screen (or **Kept on** when adding your
own installer), choose **Choose a Folder…** and pick a folder on the other
disk. To move a game later, right-click it and choose **Move…**. A game on
another disk can only be played while that disk is connected.

Each launcher or game of your own takes about 2 GB on top of the games
installed in it. On the Mac's own disk much of that is shared with
GameBeyond's engine; on another disk it is stored in full.

## Play

Select the game and press **Play**. If a game runs badly, open its settings
and try another **Graphics** choice; each one says what it is for.

## Apple's D3DMetal

Most games from recent years use DirectX 12 and need Apple's D3DMetal. If you
have not added it yet, see
[step 3 of INSTALL.md](INSTALL.md#3-add-apples-d3dmetal). Games added after
that use it automatically; for one added earlier, choose **Apple D3DMetal** in
its Graphics setting.

## Remove a game

Right-click the game or launcher and choose **Remove…**. That deletes its
Windows files, every game installed in it and their saves.

## If a game goes wrong

- **A launcher opens as an empty window**: stop it and press Play again. For
  Steam and the Rockstar Games Launcher, **Repair** under **Windows tools** in
  the launcher's settings reapplies the fix.
- **A game will not start or runs badly**: try another Graphics choice. For a
  DirectX 12 game, check that Apple's D3DMetal is added.
- **Games with kernel-level anti-cheat** (Valorant, Call of Duty and similar)
  cannot work. Wine cannot run those drivers, and no setting changes that.
- **Anything else**: open an
  [issue](https://github.com/game-beyond/gamebeyond/issues/new/choose) with
  the game, the launcher, your Mac model and macOS version.

Back to [INSTALL.md](INSTALL.md).
