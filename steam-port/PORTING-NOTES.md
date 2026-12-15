# Porting notes

How the Unity plugins map onto the Godot 4.1 Steam build, and why each decision
was made.

## Why not BepInEx / Harmony

The Microsoft Store build is Unity with Mono: plugins load as assemblies and
Harmony patches methods at runtime. The Steam build is a Godot 4.1.1 export —
GDScript, no Mono, no managed runtime to hook. There is nothing for BepInEx to
attach to.

## Why the exe has to be patched

The pack is embedded in the executable, not a separate `.pck`. Measured layout of
the shipped `Buckshot Roulette.exe`:

| Piece | Offset |
| --- | --- |
| `GDPC` header start | 57,826,816 |
| `file_base` (exe-absolute) | 58,282,384 |
| packed entries | 3572 |
| trailer | `u64 pack_size` + `u32 'GDPC'` at EOF |

Entry file position is `file_base + entry_offset`, matching
`PackedSourcePCK::try_open_pack` (`uint64_t ofs = file_base + f->get_64();`).
`tools/pck.py` rebuilds the pack at the same offset with the same
`u64 pack_size + 'GDPC'` trailer, so the exe stays bootable and the game never
notices.

`--main-pack` is not an alternative: the untouched pack booted through it fails
with `Corrupted header in binary project.binary (not ECFG)`, because the loader
is only happy with the embedded copy. That rules out the "keep a separate pack"
approach that would otherwise avoid touching the exe at all.

Rebuilds are content-addressed per entry: `build` reports
`verified 3572 entries byte for byte`, which means every packed file other than
`scripts/Steam.gd` is identical to the original.

## Where the hook lives

`res://scripts/Steam.gd` is the `GlobalSteam` autoload — the first script the
game runs, and it is not part of the multiplayer scenes, so patching it does not
disturb the lobby or match code. `BootMods()` at the end of `_ready()` stages
`<game>/mods/*.gd` into `user://mpe_mods/` and loads the manager from there.
Staging is deliberate: `load()` on an absolute filesystem path is not reliable in
an export, `user://` always is.

## Unity → Godot mapping

| Unity plugin | Unity mechanism | Godot equivalent used here |
| --- | --- | --- |
| BotSeats | extra Fusion clients in-process | lobby members + seats + client-shaped requests through the host verifier |
| BotSeatManager | Fusion runners, ready RPCs | lobby membership, arrival reports, item-phase requests |
| BotNames | `Random.Range` over a pool | same pool, `RandomNumberGenerator` |
| LobbyBotButton | uGUI canvas overlay | `CanvasLayer` + `Button`, bottom-left |
| LobbyGate | Harmony patch on `MPLobbyUIController` | bot ids added to `steam_id_version_checked_array` |
| BotBrain | Harmony hooks + action requests | requests only, plus polling of public game state |
| BotMind | pure C# model | pure GDScript model |
| RoundRandomizer | rewrite `MPMatchCustomizationSetting`, RPC to the table | write `active_match_customization_dictionary` before the round rolls |

### RoundRandomizer

`MP_RoundManager.GenerateRandomSequence()` builds the shells from
`active_match_customization_dictionary` and treats `-1` in a load as "roll from
the preset"; `GetRandomItemGrabAmount()` does the same for
`number_of_items`. Both run on the host only, and the host ships the finished
sequence to peers in packet 8. So writing the numbers into that same dictionary
is exactly what the lobby's own customizer does, and it needs no networking.

Planning happens in the lobby, before `MAIN_active_round_index` becomes 0, so
there is no race with the host rolling in the same frame.

### BotSeats — the lobby

This is the part that had to change most, because the Store build's bots were
Fusion peers and the Steam build's bots are not.

**The button.** `LobbyBotButton` drew a uGUI button and called
`FillEmptySeats()` / `DisconnectAll()`. The Godot port draws the same button on a
`CanvasLayer` and instead adds or removes entries in
`GlobalSteam.LOBBY_MEMBERS`. The game paints its player rows straight from that
list (`MP_LobbyUI.UpdatePlayerList`), so the bots show up by name and the host
sees a full table before pressing START.

