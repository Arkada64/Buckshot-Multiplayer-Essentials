using System;
using System.Text;
using BepInEx;
using BepInEx.Configuration;
using BepInEx.Logging;
using HarmonyLib;
using UnityEngine;
using _2AwesomeStudio.Buckshot.Multiplayer;

namespace RoundRandomizer
{
    /// <summary>
    /// Host-side randomization of the multiplayer shell and item counts, sent through the game's own
    /// match-customization channel so that unmodded clients play the same numbers.
    ///
    /// The shell sequence itself is built locally by every peer and cannot be dictated over the
    /// network, but the numbers it is built *from* can: MPRoundManager.GetShellSequence reads
    /// matchShellLoadProperties[sequenceIndex].numLives / numBlanks, and SetNumItemsToGrab reads
    /// .numItems, from MPMatchCustomizationSetting - and that object is host-authoritative and
    /// shipped to every peer as compressed JSON by the game's own RPC. A value of -1 there means
    /// "roll from the hardcoded preset", so writing concrete numbers is exactly the path the lobby's
    /// match customization already uses.
    ///
    /// The host therefore rolls a plan per round and broadcasts it at round start, before any peer
    /// reaches the shotgun load. Nothing is patched on the receiving side, so a vanilla client needs
    /// no mod at all.
    /// </summary>
    [BepInPlugin(Guid, "Round Randomizer", PluginVersion)]
    public class RoundRandomizerPlugin : BaseUnityPlugin
    {
        public const string Guid = "buckshot.roundrandomizer";
        public const string PluginVersion = "0.2.2";

        internal static ManualLogSource L;

        internal static ConfigEntry<bool> Enabled;
        internal static ConfigEntry<bool> Verbose;
        internal static ConfigEntry<int> ItemsMin;
        internal static ConfigEntry<int> ItemsMax;
        internal static ConfigEntry<int> ShellsMin;
        internal static ConfigEntry<int> ShellsMax;
        internal static ConfigEntry<int> MinLivePercent;
        internal static ConfigEntry<int> MaxLivePercent;
        internal static ConfigEntry<int> AvoidEvenSplitPercent;
        internal static ConfigEntry<int> LopsidedPercent;

        private void Awake()
        {
            L = Logger;

            Enabled = Config.Bind("General", "Enabled", true,
                "Host rolls shell and item counts and sends them to the table through the match customization channel.");
            Verbose = Config.Bind("General", "Verbose", true,
                "Log the plan and the counts each peer reports using at shotgun load.");

            ItemsMin = Config.Bind("Items", "ItemsMin", 1,
                "Fewest items a player is told to grab in one item phase.");
            ItemsMax = Config.Bind("Items", "ItemsMax", 5,
                "Most items a player is told to grab in one item phase. The inventory holds eight.");

            ShellsMin = Config.Bind("Shells", "ShellsMin", 2,
                "Fewest shells loaded in one shotgun load. Two is the floor: every load keeps at " +
                "least one live and one blank shell.");
            ShellsMax = Config.Bind("Shells", "ShellsMax", 10,
                "Most shells loaded in one shotgun load. The loader has ten slots, so 10 is the ceiling.");

            MinLivePercent = Config.Bind("Shells", "MinLivePercent", 35,
                "Lowest share of live shells in a load, as a percentage of that load's total.");
            MaxLivePercent = Config.Bind("Shells", "MaxLivePercent", 65,
                "Highest share of live shells in a load, as a percentage of that load's total.");
            AvoidEvenSplitPercent = Config.Bind("Shells", "AvoidEvenSplitPercent", 65,
                "Chance to nudge an exactly even split (3/3, 4/4, 5/5) by one shell so the table stops reading every load as a perfect half.");
            LopsidedPercent = Config.Bind("Shells", "LopsidedPercent", 30,
                "Chance for a load to be visibly lopsided - roughly a third of the shells live, or that " +
                "share blank - instead of sitting near half. At least one of each kind is always kept.");

            L.LogInfo($"=== Round Randomizer {PluginVersion} (match customization) ===");
            L.LogInfo($"[rr] shells {ShellsMin.Value}-{ShellsMax.Value}, live {MinLivePercent.Value}-{MaxLivePercent.Value}%, " +
                $"lopsided {LopsidedPercent.Value}%, items {ItemsMin.Value}-{ItemsMax.Value} per player, enabled={Enabled.Value}");

            try
            {
                new Harmony(Guid).PatchAll(typeof(RoundRandomizerPlugin).Assembly);
                L.LogInfo("[patch] RoundRandomizer patches applied");
            }
            catch (Exception e)
            {
                L.LogError("[patch] RoundRandomizer failed: " + e);
            }
        }

