using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using Cysharp.Threading.Tasks;
using Fusion;
using Fusion.Photon.Realtime;
using HarmonyLib;
using UnityEngine;
using _2AwesomeStudio.Buckshot.Multiplayer;

namespace BotSeats
{
    internal sealed class BotSeat
    {
        public string Name;
        public Guid Guid;
        public NetworkRunner Runner;
        public PlayerRef Player;
        public int Socket = -1;
        public int SceneSocket = -1;
        public float CreatedAt;
        public float ConnectedAt;
        public bool ConnectFinished;
        public bool ConnectFailed;
        public bool SocketWarned;
        public float NextGrabAt;
        public float GrabPhaseSince;

        /// <summary>
        /// The last placement was sent with isLastItem, so the game already returned the briefcase
        /// (MPHandManager.Hand_PlaceItem calls Hands_ReturnBriefcase). Closing it again is the second
        /// box sound.
        /// </summary>
        public bool LastPlacementClosed;

        /// <summary>
        /// The game actually started the grab phase for this seat. A bot that was never dealt items
        /// (dead, or dropped mid-sequence) must not get any briefcase or hand animation: those
        /// re-enable the third-person animator, which stands a dead bot back up.
        /// </summary>
        public bool GrabbedThisPhase;

        public bool IsAlive => Runner != null && Runner.IsRunning;
    }

    /// <summary>
    /// Owns the bot clients. Each seat is a second NetworkRunner in the host process that joins the
    /// host's session by name with a unique connection token, exactly like a remote client would.
    ///
    /// The bot runner is a silent puppet: it loads no scene (BotSceneManager) and instantiates no
    /// network objects (BotObjectProvider). The host owns and simulates the bot's player, scene
    /// player and items, so local copies on the bot peer would only duplicate avatars, cameras,
    /// scene roots and item grids in the same Unity world.
    /// </summary>
    internal sealed class BotSeatManager
    {
        /// <summary>A client that never reports a connection is abandoned after this long.</summary>
        private const float ConnectTimeoutSeconds = 60f;

        /// <summary>How long after joining a bot is still "the lobby is being refreshed by a bot".</summary>
        private const float LobbyRefreshWindowSeconds = 6f;

        /// <summary>
        /// How often bot names are re-broadcast while in a lobby. A client that connects after the
        /// bots have spawned their player objects never sees a one-shot RPC sent before it arrived,
        /// so the publish has to repeat rather than happen once.
        /// </summary>
        private const float ProfileRepublishSeconds = 2f;

        /// <summary>
        /// How long bot readiness is re-broadcast after the gameplay scene loads. A client can finish
        /// loading the scene after the host already reached "ready", and an RPC for a scene player
        /// that peer has not spawned yet is discarded.
        /// </summary>
        private const float ReadyRebroadcastSeconds = 20f;

        /// <summary>The ready tally only moves in whole reports, so one pass per second is plenty.</summary>
        private const float ReadyRebroadcastStepSeconds = 1f;

        private readonly List<BotSeat> _seats = new List<BotSeat>();

        /// <summary>
        /// Runners that are shutting down but still own a GameObject. A NetworkRunner destroyed by a
        /// scene unload half way through its own shutdown is what hung leaving to the main menu, so
        /// they are destroyed here only once Fusion reports them stopped.
        /// </summary>
        private readonly List<RetiredRunner> _retired = new List<RetiredRunner>();

        private sealed class RetiredRunner
        {
            public NetworkRunner Runner;
            public float At;
        }
        private readonly HashSet<PlayerRef> _profileLogged = new HashSet<PlayerRef>();
        private readonly HashSet<int> _readyLogged = new HashSet<int>();
        private readonly HashSet<int> _itemPhaseEnded = new HashSet<int>();
        private float _profileTimer;
        private float _readySentAt;
        private float _readyWindowUntil;
        private int _nextBotNumber = 1;
        private float _lobbySyncTimer;

        private static readonly System.Reflection.MethodInfo SetUserNameMethod =
            AccessTools.Method(typeof(MPNetworkPlayer), "SetUserName", new[] { typeof(string) });

        /// <summary>
        /// MPNetworkPlayer.UserName is a plain local field filled by this RPC, and only the player's
        /// owning client ever sends it. Bots have no such client, so the host sends it for them.
        /// </summary>
        private static readonly System.Reflection.MethodInfo SendUserNameRpc =
            AccessTools.Method(typeof(MPNetworkPlayer), "RPC_SendUserName", new[] { typeof(string), typeof(byte[]) });

        private static readonly System.Reflection.MethodInfo PendingSetter =
            AccessTools.PropertySetter(typeof(MPNetworkPlayer), nameof(MPNetworkPlayer.IsDataPending));

        private static readonly System.Reflection.FieldInfo PlayersReadyField =
            AccessTools.Field(typeof(MPRoundManager), "_playersReady");

        internal IReadOnlyList<BotSeat> Seats => _seats;

        /// <summary>True while bots are still joining, so the lobby can skip its joiner animation.</summary>
        internal bool IsSeatingBots
        {
            get
            {
                float now = Time.realtimeSinceStartup;
                foreach (var seat in _seats)
                {
                    if (seat.ConnectFailed)
                    {
                        continue;
                    }

                    if (!seat.ConnectFinished || now - seat.ConnectedAt < LobbyRefreshWindowSeconds)
                    {
                        return true;
                    }
                }

                return false;
            }
        }

