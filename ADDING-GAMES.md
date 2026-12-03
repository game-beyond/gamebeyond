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

- Leave **Older game (Windows XP)** off for most games.
- Turn it on for games from the Windows XP era, roughly 1998 to 2010, that
  will not start otherwise. Need for Speed: Underground 2 plays this way from
  its disc.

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

Besides the engine (about 1.2 GB, once), a game's Windows files take little:
about 25 MB for the first game and 15 to 45 MB for each further one on the same
disk. On another disk the first game costs about 1.2 GB and each further one
about 15 MB. The games themselves come on top.

## Play

Select the game and press **Play**. If a game runs badly, open its settings
and try another **Graphics** choice; each one says what it is for.

## Apple's D3DMetal

Many recent games use DirectX 12. GameBeyond runs it on its own, but Apple's
D3DMetal is the path we use for them, and the only one with ray tracing and
DLSS. If you
have not added it yet, see
[step 3 of INSTALL.md](INSTALL.md#3-add-apples-d3dmetal). Games added after
that use it automatically; for one added earlier, choose **Apple D3DMetal** in
its Graphics setting.

With D3DMetal, a game's settings also show **DLSS upscaling**. Turn it on for
a game that offers NVIDIA DLSS: Apple's MetalFX then does the upscaling, and
frame generation where the game has it (how that looks is not yet checked).
Some games offer DLSS only on NVIDIA cards and may still grey it out.

## Windows extras

If a game asks for Visual C++, older DirectX parts or Microsoft fonts, open
its settings and click **Add…** next to **Windows extras**. Nothing else needs
installing; GameBeyond fetches what it needs.

## The Windows engine

Each game or launcher keeps the Windows engine it was made with. When a
GameBeyond update brings a different engine, Home offers to download it, and
games added after that use it.

To move a game or launcher you already have to the new engine, close it, open
its settings and click **Update…** next to **Windows engine**. For a launcher
this applies to every game in it. Afterwards you choose:

- **Go Back…** returns it to the previous engine and puts its Windows
  settings and anything installed into Windows back as they were on the day of
  the update. What changed there since is lost: sign-ins some launchers keep
  there, and the saves a few older games keep in Windows settings. Your games
  and the files in your user folders are not touched.
- **Keep…** stays on the new engine and deletes the previous one to free its
  space; going back is then no longer possible.

If an update is cut short, for example by a crash, it is finished or undone
the next time you play or change that game.

## Remove a game

Right-click the game or launcher and choose **Remove…**. That deletes its
Windows files, every game installed in it and their saves.

## If a game goes wrong

- **A launcher opens as an empty window**: stop it and press Play again. For
  Steam and the Rockstar Games Launcher, **Repair** under **Windows tools** in
  the launcher's settings reapplies the fix.
- **A game will not start or runs badly**: try another Graphics choice. A
  DirectX 12 game should use Apple's D3DMetal (see above); without it,
  set its Graphics to **Built-in**, which runs some of them.
- **Online games with strict anti-cheat** (Valorant, Call of Duty and
  similar) cannot work. They need real Windows, and no setting changes that.
- **Anything else**: open an
  [issue](https://github.com/game-beyond/gamebeyond/issues/new/choose) with
  the game, the launcher, your Mac model and macOS version.

Back to [INSTALL.md](INSTALL.md).
