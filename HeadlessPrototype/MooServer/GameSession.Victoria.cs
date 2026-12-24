using System.Globalization;
using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Settlements;

namespace MooServer;

// Path to Victory (F6): progreso de cada civilización mayor hacia cada condición de victoria
// (Excellence/Score, Military/Conquest, Scientific/Technological, Economic, Diplomatic y Antaran)
// más el desglose del jugador local y la serie histórica del Timeline, replicando SWFPathToVictory.cs.

public sealed record VictoryRankingRowDto(
    int CivId,
    int Rank,
    string Name,
    string RaceKey,
    string RaceAssetFolder,
    string ColorHex,
    string LogoPath,
    string ThumbnailPath,
    bool IsLocal,
    bool IsAlive,
    bool IsKnown,
    double MetricValue,
    string MetricText
);

public sealed record VictoryScoreRowDto(
    string Label,
    int Value
);

public sealed record VictoryCategoryDto(
    string Key,
    string Title,
    string Description,
    bool Enabled,
    bool Active,
    int PlayerRank,
    int PlayerScore,
    string MetricLabel,
    List<VictoryScoreRowDto> Breakdown,
    List<VictoryRankingRowDto> Rankings
);

public sealed record VictoryTimelinePointDto(
    int Turn,
    int Score,
    int Gdp,
    int Population,
    int Colonies,
    int Army,
    int Warfronts
);

public sealed record VictoryTimelineSeriesDto(
    int CivId,
    string RaceKey,
    string Name,
    string RaceAssetFolder,
    string ColorHex,
    string LogoPath,
    bool IsLocal,
    bool IsKnown,
    bool IsAlive,
    List<VictoryTimelinePointDto> Points
);

public sealed record VictoryProgressDto(
    int Turn,
    int ExcellenceTurnLimit,
    int RemainingTurns,
    int CouncilNextVoteTurns,
    int CouncilVotesNeeded,
    bool IsSandboxMode,
    int LocalCivId,
    string LocalName,
    string LocalRaceAssetFolder,
    string LocalColorHex,
    string LocalLogoPath,
    double EconomicShareTargetPct,
    int EconomicHoldTurns,
    int AntaranRelicsRequired,
    int TimelineStep,
    List<VictoryCategoryDto> Categories,
    List<VictoryTimelineSeriesDto> Timeline
);

