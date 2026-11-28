using System;
using System.Collections.Generic;
using System.Linq;
using BepInEx;
using BepInEx.Configuration;
using BepInEx.Logging;
using Fusion;
using Fusion.Sockets;
using HarmonyLib;
using UnityEngine;
using UnityEngine.SceneManagement;
using _2AwesomeStudio.Buckshot.Multiplayer;

namespace BotSeats
{
    /// <summary>
    /// Host-side bot seats for Buckshot Roulette multiplayer.
    ///
    /// A bot is a real Fusion client: a second NetworkRunner inside the host process that joins the
    /// host's session with its own connection token. Because it is a genuine connection, every client
    /// (modded or not) receives it as an ordinary player - same player object, same scene player,
    /// same seat at the table. Nothing about the bot is special-cased on the wire.
    /// </summary>
    [BepInPlugin("buckshot.botseats", "Bot Seats", PluginVersion)]
    public class BotSeatsPlugin : BaseUnityPlugin
    {
        public const string PluginVersion = "0.8.12";

        internal static BotSeatsPlugin Instance;
        internal static ManualLogSource L;
        internal static BotSeatManager Seats;
        internal static BotBrain Brain;

        internal static ConfigEntry<int> MaxBots;
        internal static ConfigEntry<bool> BrainEnabled;
        internal static ConfigEntry<float> ThinkDelay;
        internal static ConfigEntry<bool> VerboseTicks;
        internal static ConfigEntry<bool> AutoFill;
        internal static ConfigEntry<float> AutoFillDelay;
        internal static ConfigEntry<int> ReserveSeats;
        internal static ConfigEntry<float> TurnTimeout;
        internal static ConfigEntry<bool> MultiPeerSceneMode;
        internal static ConfigEntry<bool> SilentPuppets;

        /// <summary>
        /// Bot item grabbing pace. A human clicks through their box in a couple of seconds, so the
        /// bot only waits for the animations it actually has to let finish: the flap opening, the
        /// 200ms grab lerp, and the place lerp.
        /// </summary>
        internal const float GrabOpenSeconds = 2f;
        internal const float GrabStepSeconds = 0.85f;
        internal const float GrabPlaceSeconds = 0.85f;

        private float _tickTimer;
        private float _autoFillTimer;
        private bool _autoFilled;
        private float _startRequestedAt = -1f;
        private bool _startDumped;
        private bool _introEnvDumped;

