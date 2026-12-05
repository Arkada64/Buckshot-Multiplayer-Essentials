#!/usr/bin/env python3
"""Builds the Nexus Mods upload archives from the DLLs in plugins/.

    ./pack.sh                 # or: python pack.py
    GAME_DIR=... python pack.py

One archive per plugin, so a player can take one, two or all three, plus one
archive for the loader itself, because the Xbox / PC Game Pass install needs
BepInEx placed inside Content. Every archive unpacks straight into Content:

    dist/AdrenalineFix-0.2.3.zip            BepInEx/plugins/AdrenalineFix.dll + README.txt
    dist/BotSeats-0.8.12.zip                BepInEx/plugins/BotSeats.dll + README.txt
    dist/RoundRandomizer-0.2.2.zip          BepInEx/plugins/RoundRandomizer.dll + README.txt
    dist/BepInEx-5.4.23.5-x64-GamePass.zip  the unmodified loader + licenses
    dist/Buckshot-Multiplayer-Essentials-All-In-One.zip
                                            the loader and all three plugins together

No plugin archive contains another plugin, a config file or the game's files.
Archives are written with fixed timestamps, so the same DLLs always produce
the same bytes.
"""

import hashlib
import os
import re
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
GAME_DIR = Path(os.environ.get("GAME_DIR") or ROOT.parent).resolve()
CONTENT = GAME_DIR / "Content"
DIST = ROOT / "dist"

BEPINEX_VERSION = "5.4.23.5"
STAMP = (2026, 1, 1, 0, 0, 0)

PLUGIN_SOURCES = {
    "AdrenalineFix": "AdrenalineFixPlugin.cs",
    "BotSeats": "BotSeatsPlugin.cs",
    "RoundRandomizer": "RoundRandomizerPlugin.cs",
}

PLUGIN_README = """{title}{label}
{underline}

  Version {version}
  Buckshot Roulette - Microsoft Store / PC Game Pass build (Unity 6)
  Xbox edition of Buckshot Multiplayer Essentials

These files are for the Xbox / PC Game Pass build only. The Steam release is a
different game on a different engine, where a BepInEx DLL does nothing at all;
the same mods exist for Steam as a separate package (Install.bat plus plain .gd
mod files, no game data), described on the page.

WHO INSTALLS IT
{who}

REQUIREMENTS
  * Buckshot Roulette from the Xbox app / PC Game Pass. The game files live in
    ...\\XboxGames\\Buckshot Roulette\\Content.
  * BepInEx 5.4.23 x64 (Mono). If the game folder has no BepInEx folder yet,
    download "BepInEx 5 (x64) for the PC Game Pass build" from the same page
    first. BepInEx 6 is not supported.
  * Everyone in the lobby on the same game version. An update can change the
    methods these plugins patch; a plugin that no longer matches logs
    [patch] failed and does nothing rather than misbehaving.

INSTALL
  1. Close the game.
  2. Copy  BepInEx\\plugins\\{dll}  into
         ...\\XboxGames\\Buckshot Roulette\\Content\\BepInEx\\plugins\\
  3. Start the game.

CHECK IT LOADED
  ...\\Content\\BepInEx\\LogOutput.log should contain:
      Loading [{title} {version}]

{body}

UNINSTALL
  Delete {dll} from Content\\BepInEx\\plugins\\. Nothing else is changed.

Full documentation, source and the other plugins:
  https://github.com/Arkada64/Buckshot-Multiplayer-Essentials
"""

WHO = {
    "BotSeats": (
        "  The host only. Joining players, modded or not, install nothing for this\n"
        "  plugin - bots are ordinary network clients, so an unmodded lobby still\n"
        "  plays correctly."
    ),
    "RoundRandomizer": (
        "  The host only. Everyone else, modded or not, receives the rolled numbers\n"
        "  from the host through the game's own match customization message."
    ),
    "AdrenalineFix": (
        "  Every player who wants adrenaline and the item briefcase to work. It is\n"
        "  client-side and fixes your own clicks only, so one player having it is\n"
        "  enough for that player. Players without it keep the original bugs."
    ),
}

