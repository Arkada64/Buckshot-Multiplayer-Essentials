using System.Collections.Generic;
using Cysharp.Threading.Tasks;
using HarmonyLib;
using UnityEngine;
using _2AwesomeStudio.Buckshot.Multiplayer;

namespace BotSeats
{
    /// <summary>
    /// The bot's brain runs on the host, not inside the bot's runner.
    ///
    /// The bot client stays a dumb puppet: it holds the connection and owns nothing else. Every
    /// decision is pushed through MPActionManager's existing request funnel with the bot's socket as
    /// the requesting player, so the host validates and executes it exactly like a human request and
    /// all clients receive the same RPC feedback.
    ///
    /// Play style is Double or Nothing: count the gun, act on what is actually known, and spend
    /// items when they convert into a shot the bot would otherwise have to gamble on.
    /// </summary>
    internal sealed class BotBrain
    {
        /// <summary>How long the third-person shotgun pickup animation needs before the next action.</summary>
        private const float PickupAnimationSeconds = 2.6f;

        /// <summary>Shoot animation: aim, shot, camera return, gun put down.</summary>
        private const float ShotAnimationSeconds = 4.6f;

        /// <summary>
        /// A look-around still ends with the head turning onto the seat that is about to be shot.
        /// MPUserLook lerps the model over a full second, so firing on the frame the turn starts
        /// leaves the bot shooting the wall it was looking at before.
        /// </summary>
        private const float QuickAimSeconds = 0.55f;

        /// <summary>Time the head is given to finish turning before the trigger is pulled.</summary>
        private const float LookSettleSeconds = 1.0f;

        /// <summary>Third-person item use: pick the item up, use it, put the hand back.</summary>
        private const float ItemAnimationSeconds = 4.6f;

        /// <summary>Adrenaline plays its own gesture before the steal view comes up.</summary>
        private const float StealDelaySeconds = 3.0f;

        /// <summary>Jammer boot-up, then the modem beeps before the target call is committed.</summary>
        private const float JammerBootSeconds = 5.0f;

        /// <summary>
        /// Beers a bot may drink in one turn segment. The dealer in Double or Nothing drinks every
        /// beer it can while the chamber is unknown, and a bot holding a case of them should thin the
        /// gun out the same way instead of stopping at one bottle.
        /// </summary>
        private const int MaxBeersPerTurn = 3;

        private readonly Dictionary<int, float> _busyUntil = new Dictionary<int, float>();
        private readonly Dictionary<int, float> _lastCreditAt = new Dictionary<int, float>();
        private readonly Dictionary<int, float> _actionableSince = new Dictionary<int, float>();
        private readonly Dictionary<int, BotMind> _minds = new Dictionary<int, BotMind>();
        private readonly Dictionary<int, PendingSteal> _steals = new Dictionary<int, PendingSteal>();
        private readonly Dictionary<int, PendingJam> _jams = new Dictionary<int, PendingJam>();
        private readonly Dictionary<int, PendingAim> _aims = new Dictionary<int, PendingAim>();

        /// <summary>
        /// The loader shows the shells going in before it hands out turns. Nothing on the table should
        /// be touched until the camera has come back from that, so any fresh load restarts this clock.
        /// </summary>
        private float _loadAt = float.NegativeInfinity;
        private const float LoadSettleSeconds = 3.2f;

        /// <summary>
        /// The gun the table is on now, as the round manager built it. Every mind starts its count
        /// from these numbers on each load: the loader shows the whole table how many shells went in
        /// and how many of them are live, so nothing from the previous sequence carries over.
        /// </summary>
        private int _loadSerial;
        private int _loadShells;
        private int _loadLive;
        private readonly Dictionary<int, int> _turnBudget = new Dictionary<int, int>();
        private readonly Dictionary<int, int> _hitsOn = new Dictionary<int, int>();

        /// <summary>Seat -> when it last took damage from anybody, so the table's wounded are known.</summary>
        private readonly Dictionary<int, float> _woundedAt = new Dictionary<int, float>();
        private readonly HashSet<int> _dead = new HashSet<int>();

        private int _lastTurnSocket = -1;
        private float _turnStartedAt;
        private float _turnSeenAt;
        private int _lastTargetSocket = -1;
        private int _lastGunCount = -1;
        private ShellType _lastTopOfGun;
        private bool _adrenalineBroken;

        private sealed class PendingSteal
        {
            public int Victim;
            public int Grid;
            public ItemType Type;
            public float SendAt;
        }

        private sealed class PendingJam
        {
            public int Target;
            public float SendAt;
        }

        /// <summary>
        /// A bot that has looked around the table and is about to commit to a shot. Players do not
        /// stare at one seat and pull the trigger: they sweep the table, dwell on a couple of
        /// people, and only then turn onto the one they picked. Replaying that sweep is what keeps
        /// the target unreadable from the head alone.
        /// </summary>
        private sealed class PendingAim
        {
            public int Target;

            /// <summary>The seats still to be glanced at, in order, before the turn onto Target.</summary>
            public List<int> Glances = new List<int>();

            public int NextGlance;

            /// <summary>When the current glance has been held long enough to move on.</summary>
            public float StepUntil;

            /// <summary>The shot goes off a full head turn after the sweep ends.</summary>
            public float FireAt;

            /// <summary>The model is already turning toward Target.</summary>
            public bool Facing;
        }

        private struct Held
        {
            public int Grid;
            public ItemType Type;
            public MPItem Item;
        }

        /// <summary>MPUserPermissionManager._pendingPlayer - who has already reported an action.</summary>
        private static readonly System.Reflection.FieldInfo PendingPlayersField =
            AccessTools.Field(typeof(MPUserPermissionManager), "_pendingPlayer");

