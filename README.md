# Buckshot Multiplayer Essentials

Bots for the empty chairs, per-load shell and item randomization, and — on Xbox — a fix for the adrenaline steal grid, for **Buckshot Roulette multiplayer**.

The mod exists in **two editions, one per build of the game**. They are not interchangeable: the two builds are different engines, so the same ideas are implemented twice, once per build. This page covers both.

| I play the… | Edition | What you install | Start at |
| --- | --- | --- | --- |
| **Steam** version (`steamapps\common\Buckshot Roulette`) | **Steam edition** — Godot 4 / GDScript · **Experimental** | the patched build installed in place, then plain `.gd` mod files | [Steam edition](#steam-edition) |
| **Xbox app / PC Game Pass** version (`C:\XboxGames\Buckshot Roulette`) | **Xbox edition** — Unity 6 / Photon Fusion | BepInEx 5 plus three DLLs | [Xbox edition](#xbox-edition) |

Not sure which: look at the folder the game is installed in. `steamapps\common\Buckshot Roulette` is Steam; `C:\XboxGames\Buckshot Roulette\Content` is the Microsoft Store / Game Pass build. The two builds are unrelated under the hood, so a DLL from this repository does nothing at all on Steam, and a Steam mod file does nothing on Xbox.

Everything here is **multiplayer only**, and everything is **host side**: the host installs and runs the mod, and players who join — modded or completely vanilla — need nothing. Nothing is sent to a server you do not control, nothing phones home, and nothing outside the game's own executable is ever touched.

> ### ⚠️ Steam edition: Experimental
>
> The Steam port compiles, boots and passes its unit suites, and earlier builds have been played in live lobbies. The latest fixes — the host-side arrival count and the bot roster for modded joiners — have not been played through yet, and behaviour can still change between releases.
>
> Treat it as experimental, keep the original executable backed up (the installer does that for you, and `Uninstall.bat` undoes everything), and expect rough edges. **The Xbox edition is the stable one.**

---

## The two editions at a glance

|  | Xbox / PC Game Pass edition | Steam edition |
| --- | --- | --- |
| Status | stable | **Experimental** |
| Game build | Unity 6 (`6000.2.x`), Mono, Photon Fusion | Godot 4.1.1, GDScript |
| How the mod gets in | BepInEx 5.4.23 x64 loader; plugins patch the game's methods at runtime | one patched **copy** of the exe; mods are plain `.gd` files read at launch |
| Install effort | extract BepInEx, drop in DLLs | build once, install once, then Play in Steam |
| Files touched | none of the game's | the game's own exe is replaced in place; the original is kept beside it and `Uninstall.bat` undoes it |
| Editing a mod | rebuild the DLL | edit a text file, restart the game |
| Source in this repo | `BotSeats/`, `RoundRandomizer/`, `AdrenalineFix/` | `steam-port/` |
| Ready-built download | yes — archives in `dist/` (built by `pack.sh`) | yes — installer only, no game data (see [the download](#the-download)) |
| Picking which mods to install | drop in the DLLs you want | a menu in `Install.bat`: bots, randomizer, or both |

## What each edition has

| Feature | Xbox edition | Steam edition |
| --- | --- | --- |
| **Bot Seats** | yes — every bot is a real Photon Fusion client | yes — every bot is a seat the host drives |
| Bot brain (item use, targets, glances, steals, jams) | yes | yes — 1:1 port of the same logic |
| Same 36 bot names, no repeats per lobby | yes | yes |
| Bots grab their own items from the briefcase on screen | yes | yes |
| Bots listed in the lobby | yes | yes — on the host, and on joiners who also install the mod |
| Bots listed in the in-game player tab | yes | no — [why](#why-steam-bots-do-not-show-in-the-player-tab) |
| Host buttons | `ADD BOTS`, plus `F8`/`F9`/`F10` | an `ADD BOTS` row in the lobby, under `START GAME` (`REMOVE BOTS` once they are seated) |
| Auto-seat on reaching the lobby | `AutoFill` (off behind a delay) | none — the `ADD BOTS` row is the only thing that seats a bot |
| CPU cost of a bot | a second network runner inside the host's process (no second install) | a seat — no second runner at all |
| **Round Randomizer** | yes — pushes the numbers through the game's match-customization message | yes — writes the same numbers into the active match settings before the round rolls |
| Same defaults (2–10 shells, 35–65% live, 30% lopsided, 1–5 items) | yes | yes |
| **Adrenaline Fix** | yes — **Highly Recommend**, every player who wants it | **not included**, and not needed — [why](#why-there-is-no-adrenaline-fix-on-steam) |
| Settings file | `Content\BepInEx\config\buckshot.*.cfg` | `%APPDATA%\Godot\app_userdata\Buckshot Roulette\buckshot.mpe.cfg` |
| Log | `Content\BepInEx\LogOutput.log` | `%APPDATA%\Godot\app_userdata\Buckshot Roulette\mpe.log` |

The table is the short version: **the behaviour is the same, the plumbing is not.** A bot on either edition counts the gun from public information, spends items the same way, picks targets the same way, and can be outplayed the same way. What differs is how it gets into the game.

## Why they are different

Four plain reasons, and what each one costs you.

**1. Different engine, so different mod technology.** The Xbox build is Unity with Mono: a managed assembly (`Assembly-CSharp.dll`) that BepInEx can load DLLs into and patch at runtime. The Steam build is Godot 4.1 with GDScript, packed into the executable itself — there is no managed runtime to hook and no plugin API, so BepInEx has nothing to attach to. Instead the Steam edition patches **one** file inside the game's packed scripts (`res://scripts/Steam.gd`, the autoload that runs first) and rebuilds the executable as a copy. That one file is the whole hook: it looks for a `mods` folder and loads the `.gd` files it finds. This is why the Steam edition needs a patched copy of the exe and the Xbox edition does not, and why the Steam edition is the only one where you can edit a mod without rebuilding anything.

**2. Different networking, so different kinds of bot.** Photon Fusion lets the Xbox edition run a second network runner *inside the host's process* and have it join the host's own session. That is what makes an Xbox bot a real client: the game sees a normal connection, a normal player object and a normal turn, and every peer replicates it exactly as it would a person's. The Steam build's networking (Steam P2P packets verified by the host) has no equivalent, so a Steam bot is a **seat the host acts as**: the host sends the same requests a human's game sends, through the host's own verifier, and the game broadcasts the result to everybody. The result at the table is the same — same seat, same turn, same animation, same broadcast — but a Steam bot costs a seat rather than a network connection of its own, it disappears with the host, and it is not a Steam member, which is why it is missing from the in-game player tab.

Neither edition needs a second copy of the game, and neither one asks you to install it twice: the Xbox bot is a second network runner *inside the host's own process*, running from the same files the host is already playing. What the Xbox edition spends is CPU and a connection token; what the Steam edition spends is a seat in the host's lobby.

**3. Different item code, so one plugin has no Steam edition.** The adrenaline bug on Xbox is real: the steal grid goes live while the action that started the adrenaline is still registered as pending, so a click inside that window is thrown away. The Steam build's interaction manager sends the steal immediately, so the click is never dropped and the bug does not exist. Porting `AdrenalineFix` would have meant shipping a fix for something that cannot happen, so it was dropped from the Steam edition instead of being rewritten.

**4. Different loading model, so the Steam edition cannot ship a download.** The Steam game's data pack is *inside* `Buckshot Roulette.exe`. Patching means rebuilding that pack with one script replaced, which means the patched copy contains the game's own data (about 800 MB of it). That is not something that can be handed out, so the Steam edition ships as source plus a build script you run against your own legally owned copy. The Xbox edition patches at runtime, so its archives carry only the plugins — and the BepInEx loader, which travels with its MIT notice.

What that costs, in practice: an Xbox lobby needs everyone on the same game build (the bot's connection token carries it), and running a second peer in-process loses the gameplay scene's lightmap bake, so the building exterior renders unlit white — cosmetic only, and explained in the [Xbox edition limitations](#bot-seats-limitations). A Steam lobby needs the patched executable on the host only, and its two visible trade-offs are the player-tab listing and having bots driven by the host instead of by their own client.

---

<a id="steam-edition"></a>
# Steam edition — Experimental

**Godot 4.1 / GDScript.** One patched copy of the executable, then plain `.gd` mod files. **Experimental:** it compiles, boots, passes its unit suites and has been played in live lobbies; the latest fixes (host-side arrival count, modded-client bot roster) still need a live match. Source, build script and technical notes are in [`steam-port/`](steam-port); the engine-level detail (pack layout, packet gates, why each mapping was chosen) is in [`steam-port/PORTING-NOTES.md`](steam-port/PORTING-NOTES.md).

## Install

**From the download.** Extract the archive anywhere and run `Install.bat` (double-click). It finds the game through your Steam library folders, asks which mods you want — **bots**, **Round Randomizer**, or **both** — copies them into `<game>\mods`, and installs the loader into your own `Buckshot Roulette.exe`. Then press **Play** in Steam. `Uninstall.bat` puts everything back, and running `Install.bat` again is how you change your mind about which mods you have.

Joiners do not need the mod. A joiner who runs `Install.bat` too gets the bot rows in the lobby, the bot names in the match and the right player count on the waiting screen; a joiner without it still joins and plays normally.

**From this repository.** The same installer, run from the source:

```bat
cd steam-port
Install.bat
```

## Build from source

Needs Windows with Git Bash, Python 3 (`python` on PATH) and your own Steam copy of the game. The tests also need Godot 4.1.1; building the exe and the zip does not.

```bash
cd steam-port
./build.sh                          # builds build/BuckshotRoulette-modded.exe from your game
GAME="/c/path/to/Buckshot Roulette_windows" ./build.sh   # if the game is not one level up
./tools/make-dist.sh                # builds the download zip in dist/
GODOT=/path/to/Godot_v4.1.1-stable_win64_console.exe ./tools/run-tests.sh
```

`./build.sh` reads the untouched original (`Buckshot Roulette (vanilla).exe` once the installer has kept one, otherwise the game's own exe), rebuilds its data pack with the loader spliced in at the same offset, and prints `verified 3572 entries byte for byte`: every packed file except the loader is identical to the one you started with. It looks for the game one level up; point it elsewhere with `GAME=".../Buckshot Roulette_windows" ./build.sh`.

`./tools/make-dist.sh` packs `Install.bat`, `Uninstall.bat`, `README.txt` (from `tools/dist-readme.txt`), the mods, the loader and `tools/install.ps1` into `dist/Buckshot-Multiplayer-Essentials-Steam-<VERSION>.zip`. It uses Windows PowerShell's `Compress-Archive`, so it needs no extra tools. The zip holds plain text only and no executable.

`./tools/run-tests.sh` loads every mod the way the game does and runs the unit suites. `./tools/boot-test.sh` starts the patched exe for 30 seconds and prints what it logged (run `./build.sh` first).

**What it touches.** Steam launches the game's own executable, so the patched build is installed under that name and the original is kept beside it as `Buckshot Roulette (vanilla).exe`. Nothing is deleted, nothing is registered anywhere, and a Steam *verify integrity of game files* — or a game update — puts the original back, so the mods stop loading until `Install.bat` is run again. The installer hashes every entry of the result against your original before it replaces anything, and refuses to continue if one differs.

**Check it loaded.** `%APPDATA%\Godot\app_userdata\Buckshot Roulette\mpe.log` should end with:

   ```
   [bots] Bot Seats ready (host side): max 3, reserve 0, enabled=true
   [brain] ready: think 1.2s, stuck-turn timeout 15s, enabled=true
   [rr] ready: shells 2-10, live 35-65%, items 1-5, overwrite=false, enabled=true
   [mpe] Buckshot Multiplayer Essentials (Steam) ready - 3 mod(s) active
   ```

   `3 mod(s) active` is a healthy load. A mod that is missing from that list did not compile, and the line above it says why.

Mods are read at launch from two places, later winning:

```
<game>\mods\*.gd            an installed copy (what you would send to someone else)
<game>\..\steam-port\mods   this repository, used when you run from here
```

Editing any of them is a text edit and a restart — no repack, no rebuild, no re-patch.

## Bot Seats on Steam

`mods/bot_seats.gd` · `mods/bot_brain.gd` · `mods/bot_mind.gd`

**The lobby row.** The host gets an `ADD BOTS` row in the lobby's own column, one line under `START GAME`, in the lobby's font and size — it is a clone of that row, so it reads as another lobby option rather than a box floating over them. `ADD BOTS` fills the free seats (up to three) and then reads `REMOVE BOTS`, which clears them again and leaves them cleared. The row is the only thing that seats a bot — there is no auto-seat on this edition.

**The flow is the Xbox one: everyone in, then bots.** Get your friends into the lobby first, then press `ADD BOTS` — a human who joins keeps their seat, and the bots only take what is left (`ReserveSeats` reserves chairs they will not touch), and nothing seats a bot until you press that row.

**How they get seated.** A bot is added to the game's own lobby member list, so it appears in the lobby's player rows with its name, and its id is put where the game's START button looks for "this player's version is known" — that is the Xbox edition's `LobbyGate` problem, solved here through the game's own data instead of a code patch. The match then waits for every member to report that it has loaded, which a bot cannot do, so the mod reports each bot directly to the host's own checker, and the game seats the bots exactly as it seats people: shuffled into sockets with everyone else. The mod does not send the checker's member-list update to the lobby: that broadcast carried the host's count to clients, whose own Steam list holds real players only, and it is what showed `4/2` on a client's waiting screen while the host read `4/4`.

Once the seats exist, the bots leave the lobby member list again. Broadcasts iterate that list, and a lobby refresh rebuilds it from Steam — which would look like every bot leaving at once and would tear their seats down mid-match.

**Joiners and the bot roster.** A vanilla joiner still joins and plays normally, but it cannot draw a player Steam has never heard of: it sees real players only, in the lobby and at the table, and its waiting screen counts real players only. The host therefore also sends the bot roster on a side channel the game never reads (Steam P2P channel 1), unreliably, when it changes and every 1.5 s. A joiner who also has the mod reads it, adds the bot rows to the lobby list under the host's names, clears them again when the match starts (so the game does not read them as players who left), names bot seats and name tags in the match, and prints the host's full table count on the waiting screen. A joiner cannot change the match either way.

<a id="why-steam-bots-do-not-show-in-the-player-tab"></a>
**Why they are missing from the in-game player tab.** That tab is painted from the same lobby member list, so a seat that is not a Steam member is not in it. The table itself — seats, name tags, health bars, turns, the gun — is per-seat and correct. The trade is deliberate: a bot that stays in the list would be removed by any Steam persona or lobby refresh.

**Names.** The same 36-name pool as the Xbox edition (`Zhenya Nine Lives`, `Vadim No Refund`, `Boris Ten Percent`, and thirty-three more), picked without repeats for the table. The game names seats by asking Steam for the persona name of the id, which cannot answer for a bot, so the name is written onto the seat once it exists.

**Item phases.** Bots open their briefcase, take items and close it again through the game's own grab and place requests, so the hand, the case, the grid and the inventory all play out on screen at the original timings (2 s to open, 0.85 s per grab, 0.85 s per placement, 20 s watchdog).

**The brain** is a 1:1 port of the Xbox one: it counts the gun from public information only — the visible shell split, fired shells, magnifier and phone results, and chamber flips. It never reads the hidden sequence, and a stolen item teaches it nothing until it uses that item. It uses cigarettes, magnifier, handsaw, inverter, phone, jammer, adrenaline, beer and remote in the same order and under the same conditions, steals and jams in two steps, sweeps the table with its glances before aiming, scores opponents on health, items, recent damage and grudges, never gambles on itself at one health, sits out its own death, and ends a turn it cannot act on after `TurnTimeout` seconds. A cut barrel with an unknown chamber always aims at an opponent, never itself: the dealer's gamble-saw also goes at the player only.

**Settings** — `%APPDATA%\Godot\app_userdata\Buckshot Roulette\buckshot.mpe.cfg`, written on first launch, read at startup.

```ini
[Bots]
Enabled=true          ; master switch for bot seats
MaxBots=3
ReserveSeats=0        ; seats kept free for friends
BrainEnabled=true     ; false keeps the bots as idle seats
ThinkDelay=1.2        ; seconds a bot waits before acting on its turn
TurnTimeout=15.0      ; seconds before a stuck bot turn is ended for it
Verbose=true          ; log the brain's reasoning
```

## Round Randomizer on Steam

`mods/rr_round_randomizer.gd` · host side, no UI, nothing to press.

The same plan, rolled the same way — 2–10 shells, 35–65% live, 30% of loads deliberately lopsided, 65% of exactly even splits nudged by one shell, 1–5 items per player — and delivered differently. On Xbox the numbers travel as the lobby's match-customization message; on Steam the host writes them into the active match settings before the round starts, and the game's own loader builds the load and ships the finished sequence to every peer. Either way, vanilla clients play it.

Settings live under `[RoundRandomizer]` and `[RoundRandomizer.Shells]` / `[RoundRandomizer.Items]` in the same file, with the same keys and defaults as the Xbox edition, plus `OverwriteCustomLoads` (default `false`) which decides whether a load you configured by hand may be overwritten.

## Why there is no Adrenaline Fix on Steam

Because the bug is not there. On Xbox the steal grid accepts clicks while the action that started the adrenaline is still pending, and a click in that window is dropped; `AdrenalineFix` holds and replays it. The Steam build's interaction manager sends the steal request immediately, with no pending action in front of it, so the click always lands. Nothing to hold, nothing to replay — so nothing was ported.

<a id="the-download"></a>
## The download, and why there is no exe in it

The archive is about 43 KB and holds the whole thing:

```
Install.bat                 what you run
Uninstall.bat               what undoes it
README.txt
mods\*.gd                   the mods, as plain GDScript
overlay\scripts\Steam.gd    the loader that goes into the game
tools\install.ps1           the installer, as plain PowerShell
```

`./tools/make-dist.sh` rebuilds it from this repository (into `dist/`, ignored by git).

There is no executable in it, nothing packed or obfuscated, nothing downloaded at install time and no network access at all: the installer reads your own game, rebuilds the pack in `%TEMP%`, hashes all 3572 entries against your original and only then writes the result. A patched exe could not be shipped anyway — it would be ~800 MB of the game's own data. A compiled patcher would be the alternative, and that means handing people an unsigned binary whose only job is rewriting game executables, which is exactly the shape a scanner should be suspicious of. Plain text that does the same work in the open, and stops dead when the result does not match, is both the honest option and the one with nothing to flag.

## Limits of the Steam edition

- **It is still a copy.** Steam Play loads the mods only while the patched build is installed in place; `Uninstall.bat` (or a Steam file verification, or a game update) puts the original back.
- **Bots are simulated by the host.** If the host leaves, they leave with it; there is no per-bot CPU cost, but there is no per-bot client either.
- **Bots are not in the in-game player tab** (see above). They are in the lobby list and at the table.
- **Host only.** Clients cannot add bots to someone else's lobby.
- **Vanilla joiners see real players only.** Without the mod a joiner plays normally, but sees no bot rows in the lobby, no bot names in the match, and only the real-player count on the waiting screen.
- **Modded joiners see the bots.** A joiner who also installs the mod gets the bot rows in the lobby, the bot names in the match and the host's full count on the waiting screen. They still cannot change the match, and the bot rows leave their lobby list when the match starts.
- **They play fair.** They can misjudge a gun and get shot, they do not read chat, and they ignore medicine and handcuffs, capped at three beers per turn segment. They only use public information, and a stolen item teaches them nothing until they use it.
- **No Adrenaline Fix**, because there is no bug to fix.
- **Mods are code.** A `.gd` file in the mods folder runs with the game's own privileges; only install mods you have read.

## Checks and log

```bash
GODOT=/path/to/Godot_v4.1.1-stable_win64_console.exe ./steam-port/tools/run-tests.sh
```

Loads every mod the way the game does (a script that fails to compile silently disappears at runtime) and runs the unit suites: 47 checks on the mind, 92 on the brain — target choice, opponent scoring, glances, steals, jams, item choice — and 40 on the lobby and client roster. `./steam-port/tools/boot-test.sh` starts the patched exe for 30 seconds and prints what it logged.

`mpe.log` records the boot, the lobby button, seat assignment, every request a bot sends and the reason for it, which is the first place to look if a bot does something you did not expect.

---

<a id="xbox-edition"></a>
# Xbox edition

**Unity 6 + Photon Fusion.** Three BepInEx 5 plugins: bot seats for empty chairs, per-load randomization of shells and items, and a fix for the adrenaline steal grid. Compiled against the build that ships with **Xbox / PC Game Pass** (`Content\BuckshotRoulette.exe`, Mono, `Assembly-CSharp.dll`).

## Requirements

- **Buckshot Roulette, Microsoft Store / PC Game Pass version.** Installed through the Xbox app, normally at
  `C:\XboxGames\Buckshot Roulette`, with the game files in the `Content` subfolder.
  The `XboxGames` folder is ordinary writable storage, so mods can be installed there — unlike `WindowsApps`.
- **BepInEx 5.4.23 x64 (Mono)** — the `BepInEx_win_x64_5.4.23.x.zip` build. BepInEx 6 (IL2CPP or Mono) is **not** supported; the game is a Mono build and these plugins are BepInEx 5 plugins.
- Everyone in the lobby on the **same game version**. Updates to the game can change the methods these plugins patch; see [Troubleshooting](#troubleshooting).

## Install

1. **Close the game.**

2. **Install BepInEx 5** into the game folder. Extract the BepInEx zip so that these end up next to `BuckshotRoulette.exe`:

   ```
   Content\
     BuckshotRoulette.exe
     winhttp.dll
     doorstop_config.ini
     BepInEx\
       core
       plugins
   ```

   That is the whole BepInEx install: `winhttp.dll` is the doorstop that starts BepInEx before the game, and `BepInEx\core` holds it. Do not rename anything.

3. **Launch the game once and quit.** This lets BepInEx build its folder structure and write `Content\BepInEx\LogOutput.log`. Launch it the way you normally do — the Xbox app, or `BuckshotRoulette.exe` directly.

4. **Copy the plugin DLLs** from this repository's [`plugins/`](plugins) folder into:

   ```
   C:\XboxGames\Buckshot Roulette\Content\BepInEx\plugins\
   ```

   You can install one, two or all three. They are independent.

5. **Launch the game.** `Content\BepInEx\LogOutput.log` should contain a block like this near the top:

   ```
   [Info   :   BepInEx] BepInEx 5.4.23.5 - BuckshotRoulette
   [Info   :   BepInEx] Loading [Adrenaline Fix 0.2.3]
   [Info   :Adrenaline Fix] === Adrenaline Fix 0.2.3 ===
   [Info   :Adrenaline Fix] [patch] 3 applied, 0 failed
   [Info   :   BepInEx] Loading [Bot Seats 0.8.12]
   [Info   : Bot Seats] === BotSeats 0.8.12 ===
   [Info   : Bot Seats] [patch] 17 applied, 0 failed
   [Info   :   BepInEx] Loading [Round Randomizer 0.2.2]
   [Info   :Round Randomizer] [rr] shells 2-10, live 35-65%, lopsided 30%, items 1-5 per player, enabled=True
   ```

   `17 applied, 0 failed` is a healthy Bot Seats load. A plugin that is missing from the log did not load at all, which almost always means BepInEx is not installed where the game starts from.

Per-plugin settings are created on first run in `Content\BepInEx\config\`, one `.cfg` per plugin. Edit them with the game closed; the values are read at startup.

## Ready-to-upload packages

`./pack.sh` (or `python pack.py`) turns the DLLs in `plugins/` into the archives in `dist/`. The all-in-one is the one to upload as the main file and the one to point people at: one download, drag the contents into `Content`, done. The per-plugin archives are there for someone who wants only adrenaline, or for separate Nexus pages.

| Archive | Contains | Take it if |
| --- | --- | --- |
| `Buckshot-Multiplayer-Essentials-All-In-One.zip` | the loader **and** all three plugins: `winhttp.dll`, `doorstop_config.ini`, `.doorstop_version`, `BepInEx\core`, `BepInEx\plugins\*.dll` | **start here** — one download, one drag into `Content` |
| `BepInEx-5.4.23.5-x64-GamePass.zip` | unmodified BepInEx 5.4.23.5 x64: `winhttp.dll`, `doorstop_config.ini`, `.doorstop_version`, `BepInEx\core` | you have no BepInEx yet (once) |
| `AdrenalineFix-0.2.3.zip` | `BepInEx\plugins\AdrenalineFix.dll` | **Highly Recommend** — every player |
| `BotSeats-0.8.12.zip` | `BepInEx\plugins\BotSeats.dll` | you are the host |
| `RoundRandomizer-0.2.2.zip` | `BepInEx\plugins\RoundRandomizer.dll` | you are the host |

Every archive unpacks straight into `Content` and carries its own `README.txt` with the install steps, the settings and the limitations — extract, drag, play, with no config editing and nothing to enable. Apart from the all-in-one, no archive contains another plugin, a config file or anything of the game's, so any one of them can be uploaded and installed on its own.

The loader archive ships `LICENSE-BepInEx.txt` and `THIRD-PARTY-NOTICES.txt` because BepInEx 5 is MIT licensed: the copyright notice has to travel with the binaries, and the binaries here are the official release, unmodified. That is also why bundling it is allowed at all.

The archives are build output, not repository content — `dist/` is ignored by git.

## Bot Seats

`BotSeats.dll` · host-side bots in the empty chairs of a multiplayer lobby.

### What it does

Each bot is a **real Photon Fusion client** — a second network runner inside the host's game process that joins the host's own session with its own connection token. It is not a fake player object, a renamed drone or a special case in the game's code. The host's session sees a normal connection; every other client receives a normal player, with a normal player object, a normal seat at the table and a normal turn.

Because of that:

- Bots appear in the lobby list, at the table, and in turn order like anyone else.
- Their turns, shots, item uses, camera moves and animations are the host's ordinary validated actions, replicated to every peer. Vanilla clients see exactly what modded clients see.
- The host owns and simulates them. The bot client itself is a silent puppet: it loads no scene and instantiates nothing, so it cannot duplicate avatars, cameras or item grids in the host's world.

The brain runs on the host and plays **Double or Nothing**: count the gun, act on what is actually known, and spend items when they convert into a shot the bot would otherwise have to gamble on.

What that means in practice:

- **It counts.** Every load it restarts from the numbers the loader shows the table (how many shells went in, how many of them live), then tracks every shot, rack, inversion and peek from there.
- **It only uses public information.** It never reads the hidden sequence. Its beliefs come from the same things a person at the table can see and remember, which is also why it can be outplayed.
- **It picks targets unpredictably**, with a mild preference for seats that are already wounded — pressure on the weakest player, rather than a fixed "always shoot the leader" rule.
- **It uses items the way a person would**: beer to rack a round it has not identified, magnifier when the split is genuinely unclear, handsaw on a known live round, inverter on a known blank it is about to fire, burner phone only when the call can actually name something it does not already know, jammer to buy a turn, adrenaline to take an item it needs, remote to flip the order away from a dangerous seat, cigarettes when it is hurt.
- **It does not use medicine or handcuffs**, and it will not drink more than three beers in one turn segment.
- Bots grab their own items from a briefcase like a player, with the briefcase opening and closing on screen.
- Bots have names — the sort of patron found in a Russian nightclub basement at four in the morning (`Zhenya Nine Lives`, `Vadim No Refund`, `Boris Ten Percent`, and thirty-three more). No two bots in a lobby use the same name.

### Using it

Everything is in the lobby, and only the host sees it.

- **`ADD BOTS` button** — appears in the multiplayer lobby for the host. Each click fills the remaining free seats with bots, up to `MaxBots` and keeping `ReserveSeats` seats empty.
- **`F8`** — fill empty seats with bots (same as the button; works without the lobby UI).
- **`F9`** — disconnect every bot.
- **`F10`** — dump bot and peer readiness to the log (for troubleshooting).
- **`AutoFill`** — set it to `true` to seat bots automatically a few seconds after you reach the lobby, so you can host, invite a friend and just start.

Bots can only occupy seats that exist. The game's session is four players, so with four humans there is nowhere for them to sit; with one human host you can seat up to three bots.

### Configuration

`Content\BepInEx\config\buckshot.botseats.cfg`

| Section | Key | Default | Meaning |
| --- | --- | --- | --- |
| Bots | `MaxBots` | `3` | Most bots to seat (also limited by free seats). |
| Bots | `BrainEnabled` | `true` | Let bots take their turn and shoot. `false` keeps them as idle seats. |
| Bots | `ThinkDelay` | `1.2` | Seconds a bot waits before acting on its turn. |
| Bots | `TurnTimeout` | `15` | Seconds before a stuck bot turn is ended on its behalf. |
| Seating | `AutoFill` | `false` | Seat bots automatically when the host reaches the lobby. |
| Seating | `AutoFillDelay` | `3` | Seconds to wait in the lobby before auto-seating. |
| Seating | `ReserveSeats` | `0` | Seats kept free for human players. |
| Seating | `MultiPeerSceneMode` | `true` | Puts Fusion in `PeerMode.Multiple` at startup, which a second runner in-process requires. Must stay `true`; changing it breaks bot seating. |
| Seating | `SilentPuppets` | `true` | Keep bot peers from loading scenes or instantiating objects. Leave `true`. |
| Diagnostics | `VerboseTicks` | `false` | Log network/bot state every 5 seconds. |

<a id="bot-seats-limitations"></a>
### Limitations

- **Host only.** The host creates and drives the bots. Clients cannot add bots to someone else's lobby. If the host leaves, the bots leave with them.
- **Bots are real clients.** They occupy player slots, appear to the game as players, and use host CPU and bandwidth. A host running two bots is running three game clients in one process.
- **They are not experts.** They play fair, so they are wrong at the same rate an attentive person is wrong: they can misjudge a gun, make a losing call and get shot. They do not read chat, do not vote, do not emote, and cannot be talked to.
- **They do not use every item.** Medicine and handcuffs are ignored. Beers are capped at three per turn segment.
- **The white building.** With `MultiPeerSceneMode` on — required for bots — the gameplay scene's lightmap bake is dropped when the scene reloads, so lightmapped surfaces (most visibly the building exterior) render unlit white. This is a rendering-only issue: seats, turns and shooting are unaffected. Caching the bake, restoring it after the reload, re-binding the renderers and re-writing the bindings for twenty seconds afterwards were all tried and none worked — the room's renderers are built after the bake returns and never join the lightmap batch. It is left as a known cosmetic limitation rather than dead code.
- **The gun can change hands after a reload.** When a load begins, the game hands the first turn to its own first-turn seat, and if the previous turn ended on an empty gun that seat may not be the player who was shooting. The shotgun therefore rotates when it refills, sometimes toward a seat that was not expecting it. This is the game's behaviour, not the mod's, and every peer — modded or not — computes it identically, so the gun position and the seat lights stay in agreement. Keeping the turn on the shooter across a reload would change replicated turn data that vanilla clients also read, which would desync them; it is deliberately not done.
- **Same game version required.** A bot's connection token carries the build's platform version. Hosting a bot session with players on a different game build makes the connection fail (visible as `[connect]`/`[connect failed]` lines in the log).
- **Not compatible with other bot mods.** Anything else that inserts players, fakes players or drives turns will fight this one.

## Round Randomizer

`RoundRandomizer.dll` · host-side randomization of shells and items that vanilla clients still play.

### What it does

The multiplayer match normally uses whatever shell and item counts the host's match customization says. This plugin rolls a fresh plan for every load in every round and sends it to the table **through the game's own match-customization channel**, the same compressed-JSON message the lobby uses when you change settings.

That is the important part: nothing is patched on the receiving side and no client needs the mod. The host installs the rolled numbers as the active match settings and broadcasts them; every peer, modded or vanilla, then builds the load from those numbers because that is what the game already does with them.

Default behaviour, per load:

- **2–10 shells**, in total.
- **35–65% of them live** — never all live, never all blank.
- **30% of loads are visibly lopsided** (about a third live, or about a third blank), so the table cannot assume "roughly half" and count on autopilot.
- **65% of exactly even splits** (3/3, 4/4, 5/5) are nudged by one shell, for the same reason.
- **1–5 items per player** per item phase. The inventory holds eight, so five is a comfortable ceiling.

The host's own lobby settings are never modified: the plan is written to a clone, so returning to the lobby shows your original values.

### Using it

Install it on the host and host as usual. There is no button and no UI — the plan is rolled at the start of each round, before the item phase and well before the shotgun is loaded.

Every planned load is logged by the host, and every peer logs the numbers it is actually about to load:

```
[rr] round 0 load 1: 10 shells (4 live / 6 blank), 3 item(s) per player
[rr] load r0/1: 10 shells (4 live / 6 blank), 3 item(s) per player
```

If the second line ever says `vanilla random pair (the plan did not arrive before this load)`, that one load was not randomized — the settings message arrived too late. That is the design's only timing failure, and it affects one load rather than the session.

### Configuration

`Content\BepInEx\config\buckshot.roundrandomizer.cfg`

| Section | Key | Default | Meaning |
| --- | --- | --- | --- |
| General | `Enabled` | `true` | Master switch. `false` leaves every round vanilla. |
| General | `Verbose` | `true` | Log the plan and the counts each peer loads with. |
| Items | `ItemsMin` | `1` | Fewest items a player is told to grab per item phase. |
| Items | `ItemsMax` | `5` | Most items per item phase. |
| Shells | `ShellsMin` | `2` | Fewest shells in one load. Two is the floor: a load keeps at least one live and one blank. |
| Shells | `ShellsMax` | `10` | Most shells in one load — the loader has ten slots. |
| Shells | `MinLivePercent` | `35` | Lowest share of live shells per load. |
| Shells | `MaxLivePercent` | `65` | Highest share of live shells per load. |
| Shells | `AvoidEvenSplitPercent` | `65` | Chance to nudge an exactly even split by one shell. |
| Shells | `LopsidedPercent` | `30` | Chance for a load to be deliberately lopsided (about a third live, or a third blank). At least one shell of each kind is always kept. |

Values are clamped to sane ranges: 2–10 shells, 0–7 items, at least one live and one blank shell in every load.

### Limitations

- **Host only.** Only the host's plan is used; copies on clients do nothing.
- **Counts, not order.** What travels over the network is how many shells are live and blank. The order they sit in the gun is shuffled locally by the machine that owns the shotgun and is never sent, so the table cannot derive the sequence from the message — which is exactly the same as vanilla.
- **Round start only.** The plan is installed at the start of a round. Loads are planned for the whole round up front; a round that has already started keeps its plan.
- **Late or lost message.** If the settings broadcast does not reach a peer before that peer reaches the shotgun load, that peer logs `vanilla random pair` and plays the vanilla numbers for that load. The next round is planned normally.
- **The lobby screen still shows your lobby values.** The plan applies to the match, not the lobby UI; the host's settings object is untouched so you get your original numbers back afterwards.
- **Only what it says it randomizes.** It does not change health, dealer dialogue, item tables, or the single-player campaign.
- **Everyone on the same game build** should still be assumed, as with any multiplayer mod.

## Adrenaline Fix

`AdrenalineFix.dll` · makes the adrenaline steal grid accept the click you actually made, and stops an empty item briefcase from eating a grab. **Highly Recommend**, and Xbox-only: the Steam build does not have these bugs.

### What it does

The steal (adrenaline) grid goes live from the adrenaline animation's camera event — but at that moment the action that started the adrenaline is still registered as pending. A click inside that window reaches the game's steal handler and is thrown away because a request is already in flight. The grid stays open, the click has already hidden the cursor, and the item that was aimed at looks dead. The steal then lands on a different item, or is lost entirely.

This plugin fixes the interaction instead of the timing:

- **A click that arrives too early is held and replayed** the moment the steal view is live, nothing is in flight and the camera has settled — using the game's own call with the same owner and grid, so its mapping is untouched.
- **A click on a slot that no longer holds an item** refreshes the steal grid instead of firing a request the host cannot resolve.
- **A steal session left pending for more than five seconds** is unstuck, so the whole grid cannot stay unclickable for the rest of the match.

It is deliberately conservative: a held click is retried as soon as the game can accept it, is dropped if the item has left the grid, never invents an item or a target, and never overrides the host — it only retries a legitimate click once the game is ready to accept it.

### The item briefcase

`MPItemManager.GrabItemRequest` rolls the item out of a pool the game keeps per peer: every enabled item is either at the table's cap or at that seat's own cap. It never checks whether the roll produced anything. With an empty pool it sends the grab with item type `-1`, `GrabItem` finds no resource for it and throws — after the briefcase and the item grid have already been disabled. The click is spent, nothing is in hand, and the box is dead until the phase times out.

The plugin now:

- **Ignores that one click when the pool is empty.** Nothing is sent, nothing throws, and the briefcase is left exactly as it was, so the phase ends the way the round ends it anyway: the last item placed, or the round's own timeout.
- **Refuses a grab message that carries an invalid item type** before it can take the hand and the item counters with it. That check reads the message only, never the local item list, so one peer cannot refuse a grab another accepts.

It deliberately does not report the seat as finished when the pool reads dry. That pool is the same per-peer counter the game drifts on, and a client marked done there would lose every pick it still had.

### Using it

Install it and play. There is no button, no hotkey and no config file. It applies on your own client only, to your own steal and your own briefcase; other players see you exactly as they would normally.

Install it on any player who cares about adrenaline working. Players without it keep the original behaviour, which is harmless to everyone else.

### Limitations

- **Client-side only.** It cannot help a steal on someone else's screen, and a player who has not installed it still gets the original lost-click bug.
- **A workaround, not a rework.** The server still refuses requests made while another action is pending; the plugin simply waits and retries instead of letting the click die. If the game has already consumed the steal, or the item is gone from the grid, nothing can recover it.
- **One held click at a time.** Mashing the grid does not queue a line of steals; the first valid click is the one that is replayed.
- **It does not hand out items.** A seat whose own per-seat counts are spent stays spent; the plugin only stops that click from breaking the briefcase and throwing in the grab. The item type is rolled on the client that clicks, out of that client's counters, so an empty briefcase is the game's accounting, not a mod bug.
- **Multiplayer only.** The single-player adrenaline is a different code path and is not touched.
- **Game updates.** It patches three methods (`MPItemInteraction.StealItemAtIndex`, `MPItemManager.GrabItemRequest`, `MPItemManager.RPC_SendGrabItem`). If an update renames or reshapes one, the plugin logs `[patch] failed` and does nothing rather than misbehaving.

<a id="troubleshooting"></a>
## Troubleshooting

**Nothing in `LogOutput.log` about the plugins.**
BepInEx is not loading. Check that `winhttp.dll`, `doorstop_config.ini` and the `BepInEx` folder are next to `BuckshotRoulette.exe` inside `Content`, and that the log you are reading is `Content\BepInEx\LogOutput.log` (not a copy somewhere else). The plugin DLLs must be directly in `Content\BepInEx\plugins\`, not in a subfolder.

**BepInEx loads but a plugin is missing.**
Its load line will show an exception (usually a version mismatch after a game update). See *After a game update* below.

**`[patch] … matched nothing` / `0 applied`.**
The game changed the method the patch targets. The plugin then does nothing rather than corrupt behaviour. Rebuild against your installed game's DLLs (see below) or wait for an update.

**No `ADD BOTS` button.**
It only appears for the host, in the multiplayer lobby, before the match starts. Being in a party but not the host, or being in the gameplay scene, hides it. `F8` does the same thing without the UI.

**Bots take a long time to appear, or never do.**
Each bot is a full connection. Watch the log: `[connect]` lines show the bot's token and capacity, `[connect failed]` shows a refusal (most often a different game build, or a lobby that is already full). A client that never reports in is abandoned after 60 seconds.

**The game hangs on start with bots seated.**
Bot Seats dumps its own state twenty seconds after the start request (`[start] STALLED`), including scene, peer mode and slot occupancy. That block is what to read — and what to include in a bug report.

**Bots behave oddly, misplay a gun, or take ages.**
Turn on `VerboseTicks` and read `[load]`, `[brain]` and `[turn]` lines; they record what each bot believed about the gun and what it did. `[load] N shells (L live / B blank)` is what every seat restarted its count from.

**The building outside is white.**
Known limitation of running a second peer in-process; see Bot Seats limitations. Cosmetic only.

**The shotgun rotates after a reload, sometimes toward someone who was not shooting.**
That is the game's first-turn rule after a load, computed identically by every peer. See Bot Seats limitations.

**Multiplayer does not connect at all after installing.**
Disable Bot Seats (`MaxBots = 0` alone is not enough — move the DLL out of `plugins`) and retry, then check `PeerMode`. If it works without the mod but not with it, that is a real bug; include the log.

**After a game update.**
These are binary patches against a specific build. A game update can shift method names or signatures, and then a plugin either does nothing (safe) or needs a rebuild. Rebuild against your own install is enough:

```bash
./build.sh                    # all three
./build.sh BotSeats           # one
./build.sh --no-install       # build into plugins/ only
```

---

# Building from source

Neither edition contains game code. The Xbox plugins compile against `Assembly-CSharp.dll`, `Fusion.*.dll` and `BepInEx.dll` from **your** install; the Steam edition patches **your** packed `Buckshot Roulette.exe`. That is both the legal way to do it and the only way to build against your exact game version.

## Xbox edition

You need the game itself (for its managed DLLs) and the .NET SDK.

**Layout:** the simplest arrangement is to clone this repository inside the game folder, so the script finds the game one level up:

```
C:\XboxGames\Buckshot Roulette\
  Content\
  modding\            <- this repository
    build.sh
    BotSeats\
    RoundRandomizer\
    AdrenalineFix\
```

**Build:**

```bash
# in Git Bash, from the repository root
./build.sh
```

That builds each project in Release, copies the DLLs into `plugins/`, and installs them into `Content\BepInEx\plugins\` if the game is there.

**If the repository lives somewhere else**, point the build at the game:

```bash
GAME_DIR="/c/XboxGames/Buckshot Roulette" ./build.sh
```

**If `dotnet` is not on your PATH**, point at an SDK:

```bash
DOTNET="/c/Program Files/dotnet/dotnet" ./build.sh
```

Each project targets `netstandard2.1`, references the game and BepInEx assemblies by path, and pulls nothing from NuGet — a `dotnet build` with no network access is enough. The `GameDir` MSBuild property (or the `BUCKSHOT_DIR` environment variable) overrides the game location for a plain `dotnet build` too.

**Individual projects** can be built directly after that:

```bash
dotnet build BotSeats/BotSeats.csproj -c Release -o BotSeats/out
```

## Steam edition

You need the game (it is patched, never modified) and Python 3.

```bash
cd steam-port
./build.sh                        # rebuild the patched copy
python tools/pck.py verify "../Buckshot Roulette_windows/Buckshot Roulette.exe" \
                          build/BuckshotRoulette-modded.exe --overlay overlay
```

`./build.sh` copies the original executable, rebuilds its pack with the overlay applied, verifies it, and writes the result into `steam-port/build/`. `verify` compares the result against the original entry by entry and should report `verified 3572 entries byte for byte` — one replaced file, everything else identical. It looks for the game at `../Buckshot Roulette_windows`; set `GAME=` to point it elsewhere, and `SKIP_VERIFY=1` to skip the comparison on a slow disk.

## How it works, briefly

- **Bot Seats (Xbox)** runs a second `NetworkRunner` inside the host process and switches Fusion to `PeerMode.Multiple` before any session starts, because that is what lets one process host and also connect. The bot runner is kept silent — it loads no scene and creates no objects — so only the host simulates its player. Every bot action is pushed through the game's existing action request funnel with the bot's seat as the requester, so the host validates it exactly like a human request, and every client gets the same replicated result. All patches are applied one class at a time so a single bad patch cannot silently disable the rest.
- **Bot Seats (Steam)** does the same job without a second network runner: the bots are seats, and every action is sent as the request a client would send (`pickup`, `shoot`, `look`, `grab`, `place`, `interact`, jammer confirm) into the host's own `VerifyPacket`. Illegal moves are refused exactly as they would be for a person. The brain lives in the host process and reads only public game state.
- **Round Randomizer** rolls a full-round plan. On Xbox it is written into a clone of `ActiveMatchSettings` and sent as the same compressed-JSON `RPC_SendMatchCustomizationSettings` payload the lobby uses; on Steam it is written into the active match customization dictionary before the round rolls, and the host ships the finished sequence. Either way the game's loader reads concrete `numLives`/`numBlanks`/`numItems` values instead of `-1` ("roll from preset") on every peer, with no client patches.
- **Adrenaline Fix** hooks the steal click, and holds or refreshes it depending on what the game is currently able to accept, replaying from `Update` once the steal view is live and no action is pending. It also hooks the briefcase request, so an empty pool skips that one grab instead of sending item type `-1` into `GrabItem`, and the grab message, so an invalid type never reaches `_activeRes.Instance`.

## Who needs which mod

Nothing here requires every player to install anything. That was a deliberate design constraint: a lobby where one person is modded and the rest are vanilla must still play correctly. It holds on both editions.

| Mod | Host | Joining players | Vanilla (unmodded) players |
| --- | --- | --- | --- |
| Bot Seats | **Required** | Nothing | Fully supported — bots are players at the table either way |
| Round Randomizer | **Required** | Nothing | Fully supported — they receive the numbers through the game's own settings |
| Adrenaline Fix (Xbox only) | Optional | Only players who want it | Fully supported — they simply keep the original bugs |

If you install Bot Seats or Round Randomizer on a client, it does nothing there: both refuse to run unless the local process is the host. That is safe, just pointless.

## Recommended setup

For a private lobby with bots and a friend, on either edition:

1. Install the host's edition: BepInEx 5 and all three DLLs (Xbox), or run `Install.bat` (Steam).
2. Xbox only: install `AdrenalineFix.dll` on the friend too, if they care about adrenaline working.
3. Seat two bots and keep one chair free for your friend — `ReserveSeats = 1` with `AutoFill = true` (Xbox), or `ReserveSeats = 1` and press `ADD BOTS` once your friend is in the lobby (Steam).
4. Leave Round Randomizer at its defaults; the 2–10 shell, 35–65% live spread is what the bots reason about best.
5. Host, invite, start.

## Notes

- **Xbox edition** tested against the Microsoft Store build as of late 2026: Unity 6 (`6000.2.x`), Photon Fusion, BepInEx 5.4.23.5.
- **Steam edition** targets the Godot 4.1.1 build currently on Steam (appid 2835570) and is **Experimental**: unit-tested, boot-tested and played in live lobbies, with the latest fixes still to be checked in play. `mpe.log` is the fastest way to report anything odd.
- Not affiliated with the game's developers or publishers. Use at your own risk, in private lobbies.
- No game assets, game code or decompiled assemblies are distributed here. The Steam edition's build script patches a copy of your own executable and writes it next to itself.