BODY = {
    "BotSeats": (
        "WHAT IT DOES\n"
        "  Fills the empty seats of a multiplayer lobby with computer-controlled\n"
        "  players, so a host can run a full table without waiting for friends.\n"
        "  Bots act through the host - no second copy of the game, nothing extra\n"
        "  for anyone else to download - and play with only what any player could\n"
        "  know: no peeking at shells, items or other seats' hands.\n"
        "\n"
        "USING IT\n"
        "  * In the lobby press ADD BOTS (or F8) to seat them; F9 disconnects them,\n"
        "    F10 toggles their ready state.\n"
        "  * Seats are filled up to MaxBots; ReserveSeats keeps chairs free for\n"
        "    people.\n"
        "  * Settings: BepInEx\\config\\buckshot.botseats.cfg, created on first run\n"
        "      [Bots]         MaxBots = 3, BrainEnabled = true, ThinkDelay = 1.2,\n"
        "                     TurnTimeout = 15\n"
        "      [Seating]      AutoFill = false, AutoFillDelay = 3, ReserveSeats = 0,\n"
        "                     MultiPeerSceneMode = true, SilentPuppets = true\n"
        "      [Diagnostics]  VerboseTicks = false\n"
        "\n"
        "LIMITATIONS\n"
        "  * Host only. Installed on a client it does nothing.\n"
        "  * Bots use beer, cigarettes, magnifier, handsaw, inverter, burner phone,\n"
        "    jammer, adrenaline and remote; they never use medicine or handcuffs.\n"
        "  * MultiPeerSceneMode (required for bots) drops the gameplay scene's\n"
        "    lightmap bake, so lightmapped surfaces - most visibly the building\n"
        "    exterior - render unlit white. Rendering only; seats, turns and\n"
        "    shooting are unaffected.\n"
        "  * Bots are not smart players, they are fair ones: a bot can still make\n"
        "    a losing choice, it just will not cheat."
    ),
    "RoundRandomizer": (
        "WHAT IT DOES\n"
        "  Rolls the round instead of using the game's fixed presets: how many\n"
        "  shells are loaded and how many of them are live, and how many items each\n"
        "  player starts with. The plan is sent through the game's own match\n"
        "  customization message, so every peer reads the same numbers, with no\n"
        "  client patches and no mod needed on anyone else's machine.\n"
        "\n"
        "SETTINGS\n"
        "  BepInEx\\config\\buckshot.roundrandomizer.cfg, created on first run:\n"
        "      [General]  Enabled = true, Verbose\n"
        "      [Items]    ItemsMin = 1, ItemsMax = 5\n"
        "      [Shells]   ShellsMin = 2, ShellsMax = 10, MinLivePercent = 35,\n"
        "                 MaxLivePercent = 65, AvoidEvenSplitPercent = 65,\n"
        "                 LopsidedPercent = 30\n"
        "  Verbose = true writes every rolled plan to the log with an [rr] prefix.\n"
        "\n"
        "LIMITATIONS\n"
        "  * Host only. Installed on a client it does nothing.\n"
        "  * It changes what the round is dealt, not the rules of the round: the\n"
        "    game's own turn order, items and damage are untouched."
    ),
    "AdrenalineFix": (
        "WHAT IT FIXES\n"
        "  Two clicks the game takes and gives nothing back for.\n"
        "\n"
        "  1. The adrenaline (steal) grid goes live from the animation's camera\n"
        "     event, while the action that played the adrenaline is still\n"
        "     registered as pending. A click inside that window is refused by the\n"
        "     game and thrown away: the grid stays open, the cursor is already\n"
        "     hidden, and the steal lands on a different item or is lost. This\n"
        "     plugin holds a click on an item that really exists and replays the\n"
        "     game's own steal call once the view is live and nothing is in\n"
        "     flight. A click on a slot that no longer holds anything refreshes\n"
        "     the grid instead of firing a request the host cannot resolve. There\n"
        "     is no timer that drops the held click.\n"
        "\n"
        "  2. The item briefcase can come up empty - every enabled item already\n"
        "     at its cap - and the game does not check. It sends the grab with\n"
        "     item type -1, the grab finds no item to spawn and throws, and the\n"
        "     box is left dead with the click spent. An empty pool now ignores\n"
        "     that one click instead: nothing is sent, nothing throws, the\n"
        "     briefcase stays usable, and the phase ends the way the round ends\n"
        "     it anyway. The grab message itself also refuses a malformed item\n"
        "     type before it can take the hand and the counters with it.\n"
        "\n"
        "USING IT\n"
        "  Nothing to configure and no hotkey: install it and play.\n"
        "\n"
        "LIMITATIONS\n"
        "  * Client-side only. It cannot fix a steal or a grab on someone else's\n"
        "    screen, and a player without it keeps the original bugs.\n"
        "  * It retries or refuses a click; it never invents an item. The pool it\n"
        "    checks is the game's own per-peer count, so a seat whose count reads\n"
        "    empty stays empty - what changes is that the click no longer breaks\n"
        "    the briefcase and no longer throws in the grab.\n"
        "  * It does not rework the server rule that refuses requests while\n"
        "    another action is pending; it waits and retries instead.\n"
        "  * Multiplayer only; single-player adrenaline is a different code path.\n"
        "  * Xbox only. The Steam build sends the steal immediately, so the click is\n"
        "    never dropped there and there is nothing to fix."
    ),
}

