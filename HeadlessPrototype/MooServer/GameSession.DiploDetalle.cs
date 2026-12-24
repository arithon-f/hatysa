using System.Text.Json;
using Backend.Civilizations;
using Backend.Diplomacy;
using Backend.Galaxy;

namespace MooServer;

// Detalle diplomático por civilización: plazos de tratados (Relationship.DefensivePactRemainingTurns,
// CeaseFireRemainingTurns y DealItem.Length − (turno − firma), la misma cuenta del juego), historial de acuerdos
// (Relationship.GetDealHistory), bitácora de guerra (GetWarLog) y razones de la disposición
// (GetDispositionChangeReasons, lo que muestra el tooltip ID_DIPLOMATIC_DISPOSITION de la audiencia).
// Prefijo DD en DTOs y helpers.
public sealed partial class GameSession
{
    private partial bool TryDispatchDiploDetalle(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "diplomacy_civ_details":
                result = DdCivDetails(Program.GetRequiredInt(p, "civId"));
                return true;
            case "diplomacy_expiring_summary":
                result = DdExpiringSummary();
                return true;
            default:
                result = null;
                return false;
        }
    }

    private DiplomacyCivDetailsDto DdCivDetails(int civId)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        var civ = u.GetCivilizationByID(civId) as MajorCivilization
            ?? throw new ArgumentException($"Major civilization {civId} not found.");
        if (civ.ID == localCiv.ID)
            throw new InvalidOperationException("Diplomatic details are not available for your own empire.");
        if (!localCiv.HasRelationshipWith(civ))
            throw new InvalidOperationException($"No diplomatic contact with {LocalizeOrRaw(civ.Name)}.");

        var rel = localCiv.GetRelationshipWith(civ);
        int turn = u.turn;
        return new DiplomacyCivDetailsDto(
            civ.ID, turn,
            DdTimers(rel, localCiv, turn),
            DdDealHistory(rel, localCiv),
            DdWarLog(rel, localCiv),
            DdDispositionReasons(rel));
    }

    private List<DiplomacyExpiringSummaryDto> DdExpiringSummary()
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        var list = new List<DiplomacyExpiringSummaryDto>();
        foreach (var civ in u.MajorCivilizations)
        {
            if (civ.ID == localCiv.ID || !civ.IsAlive || !localCiv.HasRelationshipWith(civ)) continue;
            var timed = DdTimers(localCiv.GetRelationshipWith(civ), localCiv, u.turn)
                .Where(t => t.RemainingTurns > 0).OrderBy(t => t.RemainingTurns).ToList();
            var soonest = timed.FirstOrDefault();
            list.Add(new DiplomacyExpiringSummaryDto(civ.ID, LocalizeOrRaw(civ.Name),
                soonest?.Label ?? string.Empty, soonest?.RemainingTurns ?? -1, timed.Count));
        }
        return list;
    }

    // Tratados activos. Los de plazo (Length > 0: comercio, investigación, tregua, tributo) llevan cuenta regresiva;
    // los indefinidos (Length −1: no agresión, pacto defensivo, embajada, fronteras abiertas) van con remainingTurns −1.
    private static List<DiplomacyTimerDto> DdTimers(Relationship rel, MajorCivilization localCiv, int turn)
    {
        var timers = new List<DiplomacyTimerDto>();
        var seen = new HashSet<string>();
        List<DealItem> items;
        try { items = rel.GetActiveDealItems().ToList(); } catch { return timers; }

        foreach (var item in items)
        {
            if (item.Length == 0) continue;   // pagos únicos, cesiones, intercambios: no duran
            string id = $"{item.GetDealParentID()}:{F3DealItemTypeKey(item)}:{(item.isSymmetric ? -1 : item.fromID)}";
            if (!seen.Add(id)) continue;

            int remaining = -1;
            if (item.Length > 0)
            {
                remaining = item switch
                {
                    DefensivePact => DdSafe(rel.DefensivePactRemainingTurns),
                    _ when item.GetType() == typeof(CeaseFire) => DdSafe(rel.CeaseFireRemainingTurns),
                    _ => item.Length - (turn - item.GetSigningTurn())
                };
                remaining = Math.Max(0, remaining);
            }
            int expires = item.Length > 0 ? item.GetSigningTurn() + item.Length : -1;
            timers.Add(new DiplomacyTimerDto(id, DdItemLabel(item, localCiv, withParam: item is LongTermPayment),
                DdCategory(item), remaining, expires, remaining > 0 && remaining <= 5));
        }
        // Con plazo primero (el más próximo arriba), luego los indefinidos
        return timers.OrderBy(t => t.RemainingTurns < 0 ? int.MaxValue : t.RemainingTurns).ThenBy(t => t.Label).ToList();
    }

    private static int DdSafe(Func<int> f)
    {
        try { return f(); } catch { return -1; }
    }

    private static string DdCategory(DealItem item) => item switch
    {
        CeaseFire => "ceasefire",
        LongTermPayment => "tribute",
        NonAggressionPact or DefensivePact or OffensivePact or VotePact => "pact",
        TradeTreaty or ResearchTreaty or OpenBorders or AcceptEmbassy => "treaty",
        _ => "deal"
    };

    private static string DdItemLabel(DealItem item, MajorCivilization localCiv, bool withParam)
    {
        string name = F3DealItemDisplayName(item);
        if (withParam)
        {
            string legend = string.Empty;
            try { legend = MpPlain(MpRich(LocalizeOrRaw(item.GetParameterLegend()))); } catch { }
            if (!string.IsNullOrWhiteSpace(legend) && legend != "-1" && legend != "0")
            {
                if (item is TechAppTrade) return System.Text.RegularExpressions.Regex.Replace(legend, @"\s*:\s*TL\d+$", "");   // «Dreadnought : TL9»
                legend = item switch
                {
                    CreditsPayment => legend + " BC",
                    LongTermPayment => legend + " BC/turn",
                    _ => legend
                };
                name += ": " + legend;
            }
        }
        if (item is LongTermPayment)
            name += item.fromID == localCiv.ID ? " (paid by you)" : " (paid to you)";
        return name;
    }

    private static List<DiplomacyHistoryItemDto> DdDealHistory(Relationship rel, MajorCivilization localCiv)
    {
        var list = new List<DiplomacyHistoryItemDto>();
        List<Deal> deals;
        try { deals = rel.GetDealHistory(); } catch { return list; }

        foreach (var deal in deals.Where(d => d != null))
        {
            var items = deal.GetItems().Where(i => i != null).ToList();
            if (items.Count == 0) continue;
            var byPlayer = items.Where(i => !i.isSymmetric && i.fromID == localCiv.ID).Select(i => DdItemLabel(i, localCiv, true)).ToList();
            var byOther = items.Where(i => !i.isSymmetric && i.fromID != localCiv.ID).Select(i => DdItemLabel(i, localCiv, true)).ToList();
            var mutual = items.Where(i => i.isSymmetric).Select(i => DdItemLabel(i, localCiv, true)).ToList();

            string status = items.All(i => i.IsActive()) ? "active"
                : items.Any(i => i.IsBroken()) ? "broken"
                : items.All(i => i.IsRejected()) ? "rejected"
                : items.All(i => i.IsExpired()) ? (items.All(i => i.Length == 0) ? "completed" : "expired")
                : items.Any(i => i.IsActive()) ? "partial"
                : "ended";
            int ended = -1;
            try { ended = deal.GetTerminatedTurn(); } catch { }
            if (ended < 0) { try { ended = deal.GetExpiredTurn(); } catch { } }
            if (ended < 0 && !deal.IsActive()) ended = items.Max(i => i.GetTerminatedTurn());

            string verb = status switch
            {
                "broken" => "broken",
                "rejected" => "rejected",
                "expired" => "expired",
                "completed" => "completed",
                "partial" => "partly in force",
                "active" => "in force",
                _ => "ended"
            };
            string summary = string.Join(", ", items.Select(i => F3DealItemDisplayName(i)).Distinct()) + " — " + verb;

            list.Add(new DiplomacyHistoryItemDto(deal.GetTurnCreated(), ended, deal.IsActive(), status, summary,
                byPlayer, byOther, mutual));
        }
        return list.OrderByDescending(h => Math.Max(h.TurnCreated, h.TurnExpired)).ThenByDescending(h => h.TurnCreated).ToList();
    }

    private static List<DiplomacyWarLogDto> DdWarLog(Relationship rel, MajorCivilization localCiv)
    {
        var list = new List<DiplomacyWarLogDto>();
        List<WarInfo> wars;
        try { wars = rel.GetWarLog() ?? new List<WarInfo>(); } catch { return list; }

        foreach (var war in wars.Where(w => w != null))
        {
            string a = DdCivName(war.attacker, localCiv, capital: true);
            string d = DdCivName(war.defender, localCiv, capital: false);
            list.Add(new DiplomacyWarLogDto(war.turnInitiated,
                war.IsColdWar() ? $"{a} opened hostilities against {d} without a declaration." : $"{a} declared war on {d}.",
                true));

            foreach (var ev in war.battleLog.Where(e => e != null))
            {
                string ea = DdCivName(ev.attacker, localCiv, capital: true);
                string ed = DdCivName(ev.defender, localCiv, capital: false);
                string at = DdNodeName(ev.location);
                string where = at.Length > 0 ? $" at {at}" : string.Empty;
                string text = ev switch
                {
                    BombardmentInfo b => $"{ea} bombarded {ed}{where}" + (b.destroyedSettlement ? ", destroying the colony." : "."),
                    InvasionInfo inv => inv.invadedColony ? $"{ea} invaded {ed}{where}." : $"{ea} failed to invade {ed}{where}.",
                    BattleInfo => $"{ea} attacked {ed}{where}.",
                    _ => $"{ea} clashed with {ed}{where}."
                };
                list.Add(new DiplomacyWarLogDto(ev.turn, text, false));
            }

            if (war.turnEnded >= 0)
                list.Add(new DiplomacyWarLogDto(war.turnEnded, "The war ended.", false));
        }
        // Más reciente primero; en un mismo turno, la declaración queda debajo de sus combates
        return list.OrderByDescending(w => w.Turn).ThenBy(w => w.IsDeclaration).Take(80).ToList();
    }

    private static string DdCivName(Civilization? civ, MajorCivilization localCiv, bool capital)
    {
        if (civ == null) return capital ? "Someone" : "someone";
        if (civ.ID == localCiv.ID) return capital ? "You" : "you";
        string name;
        try { name = LocalizeOrRaw(civ.Name); } catch { name = "unknown"; }
        return (capital ? "The " : "the ") + name;
    }

    private static string DdNodeName(NavigationNode? node)
    {
        if (node == null) return string.Empty;
        try
        {
            if (node is Warpgate wg) return LocalizeOrRaw(wg.homeStar?.Name ?? string.Empty);
            return LocalizeOrRaw(node.Name);
        }
        catch { return string.Empty; }
    }

    // GetDispositionChangeReasons ya calcula sobre la relación inversa (lo que la otra raza siente por el jugador),
    // en orden descendente; las claves DISPOSITION_CHANGE_* traen HTML de Flash que se limpia.
    private static List<DispositionReasonDto> DdDispositionReasons(Relationship rel)
    {
        var list = new List<DispositionReasonDto>();
        Dictionary<string, float> reasons;
        try { reasons = rel.GetDispositionChangeReasons(); } catch { return list; }

        foreach (var kv in reasons)
        {
            string label = MpPlain(MpRich(LocalizeOrRaw(kv.Key)));
            if (string.IsNullOrWhiteSpace(label) || label == kv.Key) label = DdHumanize(kv.Key);
            list.Add(new DispositionReasonDto(label, kv.Value, kv.Value > 0f));
        }
        return list;
    }

    private static string DdHumanize(string key)
    {
        string s = key.StartsWith("DISPOSITION_CHANGE_") ? key["DISPOSITION_CHANGE_".Length..] : key;
        if (s.EndsWith("_ON")) s = s[..^3];
        else if (s.EndsWith("_OFF")) s = s[..^4] + " (past)";
        s = s.Replace('_', ' ').ToLowerInvariant();
        return s.Length > 0 ? char.ToUpperInvariant(s[0]) + s[1..] : key;
    }
}

public sealed record DiplomacyCivDetailsDto(
    int CivId,
    int CurrentTurn,
    List<DiplomacyTimerDto> ActiveTimers,
    List<DiplomacyHistoryItemDto> DealHistory,
    List<DiplomacyWarLogDto> WarLog,
    List<DispositionReasonDto> DispositionReasons
);

/// RemainingTurns y ExpiresTurn valen −1 en los tratados indefinidos.
public sealed record DiplomacyTimerDto(
    string Id,
    string Label,
    string Category,
    int RemainingTurns,
    int ExpiresTurn,
    bool ExpiringSoon
);

public sealed record DiplomacyHistoryItemDto(
    int TurnCreated,
    int TurnExpired,
    bool IsActive,
    string Status,
    string Summary,
    List<string> OfferedByPlayer,
    List<string> OfferedByOther,
    List<string> Mutual
);

public sealed record DiplomacyWarLogDto(int Turn, string Event, bool IsDeclaration);

public sealed record DispositionReasonDto(string Label, float Value, bool IsPositive);

public sealed record DiplomacyExpiringSummaryDto(
    int CivId,
    string CivName,
    string SoonestLabel,
    int SoonestRemainingTurns,
    int ActiveTimerCount
);