**The gate.** The Store build needed `LobbyGate`, a Harmony patch that re-enabled
`MPLobbyUIController._startGameButton` because bot joins skipped the
"a player is joining" sequence. The Godot lobby computes its START visibility in
`MP_LobbyUI.CheckStartButton()` from `all_versions_matching`, which is
`CheckAllVersions()` — every id in `LOBBY_MEMBERS` must appear in
`GlobalVariables.steam_id_version_checked_array`. Adding the bot ids there is the
whole patch, expressed as game data rather than a code edit.

**The arrival.** `MemberChecker` refuses to start until
`amountOfPlayers_here == LOBBY_MEMBERS.size()`, and every member reports itself
with packet 4. A fake id sends nothing, so the mod feeds the host's own checker
for each bot as soon as `mp_main` is up: it appends the id to
`membersHere_list`, adds one to `amountOfPlayers_here` and calls
`UpdateMemberList()`. `MemberJoinedList(id)` is deliberately not used, because it
also broadcasts "update member list" with the host's count (humans + bots) and a
client compares that count with its own Steam member list, which holds real
players only - that is what showed "4 / 2" on the client's waiting screen while
the host read "4 / 4". The manager's `process_priority` is `-100`, so the report
lands before the checker's own `_process` runs that frame. `SetupDictionary()`
then shuffles the bots into sockets with everybody else.

**The cleanup.** Once the bot seats exist, the bots are removed from
`LOBBY_MEMBERS` again. Two reasons: `send_p2p_packet(0, …)` iterates that list on
every broadcast, and `LobbyManager.get_lobby_members()` rebuilds the list from
Steam on any lobby or persona event — which would look exactly like all the bots
leaving at once, and `MP_UserInstanceHandler.CheckLobbyMemberArray()` would then
tear their seats down mid-match. With the list holding only real players, a
refresh compares equal and the game's own disconnect handling keeps working.

The cost is that the in-game player list (the tab screen) does not show the bots:
it is painted from `LOBBY_MEMBERS` too. Health bars, name tags and turns are all
per-seat, so the table itself is correct.

**Names.** `SetupInstances()` names every seat with
`Steam.getFriendPersonaName(user_id)`, which cannot answer for a synthetic id, so
`bot_seats` writes `properties.user_name` again once the seat exists and repeats
it every tick (it is a plain assignment, and nothing else touches it).

**A client with the mod.** A vanilla client paints the lobby and the player
rows from its own `LOBBY_MEMBERS` and `Steam.getFriendPersonaName()`, so it
cannot show bots at all. The host therefore also sends the bot roster on Steam
P2P channel 1 (the game reads channel 0 only), unreliably, on change and every
1.5 s, as a gzipped `var_to_bytes` dictionary. A client that has the mod reads
it: it adds the bot rows to its lobby list under the host's names, clears them
from the list again when the match starts (`CheckLobbyMemberArray` would read a
bot row as a player who left and tear the seat down), names the bot seats and
nametags in the match and prints the host's total on its waiting screen. A
client without the mod never reads the channel and joins exactly as before; it
just shows real players only.

**Item phases.** A human's briefcase calls `GrabItemRequest` / `PlaceItemRequest`
on its own peer; the host can send the same requests for a bot's socket, and the
non-owner branch of each handler runs the hands, the case animation, the grid and
the inventory registration. The port keeps the original's timing: two seconds for
the case to open, 0.85 s between grabs, 0.85 s per placement (plus a beat for the
last one, which also returns the case), and a 20 s watchdog. A dead seat's flag is
cleared instead of driven, because the grab animation re-enables the third-person
animator and stands a corpse up.

### BotBrain — requests only

`BotBrain.cs` was a mix of Harmony hooks and direct action-manager calls. In the
Godot build there is no hook to install, so everything is derived from state the
host already owns, and everything it does is a request.