        internal void Tick()
        {
            if (!BotSeatsPlugin.BrainEnabled.Value)
            {
                return;
            }

            var seats = BotSeatsPlugin.Seats;
            if (seats == null || seats.Seats.Count == 0 || !MPState.IsInGameplayScene)
            {
                _dead.Clear();
                return;
            }

            var turn = BotSeatsPlugin.Find<MPTurnManager>();
            var permissions = BotSeatsPlugin.Find<MPUserPermissionManager>();
            var actions = BotSeatsPlugin.Find<MPActionManager>();
            var gameplay = BotSeatsPlugin.Find<MPGameplayManager>();
            var interaction = BotSeatsPlugin.Find<MPInteractionManager>();
            var camera = BotSeatsPlugin.Find<MPCameraManager>();
            var items = BotSeatsPlugin.Find<MPItemManager>();
            var round = BotSeatsPlugin.Find<MPRoundManager>();
            if (turn == null || permissions == null || actions == null || gameplay == null)
            {
                return;
            }

            float now = Time.realtimeSinceStartup;

            var gun = gameplay.ActiveSequenceDictSequenceInShotgun;
            int gunCount = gun != null ? gun.Count : 0;

            // The round that was chambered last frame is the one that has just left the barrel.
            // A fired shell and a beer-racked shell are both shown to the table, so every bot is
            // allowed to count it.
            ShellType? leftTheGun = null;
            if (_lastGunCount >= 0 && gunCount < _lastGunCount)
            {
                leftTheGun = _lastTopOfGun;
            }

            if (gun != null && gun.Count > 0)
            {
                _lastTopOfGun = gun[0];
            }

            _lastGunCount = gunCount;

            TrackTurn(turn, seats, gameplay, now);
            CreditBotsWhenActionsResolve(permissions, actions, seats, now);

            if (interaction != null)
            {
                RecoverStuckShotgun(gameplay, interaction);
            }

            // Between sequences the boxes are open or the gun is being reloaded. A bot grabbing the
            // shotgun here is what produced a missing gun on the following load: the bot took the
            // table model out of the scene in the middle of the shell load.
            bool tableBusy = gameplay.ItemGrabbingInProgress
                || gameplay.ShotgunLoadingInProgress
                || gameplay.RunningWinRoutine
                || gun == null
                || gun.Count == 0;

            float sinceTurn = now - _turnSeenAt;

            foreach (var seat in seats.Seats)
            {
                // In-game seat, not the lobby join slot: the game shuffles players before spawning
                // scene players, so turns, cameras and permissions travel by the shuffled seat.
                int socket = seat.SceneSocket;
                if (socket < 0)
                {
                    continue;
                }

                // Counting is kept up before anything else, and for every seat: a bot that is dead,
                // being revived or otherwise inactive still watches the gun it will be handed when
                // it is back. Skipping this for inactive seats let a mind fall behind the barrel,
                // and a mind that is behind shifts every position it had looked at.
                var mind = MindFor(socket);
                mind.Sync(gameplay, leftTheGun, _loadSerial, _loadShells, _loadLive);

                var player = gameplay.GetScenePlayer(socket);
                if (player == null || !player.IsActive)
                {
                    continue;
                }

                var props = player.ScenePlayerProperties;
                if (props == null)
                {
                    continue;
                }

                if (player.IsDead)
                {
                    // A new load starts with MPRoundManager.ReviveAllDeadUsers, which plays the
                    // sit-up/return animation. Until that finishes the dead flag is still set, so a
                    // bot that died last round reads as dead right through the revive; writing the
                    // turn, the gun or the flags in that window fights the animation. Dead bots are
                    // only handled once the round is actually live again.
                    if (props.IsBeingRevived
                        || (round != null && !round.IsIntroFinished)
                        || gameplay.ItemGrabbingInProgress
                        || gameplay.ShotgunLoadingInProgress
                        || now - _loadAt < LoadSettleSeconds)
                    {
                        _actionableSince.Remove(socket);
                        continue;
                    }

                    HandleDeadBot(seat, turn, gameplay, props, socket);
                    continue;
                }

                if (_dead.Remove(socket))
                {
                    BotSeatsPlugin.L.LogInfo($"[brain] {seat.Name} is back in the round (seat {socket})");
                }

                // Watchdog outside the action gate: a two-step item whose second half can no longer
                // run would otherwise leave the whole table waiting on a pending action.
                if (_steals.TryGetValue(socket, out var stuckSteal) && now > stuckSteal.SendAt + 12f)
                {
                    _steals.Remove(socket);
                    ReleaseStalledRequest(permissions, seat, "adrenaline");
                }

                if (_jams.TryGetValue(socket, out var stuckJam) && now > stuckJam.SendAt + 12f)
                {
                    _jams.Remove(socket);
                    ReleaseStalledRequest(permissions, seat, "jammer");
                }

                if (turn.CurrentTurnSocket != socket)
                {
                    _actionableSince.Remove(socket);
                    continue;
                }

                // A jammed player is handed the gun and then has the turn taken away again a moment
                // later. Acting inside that window grabs the gun the table is about to take back,
                // which duplicates it and can fire it during the skip.
                if (props.IsJammed)
                {
                    _steals.Remove(socket);
                    _jams.Remove(socket);
                    _actionableSince.Remove(socket);
                    continue;
                }

                // "Actionable" is the whole gate: the gun has turned to this bot, nothing is
                // animating, and no other request is in flight. Both the think delay and the
                // stuck-turn timeout are measured from here, so time spent watching the boxes or
                // the shell load can never be mistaken for a bot that is refusing to act.
                if (tableBusy
                    || !props.HasTurn
                    || (camera != null && camera.IsCameraTweening)
                    || sinceTurn < BotSeatsPlugin.ThinkDelay.Value
                    || now - _loadAt < LoadSettleSeconds
                    || (_busyUntil.TryGetValue(socket, out float busyUntil) && now < busyUntil))
                {
                    _actionableSince.Remove(socket);
                    continue;
                }

                // Adrenaline and the jammer are two-step items: the use request only plays the
                // gesture, and the table is waiting on the follow-up (the steal, or the jam call)
                // before the action counts as finished. That follow-up has to run while a request is
                // still pending, or the bot and the whole table wait on each other forever.
                if (RunFollowUps(actions, turn, permissions, gameplay, mind, seat, socket, now))
                {
                    _actionableSince.Remove(socket);
                    continue;
                }

                if (permissions.HasPendingRPC)
                {
                    _actionableSince.Remove(socket);
                    continue;
                }

                if (!_actionableSince.TryGetValue(socket, out float actSince))
                {
                    actSince = now;
                    _actionableSince[socket] = now;
                }

                if (now - actSince > BotSeatsPlugin.TurnTimeout.Value)
                {
                    ForfeitTurn(turn, gameplay, socket, now);
                    _actionableSince.Remove(socket);
                    continue;
                }

                if (!props.IsHoldingShotgun)
                {
                    if (TryUseItem(actions, items, gameplay, props, mind, seat, socket, now))
                    {
                        _actionableSince.Remove(socket);
                        continue;
                    }

                    Request(actions, new MPRequestData
                    {
                        ActionType = MPActionType.PickShotgun,
                        PlayerIndex = socket,
                        TargetIndex = socket
                    });
                    _busyUntil[socket] = now + PickupAnimationSeconds + BotSeatsPlugin.ThinkDelay.Value;
                    _actionableSince.Remove(socket);
                    continue;
                }

                // Deciding: some bots look around the table first, the way a player does before
                // committing. It buys suspense, and the head is already turned at the target.
                if (!_aims.TryGetValue(socket, out var aim))
                {
                    int target = ChooseShotTarget(gameplay, mind, socket);

                    // Shooting its own head is not a choice that needs the table surveyed. Looking
                    // around first reads as if the bot were still picking a victim, so it stares
                    // straight ahead and pulls the trigger.
                    if (target == socket)
                    {
                        LookForward(gameplay, socket);
                        _aims[socket] = new PendingAim
                        {
                            Target = target,
                            Facing = true,
                            FireAt = now + QuickAimSeconds
                        };
                        _busyUntil[socket] = _aims[socket].FireAt;
                        _actionableSince.Remove(socket);
                        continue;
                    }

                    // Deciding: sweep the table the way a player does before committing. Each bot
                    // picks its own number of looks, so no two bots telegraph a shot the same way.
                    var glances = PickGlances(gameplay, socket, target);
                    if (glances.Count > 0)
                    {
                        LookAt(gameplay, socket, glances[0]);
                        BotSeatsPlugin.L.LogInfo($"[brain] {seat.Name} looks over seat {glances[0]} before shooting (seat {socket})");
                    }

                    // Stage one: only look around. The bot does not turn onto the target until the
                    // sweep is over, so a glance at another seat can never be the pose the shot is
                    // fired in.
                    _aims[socket] = new PendingAim
                    {
                        Target = target,
                        Glances = glances,
                        NextGlance = glances.Count > 0 ? 1 : 0,
                        StepUntil = now + (glances.Count > 0 ? GlanceSeconds() : QuickAimSeconds),
                        Facing = false
                    };
                    _busyUntil[socket] = _aims[socket].StepUntil;
                    _actionableSince.Remove(socket);
                    continue;
                }

                if (!aim.Facing)
                {
                    // Stage one, continued: one seat per beat until the sweep is done.
                    if (aim.NextGlance < aim.Glances.Count)
                    {
                        if (now < aim.StepUntil)
                        {
                            continue;
                        }

                        int glance = aim.Glances[aim.NextGlance++];
                        LookAt(gameplay, socket, glance);
                        BotSeatsPlugin.L.LogInfo($"[brain] {seat.Name} looks over seat {glance} before shooting (seat {socket})");
                        aim.StepUntil = now + GlanceSeconds();
                        _busyUntil[socket] = aim.StepUntil;
                        _actionableSince.Remove(socket);
                        continue;
                    }

                    if (now < aim.StepUntil)
                    {
                        continue;
                    }

                    int target = aim.Target;
                    var victimPlayer = gameplay.GetScenePlayer(target);
                    if (target != socket && (victimPlayer == null || !victimPlayer.IsActive || victimPlayer.IsDead))
                    {
                        target = ChooseShotTarget(gameplay, mind, socket);
                        aim.Target = target;
                    }

                    // Stage two: the head turns to whoever is actually going to be shot - the same
                    // SendRPC_Look a human's target button sends - and the shot waits for the turn.
                    LookAt(gameplay, socket, target);
                    BotSeatsPlugin.L.LogInfo($"[brain] {seat.Name} turns to seat {target} to shoot (seat {socket})");
                    aim.Facing = true;
                    aim.FireAt = now + LookSettleSeconds;
                    _busyUntil[socket] = aim.FireAt;
                    _actionableSince.Remove(socket);
                    continue;
                }

                // Stage three: the head has been on the target for a full turn - shoot.
                if (now < aim.FireAt)
                {
                    continue;
                }

                _aims.Remove(socket);

                int committed = aim.Target;
                var victim = gameplay.GetScenePlayer(committed);
                if (victim == null || !victim.IsActive || victim.IsDead)
                {
                    committed = ChooseShotTarget(gameplay, mind, socket);
                    LookAt(gameplay, socket, committed);
                }

                Shoot(actions, seat, gameplay, socket, committed, now);

                // A blank at its own head hands the turn straight back, and the bot picks the gun up
                // again for a fresh decision - the items it still has are not a continuation of the
                // decision the shot just ended. Resetting here is what lets it drink the rest of its
                // beers between two shots of the same turn.
                if (committed == socket)
                {
                    mind.BeginTurn();
                }
                _actionableSince.Remove(socket);
            }
        }