        internal void FillEmptySeats(int maxBots, int reserveSeats = 0)
        {
            var mgr = BotSeatsPlugin.Find<MPGlobalManager>();
            if (mgr == null || mgr.Runner == null)
            {
                BotSeatsPlugin.L.LogWarning("no multiplayer manager - host a lobby first");
                return;
            }

            if (!MPState.IsMultiplayer || !mgr.Runner.IsServer)
            {
                BotSeatsPlugin.L.LogWarning("bots can only be seated by the host in a multiplayer lobby");
                return;
            }

            if (mgr.Runner.SessionInfo == null)
            {
                BotSeatsPlugin.L.LogWarning("host session info unavailable");
                return;
            }

            if (MPState.IsInGameplayScene)
            {
                BotSeatsPlugin.L.LogWarning("the session is closed during a match - seat bots in the lobby");
                return;
            }

            if (NetworkProjectConfig.Global.PeerMode != NetworkProjectConfig.PeerModes.Multiple)
            {
                BotSeatsPlugin.L.LogError("PeerMode is Single; enable MultiPeerSceneMode and restart before hosting");
                return;
            }

            var active = new HashSet<PlayerRef>(mgr.Runner.ActivePlayers);
            int capacity = mgr.Runner.Config.Simulation.PlayerCount;
            int used = active.Count;

            // A seat that is still handshaking is not in ActivePlayers yet, but it has already claimed
            // a slot - count it, or a second click on ADD BOTS oversubscribes the session.
            int claiming = _seats.Count(s => !s.ConnectFailed && !(s.Player.IsRealPlayer && active.Contains(s.Player)));
            int free = capacity - used - claiming - Math.Max(reserveSeats, 0);
            int toAdd = Math.Min(Math.Max(maxBots, 0), Math.Max(free, 0));

            BotSeatsPlugin.L.LogInfo($"seating: capacity={capacity} used={used} claiming={claiming} reserve={reserveSeats} free={free} requesting={toAdd}");

            if (toAdd <= 0)
            {
                BotSeatsPlugin.L.LogInfo("no free seats");
                return;
            }

            var prefab = FindRunnerPrefab(mgr);
            if (prefab == null)
            {
                BotSeatsPlugin.L.LogError("could not locate the runner prefab on MPGlobalManager");
                return;
            }

            var callbacks = mgr.GetHandler<MPHandlerCallback>();
            if (callbacks == null)
            {
                BotSeatsPlugin.L.LogError("MPHandlerCallback handler missing");
                return;
            }

            for (int i = 0; i < toAdd; i++)
            {
                var runner = UnityEngine.Object.Instantiate(prefab, mgr.transform);
                runner.ProvideInput = false;
                runner.gameObject.name = $"Runner (Bot {_nextBotNumber})";
                runner.AddCallbacks(callbacks);

                var seat = new BotSeat
                {
                    Name = NextFreeName(),
                    Guid = Guid.NewGuid(),
                    Runner = runner,
                    CreatedAt = Time.realtimeSinceStartup
                };

                _seats.Add(seat);
                ConnectSeat(seat, mgr.Runner).Forget();
            }
        }

        /// <summary>
        /// Draws a name from the nightclub pool that no seated bot is already using. Falls back to a
        /// numbered name only once every name has been handed out, so removing and re-adding bots
        /// keeps getting fresh faces instead of BOT 1, BOT 2, BOT 1 again.
        /// </summary>
        private string NextFreeName()
        {
            string named = BotNames.Pick(_seats.Select(s => s.Name));
            if (named != null)
            {
                return named;
            }

            while (true)
            {
                string candidate = $"BOT {_nextBotNumber}";
                _nextBotNumber++;
                if (!_seats.Any(s => s.Name == candidate))
                {
                    return candidate;
                }
            }
        }

        private static async UniTaskVoid ConnectSeat(BotSeat seat, NetworkRunner host)
        {
            bool silent = BotSeatsPlugin.SilentPuppets.Value;
            var settings = PhotonAppSettings.Global.AppSettings.GetCopy();
            if (!string.IsNullOrEmpty(host.SessionInfo.Region))
            {
                settings.FixedRegion = host.SessionInfo.Region;
            }

            var args = new StartGameArgs
            {
                GameMode = GameMode.Client,
                SessionName = host.SessionInfo.Name,
                CustomPhotonAppSettings = settings,

                // Passing null here does NOT give Fusion its dummy manager: Fusion searches the
                // runner prefab for a NetworkSceneManagerDefault, finds the game's
                // MPNetworkSceneManager and loads every scene a fourth time in this process. That
                // duplicate scene root is what broke rendering, item grids and frame rate.
                SceneManager = silent
                    ? (INetworkSceneManager)new BotSceneManager()
                    : seat.Runner.GetComponent<MPNetworkSceneManager>(),
                ObjectProvider = silent
                    ? (INetworkObjectProvider)new BotObjectProvider()
                    : seat.Runner.GetComponent<MPNetworkObjectProviderDefault>(),
                ConnectionToken = BuildToken(seat.Name, seat.Guid)
            };

            BotSeatsPlugin.L.LogInfo($"connecting {seat.Name} to session {host.SessionInfo.Name} (region {settings.FixedRegion}, silent={silent})");

            StartGameResult result;
            try
            {
                result = await seat.Runner.StartGame(args);
            }
            catch (Exception e)
            {
                seat.ConnectFinished = true;
                seat.ConnectFailed = true;
                BotSeatsPlugin.L.LogError($"{seat.Name} StartGame threw: {e}");
                return;
            }

            seat.ConnectFinished = true;

            if (!result.Ok)
            {
                seat.ConnectFailed = true;
                BotSeatsPlugin.L.LogError($"{seat.Name} failed to join: {result.ShutdownReason}");
                return;
            }

            seat.Player = seat.Runner.LocalPlayer;
            seat.ConnectedAt = Time.realtimeSinceStartup;
            BotSeatsPlugin.L.LogInfo($"{seat.Name} connected as playerId={seat.Player.PlayerId} local={seat.Player.IsRealPlayer} (silent puppet={silent})");
        }