| Store build | Steam port |
| --- | --- |
| `_minds.Sync(...)` fed by `NoteReload`/`NoteDamage` hooks | `_watch_load()` detects a new `MAIN_active_sequence_dict`; `_track_damage()` diffs `health_current` |
| `NoteChamberFlipped` hooked to the host's invert call | the top shell changing type without the gun getting shorter |
| `MPActionManager.RPC_SendRequestToServer` | `mpe.request(alias, id, …)` |
| `MPTurnManager.EndTurn(...)` | `round_manager.UserEndTurn_Packet(socket, true, empty, -1)` |
| `MPTurnManager.RPC_Jammer(...)` | packet 24, the jammer's own confirm |
| `MPItemStealing` secondary request | packet 22 with `stealing_item: true` |
| `MPUserLook.SendRPC_Look` | packet 15 with the direction |
| `CreditBotsWhenActionsResolve` (Fusion ready quorum) | not needed: this build has no pending-action quorum |
| `MPItemManager.RPC_SendGrabItem/PlaceItem` | packets 17 / 19 (see Bot Seats) |

Requests used, and the gate each one has to pass in
`MP_PacketVerification.VerifyPacket`:

| ID | Request | Requires |
| --- | --- | --- |
| 10 | pickup shotgun | `!is_holding_shotgun`, turn is theirs, `has_turn` |
| 12 | shoot | `is_holding_shotgun`, turn is theirs, `has_turn` |
| 15 | look at user | `is_holding_shotgun` |
| 17 | grab item | `is_grabbing_items`, `!is_holding_item_to_place` |
| 19 | place item | `is_grabbing_items`, `is_holding_item_to_place` |
| 22 | interact with item | has the item, turn is theirs, `has_turn` (steals: `is_stealing_item`, the victim has the item) |
| 24 | secondary item interaction | `is_viewing_jammer`, `has_turn` |

Two details matter more than they look:

- The verifier reads the packet id **positionally** (`packet_data.values()[3]`),
  so the dictionary must keep `packet category`, `packet alias`, `sent_from`,
  `packet_id` in that order. `mpe.request()` builds it that way.
- `send_p2p_packet_directly_to_host()` verifies and then `PipeData()`s the result
  unconditionally, and `PipeData({})` indexes `values()[0]`. `mpe.request()`
  therefore verifies first and drops anything the game would refuse, instead of
  handing `PipeData` an empty dictionary.

Item ids come straight from `MP_ItemManager`: 1 handsaw, 2 magnifier, 3 jammer,
4 cigarettes, 5 beer, 6 phone, 7 medicine, 8 adrenaline, 9 inverter, 10 remote.
Medicine (and the non-existent handcuffs) are skipped; whether an item is usable
at all is asked of the game (`MP_GameStateManager.GetPropertyInvalidItems`), which
is what greys out a saw on a cut barrel or a jammer with no targets.

Two-step items are handled the way the Godot build actually implements them,
which differs from the Store build:

- **Adrenaline**: the use request runs `ChangeGameStateWithItem(8)`, which waits
  1.2 s, sets `is_stealing_item` and opens the selection. The steal is then a
  normal `interact with item request` with `stealing_item: true` — this is what
  `MP_ItemInteraction.InteractWithItemRequest(parent, is_stealing_item)` sends
  from a human's click. `MP_ItemStealing.StealItem()`'s secondary packet would be
  refused by this build's gate 24, which only opens for the jammer.
- **Jammer**: the use request sets `is_viewing_jammer`; the confirm is packet 24,
  the same one `MP_Jammer.ConfirmButton()` sends.

Because `GlobalVariables.timeouts_enabled` is false and this build has no pending
action, a two-step item that loses its target has nothing to release. The port
closes the interaction itself (`ReturnJammerAfterTimeout`, or clearing
`is_stealing_item` and lerping the camera home) and falls back on the brain's
15 s stuck-turn forfeit, which ends the turn on the bot's behalf the way the host
does for a player who left.

The animation constants are the original's, because they are the host's own
third-person timings: pickup 2.6 s, shot 4.6 s, item 4.6 s, quick aim 0.55 s, look
settle 1.0 s, steal 3.0 s, jammer boot 5.0 s, jammer exit 3.2 s, load settle
3.2 s. `ThinkDelay` is added on top of each, as in the original.

### BotMind

`BotMind.cs` (440 lines) is ported to `mods/bot_mind.gd`, logic for logic. The
translation choices, all forced by the engine:

| C# | GDScript |
| --- | --- |
| `List<ShellType?>` where null means unknown | `Array` of `"live"` / `"blank"` / `null` — the same strings `sequence_in_shotgun` holds, so no enum conversion at the call site |
| `int.MinValue` sentinel for "no value seen" | `NONE = -2147483648`, because `-1` is a real round index |
| `TopKnown(out ShellType)` | `top_known()` returning `{"known": bool, "type": String}` |
| properties (`LiveAtMost`, `Uncertain`, `LiveChance`, …) | functions, to keep call sites readable |
| `Sync(gameplay, observed, loadSerial, loadShells, loadLive)` | `sync(game_state, observed, load_serial, load_shells, load_live)`, duck-typed so a Dictionary can stand in for the manager in tests |

The one piece with no direct equivalent is `loadSerial`: the Unity build counted
reloads, the Godot build has no counter. It is derived instead from dictionary
identity — `is_same(sequence_dict, previous)` — because every load assigns a fresh
`MAIN_active_sequence_dict`, and the host then mutates that same dictionary as
shells are fired. That reproduces the original's intent exactly: a new gun resets
the count and forgets every position the bot had looked at.

`sync` is fed the shell the table watched leave the barrel from
`MAIN_shooter_shell` / `MAIN_shell_to_eject` (change-detected, so a repeated shell
type is treated as unseen rather than re-counted). `learn_top` is driven by the
magnifier's own reveal; `learn_position` is driven by the phone, reading the index
and shell the *game* picked (`MAIN_phone_verbal_index` /
`MAIN_phone_verbal_shell`) rather than rolling its own, so a bot hears exactly
what a human would have heard. `chamber_flipped()` is driven by watching the top
of the gun change type, which catches a human's inverter as well as a bot's;
it works on `top_known()`, so a chamber the count has already forced to blank
flips to live in the model, not only one a magnifier saw.

A sawed barrel is never tested on the bot's own head while the round is still a
guess: the dealer's gamble-saw also goes at the player only, so
`choose_shot_target()` sends a sawed unknown round to an opponent.

The model only uses public information: the loader's visible split
(`sequence_visible`), fired shells, the magnifier and phone results, and the
chamber flip. The shuffled `sequence_in_shotgun` is never read, and a
`sequence_visible` that does not describe the current gun leaves the count open
(0..shells) instead of falling back on it. Taking a stolen item never teaches the
chamber; only using it does.

### AdrenalineFix - not ported

The Store build refused a click while an adrenaline action was pending in
`MPInteractionManager.SendRPC_Interaction`; the plugin buffered the click and
replayed it. The Godot build has no pending action - `MP_InteractionManager._input`
calls `InteractWithItemRequest()` immediately - so that bug does not exist here and
the plugin was dropped from this port rather than rewritten.

## Verification

What was checked:

- `tools/run-tests.sh`, in a throwaway Godot 4.1 project:
  - `load-check`: all five mod files load and compile. This is deliberately
    stricter than `--check-only`, which passes a script that fails to compile (a
    duplicate member name, for instance) and would only show up as a silent
    "mod missing" at run time.
  - `mind_test`: 47 checks, 0 failures.
  - `brain_test`: 92 checks, 0 failures — target choice, opponent scoring, the
    sweep of glances, steal/jam target selection, turn-order danger and item
    choice, including the two deliberately probabilistic habits (magnifier on a
    level count, phone on a long gun) measured as a rate.
  - `lobby_test`: 40 checks, 0 failures — seating, the button, the arrival
    bookkeeping without a broadcast, and the client-side roster mirror.
- `tools/pck.py build` + `verify`: 3572 entries byte-for-byte identical, only
  `res://scripts/Steam.gd` replaced.
- Boot test: the patched exe starts from the game folder with no
  `project.binary` error and `user://mpe.log` records the mods loading.

What was not checked: a live multiplayer match. Starting one needs the lobby UI,
which cannot be driven without taking over the mouse and keyboard, so the button,
the seating, bot turns and the randomiser inside a real round are unverified in
play. `%APPDATA%\Godot\app_userdata\Buckshot Roulette\mpe.log` is the fastest way
to confirm them on the first real match: it logs the button press, each seat's
name, every request the brain sends and why it sent it.