        /// <summary>
        /// The chambered shell was just flipped. Every bot at the table sees the inverter go and none
        /// of them sees which way it went, but the flip itself is deterministic, so each mind is told
        /// once and updates what it knows about the chamber from there.
        /// </summary>
        internal void NoteChamberFlipped(int bySocket)
        {
            var seats = BotSeatsPlugin.Seats;
            if (seats == null || seats.Seats.Count == 0)
            {
                return;
            }

            BotSeatsPlugin.L.LogInfo($"[brain] seat {bySocket} inverted the chamber");

            foreach (var seat in seats.Seats)
            {
                int socket = seat.SceneSocket;
                if (socket < 0)
                {
                    continue;
                }

                MindFor(socket).ChamberFlipped();
            }
        }

        /// <summary>
        /// The round manager just built the gun for a new sequence. The loader shows every shell
        /// going in, so both the length and the live/blank split are public: every mind restarts
        /// from here, and nothing from the old gun - including positions a bot had looked at -
        /// survives the reload.
        /// </summary>
        internal void NoteReload()
        {
            var gameplay = BotSeatsPlugin.Find<MPGameplayManager>();
            var gun = gameplay != null ? gameplay.ActiveSequenceDictSequenceInShotgun : null;
            if (gun == null)
            {
                return;
            }

            int shells = gun.Count;
            int live = CountLive(gameplay.ActiveSequenceDictSequenceVisible, shells);
            if (live < 0)
            {
                live = CountLive(gun, shells);
            }

            _loadSerial++;
            _loadShells = shells;
            _loadLive = live;
            _loadAt = Time.realtimeSinceStartup;

            BotSeatsPlugin.L.LogInfo($"[load] {shells} shells ({live} live / {shells - live} blank) - every seat restarts its count");
        }

        private static int CountLive(List<ShellType> shells, int expected)
        {
            if (shells == null || shells.Count != expected)
            {
                return -1;
            }

            int live = 0;
            foreach (var shell in shells)
            {
                if (shell == ShellType.Live)
                {
                    live++;
                }
            }

            return live;
        }

        private BotMind MindFor(int socket)
        {
            if (!_minds.TryGetValue(socket, out var mind))
            {
                mind = new BotMind();
                _minds[socket] = mind;
            }

            return mind;
        }

        private void TrackTurn(MPTurnManager turn, BotSeatManager seats, MPGameplayManager gameplay, float now)
        {
            if (turn.CurrentTurnSocket == _lastTurnSocket)
            {
                return;
            }

            _lastTurnSocket = turn.CurrentTurnSocket;
            _turnStartedAt = now;
            _turnSeenAt = now;
            _actionableSince.Clear();
            // A follow-up that never fired belongs to the turn that just ended; keeping it would
            // have the bot steal or jam out of turn.
            _steals.Clear();
            _jams.Clear();
            _aims.Clear();

            string name = seats.NameForSceneSocket(_lastTurnSocket);
            if (name == null)
            {
                return;
            }

            BotSeatsPlugin.L.LogInfo($"[brain] {name} turn begins (seat {_lastTurnSocket})");

            var player = gameplay != null ? gameplay.GetScenePlayer(_lastTurnSocket) : null;
            var props = player != null ? player.ScenePlayerProperties : null;
            if (props == null)
            {
                return;
            }

            var mind = MindFor(_lastTurnSocket);
            mind.BeginTurn();

            // Double or Nothing's dealer keeps spending until nothing left in its case is worth
            // using, and a bot that sits on four items does not read as a player. The cap is only
            // a brake so a full case does not empty in one turn: two items out of anything worth
            // carrying, three out of a case that is nearly full.
            int held = CountItems(props);
            int budget = held >= 5 ? 3 : held >= 2 ? 2 : 1;
            if (held <= 1 && Random.value < 0.15f)
            {
                budget = 0;
            }

            _turnBudget[_lastTurnSocket] = budget;
            BotSeatsPlugin.L.LogInfo($"[brain] {name} holds {held} item(s), plans up to {budget} ({mind.Summary()})");
        }

        /// <summary>
        /// A dead player is skipped by the turn order and sits out until the next round. A bot has
        /// nobody to click for it, so if the table ever lands on a dead bot's socket the turn has to
        /// be ended for it - otherwise the table waits on a player who cannot act.
        /// </summary>
        private void HandleDeadBot(BotSeat seat, MPTurnManager turn, MPGameplayManager gameplay,
            MPScenePlayerProperties props, int socket)
        {
            props.HasTurn = false;

            if (!_dead.Add(socket))
            {
                return;
            }

            BotSeatsPlugin.L.LogInfo($"[brain] {seat.Name} died - sitting out the round (seat {socket})");

            try
            {
                if (props.IsHoldingShotgun)
                {
                    var interaction = BotSeatsPlugin.Find<MPInteractionManager>();
                    var shotgun = interaction != null ? interaction.ShotgunInteraction : null;
                    if (shotgun != null)
                    {
                        shotgun.DropShotgun(socket);
                        props.IsHoldingShotgun = false;
                        shotgun.Visual.SetShotgunVisible_Global(true);
                    }
                }
            }
            catch (System.Exception e)
            {
                BotSeatsPlugin.L.LogWarning("[brain] dropping a dead bot's shotgun failed: " + e.Message);
            }

            if (turn.CurrentTurnSocket != socket)
            {
                return;
            }

            try
            {
                bool shotgunEmpty = gameplay.ActiveSequenceDictSequenceInShotgun == null
                    || gameplay.ActiveSequenceDictSequenceInShotgun.Count == 0;
                BotSeatsPlugin.L.LogWarning($"[brain] dead {seat.Name} still had the turn - ending it");
                turn.EndTurn(socket, passingNextTurn: true, shotgunEmpty).Forget();
            }
            catch (System.Exception e)
            {
                BotSeatsPlugin.L.LogError("[brain] ending a dead bot's turn failed: " + e);
            }
        }