BEPINEX_README = """BepInEx {version} (x64, Mono) for the PC Game Pass build
=======================================================

  Version {version} - unmodified official BepInEx 5 release, packaged for
  Buckshot Roulette from the Microsoft Store / Xbox app.

This is the loader the plugins on this page need. You only need it once.

WHO NEEDS IT
  Anyone who wants to run a BepInEx plugin in this game. A player who runs no
  plugins does not need it, and it is not shared with the other players in a
  lobby - each person's copy only affects their own game.

INSTALL
  1. Close the game.
  2. Open the game folder. In the Xbox app: the game's ... menu > Manage >
     Files, or simply open  C:\\XboxGames\\Buckshot Roulette  and then Content.
     (WindowsApps is locked down; XboxGames is ordinary storage, which is why
     this works.)
  3. Extract this archive into Content, so that you end up with:
         Content\\winhttp.dll
         Content\\doorstop_config.ini
         Content\\.doorstop_version
         Content\\BepInEx\\core\\...
  4. Start the game once. BepInEx creates BepInEx\\config, BepInEx\\plugins and
     BepInEx\\LogOutput.log, and writes its banner into the log.
  5. Copy plugin DLLs into Content\\BepInEx\\plugins and start the game again.

XBOX EDITION ONLY
  The Steam release of Buckshot Roulette is a different game on a different
  engine: it has its own package and does not use BepInEx at all, so this
  loader is for the Microsoft Store / PC Game Pass build only.

LICENSING
  BepInEx 5 is MIT licensed. LICENSE-BepInEx.txt is the project's licence text,
  verbatim; THIRD-PARTY-NOTICES.txt covers the libraries inside core\\. Both
  travel with this archive because the licence requires the notice to stay.
  Source: https://github.com/BepInEx/BepInEx (branch v5-lts)

UNINSTALL
  Delete winhttp.dll, doorstop_config.ini, .doorstop_version and the BepInEx
  folder from Content. Nothing else in the game was touched.
"""