        /// <summary>
        /// The host validates "{name}|{platformVersion}|{guid}". Building the token here keeps the
        /// unique GUID per seat instead of overwriting the process-wide MPSessionProperty.GUID.
        /// </summary>
        private static byte[] BuildToken(string name, Guid guid)
        {
            return Encoding.UTF8.GetBytes($"{name}|{MPSessionProperty.GetPlatformVersion()}|{guid}");
        }

        private static NetworkRunner FindRunnerPrefab(MPGlobalManager mgr)
        {
            var field = AccessTools.Field(typeof(MPGlobalManager), "_runnerPrefab");
            if (field?.GetValue(mgr) is NetworkRunner runner)
            {
                return runner;
            }

            foreach (var candidate in typeof(MPGlobalManager).GetFields(
                System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic))
            {
                if (candidate.FieldType == typeof(NetworkRunner) && candidate.GetValue(mgr) is NetworkRunner fallback)
                {
                    return fallback;
                }
            }

            return null;
        }

        internal void Tick()
        {
            CleanupRetired();

            var mgr = BotSeatsPlugin.Find<MPGlobalManager>();
            if (mgr == null || mgr.Runner == null)
            {
                // The host session is gone; bot runners would be orphaned connections.
                if (_seats.Count > 0)
                {
                    BotSeatsPlugin.L.LogInfo("host session ended - releasing bot runners");
                    DisconnectAll();
                }
                return;
            }

            var handler = mgr.GetHandler<MPHandlerPlayer>();

            if (_seats.Count > 0)
            {
                PruneSeats();
                ResolveSockets(handler);
            }

            if (!MPState.IsInGameplayScene)
            {
                if (handler != null)
                {
                    CompleteBotProfiles(handler);
                }

                SyncLobbyNames(mgr, handler);
                return;
            }

            ResolveSceneSockets();
            CreditReadiness();
            DriveBotItemPhases();
        }

        /// <summary>
        /// A runner's IsRunning is false for the whole handshake, which is several frames. Pruning on
        /// that dropped every seat the moment it started connecting: the bots still joined the
        /// session, but the mod had forgotten them - no names, no ready credit, and the match sat on
        /// "waiting for players 1/4". Only prune a seat that actually failed or stopped after joining.
        /// </summary>
        private void PruneSeats()
        {
            float now = Time.realtimeSinceStartup;

            for (int i = _seats.Count - 1; i >= 0; i--)
            {
                var seat = _seats[i];

                if (seat.Runner == null)
                {
                    _seats.RemoveAt(i);
                    continue;
                }

                if (seat.ConnectFailed)
                {
                    _seats.RemoveAt(i);
                    continue;
                }

                if (!seat.ConnectFinished)
                {
                    if (now - seat.CreatedAt > ConnectTimeoutSeconds)
                    {
                        BotSeatsPlugin.L.LogError($"{seat.Name} never finished connecting - releasing seat");
                        ShutdownRunner(seat);
                        _seats.RemoveAt(i);
                    }

                    continue;
                }

                if (!seat.Runner.IsRunning)
                {
                    BotSeatsPlugin.L.LogWarning($"{seat.Name} runner is no longer running - releasing seat");
                    Retire(seat.Runner);
                    _seats.RemoveAt(i);
                }
            }

            if (_seats.Count == 0)
            {
                _nextBotNumber = 1;
            }
        }

        private void ShutdownRunner(BotSeat seat)
        {
            try
            {
                var runner = seat.Runner;
                if (runner == null)
                {
                    return;
                }

                if (runner.IsRunning)
                {
                    runner.Shutdown();
                    BotSeatsPlugin.L.LogInfo($"[teardown] {seat.Name}'s runner shutdown requested");
                }

                Retire(runner);
            }
            catch (Exception e)
            {
                BotSeatsPlugin.L.LogWarning($"{seat.Name} shutdown failed: {e.Message}");
            }
        }

        private void Retire(NetworkRunner runner)
        {
            if (runner == null)
            {
                return;
            }

            foreach (var retired in _retired)
            {
                if (retired.Runner == runner)
                {
                    return;
                }
            }

            _retired.Add(new RetiredRunner { Runner = runner, At = Time.realtimeSinceStartup });
        }