        private void Awake()
        {
            Instance = this;
            L = Logger;

            MaxBots = Config.Bind("Bots", "MaxBots", 3, "Maximum bot seats to fill in the lobby (also limited by free slots).");
            BrainEnabled = Config.Bind("Bots", "BrainEnabled", true, "Let bots pick up the shotgun and shoot on their turn.");
            ThinkDelay = Config.Bind("Bots", "ThinkDelay", 1.2f, "Seconds a bot waits before acting on its turn.");
            VerboseTicks = Config.Bind("Diagnostics", "VerboseTicks", false, "Log network state every 5 seconds.");

            AutoFill = Config.Bind("Seating", "AutoFill", false, "Seat bots automatically when the host reaches the lobby.");
            AutoFillDelay = Config.Bind("Seating", "AutoFillDelay", 3f, "Seconds to wait in the lobby before auto-seating.");
            ReserveSeats = Config.Bind("Seating", "ReserveSeats", 0, "Seats left empty for human players - bots will not take these.");
            TurnTimeout = Config.Bind("Bots", "TurnTimeout", 15f, "Seconds before a bot's stuck turn is ended on its behalf.");
            SilentPuppets = Config.Bind("Seating", "SilentPuppets", true,
                "Keep bot peers from loading scenes or instantiating objects. Turn off only to reproduce the old duplicate-scene behaviour.");
            MultiPeerSceneMode = Config.Bind("Seating", "MultiPeerSceneMode", true,
                "Switch Fusion to PeerMode.Multiple at startup. Required for a second runner in-process; must be set before hosting.");
            // A bot runner and the host runner share one process; the player loop must keep running
            // while the game window is unfocused or bots stop simulating.
            Application.runInBackground = true;

            L.LogInfo($"=== BotSeats {PluginVersion} ===");
            L.LogInfo($"unity={Application.unityVersion} game={Application.version} token={MPSessionProperty.GetPlatformVersion()}");

            // PeerMode decides how the runner's scene manager loads scenes. Both the host and the bot
            // runners must agree on it, and the host builds its scene manager when the session starts -
            // so this has to happen here, not when the first bot is seated.
            if (MultiPeerSceneMode.Value && NetworkProjectConfig.Global.PeerMode != NetworkProjectConfig.PeerModes.Multiple)
            {
                NetworkProjectConfig.Global.PeerMode = NetworkProjectConfig.PeerModes.Multiple;
                L.LogInfo("PeerMode Single -> Multiple (set at startup, before any session)");
            }

            L.LogInfo($"PeerMode={NetworkProjectConfig.Global.PeerMode} multipeer={MPState.IsRunningInMultipeer}");

            Seats = new BotSeatManager();
            Brain = new BotBrain();

            ApplyPatches();

            SceneManager.sceneLoaded += (s, m) =>
            {
                Seats?.OnSceneLoaded(s.name);
                FindCache.Clear();
                L.LogInfo($"[scene] {s.name} mp={MPState.IsMultiplayer} server={MPState.IsServer} multipeer={MPState.IsRunningInMultipeer}");

                _introEnvDumped = false;

                if (s.name == "MultiplayerMain")
                {
                    LogEnvironment(s);

                    // Known limitation: under PeerMode.Multiple the gameplay scene's lightmap bake is
                    // dropped with the intro and comes back empty, so lightmapped surfaces (the
                    // building exterior in particular) render unlit white. Caching the bake,
                    // restoring it after the reload, re-binding each renderer by transform path and
                    // re-writing every binding for 20s afterwards were all tried and none of them
                    // helped - the room's renderers are built after the bake returns and never join
                    // the lightmap batch. The attempt is gone rather than kept as dead code; nothing
                    // else about the match is affected.

                    // Fusion in PeerMode.Multiple keeps its own runner scene active. Unity takes
                    // ambient light, skybox and fog from the active scene, so the room is rendered
                    // with the runner scene's default environment - a flat, washed out grey instead
                    // of the night lighting authored in MultiplayerMain. Hand the active scene back
                    // to the gameplay scene, which is what a single-peer session does by itself.
                    StartCoroutine(KeepGameplaySceneActive());
                }
            };
        }

        /// <summary>
        /// Re-asserts MultiplayerMain as the active scene while Fusion still owns the process.
        /// Cheap (a name lookup every quarter second, bounded to the first 30s of the scene) and it
        /// re-applies if Fusion flips the active scene again during the start sequence.
        /// </summary>
        private System.Collections.IEnumerator KeepGameplaySceneActive()
        {
            var wait = new WaitForSecondsRealtime(0.25f);
            float until = Time.realtimeSinceStartup + 30f;

            while (Time.realtimeSinceStartup < until)
            {
                try
                {
                    var main = SceneManager.GetSceneByName("MultiplayerMain");
                    if (main.isLoaded && SceneManager.GetActiveScene() != main)
                    {
                        var previous = SceneManager.GetActiveScene();
                        if (SceneManager.SetActiveScene(main))
                        {
                            L.LogInfo($"[scene] MultiplayerMain is the active scene (was {previous.name})");
                            LogEnvironment(main);
                        }
                    }
                }
                catch (Exception e)
                {
                    L.LogWarning("[scene] activating MultiplayerMain failed: " + e.Message);
                }

                yield return wait;
            }
        }

        /// <summary>
        /// Patch class by class. Harmony's PatchAll aborts the whole run on the first bad patch, so a
        /// single wrong parameter name silently disabled every patch declared after it - including
        /// the start watchdog and the scene diagnostics that make a hung start readable.
        /// </summary>
        private static void ApplyPatches()
        {
            var harmony = new Harmony("buckshot.botseats");
            int applied = 0;
            int failed = 0;

            foreach (var type in typeof(BotSeatsPlugin).Assembly.GetTypes())
            {
                // Static classes are abstract in IL, so do not filter on IsAbstract here - that
                // silently skipped every single patch class in 0.6.1.
                if (!type.IsClass)
                {
                    continue;
                }

                if (type.GetCustomAttributes(typeof(HarmonyPatch), true).Length == 0)
                {
                    continue;
                }

                try
                {
                    var patched = harmony.CreateClassProcessor(type).Patch();
                    if (patched != null && patched.Count > 0)
                    {
                        applied++;
                        L.LogInfo($"[patch] {type.Name} -> {string.Join(", ", patched.Select(m => m.Name).ToArray())}");
                    }
                    else
                    {
                        failed++;
                        L.LogWarning($"[patch] {type.Name} matched nothing");
                    }
                }
                catch (Exception e)
                {
                    failed++;
                    L.LogError($"[patch] {type.Name} FAILED: {e.Message}");
                }
            }

            L.LogInfo($"[patch] {applied} applied, {failed} failed");
        }