        internal static void RollShells(System.Random rng, out int live, out int blank)
        {
            int min = Mathf.Clamp(ShellsMin.Value, 2, 10);
            int max = Mathf.Clamp(ShellsMax.Value, min, 10);
            int total = rng.Next(min, max + 1);

            int liveMin = Mathf.Max(1, Mathf.CeilToInt(total * Mathf.Clamp(MinLivePercent.Value, 1, 90) / 100f));
            int liveMax = Mathf.Min(total - 1, Mathf.FloorToInt(total * Mathf.Clamp(MaxLivePercent.Value, 10, 99) / 100f));
            if (liveMax < liveMin)
            {
                liveMax = liveMin;
            }

            live = rng.Next(liveMin, liveMax + 1);

            // A wide shell total is not enough on its own: with the live share kept near half, every
            // load still reads as "about half live" and the counts feel the same. A lopsided load
            // changes how the whole load has to be reasoned about, so some of them are forced.
            if (rng.Next(100) < Mathf.Clamp(LopsidedPercent.Value, 0, 90))
            {
                int few = Mathf.Max(1, Mathf.FloorToInt(total * 0.3f));
                int many = Mathf.Min(total - 1, Mathf.CeilToInt(total * 0.7f));
                live = rng.Next(2) == 0 ? rng.Next(1, few + 1) : rng.Next(many, total);
                blank = total - live;
                return;
            }

            if (total % 2 == 0 && live * 2 == total && rng.Next(100) < AvoidEvenSplitPercent.Value)
            {
                if (live - 1 >= liveMin)
                {
                    live--;
                }
                else if (live + 1 <= liveMax)
                {
                    live++;
                }
            }

            blank = total - live;
        }

        internal static int RollItems(System.Random rng)
        {
            int min = Mathf.Clamp(ItemsMin.Value, 0, 7);
            int max = Mathf.Clamp(ItemsMax.Value, min, 7);
            return rng.Next(min, max + 1);
        }

        /// <summary>
        /// Rolls one round's worth of loads on the host, installs the plan as the active match
        /// settings and ships it to the other peers. The plan is a clone, so the host's own lobby
        /// settings object is never modified and returning to the lobby shows the original values.
        /// </summary>
        internal static void PlanRound(MPRoundManager manager)
        {
            var gameplay = Refs.Play(manager);
            var customization = Refs.Custom(manager);

            if (gameplay == null || customization == null)
            {
                L.LogWarning("[rr] no gameplay/customization manager - this round stays vanilla");
                return;
            }

            var current = customization.ActiveMatchSettings;
            if (current == null || current.matchRoundProperties == null)
            {
                L.LogWarning("[rr] no active match settings - this round stays vanilla");
                return;
            }

            int roundIndex = gameplay.ActiveRoundIndex;
            var plan = current.Clone();
            var rng = new System.Random(unchecked(Environment.TickCount * 397 ^ (roundIndex + 1) * 7919));

            int planned = 0;

            for (int r = 0; r < plan.matchRoundProperties.Length; r++)
            {
                var roundProperty = plan.matchRoundProperties[r];
                if (roundProperty.roundIndex != roundIndex || roundProperty.matchShellLoadProperties == null)
                {
                    continue;
                }

                var loads = roundProperty.matchShellLoadProperties;
                int lastLive = -1;
                int lastBlank = -1;
                for (int i = 0; i < loads.Length; i++)
                {
                    int live = 0;
                    int blank = 0;
                    for (int attempt = 0; attempt < 5; attempt++)
                    {
                        RollShells(rng, out live, out blank);
                        if (live != lastLive || blank != lastBlank)
                        {
                            break;
                        }
                    }

                    lastLive = live;
                    lastBlank = blank;
                    int items = RollItems(rng);

                    loads[i].numLives = live;
                    loads[i].numBlanks = blank;
                    loads[i].numItems = items;
                    planned++;

                    if (Verbose.Value)
                    {
                        L.LogInfo($"[rr] round {roundIndex} load {loads[i].sequenceIndex}: {live + blank} shells " +
                            $"({live} live / {blank} blank), {items} item(s) per player");
                    }
                }
            }

            if (planned == 0)
            {
                L.LogWarning($"[rr] round {roundIndex} has no shell load settings to plan - leaving it vanilla");
                return;
            }

            customization.ActiveMatchSettings = plan;

            // The same payload the lobby sends. Receivers' handler just replaces their
            // ActiveMatchSettings with it, so a vanilla client plays these numbers without any mod.
            // Called directly rather than through SendMatchCustomizationSettings so the changes list
            // and the lobby's ActiveMatchSettingsSent event are left alone mid-match.
            byte[] payload = Encoding.UTF8.GetBytes(MPUtil.Compress(JsonUtility.ToJson(plan)));
            customization.RPC_SendMatchCustomizationSettings(payload);

            L.LogInfo($"[rr] round {roundIndex}: sent {planned} load plan(s) to the table");
        }
    }

