using System;
using System.Linq;
using HarmonyLib;
using UnityEngine;
using _2AwesomeStudio.Buckshot.Multiplayer;

namespace BotSeats
{
    /// <summary>
    /// The lobby only re-enables its START button at the end of the "a player is joining" sequence:
    /// ConnectionRequested hides it, then StartJoiningDotsSequence waits for the join, waits another
    /// 3 seconds and turns it back on. We skip that sequence for bot connections, so the button was
    /// left hidden with bots in the lobby and the host could not start.
    ///
    /// This drives the same end state the sequence would have produced, without the dots.
    /// </summary>
    internal static class LobbyGate
    {
        private static readonly System.Reflection.FieldInfo StartButtonField =
            AccessTools.Field(typeof(MPLobbyUIController), "_startGameButton");

        private static readonly System.Reflection.FieldInfo JoiningDotsField =
            AccessTools.Field(typeof(MPLobbyUIController), "_joiningDots");

        private static readonly System.Reflection.FieldInfo FinishedJoiningField =
            AccessTools.Field(typeof(MPLobbyUIController), "_playerFinishedJoining");

        private static bool _loggedStart;

        internal static void Tick()
        {
            if (!MPState.IsMultiplayer || !MPState.IsServer || MPState.IsInGameplayScene)
            {
                _loggedStart = false;
                return;
            }

            if (BotSeatsPlugin.Seats == null || BotSeatsPlugin.Seats.Seats.Count == 0)
            {
                return;
            }

            var mgr = BotSeatsPlugin.Find<MPGlobalManager>();
            int players = mgr?.Runner == null ? 0 : mgr.Runner.ActivePlayers.Count();
            if (players < 2)
            {
                return;
            }

            var ui = BotSeatsPlugin.Find<MPLobbyUIController>();
            if (ui == null)
            {
                return;
            }

            try
            {
                if (JoiningDotsField?.GetValue(ui) is GameObject dots && dots.activeSelf)
                {
                    dots.SetActive(false);
                }

                if (FinishedJoiningField?.GetValue(ui) is bool finished && !finished)
                {
                    FinishedJoiningField.SetValue(ui, true);
                }

                if (StartButtonField?.GetValue(ui) is GameObject start && !start.activeSelf)
                {
                    start.SetActive(true);
                    if (!_loggedStart)
                    {
                        _loggedStart = true;
                        BotSeatsPlugin.L.LogInfo($"[lobby] start button enabled with {players} players");
                    }
                }
            }
            catch (Exception e)
            {
                BotSeatsPlugin.L.LogWarning("[lobby] start button gate failed: " + e.Message);
            }
        }
    }
}