        private void Update()
        {
            if (InputPressed(KeyCode.F8))
            {
                L.LogInfo("[F8] filling empty seats with bots");
                Seats.FillEmptySeats(MaxBots.Value, ReserveSeats.Value);
            }

            if (InputPressed(KeyCode.F9))
            {
                L.LogInfo("[F9] disconnecting all bots");
                Seats.DisconnectAll();
            }

            if (InputPressed(KeyCode.F10))
            {
                Seats.LogReadiness();
            }

            AutoFillTick();
            Seats.Tick();
            Brain.Tick();
            LobbyBotButton.Tick();
            LobbyGate.Tick();

            StartWatchdog();
            IntroEnvironmentDump();

            if (VerboseTicks.Value)
            {
                _tickTimer += Time.unscaledDeltaTime;
                if (_tickTimer >= 5f)
                {
                    _tickTimer = 0f;
                    var mgr = Find<MPGlobalManager>();
                    L.LogInfo($"[tick] scene={SceneManager.GetActiveScene().name} mp={MPState.IsMultiplayer} " +
                        $"bots={Seats.Seats.Count} active={mgr?.Runner?.ActivePlayers.Count()} " +
                        $"slots={Seats.SlotSummary()}");
                }
            }
        }

        internal void BeginStartWatch()
        {
            _startRequestedAt = Time.realtimeSinceStartup;
            _startDumped = false;
        }

        /// <summary>
        /// If the game start never reaches the gameplay scene, dump everything that could have stalled
        /// it. The alternative is a silent hang with no useful line in the log.
        /// </summary>
        private void StartWatchdog()
        {
            if (_startRequestedAt < 0f || _startDumped)
            {
                return;
            }

            if (MPState.IsInGameplayScene)
            {
                L.LogInfo($"[start] gameplay scene reached after {Time.realtimeSinceStartup - _startRequestedAt:0.0}s");
                _startRequestedAt = -1f;
                return;
            }

            if (Time.realtimeSinceStartup - _startRequestedAt < 20f)
            {
                return;
            }

            _startDumped = true;
            L.LogError("[start] STALLED - no gameplay scene 20s after start request");
            L.LogError($"  activeScene={SceneManager.GetActiveScene().name} multipeer={MPState.IsRunningInMultipeer} peerMode={NetworkProjectConfig.Global.PeerMode}");
            L.LogError($"  loaded scenes: {string.Join(", ", SceneManager.sceneCount > 0 ? Enumerable.Range(0, SceneManager.sceneCount).Select(i => SceneManager.GetSceneAt(i).name).ToArray() : new string[0])}");
            foreach (var seat in Seats.Seats)
            {
                L.LogError($"  {seat.Name}: running={seat.Runner != null && seat.Runner.IsRunning} player={seat.Player.PlayerId} socket={seat.Socket}");
            }

            var mgr = Find<MPGlobalManager>();
            L.LogError($"  host: running={mgr?.Runner?.IsRunning} server={mgr?.Runner?.IsServer} players={mgr?.Runner?.ActivePlayers.Count()} open={mgr?.Runner?.SessionInfo?.IsOpen}");
        }

