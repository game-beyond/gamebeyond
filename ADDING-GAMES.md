# Adding games

How to add and play games. If GameBeyond is not installed yet, start with
[INSTALL.md](INSTALL.md).

## Add a launcher

Click **Add a Game** and choose a launcher such as Steam or the Rockstar Games
Launcher. GameBeyond downloads it from its maker and runs its installer. Sign
in with your own account and install games as you would on Windows.

Steam and the Rockstar Games Launcher work. Battle.net, Epic Games Store and GOG
Galaxy install and sign in, but few games have been tried in them. The EA app
installs and shows its sign-in, but few games have been tried with it. Ubisoft
Connect does not work yet.

Some Steam games, such as Mass Effect Legendary Edition, start through the EA
app and install it the first time you press Play. Leave about 3 GB free for it.

## Add your own installer or disc image

Click **Add a Game** and choose **Installer** (`.exe` or `.msi`) or **Disc
image** (`.iso` or `.img`). Name the game and click **Add and Install**.

Leave **Older game (Windows XP)** off unless the game is from roughly 1998 to
2010 and will not start otherwise. You cannot change it after adding the game.

When the installer finishes, choose which program **Play** starts. You can
change it later under **Starts with** in the game's settings, or with
**Choose What Starts the Game** if you skipped it.

## Keep a game on another disk

On the Add a Game screen, open **New games are kept on** (or **Kept on** for
your own installer), choose **Choose a Folder…** and pick a folder on the
other disk. To move a game later, right-click it and choose **Move…**. The
disk must be connected to play.

## Play

Select the game and press **Play**. If it runs badly, try another
**Graphics** choice in its settings.

## Apple's D3DMetal

With Apple's D3DMetal
([INSTALL.md, step 3](INSTALL.md#3-add-apples-d3dmetal)), games that offer
NVIDIA DLSS can use it: Apple's MetalFX does the upscaling. Turn DLSS on in the
game's own video options. Frame generation is handed over too, but how it looks
is not checked yet. Some games offer DLSS only on NVIDIA cards and may still
grey it out.

## Windows extras

If a game asks for Visual C++, older DirectX parts or Microsoft fonts, open
its settings and click **Add…** next to **Windows extras**. .NET comes with
every game you add; one added with the first beta can get it there too.

## The Windows engine

Each game or launcher keeps the Windows engine it was made with. When an
update brings a new engine, only games added after that use it.

To move an existing game or launcher to the new engine, close it, open its
settings and click **Update…** next to **Windows engine**. For a launcher this
covers every game in it. Afterwards, choose one:

- **Go Back…** returns to the old engine and restores its Windows settings
  and installed programs as they were on the day of the update. Anything that
  changed there since is lost, such as launcher sign-ins and the saves of a
  few older games. Your games and the files in your user folders are not
  touched.
- **Keep…** stays on the new engine and deletes the old one. You can no
  longer go back.

## Remove a game

Right-click the game or launcher and choose **Remove…**. This deletes it,
every game installed in it and their saves.

## If a game goes wrong

- **A launcher opens as an empty window**: stop it and press Play again. For
  Steam and the Rockstar Games Launcher, click **Repair** under **Windows
  tools** in its settings.
- **A game will not start or runs badly**: try another Graphics choice in its
  settings.
- **Online games with strict anti-cheat** (Valorant, Call of Duty and
  similar) cannot work. They need real Windows.
- **Anything else**: open an
  [issue](https://github.com/game-beyond/gamebeyond/issues/new/choose) with
  the game, the launcher, your Mac model and macOS version.