        /// <summary>
        /// A bot that is still flagged as holding the shotgun when the table resets keeps the table
        /// model hidden for the whole next load - that is the gun that "disappears" until the round
        /// after. Drop it the same way the host drops the gun of a player who left.
        /// </summary>
        private void RecoverStuckShotgun(MPGameplayManager gameplay, MPInteractionManager interaction)
        {
            if (!gameplay.ItemGrabbingInProgress && !gameplay.ShotgunLoadingInProgress)
            {
                return;
            }

            var shotgun = interaction.ShotgunInteraction;
            if (shotgun == null)
            {
                return;
            }

            foreach (var seat in BotSeatsPlugin.Seats.Seats)
            {
                int socket = seat.SceneSocket;
                if (socket < 0)
                {
                    continue;
                }

                var player = gameplay.GetScenePlayer(socket);
                if (player == null)
                {
                    continue;
                }

                var props = player.ScenePlayerProperties;
                if (props == null || props.IsShooting || !props.IsHoldingShotgun)
                {
                    continue;
                }

                BotSeatsPlugin.L.LogWarning($"[brain] {seat.Name} still held the shotgun into a table reset - dropping it");

                try
                {
                    shotgun.DropShotgun(socket);
                    props.IsHoldingShotgun = false;
                    props.IsOnSecondaryInteraction = false;
                    shotgun.Visual.SetShotgunVisible_Global(true);
                }
                catch (System.Exception e)
                {
                    BotSeatsPlugin.L.LogWarning("[brain] shotgun recovery failed: " + e.Message);
                }
            }
        }

        // --- items ---------------------------------------------------------------------------

        /// <summary>
        /// Items are used through the same request the item grid sends: the host then runs the
        /// third-person pickup, the item's own animation and its animation events, so the item is
        /// consumed, its effect applied and the hand put back exactly like a human's.
        /// </summary>
        private bool TryUseItem(MPActionManager actions, MPItemManager itemManager, MPGameplayManager gameplay,
            MPScenePlayerProperties props, BotMind mind, BotSeat seat, int socket, float now)
        {
            int budget;
            if (!_turnBudget.TryGetValue(socket, out budget))
            {
                budget = 1;
            }

            if (mind.Remaining == 0)
            {
                return false;
            }

            var held = HeldItems(itemManager, props, socket);
            if (held.Count == 0)
            {
                return false;
            }

            var pick = ChooseItem(held, props, gameplay, mind, socket);
            if (pick < 0)
            {
                return false;
            }

            var choice = held[pick];

            // A beer keeps paying after the turn's item budget is spent: it ejects a shell, shows it
            // to the table and hands the turn back, so a bot with a case of beer and a gun full of
            // mostly blanks is meant to drink more than one. Bots stopped at a single bottle because
            // the budget was already used up by the first item of the turn.
            bool budgetLeft = mind.ItemsUsedThisTurn < budget;
            bool beerChain = choice.Type == ItemType.BEER
                && mind.Remaining >= 2
                && mind.BeersUsedThisTurn < MaxBeersPerTurn
                && mind.BlankAtLeast > mind.LiveAtMost;

            if (!budgetLeft && !beerChain)
            {
                return false;
            }

            mind.ItemsUsedThisTurn++;
            if (choice.Type == ItemType.BEER)
            {
                mind.BeersUsedThisTurn++;
            }

            _busyUntil[socket] = now + ItemAnimationSeconds + BotSeatsPlugin.ThinkDelay.Value;

            BotSeatsPlugin.L.LogInfo($"[brain] {seat.Name} uses {choice.Type} from slot {choice.Grid} ({mind.Summary()})");

            switch (choice.Type)
            {
                case ItemType.MAGNIFIER:
                    LearnChamberedShell(gameplay, mind);
                    break;

                // The inverter is not handled here: the flip lands when the host actually applies
                // it (MPGameplayManager.InvertUpcomingShellInSequence), and every bot's count is
                // moved from there. Flipping the model at request time counted a use that the
                // animation might still be waiting on.
                case ItemType.INVERTER:
                    break;

                case ItemType.PHONE:
                    LearnPhonePosition(gameplay, mind);
                    break;

                case ItemType.ADRENALINE:
                {
                    if (FindStealTarget(gameplay, socket, mind, out int victim, out int grid, out ItemType stolen))
                    {
                        _steals[socket] = new PendingSteal
                        {
                            Victim = victim,
                            Grid = grid,
                            Type = stolen,
                            SendAt = now + StealDelaySeconds
                        };
                        BotSeatsPlugin.L.LogInfo($"[brain] {seat.Name} will take {stolen} from seat {victim} (slot {grid})");
                    }

                    break;
                }

                case ItemType.JAMMER:
                {
                    if (FindJammerTarget(gameplay, socket, out int jamTarget, out float jamScore))
                    {
                        _jams[socket] = new PendingJam
                        {
                            Target = jamTarget,
                            SendAt = now + JammerBootSeconds
                        };

                        // Nothing else should happen while the box is booting.
                        _busyUntil[socket] = now + JammerBootSeconds;
                        BotSeatsPlugin.L.LogInfo($"[brain] {seat.Name} boots the jammer for seat {jamTarget} (score {jamScore:0.0})");
                    }

                    break;
                }
            }

            Request(actions, new MPRequestData
            {
                ActionType = MPActionType.UseItem,
                PlayerIndex = socket,
                TargetIndex = socket,
                TableSlotIndex = choice.Grid,
                ItemType = choice.Type
            });

            return true;
        }