    /// <summary>Private-field access shared by the patches.</summary>
    internal static class Refs
    {
        private static readonly AccessTools.FieldRef<MPRoundManager, MPGameplayManager> GameplayField =
            AccessTools.FieldRefAccess<MPRoundManager, MPGameplayManager>("_gameplayManager");

        private static readonly AccessTools.FieldRef<MPRoundManager, MPMatchCustomizationManager> CustomizationField =
            AccessTools.FieldRefAccess<MPRoundManager, MPMatchCustomizationManager>("_matchCustomizationManager");

        internal static MPGameplayManager Play(MPRoundManager manager)
        {
            try
            {
                var found = GameplayField(manager);
                if (found != null)
                {
                    return found;
                }
            }
            catch (Exception)
            {
            }

            return UnityEngine.Object.FindFirstObjectByType<MPGameplayManager>();
        }

        internal static MPMatchCustomizationManager Custom(MPRoundManager manager)
        {
            try
            {
                var found = CustomizationField(manager);
                if (found != null)
                {
                    return found;
                }
            }
            catch (Exception)
            {
            }

            return UnityEngine.Object.FindFirstObjectByType<MPMatchCustomizationManager>();
        }
    }

    /// <summary>
    /// Round start is the earliest point the round index is already advanced and the latest point
    /// that is still seconds ahead of the item phase, so it is where the host installs the plan.
    /// </summary>
    [HarmonyPatch(typeof(MPRoundManager), "SetRoundHealth")]
    internal static class PatchPlanRound
    {
        private static void Postfix(MPRoundManager __instance)
        {
            if (!RoundRandomizerPlugin.Enabled.Value)
            {
                return;
            }

            try
            {
                if (__instance == null || __instance.Runner == null || !__instance.Runner.IsServer)
                {
                    return;
                }

                RoundRandomizerPlugin.PlanRound(__instance);
            }
            catch (Exception e)
            {
                RoundRandomizerPlugin.L.LogWarning("[rr] planning failed, round stays vanilla: " + e);
            }
        }
    }

    /// <summary>
    /// Reports the numbers this peer is actually about to load. If a peer logs the vanilla random
    /// pair instead of the plan, the broadcast did not arrive before the shotgun load - which is the
    /// one timing failure this design can have.
    /// </summary>
    [HarmonyPatch(typeof(MPRoundManager), "GetShellSequence")]
    internal static class PatchLogLoad
    {
        private static void Prefix(MPRoundManager __instance)
        {
            if (!RoundRandomizerPlugin.Enabled.Value || !RoundRandomizerPlugin.Verbose.Value)
            {
                return;
            }

            try
            {
                var gameplay = Refs.Play(__instance);
                var customization = Refs.Custom(__instance);
                if (gameplay == null || customization == null || customization.ActiveMatchSettings == null)
                {
                    return;
                }

                int round = gameplay.ActiveRoundIndex;
                int sequence = gameplay.ActiveSequenceIndexToPull;
                var load = customization.ActiveMatchSettings.GetMatchShellLoadProperty(round, sequence);

                if (load.numLives < 0 || load.numBlanks < 0)
                {
                    RoundRandomizerPlugin.L.LogWarning($"[rr] load r{round}/{sequence}: vanilla random pair " +
                        "(the plan did not arrive before this load)");
                    return;
                }

                RoundRandomizerPlugin.L.LogInfo($"[rr] load r{round}/{sequence}: {load.numLives + load.numBlanks} shells " +
                    $"({load.numLives} live / {load.numBlanks} blank), {load.numItems} item(s) per player");
            }
            catch (Exception e)
            {
                RoundRandomizerPlugin.L.LogWarning("[rr] load report failed: " + e.Message);
            }
        }
    }
}