public sealed partial class GameSession
{
    private partial bool TryDispatchVictoria(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "victory_progress":
                result = GetVictoryProgress(Program.GetBool(p, "revealAll", false));
                return true;
            default:
                result = null;
                return false;
        }
    }

    public VictoryProgressDto GetVictoryProgress(bool revealAll = false)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        var majors = u.MajorCivilizations.Where(c => !c.IsDeleted()).ToList();

        int remainingTurns = Math.Max(0, u.ExcellenceVictoryTurnLimit - u.turn);
        int councilNextVoteTurns = u.IsVictoryConditionActive(Universe.VictoryType.Diplomatic) ? VicTurnosAlVoto(u) : -1;
        // Dos tercios de los votos del consejo (GalacticCouncil.VotesNeededToWin); -1 = el consejo no sesiona
        int councilVotesNeeded = u.IsVictoryConditionActive(Universe.VictoryType.Diplomatic) ? u.galacticCouncil!.VotesNeededToWin() : -1;

        int liveMajorCount = Math.Max(1, majors.Count(c => c.IsAlive));
        double econTargetPct = InterstellarStockExchange.GetSharesToWin(liveMajorCount) * 100.0;
        int econHoldTurns = InterstellarStockExchange.GDP_ACCOMPLISHED_TURNS;
        int antaranRelicsRequired = AntaranCivilization.RELICS_TO_BE_RESEARCHED;

        var localScore = localCiv.GetScore();

        // 1. Excellence (Score)
        var excellenceRankings = BuildVictoryRankings(
            majors, localCiv, revealAll,
            c => c.GetScore().GetTotalScore(),
            c => c.GetScore().GetTotalScore().ToString(CultureInfo.InvariantCulture),
            out int excellenceRank);
        var excellenceBreakdown = new List<VictoryScoreRowDto>
        {
            new(VicLoc("FE_MILITARY_SCORE", "Military Score"), localScore.GetMilitaryScore()),
            new(VicLoc("FE_TECHNOLOGIC_SCORE", "Technological Score"), localScore.GetScientificScore()),
            new(VicLoc("FE_ECONOMIC_SCORE", "Economic Score"), localScore.GetEconomicScore()),
            new(VicLoc("FE_DIPLOMATIC_SCORE", "Diplomatic Score"), localScore.GetDiplomaticScore()),
            new(VicLoc("FE_ANTARANS_SCORE", "Antaran Score"), localScore.GetAntaransScore()),
        };
        if (localScore.guardianDefeated != 0)
        {
            excellenceBreakdown.Add(new(
                VicLoc("TECHNOLOGY_ORION_ARCHAEOLOGY_NAME", "Orion Guardian"),
                localScore.GetModifiedScoreIgnorePlanets((int)MajorCivilization.GUARDIAN_DEFEATED_SCORE_FACTOR)));
        }
        excellenceBreakdown.Add(new(
            VicLoc("UCP_TURN_ADJUSTMENT", "Turn Adjustment"),
            localScore.GetTurnScoreAdjustment()));

        // 2. Military (Conquest)
        var militaryRankings = BuildVictoryRankings(
            majors, localCiv, revealAll,
            c => c.GetScore().GetMilitaryScore(),
            c => c.GetScore().GetMilitaryScore().ToString(CultureInfo.InvariantCulture),
            out int militaryRank);
        var militaryBreakdown = new List<VictoryScoreRowDto>
        {
            new(VicLoc("FE_COLONY_SCORE", "Colony Score"),
                localScore.GetModifiedScore((int)(localScore.colonies * MajorCivilization.COLONY_MILITARY_SCORE))),
            new(VicLoc("FE_FLEET_SCORE", "Fleet Score"),
                localScore.GetModifiedScore((int)(localScore.fleet * MajorCivilization.FLEET_SCORE_FACTOR))),
        };

        // 3. Scientific (Technological)
        var scientificRankings = BuildVictoryRankings(
            majors, localCiv, revealAll,
            c => c.GetScore().GetScientificScore(),
            c => c.GetScore().GetScientificScore().ToString(CultureInfo.InvariantCulture),
            out int scientificRank);
        var scientificBreakdown = new List<VictoryScoreRowDto>
        {
            new(VicLoc("FE_RESEARCH_SCORE", "Research Score"),
                localScore.GetModifiedScore((int)(localScore.researchPoints / 8f))),
            new(VicLoc("FE_BUILDING1_SCORE", "Tech Building I"),
                localScore.GetModifiedScore((int)(localScore.techBuilding1 * MajorCivilization.TECH_BUILDING_1_FACTOR))),
            new(VicLoc("FE_BUILDING2_SCORE", "Tech Building II"),
                localScore.GetModifiedScore((int)(localScore.techBuilding2 * MajorCivilization.TECH_BUILDING_2_FACTOR))),
            new(VicLoc("FE_BUILDING3_SCORE", "Tech Building III"),
                localScore.GetModifiedScore((int)(localScore.techBuilding3 * MajorCivilization.TECH_BUILDING_3_FACTOR))),
        };

        // 4. Economic
        var economicRankings = BuildVictoryRankings(
            majors, localCiv, revealAll,
            c => c.GetScore().gdpShare * 100.0,
            c => (c.GetScore().gdpShare * 100f).ToString("0.0", CultureInfo.InvariantCulture) + "%",
            out int economicRank);
        var economicBreakdown = new List<VictoryScoreRowDto>
        {
            new(VicLoc("FE_GDP_SCORE", "GDP Score"),
                localScore.GetModifiedScore((int)(localScore.gdp * MajorCivilization.CREDITS_SCORE_FACTOR))),
            new(VicLoc("FE_MARKET_SHARE_SCORE", "Market Share Score"),
                localScore.GetModifiedScore((int)(localScore.gmfShares * MajorCivilization.GMF_SHARE_SCORE_FACTOR))),
        };

        // 5. Diplomatic (Galactic Council)
        var diplomaticRankings = BuildVictoryRankings(
            majors, localCiv, revealAll,
            c => c.GetScore().population + c.GetScore().minorCivVotes,
            c => (c.GetScore().population + c.GetScore().minorCivVotes).ToString(CultureInfo.InvariantCulture),
            out int diplomaticRank);
        var diplomaticBreakdown = new List<VictoryScoreRowDto>
        {
            new(VicLoc("FE_POPULATION_SCORE", "Population Score"),
                localScore.GetModifiedScore((int)(localScore.population * MajorCivilization.POPULATION_SCORE_FACTOR))),
        };
        foreach (var indep in u.IndependentCivilizations)
        {
            if (indep.GetProtector() == localCiv)
            {
                string empireName = LocalizeOrRaw(indep.race?.empireName ?? indep.Name);
                string label;
                try
                {
                    label = Localization.Format("FE_PROTECTOR_SCORE", empireName);
                    if (label == "FE_PROTECTOR_SCORE") label = $"Protector of {empireName}";
                }
                catch
                {
                    label = $"Protector of {empireName}";
                }
                int votes = indep.Colonies.Sum(m => m.Citizens.Count()) + IndependentCivilization.GALACTIC_COUNCIL_BASE_VOTES;
                diplomaticBreakdown.Add(new(
                    label,
                    localScore.GetModifiedScore((int)(votes * MajorCivilization.POPULATION_SCORE_FACTOR))));
            }
        }

        // 6. Antarans
        int antaranMax = (antaranRelicsRequired + 1) * 100;
        var antaranRankings = BuildVictoryRankings(
            majors, localCiv, revealAll,
            c => (c.GetScore().antaranRelicProgress + c.GetScore().antaranPortalProgress) * 100.0,
            c => $"{(int)((c.GetScore().antaranPortalProgress + c.GetScore().antaranRelicProgress) * 100f)}/{antaranMax}",
            out int antaranRank);
        var antaranBreakdown = new List<VictoryScoreRowDto>
        {
            new(VicLoc("FE_ANTARAN_RELIC_PROGRESS", "Antaran Relic Progress"),
                localScore.GetModifiedScoreIgnorePlanets((int)(localScore.antaranRelicProgress * MajorCivilization.ANTARAN_RELIC_SCORE_FACTOR))),
            new(VicLoc("FE_ANTARAN_PORTAL_PROGRESS", "Antaran Portal Progress"),
                localScore.GetModifiedScoreIgnorePlanets((int)(localScore.antaranPortalProgress * MajorCivilization.ANTARAN_PORTAL_SCORE_FACTOR))),
        };

        var categories = new List<VictoryCategoryDto>
        {
            new("excellence",
                VicLoc("FE_VICTORY_EXCELLENCE", "Score"),
                VicLoc("FE_VICTORY_DESCRIPTION_EXCELLENCE", "Achieve the highest total score before the turn limit expires."),
                u.IsVictoryConditionEnabled(Universe.VictoryType.Excellence),
                u.IsVictoryConditionActive(Universe.VictoryType.Excellence),
                excellenceRank,
                localScore.GetTotalScore(),
                "SCORE",
                excellenceBreakdown,
                excellenceRankings),
            new("military",
                VicLoc("FE_VICTORY_MILITARY", "Conquest"),
                VicLoc("FE_VICTORY_DESCRIPTION_MILITARY", "Conquer or eliminate all rival major civilizations."),
                u.IsVictoryConditionEnabled(Universe.VictoryType.Military),
                u.IsVictoryConditionActive(Universe.VictoryType.Military),
                militaryRank,
                localScore.GetMilitaryScore(),
                "MILITARY",
                militaryBreakdown,
                militaryRankings),
            new("scientific",
                VicLoc("FE_VICTORY_TECHNOLOGIC", "Technological"),
                VicLoc("FE_VICTORY_DESCRIPTION_TECHNOLOGIC", "Research the final technologies and construct all three scientific victory structures."),
                u.IsVictoryConditionEnabled(Universe.VictoryType.Scientific),
                u.IsVictoryConditionActive(Universe.VictoryType.Scientific),
                scientificRank,
                localScore.GetScientificScore(),
                "SCIENCE",
                scientificBreakdown,
                scientificRankings),
            new("economic",
                VicLoc("FE_VICTORY_ECONOMIC", "Economic"),
                VicLoc("FE_VICTORY_DESCRIPTION_ECONOMIC", $"Control at least {econTargetPct:0}% of galactic GDP and Interstellar Stock Exchange shares for {econHoldTurns} consecutive turns."),
                u.IsVictoryConditionEnabled(Universe.VictoryType.Economic),
                u.IsVictoryConditionActive(Universe.VictoryType.Economic),
                economicRank,
                localScore.GetEconomicScore(),
                "GDP SHARE",
                economicBreakdown,
                economicRankings),
            new("diplomatic",
                VicLoc("FE_VICTORY_DIPLOMATIC", "Diplomatic"),
                VicLoc("FE_VICTORY_DESCRIPTION_DIPLOMATIC", "Win the Galactic Council election with a two-thirds majority of council votes."),
                u.IsVictoryConditionEnabled(Universe.VictoryType.Diplomatic),
                u.IsVictoryConditionActive(Universe.VictoryType.Diplomatic),
                diplomaticRank,
                localScore.GetDiplomaticScore(),
                "VOTES",
                diplomaticBreakdown,
                diplomaticRankings),
            new("antarans",
                VicLoc("FE_VICTORY_ANTARANS", "Antaran"),
                VicLoc("FE_VICTORY_DESCRIPTION_ANTARANS", "Research Antaran relics, open the dimensional portal, and defeat the Antaran homeworld."),
                u.IsVictoryConditionEnabled(Universe.VictoryType.Antarans),
                u.IsVictoryConditionActive(Universe.VictoryType.Antarans),
                antaranRank,
                localScore.GetAntaransScore(),
                "PROGRESS",
                antaranBreakdown,
                antaranRankings),
        };

        var timeline = BuildVictoryTimeline(u, localCiv, revealAll);

        return new VictoryProgressDto(
            Turn: u.turn,
            ExcellenceTurnLimit: u.ExcellenceVictoryTurnLimit,
            RemainingTurns: remainingTurns,
            CouncilNextVoteTurns: councilNextVoteTurns,
            CouncilVotesNeeded: councilVotesNeeded,
            IsSandboxMode: u.IsSandboxMode,
            LocalCivId: localCiv.ID,
            LocalName: LocalizeOrRaw(localCiv.Name),
            LocalRaceAssetFolder: ResolveRaceAssetFolder(localCiv.race),
            LocalColorHex: RaceColorHex(localCiv.race),
            LocalLogoPath: localCiv.race?.logo ?? string.Empty,
            EconomicShareTargetPct: econTargetPct,
            EconomicHoldTurns: econHoldTurns,
            AntaranRelicsRequired: antaranRelicsRequired,
            TimelineStep: Math.Max(1, u.timelineStep),
            Categories: categories,
            Timeline: timeline
        );
    }

    /// Fines de turno hasta la próxima votación, contando el que la abre: ServerFinishTurn compara antes de turn++
    /// (GalacticCouncil.UpdateCouncil). -1 si todavía no hubo ninguna.
    private static int VicTurnosAlVoto(Universe u) => u.galacticCouncil is not { lastVoteDate: not -1 } consejo ? -1
        : Math.Max(1, consejo.lastVoteDate + GalacticCouncil.ELECTION_FREQUENCY + 2 - u.turn);

    private static List<VictoryRankingRowDto> BuildVictoryRankings(
        List<MajorCivilization> majors,
        MajorCivilization localCiv,
        bool revealAll,
        Func<MajorCivilization, double> metricSelector,
        Func<MajorCivilization, string> textSelector,
        out int localRank)
    {
        var sorted = new List<MajorCivilization>(majors);
        sorted.Sort((a, b) =>
        {
            if (!a.IsAlive && !b.IsAlive) return 0;
            if (!a.IsAlive) return 1;
            if (!b.IsAlive) return -1;
            double va = metricSelector(a);
            double vb = metricSelector(b);
            if (va > vb) return -1;
            if (va < vb) return 1;
            return a.ID.CompareTo(b.ID);
        });

        localRank = -1;
        var rows = new List<VictoryRankingRowDto>(sorted.Count);
        for (int i = 0; i < sorted.Count; i++)
        {
            var civ = sorted[i];
            bool isLocal = civ.ID == localCiv.ID;
            if (isLocal) localRank = i + 1;
            bool known = revealAll || isLocal || localCiv.HasRelationshipWith(civ);
            string folder = known ? ResolveRaceAssetFolder(civ.race) : "UNKNOWN";
            rows.Add(new VictoryRankingRowDto(
                CivId: civ.ID,
                Rank: i + 1,
                Name: known ? LocalizeOrRaw(civ.Name) : VicLoc("RACE_TYPE_UNKNOWN", "Unknown"),
                RaceKey: known ? (civ.race?.key ?? string.Empty) : "unknown",
                RaceAssetFolder: folder,
                ColorHex: known ? RaceColorHex(civ.race) : "#666666",
                LogoPath: known ? (civ.race?.logo ?? $"assets/races/{folder}/logo.png") : "assets/races/UNKNOWN/logo.png",
                ThumbnailPath: known ? (civ.race?.thumbnail ?? $"assets/races/{folder}/thumbnail.png") : "assets/races/UNKNOWN/thumbnail.png",
                IsLocal: isLocal,
                IsAlive: civ.IsAlive,
                IsKnown: known,
                MetricValue: metricSelector(civ),
                MetricText: textSelector(civ)
            ));
        }
        return rows;
    }

    private List<VictoryTimelineSeriesDto> BuildVictoryTimeline(Universe u, MajorCivilization localCiv, bool revealAll)
    {
        var result = new List<VictoryTimelineSeriesDto>();
        var statsDict = _loadedSavegame?.timelineStats;
        if (statsDict == null || statsDict.Count == 0)
            return result;

        foreach (var civ in u.MajorCivilizations.Where(c => !c.IsDeleted()))
        {
            string raceKey = civ.race?.key ?? string.Empty;
            if (string.IsNullOrEmpty(raceKey) || !statsDict.TryGetValue(raceKey, out var civStats) || civStats?.turns == null)
                continue;

            bool isLocal = civ.ID == localCiv.ID;
            bool known = revealAll || isLocal || localCiv.HasRelationshipWith(civ);
            string folder = known ? ResolveRaceAssetFolder(civ.race) : "UNKNOWN";

            var points = new List<VictoryTimelinePointDto>(civStats.turns.Count);
            for (int i = 0; i < civStats.turns.Count; i++)
            {
                var ts = civStats.turns[i];
                points.Add(new VictoryTimelinePointDto(
                    Turn: i,   // Savegame.PushStats agrega una entrada por turno desde el 0 (timelineStep es de las instantáneas)
                    Score: ts.score,
                    Gdp: (int)ts.gdp_raw,
                    Population: (int)ts.population,
                    Colonies: ts.colonies,
                    Army: (int)ts.army,
                    Warfronts: ts.warfronts
                ));
            }

            result.Add(new VictoryTimelineSeriesDto(
                CivId: civ.ID,
                RaceKey: known ? raceKey : "unknown",
                Name: known ? LocalizeOrRaw(civ.Name) : VicLoc("RACE_TYPE_UNKNOWN", "Unknown"),
                RaceAssetFolder: folder,
                ColorHex: known ? RaceColorHex(civ.race) : "#666666",
                LogoPath: known ? (civ.race?.logo ?? $"assets/races/{folder}/logo.png") : "assets/races/UNKNOWN/logo.png",
                IsLocal: isLocal,
                IsKnown: known,
                IsAlive: civ.IsAlive,
                Points: points
            ));
        }
        return result;
    }

    /// Savegame.PushStats al llegar TurnComplete: una entrada por civilización mayor y turno (índice = turno).
    /// Lo llaman EndTurn y el cierre del turno por voto del Consejo; si el turno ya tiene su entrada, no hace nada.
    /// Una partida nueva no tiene Savegame: se crea aquí y los turnos sin registro se rellenan con los valores actuales.
    private void VicRegistrarTurno()
    {
        var u = _universe;
        if (u == null) return;
        try { NovCerrarTurno(u, RequireLocalCiv()); }   // avisos del turno, antes del autoguardado (GameSession.Novedades.cs)
        catch (Exception ex) { Console.Error.WriteLine($"[novedades] cierre: {ex.Message}"); }
        AdaColoniasNuevas(RequireLocalCiv());   // GameSession.Adaptive.cs
        AdaReconsiderar(RequireLocalCiv());
        var sg = _loadedSavegame ??= new Savegame();
        float geo = u.GetGEOValue();   // el mismo para todos: recorre cada colonia de la galaxia
        foreach (var civ in u.Civilizations.OfType<MajorCivilization>())
        {
            string key = civ.race?.key ?? string.Empty;
            if (string.IsNullOrEmpty(key)) continue;
            if (!sg.timelineStats.TryGetValue(key, out var cs) || cs == null)
                sg.timelineStats[key] = cs = new CivStats { raceKey = key, turns = new List<TurnStats>() };
            cs.turns ??= new List<TurnStats>();
            if (cs.turns.Count > u.turn) continue;
            var ts = VicTurnStats(u, civ, geo, cs.turns.LastOrDefault()?.playTime ?? 0);
            while (cs.turns.Count <= u.turn) cs.turns.Add(ts);
        }
    }

    /// Savegame.GetTurnStats sin Client ni TimelineManager (no existen en el servidor): el tiempo de juego sigue el anterior.
    private static TurnStats VicTurnStats(Universe u, MajorCivilization c, float geo, int playTime)
    {
        var ts = new TurnStats { playTime = playTime };
        if (!c.IsAlive) return ts;
        ts.credits = c.billionCredits;
        ts.population = c.GetTotalPopulation();
        ts.colonies = c.Colonies.Count;
        ts.army = c.GetMilitaryRating();
        ts.warfronts = c.GetCivilizationsAtWarWith().Count;
        ts.knownRaces = c.GetKnownMajorCivilizationsCount();
        ts.score = c.GetScore().GetTotalScore();
        try
        {
            ts.gmf_shares = u.interstellarStockExchanges[c.ID].gmfShares;
            ts.gmf_share_percentage = ts.gmf_shares == 0 ? 0f : (float)ts.gmf_shares / u.GetGSMTotalShares();
            ts.gdp_raw = u.interstellarStockExchanges[c.ID].GetGDP();
            ts.gdp = ts.gdp_raw / geo;   // Universe.GetGEOPercentage
        }
        catch { }
        return ts;
    }

    private static string VicLoc(string key, string fallback)
    {
        string txt = LocalizeOrRaw(key);
        if (string.IsNullOrWhiteSpace(txt) || txt == key) return fallback;
        return txt;
    }
}