        /// <summary>Best item to spend this turn, by grid slot, or -1 to keep everything.</summary>
        private int ChooseItem(List<Held> held, MPScenePlayerProperties props, MPGameplayManager gameplay,
            BotMind mind, int socket)
        {
            int count = held.Count;
            bool hurt = props.HealthOnRoundStart > 0 && props.HealthCurrent < props.HealthOnRoundStart;
            bool topKnown = mind.TopKnown(out ShellType top);
            int targetHealth = HealthiestOpponent(gameplay, socket);

            // Do not light up on reflex. A scratch stays "hurt" until the round ends, so always
            // smoking when wounded is what made the case look like it only ever held cigarettes. On
            // three or more health there is room to look at the chamber first and heal afterwards;
            // on two or less one live round is the round, so that smoke is unconditional.
            bool dire = props.HealthCurrent <= 2;
            if (hurt && (dire || Random.value < 0.45f))
            {
                int cigarette = Find(held, ItemType.CIGARETTE);
                if (cigarette >= 0)
                {
                    return cigarette;
                }
            }

            // Information converts every later decision. How much the glass is worth depends on the
            // count, though: an even split is exactly the case it settles, while a split that
            // already leans one way has nearly answered the question by arithmetic - looking then is
            // what made bots use a magnifier almost every single blind turn.
            if (!topKnown)
            {
                int magnifier = Find(held, ItemType.MAGNIFIER);
                if (magnifier >= 0 && Random.value < MagnifierChance(mind))
                {
                    return magnifier;
                }
            }

            // A known live round with a saw is two points of damage nobody can argue with.
            if (topKnown && top == ShellType.Live && !gameplay.IsBarrelSawedOff && targetHealth >= 2)
            {
                int saw = Find(held, ItemType.HANDSAW);
                if (saw >= 0 && (count >= 2 || targetHealth >= 3))
                {
                    return saw;
                }
            }

            // Double or Nothing does not only saw a shell it has looked at: the dealer also takes the
            // gamble when the count leans live. That is how a handsaw gets spent instead of riding
            // out the round in the case, and it is only done from a case that can spare it.
            if (!topKnown && !gameplay.IsBarrelSawedOff && count >= 2 && mind.Remaining >= 2
                && mind.LiveChance >= 0.5f && Random.value < 0.3f)
            {
                int gambleSaw = Find(held, ItemType.HANDSAW);
                if (gambleSaw >= 0)
                {
                    return gambleSaw;
                }
            }

            // A known blank can be turned into a sure live round. That is worth the inverter on its
            // own - a blank aimed at somebody does nothing.
            if (topKnown && top == ShellType.Blank && targetHealth >= 1)
            {
                int inverter = Find(held, ItemType.INVERTER);
                if (inverter >= 0)
                {
                    return inverter;
                }
            }

            // A phone names a round further down the gun - the positions the count cannot resolve,
            // and the ones the next few turns hinge on. It is only worth the call when the gun is
            // long enough for the game to name anything at all (two shells or fewer is "How
            // unfortunate") and when the position it can name is one the count has not already
            // settled. The gun's own length is used here, not the bot's model of it.
            int gunCount = gameplay.ActiveSequenceDictSequenceInShotgun?.Count ?? 0;
            if (gunCount >= 3 && mind.PhoneWouldTell(gunCount) && Random.value < 0.85f)
            {
                int phone = Find(held, ItemType.PHONE);
                if (phone >= 0)
                {
                    return phone;
                }
            }

            // The jammer buys a whole turn: the target's next turn is spent clearing their own
            // screen. That is worth more than most of the case, so it is spent early - but not from
            // a case of one.
            if (Random.value < 0.8f && FindJammerTarget(gameplay, socket, out _, out _))
            {
                int jammer = Find(held, ItemType.JAMMER);
                if (jammer >= 0)
                {
                    return jammer;
                }
            }

            // Depriving someone else of the item that answers this turn. The dealer reaches for
            // adrenaline as soon as it wants an item it does not own, even with an otherwise empty
            // case, so the only question here is whether there is a target worth taking.
            if (!_adrenalineBroken && FindStealTarget(gameplay, socket, mind, out _, out _, out _))
            {
                int adrenaline = Find(held, ItemType.ADRENALINE);
                if (adrenaline >= 0)
                {
                    return adrenaline;
                }
            }

            // Blind: rack the unknown round away and keep the turn. The dealer does this whenever
            // the chamber is unknown and the gun is not down to its last shell, whether or not the
            // rest of the case is worth anything.
            if (!topKnown && mind.Remaining >= 2)
            {
                int beer = Find(held, ItemType.BEER);
                if (beer >= 0)
                {
                    return beer;
                }
            }

            // Flip the order away from whoever is closest to running the table.
            if (count >= 2 && NextPlayerIsDangerous(gameplay, socket))
            {
                int remote = Find(held, ItemType.REMOTE);
                if (remote >= 0)
                {
                    return remote;
                }
            }

            return -1;
        }

        /// <summary>
        /// A magnifier decides the turn outright when live and blank rounds are level, so that is
        /// when bots look. As the count leans, the odds already name the chamber and the glass is
        /// worth keeping for a closer call later in the round.
        /// </summary>
        private static float MagnifierChance(BotMind mind)
        {
            if (mind.Uncertain)
            {
                return 0.55f;
            }

            switch (Mathf.Abs(mind.LiveLeft - mind.BlankLeft))
            {
                case 0:
                    return 0.95f;
                case 1:
                    return 0.45f;
                case 2:
                    return 0.2f;
                default:
                    return 0.08f;
            }
        }

        private List<Held> HeldItems(MPItemManager itemManager, MPScenePlayerProperties props, int socket)
        {
            var list = new List<Held>();

            if (itemManager == null || itemManager.ItemGridPanels == null || socket >= itemManager.ItemGridPanels.Length)
            {
                return list;
            }

            var panel = itemManager.ItemGridPanels[socket];
            if (panel == null)
            {
                return list;
            }

            for (int grid = 0; grid < props.UserInventory.Length; grid++)
            {
                var type = props.UserInventory[grid];
                if (type == ItemType.NONE)
                {
                    continue;
                }

                // Neither exists in the multiplayer build - the enum declares them, but there is no
                // MPItemMedicine or MPItemHandcuffs, so no session can hand them out.
                if (type == ItemType.MEDICINE || type == ItemType.HANDCUFFS)
                {
                    continue;
                }

                MPItem item;
                try
                {
                    item = panel.GetGridItem(grid);
                    if (item == null || !item.CanUse())
                    {
                        continue;
                    }
                }
                catch (System.Exception e)
                {
                    // The jammer asks the local jammer controller whether it has targets; if that
                    // is not ready yet the item simply waits a turn instead of throwing.
                    BotSeatsPlugin.L.LogWarning($"[brain] {type} reported unusable: {e.Message}");
                    continue;
                }

                list.Add(new Held { Grid = grid, Type = type, Item = item });
            }

            return list;
        }

        private static int Find(List<Held> held, ItemType type)
        {
            for (int i = 0; i < held.Count; i++)
            {
                if (held[i].Type == type)
                {
                    return i;
                }
            }

            return -1;
        }

        private static int CountItems(MPScenePlayerProperties props)
        {
            int count = 0;
            for (int i = 0; i < props.UserInventory.Length; i++)
            {
                if (props.UserInventory[i] != ItemType.NONE)
                {
                    count++;
                }
            }

            return count;
        }

        private static int HealthiestOpponent(MPGameplayManager gameplay, int selfSocket)
        {
            int best = 0;
            for (int i = 0; i < 4; i++)
            {
                if (i == selfSocket)
                {
                    continue;
                }

                var player = gameplay.GetScenePlayer(i);
                if (player == null || !player.IsActive || player.IsDead)
                {
                    continue;
                }

                best = Mathf.Max(best, player.ScenePlayerProperties.HealthCurrent);
            }

            return best;
        }

        private static bool NextPlayerIsDangerous(MPGameplayManager gameplay, int selfSocket)
        {
            var turn = BotSeatsPlugin.Find<MPTurnManager>();
            if (turn == null)
            {
                return false;
            }

            int next = (selfSocket + (turn.ActiveTurnOrder == TurnOrder.Clockwise ? 1 : 3)) % 4;
            var player = gameplay.GetScenePlayer(next);
            if (player == null || !player.IsActive || player.IsDead)
            {
                return false;
            }

            var props = player.ScenePlayerProperties;
            return CountItems(props) >= 4 || props.HealthCurrent >= 3;
        }