        /// <summary>
        /// Destroys bot runner objects once Fusion has actually stopped them. Leaving them to a scene
        /// unload kills a runner mid-shutdown, which deadlocks the process on the way to the menu.
        /// </summary>
        private void CleanupRetired(bool force = false)
        {
            float now = Time.realtimeSinceStartup;

            for (int i = _retired.Count - 1; i >= 0; i--)
            {
                var retired = _retired[i];
                var runner = retired.Runner;

                if (runner == null)
                {
                    _retired.RemoveAt(i);
                    continue;
                }

                if (!force && (runner.IsRunning || now - retired.At < 1f))
                {
                    continue;
                }

                try
                {
                    BotSeatsPlugin.L.LogInfo($"[teardown] destroying {runner.name}");
                    UnityEngine.Object.Destroy(runner.gameObject);
                }
                catch (Exception e)
                {
                    BotSeatsPlugin.L.LogWarning("[teardown] destroy failed: " + e.Message);
                }

                _retired.RemoveAt(i);
            }
        }

        /// <summary>A scene change must not carry a half-shut-down runner into the next scene.</summary>
        internal void OnSceneLoaded(string scene)
        {
            // A new scene means a new in-game lobby: let the ready reports go out again.
            _readyWindowUntil = 0f;
            _readySentAt = 0f;
            _readyLogged.Clear();

            if (_retired.Count == 0)
            {
                return;
            }

            BotSeatsPlugin.L.LogInfo($"[teardown] scene '{scene}' loaded - clearing {_retired.Count} retired runner(s)");
            CleanupRetired(force: true);
        }

        private void ResolveSockets(MPHandlerPlayer handler)
        {
            if (handler == null)
            {
                return;
            }

            float now = Time.realtimeSinceStartup;

            foreach (var seat in _seats)
            {
                if (seat.Socket >= 0)
                {
                    continue;
                }

                if (!seat.Player.IsRealPlayer)
                {
                    seat.Player = seat.Runner.LocalPlayer;
                }

                if (!seat.Player.IsRealPlayer)
                {
                    continue;
                }

                for (int slot = 0; slot < handler.Players.Count; slot++)
                {
                    var player = handler.Players[slot];
                    if (player.HasValue && player.Value == seat.Player)
                    {
                        seat.Socket = slot;
                        BotSeatsPlugin.L.LogInfo($"{seat.Name} seated at slot {slot} (playerId {seat.Player.PlayerId})");
                        break;
                    }
                }

                if (seat.Socket < 0 && !seat.SocketWarned && seat.ConnectFinished && now - seat.ConnectedAt > 10f)
                {
                    seat.SocketWarned = true;
                    var slots = string.Join(",", handler.Players.Select(p => p.HasValue ? p.Value.PlayerId.ToString() : "-").ToArray());
                    BotSeatsPlugin.L.LogWarning($"{seat.Name} connected as playerId {seat.Player.PlayerId} but no slot matched (slots={slots})");
                }
            }
        }

        /// <summary>
        /// On spawn, every remote player's MPNetworkPlayer sets IsDataPending and asks its owner
        /// client for a name. A bot never runs that client-side answer, which leaves a permanent "..."
        /// player and makes LeaveTable wait forever. Complete the profile host-side instead.
        /// </summary>
        /// <summary>
        /// The lobby team slot and the in-game seat are different numbers: the game shuffles the
        /// player list before spawning scene players, so a bot in lobby slot 2 can end up in seat 0.
        /// Turns, cameras, item grids and permissions all travel by the in-game seat, so resolve it
        /// separately instead of reusing the lobby slot.
        /// </summary>
        private void ResolveSceneSockets()
        {
            var gameplay = BotSeatsPlugin.Find<MPGameplayManager>();
            if (gameplay == null)
            {
                return;
            }

            var scenePlayers = gameplay.GetScenePlayers();

            foreach (var seat in _seats)
            {
                int index = -1;
                foreach (var scenePlayer in scenePlayers)
                {
                    if (scenePlayer == null || !scenePlayer.IsActive)
                    {
                        continue;
                    }

                    if (SeatForScenePlayer(scenePlayer) != seat)
                    {
                        continue;
                    }

                    index = scenePlayer.PlayerIndex;
                    break;
                }

                if (seat.SceneSocket == index)
                {
                    continue;
                }

                seat.SceneSocket = index;
                if (index >= 0)
                {
                    // Only on change: this runs every frame.
                    BotSeatsPlugin.L.LogInfo($"[seat] {seat.Name} plays in seat {index} (lobby slot {seat.Socket})");
                }
            }
        }

        internal string NameForSceneSocket(int socket)
        {
            foreach (var seat in _seats)
            {
                if (seat.SceneSocket == socket)
                {
                    return seat.Name;
                }
            }

            return null;
        }

        private void CompleteBotProfiles(MPHandlerPlayer handler)
        {
            _profileTimer += Time.unscaledDeltaTime;
            if (_profileTimer < ProfileRepublishSeconds)
            {
                return;
            }

            _profileTimer = 0f;

            foreach (var networkPlayer in handler.NetworkPlayers.ToArray())
            {
                try
                {
                    if (networkPlayer == null || networkPlayer.Object == null)
                    {
                        continue;
                    }

                    var playerRef = networkPlayer.Object.InputAuthority;
                    var seat = SeatFor(playerRef);
                    if (seat == null)
                    {
                        continue;
                    }

                    PublishName(networkPlayer, seat);

                    if (_profileLogged.Add(playerRef))
                    {
                        BotSeatsPlugin.L.LogInfo($"[profile] {seat.Name} name published to all peers (slot {networkPlayer.PlatformIndex})");
                    }
                }
                catch (Exception e)
                {
                    BotSeatsPlugin.L.LogWarning("[profile] publish failed: " + e.Message);
                }
            }
        }