        /// <summary>
        /// The gameplay scene's environment only becomes final when the intro puts its skybox in
        /// place. Dumping once at that point records what the room is actually lit by, instead of the
        /// defaults that are still in effect while the scene loads.
        /// </summary>
        private void IntroEnvironmentDump()
        {
            if (_introEnvDumped || !MPState.IsInGameplayScene)
            {
                return;
            }

            if (RenderSettings.skybox == null || Find<MPIntroManager>() == null)
            {
                return;
            }

            _introEnvDumped = true;

            // The room is lit by baked data, but the default reflection cube still came from the
            // runner scene, where the skybox was "none" - a flat, bright grey. A facade that is
            // slightly glossy then clips to white even though ambient and the skybox are correct.
            // The skybox is only in place after the intro sets it, so rebuild the environment once
            // from it - this is the step a single-peer session does for itself when the scene
            // becomes active.
            try
            {
                // This only means anything when the scene takes its ambient from the skybox; with
                // Flat black ambient it just zeroes the ambient probe.
                if (RenderSettings.ambientMode == UnityEngine.Rendering.AmbientMode.Skybox)
                {
                    DynamicGI.UpdateEnvironment();
                    L.LogInfo("[env] rebuilt ambient/reflection from the gameplay skybox");
                }
                else
                {
                    L.LogInfo($"[env] ambient mode is {RenderSettings.ambientMode} - not rebuilding the probe");
                }
            }
            catch (Exception e)
            {
                L.LogWarning("[env] environment rebuild failed: " + e.Message);
            }

            RefreshScreenGrade();
            LogEnvironment(SceneManager.GetActiveScene());
        }

        private void OnApplicationQuit()
        {
            Seats?.DisconnectAll();
        }

        private void AutoFillTick()
        {
            if (!AutoFill.Value)
            {
                return;
            }

            if (!MPState.IsMultiplayer)
            {
                _autoFilled = false;
                _autoFillTimer = 0f;
                return;
            }

            if (_autoFilled || MPState.IsInGameplayScene)
            {
                return;
            }

            _autoFillTimer += Time.unscaledDeltaTime;
            if (_autoFillTimer < AutoFillDelay.Value)
            {
                return;
            }

            _autoFilled = true;
            L.LogInfo("[auto] seating bots in lobby");
            Seats.FillEmptySeats(MaxBots.Value, ReserveSeats.Value);
        }

        /// <summary>
        /// The game renders through a full-screen material that carries each scene's brightness,
        /// contrast and saturation. It is applied from GlobalEnvironment's sceneLoaded handler, one
        /// of several handlers in the same frame, so it is worth restoring the gameplay scene's own
        /// preset once the intro is down: an ungraded frame reads as a washed out, clipped facade.
        /// Logs the values either side so the next log shows whether the preset actually changed.
        /// </summary>
        private static void RefreshScreenGrade()
        {
            try
            {
                var env = Find<GlobalEnvironment>();
                if (env == null)
                {
                    L.LogInfo("[env] no GlobalEnvironment instance to refresh");
                    return;
                }

                var mat = AccessTools.Field(typeof(GlobalEnvironment), "_fullScreenMaterial")?.GetValue(env) as Material;
                if (mat == null)
                {
                    L.LogInfo("[env] GlobalEnvironment has no full screen material");
                    return;
                }

                int brightness = Shader.PropertyToID("_Brightness");
                int contrast = Shader.PropertyToID("_Contrast");
                int contrastLv = Shader.PropertyToID("_Contrast_lv");
                int saturation = Shader.PropertyToID("_Final_Saturation");

                L.LogInfo($"[env] grade before: brightness={mat.GetFloat(brightness):0.###} contrast={mat.GetFloat(contrast):0.###} " +
                    $"contrastLv={mat.GetFloat(contrastLv):0.###} saturation={mat.GetFloat(saturation):0.###}");

                env.OnEditorSceneLoaded(SceneManager.GetSceneByName("MultiplayerMain"));

                L.LogInfo($"[env] grade after: brightness={mat.GetFloat(brightness):0.###} contrast={mat.GetFloat(contrast):0.###} " +
                    $"contrastLv={mat.GetFloat(contrastLv):0.###} saturation={mat.GetFloat(saturation):0.###}");
            }
            catch (Exception e)
            {
                L.LogWarning("[env] screen grade refresh failed: " + e.Message);
            }
        }

        private static void LogEnvironment(UnityEngine.SceneManagement.Scene scene)
        {
            try
            {
                var names = new List<string>();
                for (int i = 0; i < SceneManager.sceneCount; i++)
                {
                    names.Add(SceneManager.GetSceneAt(i).name);
                }

                L.LogInfo($"[env] active={SceneManager.GetActiveScene().name} scene={scene.name} scenes=[{string.Join(", ", names.ToArray())}] " +
                    $"ambientMode={RenderSettings.ambientMode} ambient={RenderSettings.ambientLight} ambientIntensity={RenderSettings.ambientIntensity} " +
                    $"skybox={(RenderSettings.skybox != null ? RenderSettings.skybox.name : "none")} fog={RenderSettings.fog} " +
                    $"fogColor={RenderSettings.fogColor} " +
                    $"reflectMode={RenderSettings.defaultReflectionMode} reflectIntensity={RenderSettings.reflectionIntensity} " +
                    $"customReflection={(RenderSettings.customReflectionTexture != null ? RenderSettings.customReflectionTexture.name : "none")} " +
                    $"quality={QualitySettings.names[QualitySettings.GetQualityLevel()]}");
            }
            catch (Exception e)
            {
                L.LogWarning("[env] dump failed: " + e.Message);
            }
        }