        /// <summary>
        /// Picks an item worth taking off somebody else, and prefers taking it from the player best
        /// able to spare it, so the same person is not picked clean every round.
        /// </summary>
        private bool FindStealTarget(MPGameplayManager gameplay, int selfSocket, BotMind mind,
            out int victimSocket, out int grid, out ItemType type)
        {
            victimSocket = -1;
            grid = -1;
            type = ItemType.NONE;

            var props = gameplay.GetScenePlayer(selfSocket)?.ScenePlayerProperties;
            if (props == null)
            {
                return false;
            }

            bool hurt = props.HealthOnRoundStart > 0 && props.HealthCurrent < props.HealthOnRoundStart;
            bool topKnown = mind.TopKnown(out ShellType top);

            float bestScore = float.MinValue;

            for (int i = 0; i < 4; i++)
            {
                if (i == selfSocket)
                {
                    continue;
                }

                var player = gameplay.GetScenePlayer(i);
                if (player == null || !player.IsActive || player.IsDead)
                {
                    continue;
                }

                var theirs = player.ScenePlayerProperties;
                if (theirs == null)
                {
                    continue;
                }

                // Taking from a player who is nearly out of the game is how a bot turns into a bully.
                float victimScore = CountItems(theirs) * 1.2f + theirs.HealthCurrent * 0.8f;

                for (int slot = 0; slot < theirs.UserInventory.Length; slot++)
                {
                    var candidate = theirs.UserInventory[slot];
                    if (candidate == ItemType.NONE || candidate == ItemType.ADRENALINE ||
                        candidate == ItemType.MEDICINE || candidate == ItemType.HANDCUFFS || candidate == ItemType.JAMMER)
                    {
                        continue;
                    }

                    float value;
                    switch (candidate)
                    {
                        case ItemType.HANDSAW:
                            if (gameplay.IsBarrelSawedOff || !topKnown || top != ShellType.Live)
                            {
                                continue;
                            }

                            value = 3f;
                            break;

                        case ItemType.CIGARETTE:
                            // Spending adrenaline on a cigarette is only worth it when the health is
                            // actually short; a scratch is not a reason to take one off the table.
                            if (!hurt || props.HealthCurrent > 2)
                            {
                                continue;
                            }

                            value = 2.5f;
                            break;

                        case ItemType.MAGNIFIER:
                            if (topKnown)
                            {
                                continue;
                            }

                            value = 2.2f;
                            break;

                        case ItemType.INVERTER:
                            if (!topKnown || top != ShellType.Blank)
                            {
                                continue;
                            }

                            value = 2f;
                            break;

                        case ItemType.BEER:
                            if (topKnown || mind.Remaining < 2)
                            {
                                continue;
                            }

                            value = 1.4f;
                            break;

                        default:
                            continue;
                    }

                    float score = value + victimScore + Random.value * 0.4f;
                    if (score > bestScore)
                    {
                        bestScore = score;
                        victimSocket = i;
                        grid = slot;
                        type = candidate;
                    }
                }
            }

            if (victimSocket < 0)
            {
                return false;
            }

            BotSeatsPlugin.L.LogInfo($"[brain] steal option: {type} from seat {victimSocket} slot {grid}");
            return true;
        }

        private bool SendSteal(MPActionManager actions, MPGameplayManager gameplay, BotMind mind,
            BotSeat seat, int socket, PendingSteal steal, float now)
        {
            var victim = gameplay.GetScenePlayer(steal.Victim);
            bool stillThere = victim != null
                && victim.ScenePlayerProperties != null
                && steal.Grid >= 0
                && steal.Grid < victim.ScenePlayerProperties.UserInventory.Length
                && victim.ScenePlayerProperties.UserInventory[steal.Grid] == steal.Type;

            if (!stillThere)
            {
                BotSeatsPlugin.L.LogWarning($"[brain] {seat.Name}'s steal target changed - looking again");
                if (!FindStealTarget(gameplay, socket, mind, out int retryVictim, out int retryGrid, out ItemType retryType))
                {
                    // An adrenaline that never turns into a steal leaves the table waiting on a
                    // selection that will never come. Stop spending the item for this session.
                    _adrenalineBroken = true;
                    BotSeatsPlugin.L.LogWarning($"[brain] {seat.Name} has nothing left worth stealing - adrenaline disabled for this session");
                    return false;
                }

                steal.Victim = retryVictim;
                steal.Grid = retryGrid;
                steal.Type = retryType;
            }

            BotSeatsPlugin.L.LogInfo($"[brain] {seat.Name} steals {steal.Type} from seat {steal.Victim} (slot {steal.Grid})");

            Request(actions, new MPRequestData
            {
                ActionType = MPActionType.StealItem,
                PlayerIndex = socket,
                TargetIndex = steal.Victim,
                TableSlotIndex = steal.Grid,
                ItemType = steal.Type
            });

            // A stolen inverter sits in the grid until it is used - taking it does not flip the
            // chamber. Counting it as a flip here is one of the ways the old live count drifted.
            if (steal.Type == ItemType.MAGNIFIER)
            {
                LearnChamberedShell(gameplay, mind);
            }

            _busyUntil[socket] = now + ItemAnimationSeconds;
            return true;
        }

        /// <summary>
        /// Runs the second half of a two-step item. Returns true when it handled this tick, so the
        /// brain does not start another action on top of a pending one.
        /// </summary>
        private bool RunFollowUps(MPActionManager actions, MPTurnManager turn, MPUserPermissionManager permissions,
            MPGameplayManager gameplay, BotMind mind, BotSeat seat, int socket, float now)
        {
            if (_steals.TryGetValue(socket, out var steal) && now >= steal.SendAt)
            {
                _steals.Remove(socket);
                if (!SendSteal(actions, gameplay, mind, seat, socket, steal, now))
                {
                    ReleaseStalledRequest(permissions, seat, "adrenaline");
                }

                return true;
            }

            if (_jams.TryGetValue(socket, out var jam) && now >= jam.SendAt)
            {
                _jams.Remove(socket);
                if (!SendJam(turn, gameplay, seat, socket, jam, now))
                {
                    ReleaseStalledRequest(permissions, seat, "jammer");
                }

                return true;
            }

            return false;
        }

        /// <summary>
        /// The use of a two-step item leaves the table waiting on its second half. If that half has
        /// nowhere to go, the pending action has to be released by hand or the round stops here.
        /// </summary>
        private static void ReleaseStalledRequest(MPUserPermissionManager permissions, BotSeat seat, string item)
        {
            BotSeatsPlugin.L.LogWarning($"[brain] {seat.Name}'s {item} had no target left - releasing the pending action");

            try
            {
                permissions.ResetPendingRPC(backToPreviousCamera: false);
            }
            catch (System.Exception e)
            {
                BotSeatsPlugin.L.LogWarning("[brain] clearing the pending action failed: " + e.Message);
            }

            permissions.HasPendingRPC = false;
        }

        /// <summary>
        /// Commits the jammer's target. A human confirms it on the jammer's own screen
        /// (MPItemJammerController.ConfirmButton) which ends in MPTurnManager.RPC_Jammer; the host
        /// can make that same call for a bot once the boot sequence has played out.
        /// </summary>
        private bool SendJam(MPTurnManager turn, MPGameplayManager gameplay, BotSeat seat, int socket,
            PendingJam jam, float now)
        {
            int target = jam.Target;
            bool stillValid = false;

            var player = target >= 0 && target < 4 ? gameplay.GetScenePlayer(target) : null;
            if (player != null && player.IsActive)
            {
                var props = player.ScenePlayerProperties;
                stillValid = props != null && !player.IsDead && !props.IsJammed;
            }

            if (!stillValid)
            {
                BotSeatsPlugin.L.LogWarning($"[brain] {seat.Name}'s jammer target is gone - picking another");
                if (!FindJammerTarget(gameplay, socket, out target, out _))
                {
                    return false;
                }
            }

            if (turn == null)
            {
                return false;
            }

            BotSeatsPlugin.L.LogInfo($"[brain] {seat.Name} jams seat {target}");

            try
            {
                turn.RPC_Jammer(socket, target);
            }
            catch (System.Exception e)
            {
                BotSeatsPlugin.L.LogError("[brain] jammer call failed: " + e);
                return false;
            }

            // The jammer exit gesture and camera move need a moment before the bot acts again.
            _busyUntil[socket] = now + 3.2f;
            return true;
        }