        /// <summary>
        /// Sends a bot's name the way its own client would have. The game's lobby rows are painted
        /// from LocalUserInfo on every peer by RPC_SendUserName, so a host-side field write left
        /// every other client with a "..." seat and a permanently pending player profile.
        /// </summary>
        private static void PublishName(MPNetworkPlayer networkPlayer, BotSeat seat)
        {
            if (SendUserNameRpc != null)
            {
                try
                {
                    SendUserNameRpc.Invoke(networkPlayer, new object[] { seat.Name, seat.Guid.ToByteArray() });
                }
                catch (Exception e)
                {
                    BotSeatsPlugin.L.LogWarning("[profile] name RPC failed: " + e.Message);
                }
            }

            // The RPC also runs on the host, but only when the host holds authority over the player
            // object; keep the direct write so the host is never the peer without the name.
            if (SetUserNameMethod != null)
            {
                SetUserNameMethod.Invoke(networkPlayer, new object[] { seat.Name });
            }
            else if (PendingSetter != null)
            {
                PendingSetter.Invoke(networkPlayer, new object[] { false });
            }
        }

        /// <summary>
        /// The lobby panel reads its four player rows straight out of PlatformLobbyController.Users,
        /// and in a one-process session every bot's row resolves to the host's Xbox profile. Give each
        /// bot its own row so the lobby lists it by name as it joins.
        /// </summary>
        private void SyncLobbyNames(MPGlobalManager mgr, MPHandlerPlayer handler)
        {
            if (handler == null)
            {
                return;
            }

            _lobbySyncTimer += Time.unscaledDeltaTime;
            bool due = _lobbySyncTimer >= 0.5f;
            if (!due)
            {
                return;
            }
            _lobbySyncTimer = 0f;

            try
            {
                var controller = mgr.GetHandler<MPHandlerLobby>()?.LobbyController;
                var users = controller?.Users;
                if (users == null)
                {
                    return;
                }

                bool changed = false;
                foreach (var networkPlayer in handler.NetworkPlayers)
                {
                    if (networkPlayer == null || networkPlayer.Object == null)
                    {
                        continue;
                    }

                    var seat = SeatFor(networkPlayer.Object.InputAuthority);
                    if (seat == null)
                    {
                        continue;
                    }

                    int index = networkPlayer.PlatformIndex;
                    if (index <= 0 || index >= users.Length)
                    {
                        continue;
                    }

                    var info = users[index];
                    if (info != null && info.IsOccupied && info.UserName == seat.Name)
                    {
                        continue;
                    }

                    users[index] = new MPUserInfo(index) { UserName = seat.Name, IsOccupied = true };
                    changed = true;
                }

                if (changed)
                {
                    controller.OnUserInfoUpdated?.Invoke();
                    BotSeatsPlugin.L.LogInfo("[lobby] bot rows updated: " + SlotSummary());
                }
            }
            catch (Exception e)
            {
                BotSeatsPlugin.L.LogWarning("[lobby] name sync failed: " + e.Message);
            }
        }

        /// <summary>
        /// A bot peer loads no scene, so its scene player never sends RPC_MemberReady. The in-game
        /// lobby waits for every member before starting a round, so credit the bots host-side.
        ///
        /// The game's own ready RPC carries the player's PlayerId, not its seat index - crediting a
        /// seat index instead collides with the host's PlayerId (1) and can never reach 4/4.
        /// </summary>
        private void CreditReadiness()
        {
            var lobby = BotSeatsPlugin.Find<MPInGameLobbyManager>();
            if (lobby == null)
            {
                return;
            }

            var gameplay = BotSeatsPlugin.Find<MPGameplayManager>();
            if (gameplay == null)
            {
                return;
            }

            float now = Time.realtimeSinceStartup;
            if (_readyWindowUntil <= 0f)
            {
                _readyWindowUntil = now + ReadyRebroadcastSeconds;
            }

            if (now > _readyWindowUntil || now - _readySentAt < ReadyRebroadcastStepSeconds)
            {
                return;
            }

            _readySentAt = now;

            foreach (var scenePlayer in gameplay.GetScenePlayers())
            {
                if (scenePlayer == null || !scenePlayer.IsActive)
                {
                    continue;
                }

                var networkPlayer = scenePlayer.NetworkPlayer;
                if (networkPlayer == null || networkPlayer.Object == null)
                {
                    continue;
                }

                var seat = SeatForScenePlayer(scenePlayer);
                if (seat == null)
                {
                    continue;
                }

                var player = networkPlayer.Object.InputAuthority;
                if (!player.IsRealPlayer)
                {
                    continue;
                }

                try
                {
                    // RPC_MemberReady is the game's own ready report, and it is what moves every
                    // peer's "waiting for players" count. Only the owning client sends it, and a
                    // bot's peer loads no scene and runs no scene player, so nobody ever did - the
                    // host merely added itself to its local tally. That is exactly how a real
                    // client froze on "waiting for players" while the host's match carried on.
                    scenePlayer.RPC_MemberReady(player.PlayerId);

                    // Also credit locally: the RPC invokes on the sender too, and a duplicate add
                    // is free, but the host must never be the peer left waiting.
                    lobby.MemberJoined(player.PlayerId);

                    if (_readyLogged.Add(player.PlayerId))
                    {
                        BotSeatsPlugin.L.LogInfo($"[ready] {seat.Name} marked ready for all peers (playerId {player.PlayerId})");
                    }
                }
                catch (Exception e)
                {
                    BotSeatsPlugin.L.LogWarning("[ready] credit failed: " + e.Message);
                }
            }
        }