        private static bool InputPressed(KeyCode legacyKey)
        {
            try
            {
                return Input.GetKeyDown(legacyKey);
            }
            catch (Exception)
            {
                return false;
            }
        }

        private static readonly Dictionary<Type, UnityEngine.Object> FindCache = new Dictionary<Type, UnityEngine.Object>();

        /// <summary>
        /// Cached scene lookup. The brain and seat manager ask for managers every frame, and a
        /// full-scene FindFirstObjectByType per call is both slow and allocation-heavy - it is the
        /// sort of thing that shows up as a hitch at a bad moment, such as the shotgun turning to a
        /// player. The cache is dropped whenever a scene loads.
        /// </summary>
        internal static T Find<T>() where T : UnityEngine.Object
        {
            if (FindCache.TryGetValue(typeof(T), out var cached) && cached != null && cached is T hit)
            {
                return hit;
            }

            var found = UnityEngine.Object.FindFirstObjectByType<T>();
            FindCache[typeof(T)] = found;
            return found;
        }
    }

    /// <summary>
    /// Fusion calls OnShutdown on every runner. The shipping handler unconditionally tears the whole
    /// multiplayer session down, which would kill the host's game the moment a bot disconnects.
    /// </summary>
    [HarmonyPatch(typeof(MPHandlerCallback), nameof(MPHandlerCallback.OnShutdown))]
    internal static class PatchShutdown
    {
        private static bool Prefix(NetworkRunner runner)
        {
            var mgr = BotSeatsPlugin.Find<MPGlobalManager>();
            if (mgr == null || mgr.Runner == null || runner == null || runner == mgr.Runner)
            {
                return true;
            }

            BotSeatsPlugin.L.LogInfo($"[patch] suppressing global disconnect for runner={runner.name}");
            return false;
        }
    }

    /// <summary>
    /// MPState.SetMultipeerStatus ignores its argument in the shipping build, so every multipeer
    /// branch is dead. Restore the intended behaviour.
    /// </summary>
    [HarmonyPatch(typeof(MPState), nameof(MPState.SetMultipeerStatus))]
    internal static class PatchMultipeerStatus
    {
        private static readonly System.Reflection.MethodInfo Setter =
            AccessTools.PropertySetter(typeof(MPState), nameof(MPState.IsRunningInMultipeer));

        private static bool Prefix(bool state)
        {
            try
            {
                Setter?.Invoke(null, new object[] { state });
            }
            catch (Exception e)
            {
                BotSeatsPlugin.L.LogWarning("multipeer status set failed: " + e.Message);
            }
            return false;
        }
    }

    /// <summary>
    /// A bot has no Xbox profile. The game resolves display names from the shared GDK lobby user info,
    /// which in a single-process multipeer session is the host's own profile - so every bot would wear
    /// the host's gamertag. Overwrite the seat's own entry after the game resolves it.
    /// </summary>
    [HarmonyPatch(typeof(MPNetworkPlayer), nameof(MPNetworkPlayer.SetPlatformData))]
    internal static class PatchPlatformData
    {
        private static readonly System.Reflection.MethodInfo NameSetter =
            AccessTools.PropertySetter(typeof(MPNetworkPlayer), nameof(MPNetworkPlayer.UserName));

        private static void Postfix(MPNetworkPlayer __instance)
        {
            if (__instance == null || BotSeatsPlugin.Seats == null)
            {
                return;
            }

            string botName = BotSeatsPlugin.Seats.NameFor(__instance.Object.InputAuthority);
            if (botName == null)
            {
                return;
            }

            try
            {
                NameSetter?.Invoke(__instance, new object[] { botName });
                __instance.gameObject.name = botName;

                int index = __instance.PlatformIndex;
                if (index != 0)
                {
                    var lobby = BotSeatsPlugin.Find<MPGlobalManager>()?.GetHandler<MPHandlerLobby>();
                    var info = lobby?.LobbyController?.GetUserInfo(index);
                    if (info != null)
                    {
                        info.UserName = botName;
                    }
                }
            }
            catch (Exception e)
            {
                BotSeatsPlugin.L.LogWarning("bot rename failed: " + e.Message);
            }
        }
    }