ALLINONE_README = """Buckshot Multiplayer Essentials - all in one
============================================

  Buckshot Roulette - Microsoft Store / PC Game Pass build (Unity 6)
  BepInEx {bepinex} x64, plus
    Adrenaline Fix {AdrenalineFix}   (Highly Recommend)
    Bot Seats {BotSeats}
    Round Randomizer {RoundRandomizer}

This is the Xbox edition, for the PC Game Pass build only. The Steam release is
a different game on a different engine, and these DLLs do nothing there; the
Steam edition has its own package (Install.bat plus .gd mod files, no game
data), described on the page.

Everything is already in this folder: the loader and all three plugins.

INSTALL - THREE STEPS
  1. Close the game.
  2. Copy EVERYTHING in this folder into
         C:\\XboxGames\\Buckshot Roulette\\Content\\
     so that you end up with  Content\\winhttp.dll, Content\\doorstop_config.ini,
     Content\\.doorstop_version  and  Content\\BepInEx\\...
     Dragging the files over the Content folder and letting Explorer merge them
     is enough. (WindowsApps is locked down; XboxGames is ordinary storage,
     which is why this works.)
  3. Start the game.

CHECK IT LOADED
  Content\\BepInEx\\LogOutput.log should contain:
      Loading [Adrenaline Fix {AdrenalineFix}]
      Loading [Bot Seats {BotSeats}]
      Loading [Round Randomizer {RoundRandomizer}]
  each followed by a line like  [patch] 1 applied, 0 failed.

WHAT IS IN HERE
  Adrenaline Fix    Highly Recommend. Every player. Makes the adrenaline
                    (steal) grid accept the click you actually made, and stops
                    an empty item briefcase from eating the click and dying.
                    No config, no hotkey.
  Bot Seats         Host only. Bots in the empty seats: the ADD BOTS button in
                    the lobby, or F8. Config: BepInEx\\config\\buckshot.botseats.cfg
  Round Randomizer  Host only. Shells and items rolled per load instead of the
                    fixed presets. Config:
                    BepInEx\\config\\buckshot.roundrandomizer.cfg

  Hosting? You want Bot Seats and Round Randomizer. Joining someone? You only
  need Adrenaline Fix - or leave all three installed, the other two refuse to
  run on a client. Nobody else has to install anything, and unmodded players
  can join a modded host.

  The other files: LICENSE-BepInEx.txt and THIRD-PARTY-NOTICES.txt. BepInEx 5
  is MIT licensed, so its notice has to travel with it.

UNINSTALL
  Delete the BepInEx folder, winhttp.dll, doorstop_config.ini and
  .doorstop_version from Content. Nothing else in the game was touched.

One plugin at a time, more detail and source:
  https://github.com/Arkada64/Buckshot-Multiplayer-Essentials
"""

NOTICES = """Third-party notices - BepInEx archive
=====================================

Everything in this archive is the official, unmodified BepInEx {version} x64
release (https://github.com/BepInEx/BepInEx, branch v5-lts). No source changes
were made and nothing was added to the loader.

BepInEx 5
  Copyright (c) 2018 Bepis and contributors
  MIT License - full text in LICENSE-BepInEx.txt, which is the LICENSE file of
  the 5.x branch this build comes from. (BepInEx 6, the IL2CPP-era line, is
  LGPL-2.1; nothing from it is in this archive.)
  The author asks for credit and a link back to the project - both travel with
  this archive and belong in the upload description.

Libraries bundled inside BepInEx\\core\\
  0Harmony.dll, 0Harmony20.dll, HarmonyXInterop.dll, BepInEx.Harmony.dll
      HarmonyX / Harmony - MIT License
      https://github.com/BepInEx/HarmonyX
      https://github.com/pardeike/Harmony
  Mono.Cecil.dll, Mono.Cecil.Mdb.dll, Mono.Cecil.Pdb.dll, Mono.Cecil.Rocks.dll
      Mono.Cecil - MIT License
      https://github.com/jbevain/cecil
  MonoMod.RuntimeDetour.dll, MonoMod.Utils.dll
      MonoMod - MIT License
      https://github.com/MonoMod/MonoMod
  BepInEx.dll, BepInEx.Preloader.dll
      Part of BepInEx - MIT License, as above.

Each library is redistributed unmodified under those terms, with its copyright
notice intact in the assembly metadata.
"""


def crlf(text):
    """Windows line endings, without doubling any the source already has."""
    return text.replace("\r\n", "\n").replace("\n", "\r\n")


def version_of(mod):
    source = (ROOT / mod / PLUGIN_SOURCES[mod]).read_text(encoding="utf-8")
    match = re.search(r'PluginVersion\s*=\s*"([^"]+)"', source)
    if not match:
        raise SystemExit(f"could not read the version from {mod}/{PLUGIN_SOURCES[mod]}")
    return match.group(1)


def put_bytes(archive, name, data, mode=0o644):
    info = zipfile.ZipInfo(name, date_time=STAMP)
    info.compress_type = zipfile.ZIP_DEFLATED
    info.external_attr = (0o100000 | mode) << 16
    archive.writestr(info, data, compresslevel=9)


def put_file(archive, path, name, mode=0o644):
    put_bytes(archive, name, Path(path).read_bytes(), mode)