        /// <summary>
        /// Who to jam: mostly the player holding the most items and health, with a nudge towards
        /// whoever takes the next turn, and enough noise that the same seat is not always the
        /// victim. Players already jammed, dead players and the bot itself are not eligible - the
        /// same rule the jammer's own target screen uses.
        /// </summary>
        private bool FindJammerTarget(MPGameplayManager gameplay, int selfSocket, out int best, out float bestScore)
        {
            best = -1;
            bestScore = float.MinValue;

            var turn = BotSeatsPlugin.Find<MPTurnManager>();
            int next = -1;
            if (turn != null)
            {
                next = (selfSocket + (turn.ActiveTurnOrder == TurnOrder.Clockwise ? 1 : 3)) % 4;
            }

            for (int i = 0; i < 4; i++)
            {
                if (i == selfSocket)
                {
                    continue;
                }

                var player = gameplay.GetScenePlayer(i);
                if (player == null || !player.IsActive)
                {
                    continue;
                }

                var props = player.ScenePlayerProperties;
                if (props == null || player.IsDead || props.IsJammed)
                {
                    continue;
                }

                float score = CountItems(props) * 1.2f
                    + props.HealthCurrent * 1.2f
                    + Random.value * 2.5f;

                if (i == next)
                {
                    score += 2.5f;
                }

                if (turn != null && turn.CurrentTurnSocket == i)
                {
                    score += 1.2f;
                }

                if (score > bestScore)
                {
                    bestScore = score;
                    best = i;
                }
            }

            return best >= 0;
        }

        /// <summary>The magnifier shows the chambered round, which is exactly the top of the gun.</summary>
        private static void LearnChamberedShell(MPGameplayManager gameplay, BotMind mind)
        {
            var gun = gameplay.ActiveSequenceDictSequenceInShotgun;
            if (gun != null && gun.Count > 0)
            {
                mind.LearnTop(gun[0]);
            }
        }

        /// <summary>
        /// The burner phone call names one round from index 2 onwards, chosen by the game itself.
        /// Re-running that choice here means the bot learns the same thing a human would have heard.
        /// </summary>
        private static void LearnPhonePosition(MPGameplayManager gameplay, BotMind mind)
        {
            var gun = gameplay.ActiveSequenceDictSequenceInShotgun;
            if (gun == null || gun.Count <= 2)
            {
                return;
            }

            int index = Random.Range(2, gun.Count);
            if (index > 6)
            {
                index = 6;
            }

            if (index < gun.Count)
            {
                mind.LearnPosition(index, gun[index]);
            }
        }

        // --- shooting ------------------------------------------------------------------------

        /// <summary>
        /// A blank pointed at yourself is a free turn, a live round belongs in somebody else, and
        /// when the gun is blind the odds decide - but never at the cost of a bot on its last health.
        /// </summary>
        private void Shoot(MPActionManager actions, BotSeat seat, MPGameplayManager gameplay, int socket, int target, float now)
        {
            NoteShotFired(target, socket);

            Request(actions, new MPRequestData
            {
                ActionType = MPActionType.ShootShotgun,
                PlayerIndex = socket,
                TargetIndex = target
            });

            _busyUntil[socket] = now + ShotAnimationSeconds + BotSeatsPlugin.ThinkDelay.Value;
        }

        /// <summary>
        /// Turns the bot's head. This is the same call the game makes when a human picks a target:
        /// MPShotgunInteraction.LookAtTarget ends in MPUserLook.SendRPC_Look, which rotates the model
        /// by 45 degrees and replicates to every peer - so unmodded players see the bot look at them.
        /// </summary>
        private static void LookAt(MPGameplayManager gameplay, int socket, int target)
        {
            try
            {
                var player = gameplay.GetScenePlayer(socket);
                var interaction = BotSeatsPlugin.Find<MPInteractionManager>();
                var look = player != null ? player.GetBehaviour<MPUserLook>() : null;

                if (look == null || interaction == null)
                {
                    return;
                }

                look.SendRPC_Look((int)interaction.GetDirection(socket, target));
            }
            catch (System.Exception e)
            {
                BotSeatsPlugin.L.LogWarning("[brain] look-at failed: " + e.Message);
            }
        }

        /// <summary>
        /// How long one look lasts before the bot moves on. Players do not stare on a stopwatch: a
        /// glance away, a beat on somebody, and now and then a long look that goes on long enough to
        /// be uncomfortable. Mixing the three keeps the sweep from reading as a fixed animation.
        /// </summary>
        private static float GlanceSeconds()
        {
            float roll = Random.value;
            if (roll < 0.35f)
            {
                return 0.3f + Random.value * 0.4f;      // a quick flick away
            }

            if (roll < 0.75f)
            {
                return 0.7f + Random.value * 0.9f;      // a beat or two
            }

            return 1.6f + Random.value * 1.4f;          // a long, unhurried look
        }

        /// <summary>
        /// The sweep a player makes while deciding: sometimes none at all, usually one or two seats,
        /// occasionally the whole table. Consecutive looks never repeat the same seat, and the sweep
        /// does not come to rest on the seat that is about to be shot - a head that stops on the
        /// victim before the turn hands the target away.
        /// </summary>
        private static List<int> PickGlances(MPGameplayManager gameplay, int selfSocket, int realTarget)
        {
            var result = new List<int>();
            var seats = new List<int>();

            for (int i = 0; i < 4; i++)
            {
                if (i == selfSocket)
                {
                    continue;
                }

                var player = gameplay.GetScenePlayer(i);
                if (player != null && player.IsActive && !player.IsDead)
                {
                    seats.Add(i);
                }
            }

            if (seats.Count == 0)
            {
                return result;
            }

            float roll = Random.value;
            int count = roll < 0.2f ? 0 : roll < 0.65f ? 1 : roll < 0.9f ? 2 : 3;

            int last = -1;
            for (int i = 0; i < count; i++)
            {
                int pick = seats[Random.Range(0, seats.Count)];
                int guard = 0;
                while (pick == last && seats.Count > 1 && guard++ < 6)
                {
                    pick = seats[Random.Range(0, seats.Count)];
                }

                last = pick;
                result.Add(pick);
            }

            if (result.Count > 0 && result[result.Count - 1] == realTarget)
            {
                for (int i = 0; i < seats.Count; i++)
                {
                    int other = seats[i];
                    if (other != realTarget && (result.Count < 2 || other != result[result.Count - 2]))
                    {
                        result[result.Count - 1] = other;
                        break;
                    }
                }
            }

            return result;
        }

        /// <summary>
        /// Puts the head back to the middle. A glance or a turn leaves the model rotated, and a bot
        /// that shoots itself should be facing the gun, not the seat it happened to look at last.
        /// </summary>
        private static void LookForward(MPGameplayManager gameplay, int socket)
        {
            try
            {
                var player = gameplay.GetScenePlayer(socket);
                var look = player != null ? player.GetBehaviour<MPUserLook>() : null;
                if (look == null)
                {
                    return;
                }

                look.SendRPC_Look((int)Direction.Forward);
            }
            catch (System.Exception e)
            {
                BotSeatsPlugin.L.LogWarning("[brain] look-forward failed: " + e.Message);
            }
        }

