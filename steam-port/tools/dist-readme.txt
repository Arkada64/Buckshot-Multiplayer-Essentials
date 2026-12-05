Buckshot Multiplayer Essentials - Steam edition        0.1.0 (experimental)
==========================================================================

Bots for the empty chairs and per-round shell/item randomization, for the
Steam build of Buckshot Roulette. Host side only: players who join need
nothing installed, modded or not.

You pick what you want when you run the installer - bots, the randomizer, or
both. Nothing here requires the other to work.


WHAT IS IN THIS DOWNLOAD
------------------------
Install.bat                     what you run
Uninstall.bat                   what undoes it
README.txt                      this file
mods\*.gd                       the mods (plain GDScript source)
overlay\scripts\Steam.gd        the loader that goes into the game
tools\install.ps1               the installer (plain PowerShell)

There is no executable in this download, nothing is packed or obfuscated,
nothing is downloaded at install time, and no file leaves your PC. The
installer reads your own copy of the game, rebuilds its data pack with one
script replaced, checks every one of the 3572 entries against your original,
and puts the result back. If that check fails it stops and changes nothing.


REQUIREMENTS
------------
* Buckshot Roulette on Steam (the Godot 4.1 build, appid 2835570).
* Windows 10 or 11. Nothing else - no Python, no .NET SDK, no BepInEx.
* The Xbox / PC Game Pass build is a different game engine and is not
  supported by this download (it has its own BepInEx releases).


INSTALL
-------
1. Close the game.
2. Extract this folder anywhere (Desktop is fine; it does not have to be in
   the game folder).
3. Run Install.bat.
4. Choose your mods:
     1  Bots only
     2  Round Randomizer only
     3  Both
5. Press Play in Steam.

The installer finds the game through your Steam library folders. If it cannot,
it asks you to paste the folder that contains "Buckshot Roulette.exe"
(normally ...\steamapps\common\Buckshot Roulette\Buckshot Roulette_windows).

Running Install.bat again is how you change your selection: it adds what you
pick and removes what you did not. It is safe to run as often as you like.


WHAT IT CHANGES
---------------
* <game>\Buckshot Roulette.exe is replaced by a patched copy of itself, so
  Steam's Play button loads the mods. The untouched original is kept beside
  it as "Buckshot Roulette (vanilla).exe".
* <game>\mods\ gets the mod files you chose. The game reads them at launch;
  editing one only needs a restart, never a reinstall.
* Nothing else. No registry keys, no services, no scheduled tasks, no files
  outside the game folder and your temp folder.

A Steam "verify integrity of game files", or a game update, puts the original
executable back. That is expected: the mods stop loading until you run
Install.bat again.


REMOVE IT
---------
Run Uninstall.bat. It copies the original executable back, deletes the mod
files it added, and leaves everything else alone. You can delete this folder
afterwards; there is no registry entry to clean up.


IF SOMETHING IS WRONG
---------------------
The mods log everything they do to:

  %APPDATA%\Godot\app_userdata\Buckshot Roulette\mpe.log

It records the boot, which mods loaded, the lobby button, every bot action and
why the brain made it. If the game starts with no mods, that file will not
exist at all - which means Steam launched the original exe, not this one.

Common ones:
* "no mods folder next to the game" - the exe was patched but mods\ is empty.
  Run Install.bat again.
* "bot button hidden - ..." - the lobby button is host-only, appears only in
  the multiplayer lobby, and needs a Steam lobby to exist.
* Nothing at all in mpe.log - you are running the unpatched exe.


WHAT IS EXPERIMENTAL
--------------------
Everything here is host side and single-player is untouched, but the Steam
edition is new: the bot seats, the lobby button and the randomizer have not
been played through real lobbies yet. Back up nothing - the installer already
keeps your original - but expect rough edges and report them.

The Xbox / PC Game Pass edition on the same repository is the stable one.
