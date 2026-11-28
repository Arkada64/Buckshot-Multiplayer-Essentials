using System.Collections.Generic;
using System.Linq;
using UnityEngine;

namespace BotSeats
{
    /// <summary>
    /// Names for the bot seats: the kind of patron who would be in the back room of a Russian
    /// nightclub's basement at four in the morning. Short enough for the lobby row, and the
    /// nicknames are all the sort of thing that gets written down next to a debt.
    /// </summary>
    internal static class BotNames
    {
        private static readonly string[] Pool =
        {
            "Kolya Voronin",
            "Zhenya Nine Lives",
            "Tolya Two Shells",
            "Vadim No Refund",
            "Grisha Bookie",
            "Sasha Cold Hands",
            "Boris Ten Percent",
            "Yura the Grease",
            "Pasha Underpass",
            "Ilya Nightshift",
            "Dima Deadbolt",
            "Maks Collateral",
            "Sergei Shortchange",
            "Roman Rouble",
            "Lyonya Last Call",
            "Kostya Black Tooth",
            "Misha the Ledger",
            "Anton Grey Market",
            "Stepan Backroom",
            "Vitya Half Bottle",
            "Slava Cash Only",
            "Gena the Doorman",
            "Timur No Questions",
            "Arkady Wiretap",
            "Oleg Quiet Money",
            "Fyodor Night Bus",
            "Vasya Three Aces",
            "Ruslan Back Alley",
            "Igor Kerosene",
            "Bogdan Dead Chamber",
            "Lev the Curtain",
            "Petya One Shot",
            "Kirill Blackjack",
            "Senyak the Loop",
            "Artem Payday",
            "Yefim Quiet Table",
        };

        /// <summary>Picks a name nobody at the table is using, or null when the pool runs dry.</summary>
        internal static string Pick(IEnumerable<string> taken)
        {
            var used = new HashSet<string>(taken);
            var free = Pool.Where(n => !used.Contains(n)).ToArray();
            if (free.Length == 0)
            {
                return null;
            }

            return free[Random.Range(0, free.Length)];
        }
    }
}