        private int ChooseShotTarget(MPGameplayManager gameplay, BotMind mind, int socket)
        {
            var self = gameplay.GetScenePlayer(socket)?.ScenePlayerProperties;

            if (mind.TopKnown(out ShellType top))
            {
                return top == ShellType.Blank ? socket : PickOpponent(gameplay, socket);
            }

            // Nothing live can be left in the gun: shooting itself is a free turn whatever its
            // health is, and with the gun empty that turn carries straight into the next load.
            // This is a certainty, not a gamble, so it is decided before the health rule - a bot on
            // one health used to hand the blank to somebody else and lose the turn for it.
            if (mind.Remaining > 0 && mind.LiveAtMost == 0)
            {
                return socket;
            }

            // On one health the bot never gambles on itself: a wrong guess there is the end of its
            // round, while a blank aimed at somebody else only costs the turn.
            if (self != null && self.HealthCurrent <= 1)
            {
                return PickOpponent(gameplay, socket);
            }

            // Shooting an opponent with a blank does nothing at all; shooting itself with a blank
            // keeps the turn. So once the count says blanks outnumber live rounds, the round is
            // worth taking at its own head - the only risk is a health point it can afford.
            if (self != null && self.HealthCurrent >= 2)
            {
                if (mind.BlankAtLeast > mind.LiveAtMost)
                {
                    return socket;
                }

                // Even money: the game's own tempo argument still favours keeping the turn, so it
                // happens sometimes rather than every time.
                if (!mind.Uncertain && mind.BlankLeft == mind.LiveLeft && Random.value < 0.35f)
                {
                    return socket;
                }
            }

            return PickOpponent(gameplay, socket);
        }

        /// <summary>
        /// Normally spreads the damage - the healthiest opponent is the best target and a seat that
        /// was already shot is a worse one. Sometimes, though, a bot presses an advantage instead:
        /// it goes back for the seat it already hit, or finishes the one somebody else just put a
        /// round into, rather than handing the table a fair share each.
        /// </summary>
        private int PickOpponent(MPGameplayManager gameplay, int selfSocket)
        {
            int best = -1;
            float bestScore = float.MinValue;
            float now = Time.realtimeSinceStartup;

            bool press = Random.value < 0.35f;

            for (int i = 0; i < 4; i++)
            {
                if (i == selfSocket)
                {
                    continue;
                }

                var player = gameplay.GetScenePlayer(i);
                if (player == null || !player.IsActive || player.IsDead)
                {
                    continue;
                }

                var props = player.ScenePlayerProperties;
                _hitsOn.TryGetValue(i, out int hits);
                _woundedAt.TryGetValue(i, out float woundedAt);
                bool wounded = now - woundedAt < 15f;

                float score = props.HealthCurrent * 2f
                    + CountItems(props) * 0.35f
                    + Random.value * 0.6f;

                if (press)
                {
                    // Playing up an advantage: finish what is already bleeding, including a seat
                    // somebody else (bot or human) shot a moment ago.
                    if (i == _lastTargetSocket)
                    {
                        score += 2.4f;
                    }

                    if (wounded)
                    {
                        score += 1.8f;
                    }

                    if (props.HealthCurrent <= 2)
                    {
                        score += 1.1f;
                    }
                }
                else
                {
                    // Otherwise keep the table honest: damage goes where it has not gone yet.
                    score -= hits * 1.5f;
                    score -= i == _lastTargetSocket ? 1.25f : 0f;
                    score += wounded ? 0.4f : 0f;
                }

                if (score > bestScore)
                {
                    bestScore = score;
                    best = i;
                }
            }

            return best < 0 ? selfSocket : best;
        }

        /// <summary>
        /// Called for every shot that lands, whoever fired it, so a bot can see who the table is
        /// already working on and join in.
        /// </summary>
        internal void NoteDamage(int victimSocket, int shooterSocket)
        {
            if (victimSocket < 0 || victimSocket == shooterSocket)
            {
                return;
            }

            _woundedAt[victimSocket] = Time.realtimeSinceStartup;
        }

        private void NoteShotFired(int target, int selfSocket)
        {
            if (target == selfSocket)
            {
                return;
            }

            _hitsOn.TryGetValue(target, out int hits);
            _hitsOn[target] = hits + 1;
            _lastTargetSocket = target;
        }

        /// <summary>
        /// If a bot's turn never resolves - a rejected request, an animation that never ends - the
        /// table would sit there forever, because nobody can act for the bot. The host already knows
        /// how to end a turn on someone else's behalf (it does it when a player disconnects).
        /// </summary>
        private void ForfeitTurn(MPTurnManager turn, MPGameplayManager gameplay, int socket, float now)
        {
            try
            {
                bool shotgunEmpty = gameplay.ActiveSequenceDictSequenceInShotgun == null
                    || gameplay.ActiveSequenceDictSequenceInShotgun.Count == 0;
                BotSeatsPlugin.L.LogWarning($"[brain] bot slot {socket} could not act for {BotSeatsPlugin.TurnTimeout.Value:0}s - ending its turn");
                turn.EndTurn(socket, passingNextTurn: true, shotgunEmpty).Forget();
                _turnStartedAt = now;
                _busyUntil[socket] = now + 3f;
            }
            catch (System.Exception e)
            {
                BotSeatsPlugin.L.LogError("[brain] forced end turn failed: " + e);
            }
        }

        private static void Request(MPActionManager actions, MPRequestData data)
        {
            try
            {
                if (data.ActionType != MPActionType.UseItem)
                {
                    BotSeatsPlugin.L.LogInfo($"[brain] {data.ActionType} player={data.PlayerIndex} target={data.TargetIndex}");
                }

                actions.RPC_SendRequestToServer(data);
            }
            catch (System.Exception e)
            {
                BotSeatsPlugin.L.LogError("[brain] request failed: " + e);
            }
        }

        /// <summary>
        /// The turn flow waits for every player to report that an action finished before the next
        /// turn starts. A bot client cannot run that client-side code path, so credit its socket as
        /// soon as a request goes pending; otherwise the game deadlocks waiting on it.
        /// </summary>
        private void CreditBotsWhenActionsResolve(MPUserPermissionManager permissions, MPActionManager actions,
            BotSeatManager seats, float now)
        {
            if (!permissions.HasPendingRPC)
            {
                _lastCreditAt.Clear();
                return;
            }

            var pending = PendingPlayersField?.GetValue(permissions) as HashSet<int>;

            foreach (var seat in seats.Seats)
            {
                if (!seat.Player.IsRealPlayer)
                {
                    continue;
                }

                // The game's action-finished RPC carries the player's PlayerId
                // (MPReferencesManager.PlayerRefIndex), not the seat index. Reporting a seat index
                // collides with the host's own PlayerId, the pending quorum can never be reached and
                // the host's controls stay locked after the first action.
                int id = seat.Player.PlayerId;

                if (pending != null && pending.Contains(id))
                {
                    continue;
                }

                if (_lastCreditAt.TryGetValue(id, out float last) && now - last < 1f)
                {
                    continue;
                }

                _lastCreditAt[id] = now;

                try
                {
                    actions.RPC_NotifyServerOnActionFinished(id);
                }
                catch (System.Exception e)
                {
                    BotSeatsPlugin.L.LogWarning($"[brain] credit failed for {seat.Name}: {e.Message}");
                }
            }
        }
    }
}
