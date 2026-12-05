using System;
using BepInEx;
using BepInEx.Logging;
using Cysharp.Threading.Tasks;
using HarmonyLib;
using UnityEngine;
using _2AwesomeStudio.Buckshot.Multiplayer;

namespace AdrenalineFix
{
    /// <summary>
    /// Repairs the adrenaline (steal) pick.
    ///
    /// The steal grid goes live from the adrenaline animation's camera event, but the action that
    /// played the adrenaline is still registered as pending at that moment. A click inside that
    /// window reaches MPItemInteraction.StealItemAtIndex and dies inside
    /// MPInteractionManager.SendRPC_Interaction, which refuses to send while a request is in flight.
    /// The steal view stays open, the click has already hidden the cursor, and the item that was
    /// aimed at looks dead - so the adrenaline ends up spent on a different item or lost.
    ///
    /// Here a click on an item that really exists is held and replayed the moment the steal view is
    /// live and nothing is in flight. The hold has no expiry: it waits for the steal view instead of
    /// dropping the click after a fixed number of seconds, and it is only discarded when the steal
    /// view has come and gone, or when the slot no longer holds an item. A click on an item that is
    /// already gone refreshes the steal grid instead of firing a request the server cannot resolve,
    /// and a steal session left pending for too long is unstuck rather than leaving the whole grid
    /// unclickable.
    ///
    /// The second repair is the item briefcase. GrabItemRequest hands out a random item from a pool
    /// the game keeps per peer, and that pool can come up empty - every enabled item either at the
    /// table's cap or at the seat's own cap. The request does not check for that: it sends
    /// MPItemManager.RPC_SendGrabItem with item type -1, GrabItem finds no resource for it and throws
    /// on _activeRes.Instance, and by then the briefcase and the item grid are already disabled. The
    /// click is gone, nothing is in hand, and the box sits dead until the phase times out. An empty
    /// pool now ignores that one click: nothing is sent, nothing throws, the briefcase is left as it
    /// was, and the phase ends the way the round ends it anyway (last placement, or its own timeout).
    /// It deliberately does not report the seat as finished - that pool is the same per-peer counter
    /// the game drifts on, and a client marked done there would lose every pick it still had.
    /// The RPC itself refuses an invalid item type, so a grab
    /// that still arrives malformed cannot take the hand and the counters with it. That refusal is
    /// deliberately payload-only: checking the local resource list would let one peer refuse a grab
    /// another accepts and desync the inventory.
    /// </summary>
    [BepInPlugin("buckshot.adrenalinefix", "Adrenaline Fix", PluginVersion)]
    public class AdrenalineFixPlugin : BaseUnityPlugin
    {
        public const string PluginVersion = "0.2.3";

        internal static AdrenalineFixPlugin Instance;
        internal static ManualLogSource L;

        /// <summary>A steal that stays pending this long is not going to resolve by itself.</summary>
        private const float StuckSeconds = 5f;

        private static readonly System.Reflection.FieldInfo GridPanelsField =
            AccessTools.Field(typeof(MPItemInteraction), "_itemGridPanels");

        private static bool _held;
        private static bool _heldSawStealing;
        private static int _heldOwner;
        private static int _heldGrid;
        private static int _heldReplays;

        private static float _stealingSince = -1f;
        private static bool _wasStealing;

        private void Awake()
        {
            Instance = this;
            L = Logger;
            L.LogInfo($"=== Adrenaline Fix {PluginVersion} ===");

            try
            {
                var harmony = new Harmony("buckshot.adrenalinefix");
                harmony.PatchAll(typeof(PatchStealClick));
                harmony.PatchAll(typeof(PatchGrabRequest));
                harmony.PatchAll(typeof(PatchGrabRpc));
                L.LogInfo("[patch] 3 applied, 0 failed");
            }
            catch (Exception e)
            {
                L.LogError("[patch] failed: " + e);
            }
        }

        private void Update()
        {
            ReplayHeldClick();
            UnstickStealSession();
        }