        /// <summary>
        /// Bot item grabbing, played out through the game's own third-person hand animations.
        ///
        /// A human client calls MPItemManager.GrabItemRequest / PlaceItemRequest from its UI; those
        /// only exist on that player's peer. The host can issue the same RPCs for a bot's socket, and
        /// the non-owner branch of each handler runs the hands, moves the item out of the briefcase,
        /// fills the bot's grid and registers the inventory - so bots really take items instead of
        /// sitting in front of an untouched box.
        /// </summary>
        private void DriveBotItemPhases()
        {
            var gameplay = BotSeatsPlugin.Find<MPGameplayManager>();
            if (gameplay == null)
            {
                return;
            }

            if (!gameplay.ItemGrabbingInProgress)
            {
                if (_itemPhaseEnded.Count > 0)
                {
                    BotSeatsPlugin.L.LogInfo("[items] grab phase closed");
                }

                _itemPhaseEnded.Clear();
                foreach (var s in _seats)
                {
                    s.NextGrabAt = 0f;
                    s.GrabPhaseSince = 0f;
                    s.GrabbedThisPhase = false;
                    s.LastPlacementClosed = false;
                }

                return;
            }

            var items = BotSeatsPlugin.Find<MPItemManager>();
            var rounds = BotSeatsPlugin.Find<MPRoundManager>();
            if (items == null || rounds == null)
            {
                return;
            }

            float now = Time.realtimeSinceStartup;

            foreach (var scenePlayer in gameplay.GetScenePlayers())
            {
                if (scenePlayer == null || !scenePlayer.IsActive)
                {
                    continue;
                }

                var seat = SeatForScenePlayer(scenePlayer);
                if (seat == null)
                {
                    continue;
                }

                int socket = scenePlayer.PlayerIndex;
                if (socket < 0)
                {
                    continue;
                }

                var props = scenePlayer.ScenePlayerProperties;
                if (props == null)
                {
                    continue;
                }

                // The item phase also runs when the shotgun is reloaded mid-round, and a dead seat can
                // still be flagged. Driving grabs there would play the briefcase/hand animations and
                // stand the corpse up, so the flag is dropped and the seat is only reported ready.
                if (scenePlayer.IsDead && props.IsGrabbingItems)
                {
                    props.IsGrabbingItems = false;
                    BotSeatsPlugin.L.LogInfo($"[items] {seat.Name} is dead - leaving its briefcase alone");
                }

                if (!props.IsGrabbingItems)
                {
                    // IsPlacingLastItem closes the phase before the hand animation has finished, so
                    // let the last placement play out before telling the server we are done.
                    if (seat.GrabPhaseSince > 0f && now < seat.NextGrabAt)
                    {
                        continue;
                    }

                    // The last placement closes the phase; report it to the server once.
                    if (_itemPhaseEnded.Add(socket))
                    {
                        bool grabbed = seat.GrabbedThisPhase;
                        seat.GrabPhaseSince = 0f;
                        seat.GrabbedThisPhase = false;

                        // The last placement already shut the box on this peer.
                        bool gameClosed = seat.LastPlacementClosed;
                        seat.LastPlacementClosed = false;

                        try
                        {
                            rounds.RPC_SendItemGrabbingEndToServer(socket);

                            // Only a seat that actually grabbed has a box to close and hands to put
                            // back. The game's own else-branch for a seat that did not grab stops
                            // here, and so must this one: running the return animation on a dead bot
                            // re-enables its third-person animator and stands it up mid-round.
                            if (grabbed)
                            {
                                // Other peers get the briefcase-return animation from
                                // RPC_PlayerFinishedItemGrabbing, which is InvokeLocal = false. The bot's
                                // own peer holds no objects and the host is the only rendering peer, so
                                // nobody would ever play it and the bot's box stays open on the table.
                                //
                                // A last placement is no different: RPC_SendPlaceItem takes the
                                // non-owner branch for a bot (Hand_PlaceItem), which puts the hands back
                                // but never plays the briefcase animation, and the matching
                                // RPC_PlayerFinishedItemGrabbing is only sent from PlaceItem - the
                                // owner's branch, which a bot never runs. Skipping the close when the
                                // last placement had already ended the phase was exactly what left an
                                // open box standing on the bot's table until its next turn moved the
                                // model.
                                // Every other peer keeps the lid open until it is told the box is
                                // finished: the return animation only exists on the peer that owns
                                // the case, and a bot's box is owned by nobody. This is the same
                                // RPC a human's last placement broadcasts, so each client clears
                                // the grabbing flag and plays the same briefcase return - without
                                // it the bot's box sat open on their table until its next turn.
                                try
                                {
                                    items.RPC_PlayerFinishedItemGrabbing(socket);
                                }
                                catch (Exception e)
                                {
                                    BotSeatsPlugin.L.LogWarning("[items] briefcase broadcast failed: " + e.Message);
                                }

                                items.AnimateItemBriefcase(false, socket, MPAnimationHolder.MPItemBriefcase.ReturnBriefcase);

                                // The hands' yoyo lerps and the third-person animator the grab disables
                                // are what a human's own client resets when they close their box. Doing
                                // it here is what lets the box shut fully and the hands go back, instead
                                // of the bot staying frozen with an open box for the whole round.
                                var botPlayer = gameplay.GetScenePlayer(socket);
                                if (botPlayer != null)
                                {
                                    botPlayer.ScenePlayerProperties.IsHoldingItemToPlace = false;
                                    // The last placement already put the hands back on its own
                                    // (Hand_PlaceItem ends in Hands_ReturnBriefcase), so only the
                                    // timeout path has hands left to return.
                                    if (!gameClosed && botPlayer.HandManager != null)
                                    {
                                        botPlayer.HandManager.Hands_ReturnBriefcase();
                                    }
                                }
                            }

                            BotSeatsPlugin.L.LogInfo($"[items] {seat.Name} finished item grabbing (socket {socket}, grabbed={grabbed}, ready={ReadySummary(rounds)})");
                        }
                        catch (Exception e)
                        {
                            _itemPhaseEnded.Remove(socket);
                            BotSeatsPlugin.L.LogWarning("[items] end failed: " + e.Message);
                        }
                    }

                    continue;
                }

                if (seat.GrabPhaseSince <= 0f)
                {
                    seat.GrabPhaseSince = now;
                    seat.GrabbedThisPhase = true;
                    // The box has to finish opening before the first grab: the grab swaps the hand
                    // lerps and disables the third-person animator, which stops an opening animation
                    // wherever it got to. The flap is quick, though, and players are already pulling
                    // items out within a second or two - waiting five left the bots picking long
                    // after every human had closed their box.
                    seat.NextGrabAt = now + BotSeatsPlugin.GrabOpenSeconds;
                    BotSeatsPlugin.L.LogInfo($"[items] {seat.Name} starting to grab (socket {socket}, allowed={gameplay.ActiveNumItemsToGrab})");
                }

                if (now - seat.GrabPhaseSince > 20f)
                {
                    BotSeatsPlugin.L.LogWarning($"[items] {seat.Name} grab phase did not finish - closing it");
                    props.IsGrabbingItems = false;
                    continue;
                }

                if (now < seat.NextGrabAt)
                {
                    continue;
                }

                try
                {
                    if (!props.IsHoldingItemToPlace)
                    {
                        int itemType = gameplay.GetItemToGrab(scenePlayer, incrementingInventory: true);
                        if (itemType < 0)
                        {
                            BotSeatsPlugin.L.LogInfo($"[items] {seat.Name} has nothing left to take");
                            props.IsGrabbingItems = false;
                            continue;
                        }

                        items.RPC_SendGrabItem(socket, (ItemType)itemType);
                        // Hand_GrabItem runs a 200ms hand lerp, then swaps the hand and mesh in.
                        // Touching the next grab before that finishes is what made the case look
                        // like it never opened: the animator was cut off mid-gesture every time.
                        // A beat past the lerp is enough; humans chain grabs faster than this.
                        seat.NextGrabAt = now + BotSeatsPlugin.GrabStepSeconds;
                        BotSeatsPlugin.L.LogInfo($"[items] {seat.Name} takes {((ItemType)itemType)} (grabbed {props.NumOfItemCurrentlyGrabbed + 1})");
                    }
                    else
                    {
                        int grid = FirstFreeGrid(props);
                        if (grid < 0)
                        {
                            BotSeatsPlugin.L.LogWarning($"[items] {seat.Name} has no free grid slot - closing grab phase");
                            props.IsGrabbingItems = false;
                            continue;
                        }

                        bool isLast = gameplay.IsPlacingLastItem(scenePlayer);
                        seat.LastPlacementClosed = isLast;
                        items.RPC_SendPlaceItem(socket, grid, isLast);
                        // Hand_PlaceItem lerps the hand to the grid and only then hides it; closing
                        // the box on the same frame would freeze the hand halfway there, which is
                        // the "hands never place the item" look. A last placement runs the
                        // briefcase return too, so it needs a slightly longer wait.
                        seat.NextGrabAt = now + (isLast ? BotSeatsPlugin.GrabPlaceSeconds + 0.3f : BotSeatsPlugin.GrabPlaceSeconds);
                        BotSeatsPlugin.L.LogInfo($"[items] {seat.Name} places into slot {grid} (last={isLast})");
                    }
                }
                catch (Exception e)
                {
                    BotSeatsPlugin.L.LogWarning($"[items] {seat.Name} grab step failed: {e.Message}");
                    seat.NextGrabAt = now + 1.5f;
                }
            }
        }

