using System.Collections.Generic;
using _2AwesomeStudio.Buckshot.Multiplayer;

namespace BotSeats
{
    /// <summary>
    /// What one bot is allowed to know about the gun, and nothing more.
    ///
    /// The host can see the whole shell sequence, but a bot that reads it is cheating, so this
    /// model only ever holds what a seated player could learn at the table:
    ///
    ///  - the load itself: the loader shows every shell that goes in, so the number of live and
    ///    blank rounds is public knowledge (ActiveSequenceDictSequenceVisible, not the shuffled
    ///    InShotgun list);
    ///  - every round that leaves the gun: a fired shell flies out and a racked (beer) shell is
    ///    shown before it is discarded, so both are public;
    ///  - a magnifier: the bot looks at the shell in the chamber and knows that one position;
    ///  - a phone: the bot learns one later position, exactly the index the game's own dialog
    ///    picks;
    ///  - an inverter: the chambered round is flipped, which everybody sees happen and nobody sees
    ///    go which way - but a flip is a flip, so a bot that already knew the chamber still knows
    ///    it, and one that did not has widened its count by a single round;
    ///  - pure reasoning: if the unknown positions outnumber the remaining live rounds, every
    ///    unknown position must be blank, and the other way round.
    ///
    /// Anything else stays unknown, which is why the bot sometimes has to guess.
    /// </summary>
    internal sealed class BotMind
    {
        /// <summary>Known shells by position in the gun; null means "could be either".</summary>
        private readonly List<ShellType?> _slots = new List<ShellType?>();

        private int _round = int.MinValue;

        /// <summary>
        /// Which load this model is counting.
        ///
        /// The round manager builds a new gun for every sequence, and that is the only moment the
        /// whole list - and with it the public live/blank split - is replaced. Watching the gun's
        /// length is not enough: a reload can hand over a gun no longer than the shells the bot
        /// thought were left, and then the old count, and every position it had looked at, survived
        /// into a gun it never described.
        /// </summary>
        private int _loadSerial = int.MinValue;

        /// <summary>
        /// How many live rounds are left in the gun, as a range.
        ///
        /// Only two things move these numbers: a round leaving the barrel (seen by the whole table)
        /// and an inverter (seen used, not seen flipping one way or the other). Nothing else is
        /// allowed to touch them - in particular the blanks are not counted at all, they are what is
        /// left over. A separate blank counter is what let the two drift apart until a bot believed
        /// a gun full of blanks still had live rounds in it and went looking for somebody to shoot.
        /// </summary>
        private int _liveMin;
        private int _liveMax;

        internal int ItemsUsedThisTurn;

        /// <summary>Beers drunk in this turn segment, counted apart from the general item budget.</summary>
        internal int BeersUsedThisTurn;

        internal int Remaining => _slots.Count;

        /// <summary>
        /// Most live rounds that can still be in the gun. This is the number the endgame hangs on:
        /// while it is zero, whatever is chambered is a blank no matter which position it came from.
        /// </summary>
        internal int LiveAtMost => System.Math.Min(_slots.Count, _liveMax);

        internal int LiveAtLeast => System.Math.Max(0, _liveMin);

        /// <summary>Fewest blanks that must still be in the gun.</summary>
        internal int BlankAtLeast => System.Math.Max(0, _slots.Count - LiveAtMost);

        internal int BlankAtMost => System.Math.Max(0, _slots.Count - LiveAtLeast);

        /// <summary>True while the count has slack in it, so every claim about it has to be hedged.</summary>
        internal bool Uncertain => _liveMin != _liveMax;

        /// <summary>Live rounds still in the gun, on the most optimistic reading of the count.</summary>
        internal int LiveLeft => LiveAtMost;

        internal int BlankLeft => BlankAtLeast;

        internal float LiveChance
        {
            get
            {
                if (TopKnown(out ShellType top))
                {
                    return top == ShellType.Live ? 1f : 0f;
                }

                int total = _slots.Count;
                return total <= 0 ? 0.5f : (_liveMin + _liveMax) * 0.5f / total;
            }
        }

        internal void BeginTurn()
        {
            ItemsUsedThisTurn = 0;
            BeersUsedThisTurn = 0;
        }

