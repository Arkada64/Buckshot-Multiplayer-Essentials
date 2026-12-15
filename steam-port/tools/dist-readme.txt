Buckshot Multiplayer Essentials - Steam edition 0.1.0
=====================================================

Bots for empty chairs and a per-round shell/item randomizer for the Steam
version of Buckshot Roulette. Everything is plain text: scripts only, no
executables, nothing downloaded.

You pick what to install: bots, the randomizer, or both.


INSTALL
-------
1. Close the game.
2. Extract this folder anywhere.
3. Run Install.bat.
4. Pick a mod:
     1  Bots only
     2  Randomizer only
     3  Both
5. Press Play in Steam.

Install.bat finds the game through your Steam library. If it cannot, it asks
for the folder that holds the game exe (normally
...\steamapps\common\Buckshot Roulette\Buckshot Roulette_windows).

Run Install.bat again to change your choice. It is safe to run as often as
you like.

Uninstall.bat puts the original game back and removes the mod files.


WHAT THE INSTALLER DOES
-----------------------
- Backs up your game exe as "Buckshot Roulette (vanilla).exe" and replaces
  the game exe with a patched copy, so Steam's Play button loads the mods.
- Copies the mods you picked into <game>\mods\.
- Checks the rebuilt game data against your original before writing it. If
  the check fails, it stops and changes nothing.
- Touches nothing outside the game folder and your temp folder.


LIMITS
------
- Steam version only. The Xbox / PC Game Pass version does not work with
  this download.
- Host only. The host installs the mod. Joiners need nothing and can play
  with any version.
- Joiners without the mod play normally but see only real players. They do
  not see bot rows in the lobby, bot names in the match, or the right player
  count on the waiting screen (for example 2/2 while the host reads 4/4).
- Joiners with the mod see bot rows in the lobby, bot names in the match and
  the right player count. They still cannot change the match.
- Nobody sees bots in the in-game Tab player list. The table, health bars,
  name tags and turns show them correctly.
- Bots fill empty chairs only, up to 4 players at the table. The bot button
  is an ADD BOTS row in the lobby, under START GAME, and host only.
- Bots use only public information: the visible shell split, fired shells,
  magnifier and phone results and chamber flips. They never look at the
  shuffled shell order. A cut barrel with an unknown chamber always aims at
  an opponent, never the bot itself.
- Single-player is not changed.
- A game update or Steam "Verify integrity of game files" removes the patch.
  Run Install.bat again to restore the mods.
- Early test build. Expect rough edges and report them.


IF SOMETHING IS WRONG
---------------------
The mod log is at:
  %APPDATA%\Godot\app_userdata\Buckshot Roulette\mpe.log

No log file at all means Steam started the original exe, not the patched one.
Run Install.bat again.