        private static int FirstFreeGrid(MPScenePlayerProperties props)
        {
            for (int i = 0; i < props.UserInventory.Length; i++)
            {
                if (props.UserInventory[i] == ItemType.NONE)
                {
                    return i;
                }
            }

            return -1;
        }

        private static string ReadySummary(MPRoundManager rounds)
        {
            try
            {
                if (PlayersReadyField?.GetValue(rounds) is Dictionary<int, bool> ready)
                {
                    return string.Join(",", ready.Select(kv => $"{kv.Key}:{(kv.Value ? "y" : "n")}").ToArray());
                }
            }
            catch (Exception)
            {
            }

            return "?";
        }

        internal void DisconnectAll()
        {
            if (_seats.Count > 0)
            {
                BotSeatsPlugin.L.LogInfo($"[teardown] releasing {_seats.Count} bot runner(s)");
            }

            var mgr = BotSeatsPlugin.Find<MPGlobalManager>();
            var users = mgr?.GetHandler<MPHandlerLobby>()?.LobbyController?.Users;
            var handler = mgr?.GetHandler<MPHandlerPlayer>();

            foreach (var seat in _seats)
            {
                try
                {
                    // Clear the row this bot actually occupies, not its lobby join slot.
                    int index = seat.Socket;
                    var networkPlayer = handler?.NetworkPlayers.FirstOrDefault(
                        p => p != null && p.Object != null && p.Object.InputAuthority == seat.Player);
                    if (networkPlayer != null)
                    {
                        index = networkPlayer.PlatformIndex;
                    }

                    if (users != null && index >= 0 && index < users.Length)
                    {
                        users[index] = new MPUserInfo();
                    }

                    ShutdownRunner(seat);
                }
                catch (Exception e)
                {
                    BotSeatsPlugin.L.LogWarning($"{seat.Name} shutdown failed: {e.Message}");
                }
            }

            _seats.Clear();
            _profileLogged.Clear();
            _readyLogged.Clear();
            _readyWindowUntil = 0f;
            _readySentAt = 0f;
            _itemPhaseEnded.Clear();
            _nextBotNumber = 1;
        }