        /// <summary>
        /// Re-sends a click that arrived before the steal view was ready. The same call the button
        /// would have made, with the same owner and grid, so the game's own mapping is untouched.
        /// </summary>
        private void ReplayHeldClick()
        {
            if (!_held)
            {
                return;
            }

            var interaction = UnityEngine.Object.FindFirstObjectByType<MPItemInteraction>();
            if (interaction == null)
            {
                return;
            }

            var references = interaction.ReferenceManager;
            if (references == null)
            {
                return;
            }

            var permissions = references.GetManager<MPUserPermissionManager>();
            if (permissions == null)
            {
                return;
            }

            if (!permissions.IsStealingItem)
            {
                if (_heldSawStealing)
                {
                    // The steal view was live and is now closed without the click being used: the
                    // session is over, so there is nothing left to send. No timer is involved.
                    _held = false;
                    L.LogInfo($"[steal] steal view closed before the click could be sent - dropped seat {_heldOwner} slot {_heldGrid}");
                }

                // Otherwise the view has not gone live yet; the whole point of holding is to wait.
                return;
            }

            _heldSawStealing = true;

            if (permissions.HasPendingRPC || CameraTweening(references))
            {
                return;
            }

            int owner = _heldOwner;
            int grid = _heldGrid;

            if (GridItem(interaction, owner, grid) == null)
            {
                _held = false;
                L.LogInfo($"[steal] seat {owner} slot {grid} no longer holds an item - dropped");
                return;
            }

            _held = false;
            _heldReplays++;

            try
            {
                L.LogInfo($"[steal] replaying seat {owner} slot {grid}");
                interaction.StealItemAtIndex(owner, grid);
            }
            catch (Exception e)
            {
                L.LogWarning("[steal] replay failed: " + e.Message);
            }
        }

        private void UnstickStealSession()
        {
            var interaction = UnityEngine.Object.FindFirstObjectByType<MPItemInteraction>();
            var references = interaction != null ? interaction.ReferenceManager : null;
            var permissions = references != null ? references.GetManager<MPUserPermissionManager>() : null;

            if (permissions == null || !permissions.IsStealingItem)
            {
                _wasStealing = false;
                _stealingSince = -1f;
                return;
            }

            float now = Time.realtimeSinceStartup;
            if (!_wasStealing)
            {
                _wasStealing = true;
                _stealingSince = now;
                return;
            }

            if (!permissions.HasPendingRPC)
            {
                // Normal: the steal is live and the grid is usable again.
                _stealingSince = now;
                return;
            }

            if (now - _stealingSince < StuckSeconds)
            {
                return;
            }

            _stealingSince = now;
            L.LogWarning("[steal] pending action never cleared while stealing - unsticking the grid");

            try
            {
                permissions.ResetPendingRPC(false);
                interaction.ToggleItemStealView(true);
            }
            catch (Exception e)
            {
                L.LogWarning("[steal] unstuck failed: " + e.Message);
            }
        }

        private static bool CameraTweening(MPReferencesManager references)
        {
            try
            {
                var camera = references.GetManager<MPCameraManager>();
                return camera != null && camera.IsCameraTweening;
            }
            catch (Exception)
            {
                return false;
            }
        }

        private static MPItem GridItem(MPItemInteraction interaction, int ownerIndex, int gridIndex)
        {
            var panels = GridPanelsField != null ? GridPanelsField.GetValue(interaction) as MPItemGridPanel[] : null;
            if (panels == null || ownerIndex < 0 || ownerIndex >= panels.Length)
            {
                return null;
            }

            var panel = panels[ownerIndex];
            if (panel == null || gridIndex < 0)
            {
                return null;
            }

            return panel.GetGridItem(gridIndex);
        }

        private static void Hold(int owner, int grid, string why)
        {
            _held = true;
            _heldSawStealing = false;
            _heldOwner = owner;
            _heldGrid = grid;
            L.LogInfo($"[steal] click on seat {owner} slot {grid} held ({why})");
        }

        /// <summary>
        /// Runs before the click turns into a steal request. Returning false keeps the request from
        /// being thrown away by a pending action or sent for an item that is no longer there.
        /// </summary>
        [HarmonyPatch(typeof(MPItemInteraction), nameof(MPItemInteraction.StealItemAtIndex))]
        internal static class PatchStealClick
        {
            internal static int HeldCount;
            internal static int BlockedCount;