        /// <summary>
        /// Mirrors the gun. <paramref name="observed"/> is the shell that was in the chamber before it
        /// was fired or racked out - the one the whole table just watched leave the barrel.
        /// </summary>
        internal void Sync(MPGameplayManager gameplay, ShellType? observed, int loadSerial, int loadShells, int loadLive)
        {
            // A reload replaces the gun outright and the loader showed every shell going in, so the
            // length and the split are public. Starting the count from the table's own numbers is
            // what keeps a bot that was dead, being revived or off the gun for a moment from
            // carrying a count - or a looked-at position - into a sequence it never described.
            if (loadSerial != _loadSerial)
            {
                _loadSerial = loadSerial;
                _round = gameplay.ActiveRoundIndex;
                Reset(loadShells, loadLive);
                return;
            }

            var gun = gameplay.ActiveSequenceDictSequenceInShotgun;
            if (gun == null)
            {
                return;
            }

            if (gameplay.ActiveRoundIndex != _round)
            {
                _round = gameplay.ActiveRoundIndex;
                Fill(gameplay);
                return;
            }

            if (gun.Count > _slots.Count)
            {
                Fill(gameplay);
                return;
            }

            // Only the first round out of the gun is the one the table watched leave the barrel.
            // If several left between two ticks, the rest were never seen, and an unseen round may
            // have been live - handing the same observed shell to every pop counted one live round
            // as several and left the bot believing a loaded gun was nearly all blanks.
            int popped = 0;
            while (_slots.Count > gun.Count)
            {
                Pop(popped++ == 0 ? observed : null);
            }
        }

        private void Reset(int shells, int live)
        {
            _slots.Clear();
            for (int i = 0; i < shells; i++)
            {
                _slots.Add(null);
            }

            live = System.Math.Max(0, System.Math.Min(live, shells));
            _liveMin = live;
            _liveMax = live;
        }

        private void Fill(MPGameplayManager gameplay)
        {
            _slots.Clear();

            var gun = gameplay.ActiveSequenceDictSequenceInShotgun;
            int count = gun?.Count ?? 0;
            for (int i = 0; i < count; i++)
            {
                _slots.Add(null);
            }

            // The loader shows the rounds that are going in, so the split is public. The shuffled
            // order is not, and is never read here.
            var shown = gameplay.ActiveSequenceDictSequenceVisible;
            int live = 0;

            if (shown != null && shown.Count == count)
            {
                foreach (var shell in shown)
                {
                    if (shell == ShellType.Live)
                    {
                        live++;
                    }
                }
            }
            else if (gun != null)
            {
                foreach (var shell in gun)
                {
                    if (shell == ShellType.Live)
                    {
                        live++;
                    }
                }
            }

            _liveMin = live;
            _liveMax = live;
        }

        private void Pop(ShellType? observed)
        {
            if (_slots.Count == 0)
            {
                return;
            }

            var actual = observed ?? _slots[0];

            if (actual == ShellType.Live)
            {
                LowerLive();
            }
            else if (actual == null)
            {
                // Two rounds left the gun between two ticks and only the first one was seen. The
                // unseen one may have been live, so the count can only have gone down.
                _liveMin = System.Math.Max(0, _liveMin - 1);
            }

            _slots.RemoveAt(0);
            Clamp();
        }

        /// <summary>A magnifier was just used: the bot saw the chambered round.</summary>
        internal void LearnTop(ShellType type)
        {
            if (_slots.Count == 0)
            {
                return;
            }

            _slots[0] = type;
            Clamp();
        }

        /// <summary>A phone was just used: the game reveals one position from index 2 onwards.</summary>
        internal void LearnPosition(int index, ShellType type)
        {
            if (index >= 0 && index < _slots.Count)
            {
                _slots[index] = type;
                Clamp();
            }
        }

        /// <summary>
        /// The chambered shell was flipped - by this bot's inverter or anybody else's. An inverter
        /// always turns the shell in the chamber into the other kind, so a bot that knew what was in
        /// there still knows: one known blank is now a known live round and the other way round. Only
        /// a bot that had not looked has to widen its count, and by exactly one round.
        /// </summary>
        internal void ChamberFlipped()
        {
            if (_slots.Count == 0)
            {
                return;
            }

            var known = _slots[0];
            if (known == ShellType.Blank)
            {
                _slots[0] = ShellType.Live;
                _liveMin++;
                _liveMax++;
            }
            else if (known == ShellType.Live)
            {
                _slots[0] = ShellType.Blank;
                LowerLive();
            }
            else
            {
                // It flipped something nobody could name: it may have turned a blank live or a live
                // round blank, so both ends of the count move out by one.
                _liveMin = System.Math.Max(0, _liveMin - 1);
                _liveMax++;
            }

            Clamp();
        }