        internal BotSeat SeatFor(PlayerRef player)
        {
            if (!player.IsRealPlayer)
            {
                return null;
            }

            foreach (var seat in _seats)
            {
                if (seat.Player == player)
                {
                    return seat;
                }
            }

            return null;
        }

        /// <summary>
        /// Match a scene player to its bot through the network player it belongs to. The name is a
        /// second chance: bot names are written host-side, so it is already correct when the seat's
        /// PlayerRef was resolved late.
        /// </summary>
        internal BotSeat SeatForScenePlayer(MPNetworkScenePlayer scenePlayer)
        {
            if (scenePlayer == null)
            {
                return null;
            }

            var networkPlayer = scenePlayer.NetworkPlayer;
            if (networkPlayer == null || networkPlayer.Object == null)
            {
                return null;
            }

            var seat = SeatFor(networkPlayer.Object.InputAuthority);
            if (seat != null)
            {
                return seat;
            }

            string userName = networkPlayer.UserName;
            if (string.IsNullOrEmpty(userName))
            {
                return null;
            }

            foreach (var candidate in _seats)
            {
                if (candidate.Name == userName)
                {
                    return candidate;
                }
            }

            return null;
        }

        internal string NameFor(PlayerRef player)
        {
            return SeatFor(player)?.Name;
        }

        internal string NameForSocket(int socket)
        {
            foreach (var seat in _seats)
            {
                if (seat.Socket == socket)
                {
                    return seat.Name;
                }
            }

            return null;
        }

        internal string SlotSummary()
        {
            if (_seats.Count == 0)
            {
                return "-";
            }

            return string.Join(",", _seats.Select(s => $"{s.Name}:{(s.Socket < 0 ? "?" : s.Socket.ToString())}").ToArray());
        }

        internal void LogReadiness()
        {
            var mgr = BotSeatsPlugin.Find<MPGlobalManager>();
            var runner = mgr?.Runner;
            var handler = mgr?.GetHandler<MPHandlerPlayer>();

            BotSeatsPlugin.L.LogInfo("--- readiness ---");
            BotSeatsPlugin.L.LogInfo($"scene={UnityEngine.SceneManagement.SceneManager.GetActiveScene().name} multiplayer={MPState.IsMultiplayer} server={MPState.IsServer} inGame={MPState.IsInGameplayScene}");
            BotSeatsPlugin.L.LogInfo($"peerMode={NetworkProjectConfig.Global.PeerMode} multipeer={MPState.IsRunningInMultipeer}");
            BotSeatsPlugin.L.LogInfo($"session={runner?.SessionInfo?.Name} region={runner?.SessionInfo?.Region} open={runner?.SessionInfo?.IsOpen} visible={runner?.SessionInfo?.IsVisible}");
            BotSeatsPlugin.L.LogInfo($"capacity={runner?.Config.Simulation.PlayerCount} active={runner?.ActivePlayers.Count()} pendingData={handler?.IsAnyPlayerDataPending()}");
            BotSeatsPlugin.L.LogInfo($"slots={(handler == null ? "?" : string.Join(",", handler.Players.Select(p => p.HasValue ? p.Value.PlayerId.ToString() : "-").ToArray()))} bots={SlotSummary()}");

            foreach (var seat in _seats)
            {
                BotSeatsPlugin.L.LogInfo($"  {seat.Name}: running={seat.IsAlive} connecting={!seat.ConnectFinished} failed={seat.ConnectFailed} player={seat.Player.PlayerId} slot={seat.Socket}");
            }

            BotSeatsPlugin.L.LogInfo("-----------------");
        }
    }
}