            private static bool Prefix(MPItemInteraction __instance, int targetIndex, int gridIndex)
            {
                try
                {
                    if (__instance == null || targetIndex < 0 || gridIndex < 0)
                    {
                        return false;
                    }

                    if (GridItem(__instance, targetIndex, gridIndex) == null)
                    {
                        // The button outlived its item. Nothing to send; make the grid tell the truth.
                        BlockedCount++;
                        L.LogWarning($"[steal] seat {targetIndex} slot {gridIndex} is empty - refreshing the steal grid");
                        try
                        {
                            __instance.ToggleItemStealView(true);
                        }
                        catch (Exception)
                        {
                        }

                        return false;
                    }

                    var references = __instance.ReferenceManager;
                    var permissions = references != null ? references.GetManager<MPUserPermissionManager>() : null;
                    if (permissions == null)
                    {
                        return true;
                    }

                    if (!permissions.IsStealingItem)
                    {
                        HeldCount++;
                        Hold(targetIndex, gridIndex, "steal view not live yet");
                        return false;
                    }

                    if (permissions.HasPendingRPC)
                    {
                        HeldCount++;
                        Hold(targetIndex, gridIndex, "previous action still in flight");
                        return false;
                    }

                    if (CameraTweening(references))
                    {
                        HeldCount++;
                        Hold(targetIndex, gridIndex, "camera still moving");
                        return false;
                    }

                    return true;
                }
                catch (Exception e)
                {
                    L.LogWarning("[steal] click check failed: " + e.Message);
                    return true;
                }
            }
        }

        /// <summary>
        /// The briefcase click. The game rolls the item before it validates that the pool has one, so
        /// an empty pool turns into a grab for item -1 and a null resource inside GrabItem. Closing
        /// the phase here keeps the click from eating the box.
        /// </summary>
        [HarmonyPatch(typeof(MPItemManager), nameof(MPItemManager.GrabItemRequest))]
        internal static class PatchGrabRequest
        {
            internal static int ClosedCount;

            private static bool Prefix(MPItemManager __instance)
            {
                try
                {
                    var main = __instance != null ? __instance.MainPlayer : null;
                    var gameplay = __instance != null ? __instance.GetManager<MPGameplayManager>() : null;
                    if (main == null || gameplay == null)
                    {
                        return true;
                    }

                    if (gameplay.SelectedItemTypeFromCheats != ItemType.NONE)
                    {
                        return true;
                    }

                    if (gameplay.GetIDPoolAvailableToGrab(main).Count > 0)
                    {
                        return true;
                    }

                    ClosedCount++;
                    L.LogInfo($"[grab] seat {main.PlayerIndex} has nothing left the table can give - click ignored");

                    // Deliberately does not finish grabbing for this seat: the pool this reads is the
                    // same local counter the game already drifts on, and a client told "done" here
                    // would lose every pick it still had. Leave the briefcase as it was and let the
                    // phase end the normal way (last item placed, or the round's own timeout).
                    return false;
                }
                catch (Exception e)
                {
                    L.LogWarning("[grab] pool check failed: " + e.Message);
                    return true;
                }
            }
        }

        /// <summary>
        /// A grab that reached the table with an item type no MPItemResource matches would throw in
        /// GrabItem on every peer that applies it, after bumping IsHoldingItemToPlace and the grab
        /// counter. Refuse it before it does any of that.
        /// </summary>
        [HarmonyPatch(typeof(MPItemManager), nameof(MPItemManager.RPC_SendGrabItem))]
        internal static class PatchGrabRpc
        {
            private static bool Prefix(MPItemManager __instance, int playerIndex, ItemType itemType)
            {
                try
                {
                    var gameplay = __instance != null ? __instance.GetManager<MPGameplayManager>() : null;
                    if (gameplay == null)
                    {
                        return true;
                    }

                    if (itemType != ItemType.NONE && (int)itemType >= 0)
                    {
                        return true;
                    }

                    L.LogWarning($"[grab] refused seat {playerIndex} item {(int)itemType} - not a real item");
                    return false;
                }
                catch (Exception e)
                {
                    L.LogWarning("[grab] rpc guard failed: " + e.Message);
                    return true;
                }
            }

        }
    }
}