    // --- diagnostics: cheap, and they make a test session self-explanatory in LogOutput.log ---

    [HarmonyPatch(typeof(MPHandlerCallback), nameof(MPHandlerCallback.OnConnectRequest))]
    internal static class PatchConnectRequest
    {
        private static void Prefix(NetworkRunner runner, byte[] token)
        {
            try
            {
                var mgr = BotSeatsPlugin.Find<MPGlobalManager>();
                BotSeatsPlugin.L.LogInfo($"[connect] token='{System.Text.Encoding.UTF8.GetString(token)}' canAccept={mgr?.CanAcceptConnections} runner={runner.name}");
            }
            catch (Exception e)
            {
                BotSeatsPlugin.L.LogWarning("[connect] log failed: " + e.Message);
            }
        }
    }

    [HarmonyPatch(typeof(MPHandlerCallback), nameof(MPHandlerCallback.OnPlayerJoined))]
    internal static class PatchPlayerJoined
    {
        private static void Postfix(NetworkRunner runner, PlayerRef player)
        {
            BotSeatsPlugin.L.LogInfo($"[join] runner={runner.name} isServer={runner.IsServer} playerId={player.PlayerId}");
        }
    }

    [HarmonyPatch(typeof(MPHandlerCallback), nameof(MPHandlerCallback.OnConnectFailed))]
    internal static class PatchConnectFailed
    {
        private static void Postfix(NetworkRunner runner, NetAddress remoteAddress, NetConnectFailedReason reason)
        {
            BotSeatsPlugin.L.LogError($"[connect] FAILED runner={runner.name} reason={reason} address={remoteAddress}");
        }
    }

    [HarmonyPatch(typeof(NetworkRunner), nameof(NetworkRunner.StartGame))]
    internal static class PatchStartGame
    {
        private static void Prefix(NetworkRunner __instance, StartGameArgs args)
        {
            if (args.GameMode == GameMode.Client)
            {
                BotSeatsPlugin.L.LogInfo($"[start] bot runner={__instance.name} session={args.SessionName}");
            }
        }
    }

    /// <summary>
    /// The lobby plays its "player is joining" sequence (dots, hidden start button) for every
    /// connection request. Bots appear on their own, so skip that refresh while they are joining.
    /// </summary>
    [HarmonyPatch(typeof(MPLobbyUIController), "ConnectionRequested")]
    internal static class PatchConnectionRequested
    {
        private static bool Prefix(bool requestState)
        {
            if (!requestState)
            {
                return true;
            }

            bool seating = BotSeatsPlugin.Seats != null && BotSeatsPlugin.Seats.IsSeatingBots;
            if (seating)
            {
                BotSeatsPlugin.L.LogInfo("[lobby] suppressing joiner animation for a bot connection");
            }

            return !seating;
        }
    }

    /// <summary>
    /// Every shot that lands goes through the death manager, including the ones a human fired. Bots
    /// use it to spot a wounded seat and press the advantage instead of spreading damage evenly.
    /// </summary>
    [HarmonyPatch(typeof(MPDeathManager), nameof(MPDeathManager.DeathRequest))]
    internal static class PatchDeathRequest
    {
        private static void Prefix(MPNetworkScenePlayer player, int shooterSocket)
        {
            if (player == null)
            {
                return;
            }

            BotSeatsPlugin.Brain?.NoteDamage(player.PlayerIndex, shooterSocket);
        }
    }

    /// <summary>
    /// The one place the game flips the chambered shell, whoever used the inverter. Every bot counts
    /// from this: the flip is what the whole table watches happen, and it is deterministic, so a bot
    /// that had already looked at the chamber keeps knowing it. Watching the other seats' item grids
    /// for a disappearing inverter used to stand in for this - which also fired when one was stolen
    /// with adrenaline, quietly moving every bot's live count off by one.
    /// </summary>
    [HarmonyPatch(typeof(MPGameplayManager), nameof(MPGameplayManager.InvertUpcomingShellInSequence))]
    internal static class PatchInvertShell
    {
        private static void Postfix()
        {
            var turn = BotSeatsPlugin.Find<MPTurnManager>();
            BotSeatsPlugin.Brain?.NoteChamberFlipped(turn != null ? turn.CurrentTurnSocket : -1);
        }
    }

