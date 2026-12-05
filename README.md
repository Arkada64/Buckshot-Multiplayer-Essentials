# Buckshot Multiplayer Essentials

Three BepInEx 5 plugins for **Buckshot Roulette multiplayer**: bot seats for empty chairs, per-load shell and item randomization, and a fix for the adrenaline steal grid.

> ## ⚠️ Microsoft Store / PC Game Pass build only
>
> These plugins are compiled against the **Unity 6 + Photon Fusion** build that ships with **Xbox / PC Game Pass** (`Content\BuckshotRoulette.exe`, Mono, `Assembly-CSharp.dll`).
>
> They **do not work on the Steam build**. Steam's version is a different game engine (Godot 4 / GDScript) with different class names, different networking and different item code. The DLLs will not load there and there is nothing to patch. There is no Steam version of these mods, and none is planned here.
>
> If you are on Steam: this repository is not for you, and installing it will do nothing at all.

Everything here is **multiplayer only** (except the single-player game itself, which needs none of it), and every plugin is host-authoritative in the way described below. Nothing is sent to a server you do not control, nothing phones home, and no mod is required on players who only want to join your lobby.

---

## Contents

| Plugin | Version | What it is | Install on |
| --- | --- | --- | --- |
| **Bot Seats** (`BotSeats.dll`) | 0.8.12 | Adds computer-controlled players to empty seats in a host's lobby | Host only |
| **Round Randomizer** (`RoundRandomizer.dll`) | 0.2.1 | Randomizes shells per load and items per player, for every peer | Host only |
| **Adrenaline Fix** (`AdrenalineFix.dll`) | 0.1.1 | Makes the adrenaline steal grid accept clicks reliably — **Highly Recommend** | Every player who wants the fix |

Ready-built DLLs are in [`plugins/`](plugins). Source for each is in its own folder, with the build script at the repository root.

### Ready-to-upload packages

`./pack.sh` (or `python pack.py`) turns the DLLs in `plugins/` into the archives in `dist/`. The all-in-one is the one to upload as the main file and the one to point people at: one download, drag the contents into `Content`, done. The per-plugin archives are there for someone who wants only adrenaline, or for separate Nexus pages.

| Archive | Contains | Take it if |
| --- | --- | --- |
| `Buckshot-Multiplayer-Essentials-All-In-One.zip` | the loader **and** all three plugins: `winhttp.dll`, `doorstop_config.ini`, `.doorstop_version`, `BepInEx\core`, `BepInEx\plugins\*.dll` | **start here** — one download, one drag into `Content` |
| `BepInEx-5.4.23.5-x64-GamePass.zip` | unmodified BepInEx 5.4.23.5 x64: `winhttp.dll`, `doorstop_config.ini`, `.doorstop_version`, `BepInEx\core` | you have no BepInEx yet (once) |
| `AdrenalineFix-0.1.1.zip` | `BepInEx\plugins\AdrenalineFix.dll` | **Highly Recommend** — every player |
| `BotSeats-0.8.12.zip` | `BepInEx\plugins\BotSeats.dll` | you are the host |
| `RoundRandomizer-0.2.1.zip` | `BepInEx\plugins\RoundRandomizer.dll` | you are the host |

Every archive unpacks straight into `Content` and carries its own `README.txt` with the install steps, the settings and the limitations — extract, drag, play, with no config editing and nothing to enable. Apart from the all-in-one, no archive contains another plugin, a config file or anything of the game's, so any one of them can be uploaded and installed on its own.

The loader archive ships `LICENSE-BepInEx.txt` and `THIRD-PARTY-NOTICES.txt` because BepInEx 5 is MIT licensed: the copyright notice has to travel with the binaries, and the binaries here are the official release, unmodified. That is also why bundling it is allowed at all.

The archives are build output, not repository content — `dist/` is ignored by git.

---

## Requirements

- **Buckshot Roulette, Microsoft Store / PC Game Pass version.** Installed through the Xbox app, normally at
  `C:\XboxGames\Buckshot Roulette`, with the game files in the `Content` subfolder.
  The `XboxGames` folder is ordinary writable storage, so mods can be installed there — unlike `WindowsApps`.