        /// <summary>
        /// True when the chambered round can be named without looking: seen directly, or forced by
        /// the remaining live/blank split.
        /// </summary>
        internal bool TopKnown(out ShellType type)
        {
            type = ShellType.Blank;
            if (_slots.Count == 0)
            {
                return false;
            }

            if (_slots[0].HasValue)
            {
                type = _slots[0].Value;
                return true;
            }

            int unknown = 0;
            int knownLive = 0;
            foreach (var slot in _slots)
            {
                if (!slot.HasValue)
                {
                    unknown++;
                }
                else if (slot.Value == ShellType.Live)
                {
                    knownLive++;
                }
            }

            if (unknown == 0)
            {
                return false;
            }

            // Live rounds only exist in the unknown positions. If the most the gun can still hold is
            // already accounted for by the positions this bot has looked at, the chamber is blank -
            // and if the least it must still hold fills every unknown position, it is live.
            if (LiveAtMost - knownLive <= 0)
            {
                type = ShellType.Blank;
                return true;
            }

            if (LiveAtLeast - knownLive >= unknown)
            {
                type = ShellType.Live;
                return true;
            }

            return false;
        }

        /// <summary>True while any position at or beyond <paramref name="index"/> is still unknown.</summary>
        internal bool AnyUnknownFrom(int index)
        {
            for (int i = System.Math.Max(0, index); i < _slots.Count; i++)
            {
                if (!_slots[i].HasValue)
                {
                    return true;
                }
            }

            return false;
        }

        /// <summary>
        /// True when the phone could actually name something the bot does not already know.
        ///
        /// The game reads out one round between index 2 and index 6, and it says "How unfortunate"
        /// instead of naming anything when the gun holds two shells or fewer. A call that names a
        /// position this bot could already account for is spent for nothing, which is what made
        /// bots burn phones on a gun whose split was already decided.
        /// </summary>
        internal bool PhoneWouldTell(int shells)
        {
            int last = System.Math.Min(6, shells - 1);
            if (last < 2 || _slots.Count == 0)
            {
                return false;
            }

            int unknown = 0;
            int knownLive = 0;
            foreach (var slot in _slots)
            {
                if (!slot.HasValue)
                {
                    unknown++;
                }
                else if (slot.Value == ShellType.Live)
                {
                    knownLive++;
                }
            }

            // Every unknown position is already pinned down by arithmetic, so there is nothing to
            // call about even though the positions themselves are unlooked at.
            if (LiveAtMost - knownLive <= 0 || LiveAtLeast - knownLive >= unknown)
            {
                return false;
            }

            for (int i = 2; i <= last && i < _slots.Count; i++)
            {
                if (!_slots[i].HasValue)
                {
                    return true;
                }
            }

            return false;
        }

        internal string Summary()
        {
            string top = TopKnown(out ShellType known) ? known.ToString() : "unknown";
            string live = _liveMin == _liveMax ? $"{_liveMax}L" : $"{_liveMin}..{_liveMax}L";
            return $"top={top} gun={_slots.Count} live={live}";
        }

        private void LowerLive()
        {
            _liveMin = System.Math.Max(0, _liveMin - 1);
            _liveMax = System.Math.Max(0, _liveMax - 1);
        }

        /// <summary>
        /// Keeps the count inside the gun. A position this bot has looked at is a fact, so the count
        /// can never claim fewer live rounds than the known ones.
        /// </summary>
        private void Clamp()
        {
            int count = _slots.Count;
            int knownLive = 0;
            foreach (var slot in _slots)
            {
                if (slot == ShellType.Live)
                {
                    knownLive++;
                }
            }

            _liveMax = System.Math.Min(count, System.Math.Max(_liveMax, knownLive));
            _liveMin = System.Math.Max(0, System.Math.Min(_liveMin, _liveMax));
        }
    }
}