    /// <summary>Round diagnostics: tells us whether the table ever left the item phase.</summary>
    [HarmonyPatch(typeof(MPRoundManager), nameof(MPRoundManager.MainRoutineLoadShotgun))]
    internal static class PatchLoadShotgun
    {
        private static void Prefix()
        {
            BotSeatsPlugin.L.LogInfo("[round] item grabbing done - loading shotgun");
        }

        /// <summary>
        /// The gun for the new sequence exists by the time the routine returns, so every bot's count
        /// is restarted from it here rather than inferred from the gun's length later.
        ///
        /// The turn log is here because this is also the moment the reload decides where the table
        /// gun will point: MPRoundManager.LoadShotgun calls PassTurn(FirstTurnSocket) once the dock
        /// lets go, and FirstTurnSocket is the last seat the game passed a turn to - it is not
        /// updated when a player keeps the turn with a blank, so a sequence that ends on a blank
        /// self-shot hands the new gun to that earlier seat, not to the shooter. Every peer runs
        /// the same rule from the same RPC, so the gun and the turn still agree; the seat is just
        /// not the one the self-shot was meant to keep.
        /// </summary>
        private static void Postfix()
        {
            BotSeatsPlugin.Brain?.NoteReload();

            var turn = BotSeatsPlugin.Find<MPTurnManager>();
            if (turn != null)
            {
                BotSeatsPlugin.L.LogInfo($"[turn] reload deals the first turn to seat {turn.FirstTurnSocket} (turn was seat {turn.CurrentTurnSocket})");
            }
        }
    }

    [HarmonyPatch(typeof(MPItemManager), nameof(MPItemManager.BeginItemGrabbingForPlayer))]
    internal static class PatchBeginItemGrabbing
    {
        private static void Prefix(MPNetworkScenePlayer player)
        {
            BotSeatsPlugin.L.LogInfo($"[items] begin grabbing for playerIndex={(player == null ? -1 : player.PlayerIndex)}");
        }
    }

    /// <summary>Scene synchronisation is the most likely place for a multipeer start to stall.</summary>
    [HarmonyPatch(typeof(MPHandlerCallback), nameof(MPHandlerCallback.OnSceneLoadStart))]
    internal static class PatchSceneLoadStart
    {
        private static void Prefix(NetworkRunner runner)
        {
            BotSeatsPlugin.L.LogInfo($"[sceneload] start runner={runner.name} server={runner.IsServer}");
        }
    }

    [HarmonyPatch(typeof(MPHandlerCallback), nameof(MPHandlerCallback.OnSceneLoadDone))]
    internal static class PatchSceneLoadDone
    {
        private static void Prefix(NetworkRunner runner)
        {
            BotSeatsPlugin.L.LogInfo($"[sceneload] done runner={runner.name} server={runner.IsServer}");
        }
    }

    [HarmonyPatch(typeof(MPLobbyUIController), nameof(MPLobbyUIController.StartGameSequence))]
    internal static class PatchStartSequence
    {
        private static void Prefix(bool isServer)
        {
            BotSeatsPlugin.L.LogInfo($"[startseq] entered isServer={isServer} players={BotSeatsPlugin.Seats?.SlotSummary()}");
            if (isServer)
            {
                BotSeatsPlugin.Instance?.BeginStartWatch();
            }
        }
    }

    [HarmonyPatch(typeof(MPGlobalManager), nameof(MPGlobalManager.InitializeMainGame))]
    internal static class PatchInitializeMainGame
    {
        private static void Prefix(bool skipIntro)
        {
            BotSeatsPlugin.L.LogInfo($"[startseq] InitializeMainGame skipIntro={skipIntro} inGame={MPState.IsInGameplayScene}");
        }
    }

    [HarmonyPatch(typeof(MPHandlerScene), nameof(MPHandlerScene.LoadMainMP))]
    internal static class PatchLoadMain
    {
        private static void Prefix(NetworkRunner runner)
        {
            BotSeatsPlugin.L.LogInfo($"[startseq] LoadMainMP runner={runner?.name} server={runner?.IsServer} scene={SceneManager.GetActiveScene().name}");
        }
    }
}