- **BepInEx 5.4.23 x64 (Mono)** — the `BepInEx_win_x64_5.4.23.x.zip` build. BepInEx 6 (IL2CPP or Mono) is **not** supported; the game is a Mono build and these plugins are BepInEx 5 plugins.
- Everyone in the lobby on the **same game version**. Updates to the game can change the methods these plugins patch; see [Troubleshooting](#troubleshooting).

---

## Install

1. **Close the game.**

2. **Install BepInEx 5** into the game folder. Extract the BepInEx zip so that these end up next to `BuckshotRoulette.exe`:

   ```
   Content\
     BuckshotRoulette.exe
     winhttp.dll
     doorstop_config.ini
     BepInEx\
       core\
       plugins\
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
   [Info   :   BepInEx] Loading [Adrenaline Fix 0.1.1]
   [Info   :Adrenaline Fix] === Adrenaline Fix 0.1.1 ===
   [Info   :Adrenaline Fix] [patch] 1 applied, 0 failed
   [Info   :   BepInEx] Loading [Bot Seats 0.8.12]
   [Info   : Bot Seats] === BotSeats 0.8.12 ===
   [Info   : Bot Seats] [patch] 17 applied, 0 failed
   [Info   :   BepInEx] Loading [Round Randomizer 0.2.1]
   [Info   :Round Randomizer] [rr] shells 4-10, live 35-65%, lopsided 30%, items 1-5 per player, enabled=True
   ```

   `17 applied, 0 failed` is a healthy Bot Seats load. A plugin that is missing from the log did not load at all, which almost always means BepInEx is not installed where the game starts from.

Per-plugin settings are created on first run in `Content\BepInEx\config\`, one `.cfg` per plugin. Edit them with the game closed; the values are read at startup.

---

## Who needs which mod

Nothing here requires every player to install anything. That was a deliberate design constraint: a lobby where one person is modded and the rest are vanilla must still play correctly.

| Mod | Host | Joining players | Vanilla (unmodded) players |
| --- | --- | --- | --- |
| Bot Seats | **Required** | Nothing | Fully supported — bots are ordinary network clients |
| Round Randomizer | **Required** | Nothing | Fully supported — they receive the numbers through the game's own settings message |
| Adrenaline Fix | Optional | **Highly Recommend** for every player | Fully supported — they simply keep the original bug |

If you install Bot Seats or Round Randomizer on a client, it does nothing there: both refuse to run unless the local process is the host. That is safe, just pointless.

---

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

### Limitations

- **Host only.** The host creates and drives the bots. Clients cannot add bots to someone else's lobby. If the host leaves, the bots leave with them.
- **Bots are real clients.** They occupy player slots, appear to the game as players, and use host CPU and bandwidth. A host running two bots is running three game clients in one process.
- **They are not experts.** They play fair, so they are wrong at the same rate an attentive person is wrong: they can misjudge a gun, make a losing call and get shot. They do not read chat, do not vote, do not emote, and cannot be talked to.
- **They do not use every item.** Medicine and handcuffs are ignored. Beers are capped at three per turn segment.
- **The white building.** With `MultiPeerSceneMode` on — required for bots — the gameplay scene's lightmap bake is dropped when the scene reloads, so lightmapped surfaces (most visibly the building exterior) render unlit white. This is a rendering-only issue: seats, turns and shooting are unaffected. Caching the bake, restoring it after the reload, re-binding the renderers and re-writing the bindings for twenty seconds afterwards were all tried and none worked — the room's renderers are built after the bake returns and never join the lightmap batch. It is left as a known cosmetic limitation rather than dead code.
- **The gun can change hands after a reload.** When a load begins, the game hands the first turn to its own first-turn seat, and if the previous turn ended on an empty gun that seat may not be the player who was shooting. The shotgun therefore rotates when it refills, sometimes toward a seat that was not expecting it. This is the game's behaviour, not the mod's, and every peer — modded or not — computes it identically, so the gun position and the seat lights stay in agreement. Keeping the turn on the shooter across a reload would change replicated turn data that vanilla clients also read, which would desync them; it is deliberately not done.
- **Same game version required.** A bot's connection token carries the build's platform version. Hosting a bot session with players on a different game build makes the connection fail (visible as `[connect]`/`[connect failed]` lines in the log).
- **Not compatible with other bot mods.** Anything else that inserts players, fakes players or drives turns will fight this one.

---

## Round Randomizer

`RoundRandomizer.dll` · host-side randomization of shells and items that vanilla clients still play.

### What it does

The multiplayer match normally uses whatever shell and item counts the host's match customization says. This plugin rolls a fresh plan for every load in every round and sends it to the table **through the game's own match-customization channel**, the same compressed-JSON message the lobby uses when you change settings.

That is the important part: nothing is patched on the receiving side and no client needs the mod. The host installs the rolled numbers as the active match settings and broadcasts them; every peer, modded or vanilla, then builds the load from those numbers because that is what the game already does with them.

Default behaviour, per load:

- **4–10 shells**, in total.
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
| Shells | `ShellsMin` | `4` | Fewest shells in one load. |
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

---

## Adrenaline Fix

`AdrenalineFix.dll` · makes the adrenaline steal grid accept the click you actually made. **Highly Recommend.**

### What it does

The steal (adrenaline) grid goes live from the adrenaline animation's camera event — but at that moment the action that started the adrenaline is still registered as pending. A click inside that window reaches the game's steal handler and is thrown away because a request is already in flight. The grid stays open, the click has already hidden the cursor, and the item that was aimed at looks dead. The steal then lands on a different item, or is lost entirely.

This plugin fixes the interaction instead of the timing:

- **A click that arrives too early is held and replayed** the moment the steal view is live, nothing is in flight and the camera has settled — using the game's own call with the same owner and grid, so its mapping is untouched.
- **A click on a slot that no longer holds an item** refreshes the steal grid instead of firing a request the host cannot resolve.
- **A steal session left pending for more than five seconds** is unstuck, so the whole grid cannot stay unclickable for the rest of the match.

It is deliberately conservative: a held click has no expiry and is retried for as long as the steal view is open or still opening, it never invents an item or a target, and it never overrides the host — it only retries a legitimate click once the game is ready to accept it.

### Using it

Install it and play. There is no button, no hotkey and no config file. It applies on your own client only, to your own steal; other players see your steal exactly as they would normally.

Install it on any player who cares about adrenaline working — **Highly Recommend**. Players without it keep the original behaviour, which is harmless to everyone else.

### Limitations

- **Client-side only.** It cannot help a steal on someone else's screen, and a player who has not installed it still gets the original lost-click bug.
- **A workaround, not a rework.** The server still refuses requests made while another action is pending; the plugin simply waits and retries instead of letting the click die. If the game has already consumed the steal, or the item is gone from the grid, nothing can recover it.
- **One held click, no timer.** A held click is not thrown away after a fixed number of seconds: it is sent once the steal view is live and nothing is in flight, and dropped only if that view has come and gone or the slot no longer holds an item. Mashing the grid does not queue a line of steals; the first valid click is the one that is replayed.
- **Multiplayer only.** The single-player adrenaline is a different code path and is not touched.
- **Game updates.** It patches one method (`MPItemInteraction.StealItemAtIndex`). If a game update renames or reshapes it, the plugin logs `[patch] failed` and does nothing rather than misbehaving.

---

## Recommended setup

For a private lobby with bots and a friend:

1. Install BepInEx 5 and all three DLLs on the host.
2. Install `AdrenalineFix.dll` on the friend too, if they care about adrenaline working.
3. Set `AutoFill = true`, `MaxBots = 2`, `ReserveSeats = 1` in `buckshot.botseats.cfg` so two bots join when you reach the lobby and one chair stays free for your friend.
4. Leave Round Randomizer at its defaults; the 4–10 shell, 35–65% live spread is what the bots reason about best.
5. Host, invite, start.

---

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

## Building from source

You need the game itself (for its managed DLLs) and the .NET SDK. No game code is included in this repository — the plugins are compiled against `Assembly-CSharp.dll`, `Fusion.*.dll` and `BepInEx.dll` from **your** install, which is both the legal way to do it and the only way to build against your exact game version.

**Layout:** the simplest arrangement is to clone this repository inside the game folder, so the script finds the game one level up:

```
C:\XboxGames\Buckshot Roulette\
  Content\
  modding\            <- this repository
    build.sh
    pack.sh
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

**Packaging for upload (optional).** `./pack.sh` builds the archives in `dist/` from the DLLs in `plugins/` — one per plugin, plus the loader copied from your own BepInEx install. It needs Python 3; `GAME_DIR` and `PYTHON` behave as they do for `build.sh`.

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

---

## How it works, briefly

- **Bot Seats** runs a second `NetworkRunner` inside the host process and switches Fusion to `PeerMode.Multiple` before any session starts, because that is what lets one process host and also connect. The bot runner is kept silent — it loads no scene and creates no objects — so only the host simulates its player. Every bot action is pushed through the game's existing action request funnel with the bot's seat as the requester, so the host validates it exactly like a human request, and every client gets the same replicated result. All patches are applied one class at a time so a single bad patch cannot silently disable the rest.
- **Round Randomizer** hooks round start, rolls a full-round plan, writes it into a clone of `ActiveMatchSettings`, and sends the same compressed-JSON `RPC_SendMatchCustomizationSettings` payload the lobby uses. The game's own loader then reads concrete `numLives`/`numBlanks`/`numItems` values instead of `-1` ("roll from preset"), on every peer, with no client patches.
- **Adrenaline Fix** hooks the steal click, and holds or refreshes it depending on what the game is currently able to accept, replaying from `Update` once the steal view is live and no action is pending.

None of the three modifies the game's files, and none of them talks to anything outside your own session.

---

## Notes

- Tested against the Microsoft Store build as of late 2026: Unity 6 (`6000.2.x`), Photon Fusion, BepInEx 5.4.23.5.
- Not affiliated with the game's developers or publishers. Use at your own risk, in private lobbies.
- No game assets, game code or decompiled assemblies are distributed here.