def main():
    if not (ROOT / "plugins").is_dir():
        raise SystemExit("no plugins/ folder - run ./build.sh first")

    for mod in PLUGIN_SOURCES:
        if not (ROOT / "plugins" / f"{mod}.dll").is_file():
            raise SystemExit(f"missing plugins/{mod}.dll - run ./build.sh first")

    core = CONTENT / "BepInEx" / "core"
    if not core.is_dir():
        raise SystemExit(f"no loader at {core} - point GAME_DIR at the game folder")

    for name in ("winhttp.dll", "doorstop_config.ini", ".doorstop_version"):
        if not (CONTENT / name).is_file():
            raise SystemExit(f"missing {CONTENT / name} - point GAME_DIR at the game folder")

    DIST.mkdir(exist_ok=True)
    written = []

    for mod in ("AdrenalineFix", "BotSeats", "RoundRandomizer"):
        version = version_of(mod)
        dll = f"{mod}.dll"
        label = " (Highly Recommend)" if mod == "AdrenalineFix" else ""
        title = {
            "AdrenalineFix": "Adrenaline Fix",
            "BotSeats": "Bot Seats",
            "RoundRandomizer": "Round Randomizer",
        }[mod]
        readme = PLUGIN_README.format(
            title=title,
            label=label,
            underline="=" * (len(title) + len(label)),
            version=version,
            dll=dll,
            who=WHO[mod],
            body=BODY[mod],
        )
        target = DIST / f"{mod}-{version}.zip"
        with zipfile.ZipFile(target, "w") as archive:
            put_file(archive, ROOT / "plugins" / dll, f"BepInEx/plugins/{dll}")
            put_bytes(archive, "README.txt", crlf(readme).encode("utf-8"))
        written.append(target)

    combined = DIST / "Buckshot-Multiplayer-Essentials-All-In-One.zip"
    versions = {mod: version_of(mod) for mod in PLUGIN_SOURCES}
    with zipfile.ZipFile(combined, "w") as archive:
        put_bytes(
            archive,
            "README.txt",
            crlf(ALLINONE_README.format(bepinex=BEPINEX_VERSION, **versions)).encode("utf-8"),
        )
        for name in ("winhttp.dll", "doorstop_config.ini", ".doorstop_version"):
            put_file(archive, CONTENT / name, name)
        for file in sorted(core.iterdir()):
            if file.is_file():
                put_file(archive, file, f"BepInEx/core/{file.name}")
        for mod in ("AdrenalineFix", "BotSeats", "RoundRandomizer"):
            put_file(archive, ROOT / "plugins" / f"{mod}.dll", f"BepInEx/plugins/{mod}.dll")
        put_bytes(
            archive,
            "THIRD-PARTY-NOTICES.txt",
            crlf(NOTICES.format(version=BEPINEX_VERSION)).encode("utf-8"),
        )
        put_file(archive, ROOT / "third_party" / "BepInEx-LICENSE.txt", "LICENSE-BepInEx.txt")
    written.append(combined)

    target = DIST / f"BepInEx-{BEPINEX_VERSION}-x64-GamePass.zip"
    with zipfile.ZipFile(target, "w") as archive:
        for name in ("winhttp.dll", "doorstop_config.ini", ".doorstop_version"):
            put_file(archive, CONTENT / name, name)
        for file in sorted(core.iterdir()):
            if file.is_file():
                put_file(archive, file, f"BepInEx/core/{file.name}")
        put_bytes(
            archive,
            "README.txt",
            crlf(BEPINEX_README.format(version=BEPINEX_VERSION)).encode("utf-8"),
        )
        put_bytes(
            archive,
            "THIRD-PARTY-NOTICES.txt",
            crlf(NOTICES.format(version=BEPINEX_VERSION)).encode("utf-8"),
        )
        put_file(archive, ROOT / "third_party" / "BepInEx-LICENSE.txt", "LICENSE-BepInEx.txt")
    written.append(target)

    for path in written:
        digest = hashlib.sha256(path.read_bytes()).hexdigest()[:16]
        with zipfile.ZipFile(path) as archive:
            entries = len(archive.namelist())
        print(f"{path.name:44} {path.stat().st_size / 1024:8.1f} kB  {entries:2} files  sha256 {digest}")

    print(f"\n{len(written)} archives in {DIST}")


if __name__ == "__main__":
    main()
