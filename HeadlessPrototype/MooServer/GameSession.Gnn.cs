using System.Reflection;
using System.Text.Json;
using System.Text.RegularExpressions;
using Backend.Civilizations;
using Backend.Core;
using Backend.Notifications;
using Backend.RandomEvents;

namespace MooServer;

// GNN (Galactic News Network): captura las noticias y rankings del turno y expone el RPC gnn_rankings.

public sealed record GnnBroadcastDto(
    int Turn,
    int Year,
    List<GnnNewsItemDto> News,
    GnnRankingsDto? Rankings,
    List<string> TickerJokes,
    bool Milestone = false   // hito de Orion: se abre siempre a pantalla completa (GameSession.Hallazgos.cs)
);

public sealed record GnnNewsItemDto(
    string Id,
    string EventKey,
    string EventType,
    string Headline,
    string Body,
    string Category,
    string ImageLabel,
    int? ImageSwfId,
    int? PrimaryCivId,
    string? PrimaryRaceName,
    string? PrimaryColorHex,
    string? PrimaryLogoPath,
    int? SecondaryCivId,
    string? SecondaryRaceName,
    string? SecondaryColorHex,
    string? SecondaryLogoPath,
    string? RankingCategoryKey,
    string? RankingTitle,
    string? RankingSubtitle
);

public sealed record GnnRankingsDto(
    int Turn,
    int Year,
    string? FeaturedCategoryKey,
    List<GnnRankingCategoryDto> Categories,
    List<string> TickerJokes
);

public sealed record GnnRankingCategoryDto(
    string Key,
    string Label,
    string Title,
    string Subtitle,
    List<GnnRankingEntryDto> Entries
);

public sealed record GnnRankingEntryDto(
    int Rank,
    int CivId,
    string Name,
    string RaceKey,
    string RaceAssetFolder,
    string ColorHex,
    string LogoPath,
    int? SwfEmblemId,
    int Score,
    bool IsLocal,
    bool HasContact
);

public sealed partial class GameSession
{
    private readonly List<MessageGNNEvent> _turnGnnMessages = new();

    private sealed class GnnTurnSnapshot
    {
        public HashSet<(int, int)> WarPairs { get; init; } = new();
        public HashSet<int> AliveMajorCivIds { get; init; } = new();
        public HashSet<int> AliveIndepCivIds { get; init; } = new();
        public bool GnnTriggeredBefore { get; init; }
        public HashSet<string> TriggeredOnceBefore { get; init; } = new();
        public Dictionary<int, (bool first, bool third)> SciVicState { get; init; } = new();
    }

    // Mapeo exacto de etiquetas de Sprite(179) en GNN.swf → ID de bitmap extraído en swf/GNN/<id>.png
    private static readonly Dictionary<string, int> GnnImageSwfIds = new(StringComparer.OrdinalIgnoreCase)
    {
        ["biggest_empire"] = 73,
        ["comet_destroyed"] = 75,
        ["comet_discovered"] = 77,
        ["comet_failure"] = 79,
        ["comet_partially_destroyed"] = 81,
        ["computer_virus"] = 83,
        ["diplomacy"] = 85,
        ["donation"] = 87,
        ["earthquake"] = 89,
        ["empire_defeat_alkari"] = 91,
        ["empire_defeat_bulrathi"] = 93,
        ["empire_defeat_darlok"] = 95,
        ["empire_defeat_elerian"] = 97,
        ["empire_defeat_gnolam"] = 99,
        ["empire_defeat_human"] = 101,
        ["empire_defeat_klackon"] = 103,
        ["empire_defeat_meklar"] = 105,
        ["empire_defeat_mrrshan"] = 107,
        ["empire_defeat_psilon"] = 109,
        ["empire_defeat_terran"] = 111,
        ["empire_defeat_sakkra"] = 113,
        ["empire_defeat_silicoid"] = 115,
        ["empire_defeat_trilarian"] = 117,
        ["galaxy_control"] = 119,
        ["hiperspace_flux"] = 121,
        ["independent_planets_assimilation"] = 123,
        ["independent_planets_destruction"] = 125,
        ["industrial_accident"] = 127,
        ["mineral_richness"] = 129,
        ["mineral_richness_up"] = 131,
        ["monster_activity"] = 133,
        ["orion"] = 135,
        ["path_to_diplomatic_victory"] = 137,
        ["path_to_economic_victory"] = 139,
        ["path_to_military_victory"] = 141,
        ["path_to_scientific_victory"] = 143,
        ["pirates"] = 145,
        ["plague"] = 147,
        ["population_boom"] = 149,
        ["science_research"] = 151,
        ["shipwreck"] = 153,
        ["space_time_anomaly"] = 155,
        ["supernova"] = 157,
        ["antaran_ruin_construction"] = 159,
        ["antaran_ruin_discovery"] = 161,
        ["antaran_ruin_result"] = 163,
        ["d_portal"] = 165,
        ["d_portal_fleet_defeated"] = 167,
        ["first_antaran_attack"] = 169,
        ["first_antaran_defeat"] = 171,
        ["first_antaran_sighting"] = 173,
        ["gnn_antarans"] = 175,
        ["repeated_antaran_attack"] = 177,
    };

    // Emblemas de raza en Sprite(65) de GNN.swf
    private static readonly Dictionary<string, int> GnnRaceEmblemSwfIds = new(StringComparer.OrdinalIgnoreCase)
    {
        ["race_humans"] = 39,
        ["race_human"] = 39,
        ["race_alkari"] = 41,
        ["race_bulrathi"] = 43,
        ["race_darlok"] = 45,
        ["race_klackon"] = 47,
        ["race_meklar"] = 49,
        ["race_mrrshan"] = 51,
        ["race_psilons"] = 53,
        ["race_psilon"] = 53,
        ["race_sakkra"] = 55,
        ["race_silicoids"] = 57,
        ["race_silicoid"] = 57,
        ["race_elerians"] = 59,
        ["race_elerian"] = 59,
        ["race_gnolam"] = 61,
        ["race_trilarians"] = 63,
        ["race_trilarian"] = 63,
    };

    // Notificaciones de subclases RandomEventBase cuyo notificationTypeName se define en código (CometEvent, DiplomaticIncidentEvent)
    private static readonly Dictionary<string, (string eventKey, string eventType)> GnnNotifOverrides = new(StringComparer.OrdinalIgnoreCase)
    {
        ["notification_gnn_comet_discovered"] = (GNNEvent.GNN_EVENT_COMET_DISCOVERED, "random"),
        ["notification_gnn_comet_partially_destroyed"] = (GNNEvent.GNN_EVENT_COMET_PARTIALLY_DESTROYED, "random"),
        ["notification_gnn_comet_success"] = (GNNEvent.GNN_EVENT_COMET_SUCCESS, "random"),
        ["notification_gnn_comet_failure"] = (GNNEvent.GNN_EVENT_COMET_FAILURE, "random"),
        ["notification_gnn_diplomatic_misunderstanding"] = (GNNEvent.GNN_EVENT_DIPLOMACY, "Short 1"),
        ["notification_gnn_diplomatic_assassination"] = (GNNEvent.GNN_EVENT_DIPLOMACY, "Long 1"),
        ["notification_gnn_diplomatic_cooperation"] = (GNNEvent.GNN_EVENT_DIPLOMACY, "Short 2"),
        ["notification_gnn_diplomatic_union"] = (GNNEvent.GNN_EVENT_DIPLOMACY, "Long 2"),
        ["notification_gnn_growth"] = (GNNEvent.GNN_EVENT_GROWTH, "random"),
    };

    private static Dictionary<string, string>? _notifToGnnEventMap;

    private partial bool TryDispatchGnn(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "gnn_rankings":
            {
                string? category = Program.GetString(p, "category");
                result = GetGnnRankings(category);
                return true;
            }
            default:
                result = null;
                return false;
        }
    }

    public GnnRankingsDto GetGnnRankings(string? featuredCategoryKey = null)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        return BuildGnnRankingsDto(u, localCiv, featuredCategoryKey);
    }

    // --- Captura durante EndTurn ---
    // En MooServer el Universe corre con IsServer=true, y el juego original condiciona varios
    // DispatchMessage(new MessageGNNEvent(...)) a (!IsServer). Capturamos tanto los MessageGNNEvent
    // directos como los eventos que el motor procesa en servidor (NotificationGNNEvent, rankings por turno,
    // declaraciones de guerra entre IAs, hitos y derrotas).

    private GnnTurnSnapshot GnnAntesDeFinDeTurno(Universe u, MajorCivilization localCiv)
    {
        _turnGnnMessages.Clear();

        var aliveMajors = u.MajorCivilizations.Where(c => c.IsAlive).Select(c => c.ID).ToHashSet();
        var aliveIndeps = u.Civilizations.OfType<IndependentCivilization>().Where(c => c.IsAlive).Select(c => c.ID).ToHashSet();
        if (_gnnBase == null || !ReferenceEquals(_gnnBase.U, u)) _gnnBase = GnnTomarBase(u);   // GameSession.GnnHistorias.cs
        GnnForzar(u, localCiv);
        HallForzarTurno(u, localCiv);   // solo pruebas (GameSession.Hallazgos.cs)
        _gnnHabiaFlux = u.isHyperspaceFluxActive();
        var triggeredOnce = _gnnBase.UnaVez;

        var sciState = new Dictionary<int, (bool, bool)>();
        foreach (var mc in u.MajorCivilizations)
        {
            sciState[mc.ID] = (ReadCivBool(mc, "startedFirstSciVicBuilding"), ReadCivBool(mc, "startedThirdSciVicBuilding"));
        }

        return new GnnTurnSnapshot
        {
            WarPairs = _gnnBase.Guerras,
            AliveMajorCivIds = aliveMajors,
            AliveIndepCivIds = aliveIndeps,
            GnnTriggeredBefore = u.gnn?.triggered ?? false,
            TriggeredOnceBefore = triggeredOnce,
            SciVicState = sciState,
        };
    }

    private GnnBroadcastDto? GnnDespuesDeFinDeTurno(
        Universe u,
        MajorCivilization localCiv,
        GnnTurnSnapshot before,
        HashSet<int> notifsBefore)
    {
        var news = new List<GnnNewsItemDto>();
        var dedupe = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        void AddUnique(GnnNewsItemDto? item)
        {
            if (item == null) return;
            string sig = $"{item.EventKey}|{item.EventType}|{item.PrimaryCivId}|{item.SecondaryCivId}|{item.RankingCategoryKey}";
            if (dedupe.Add(sig))
                news.Add(item);
        }

        // 0. Las que el motor solo lanza en el cliente; primero, el rival cerca de la victoria económica (GameSession.GnnHistorias.cs)
        foreach (var h in GnnHistorias(u, localCiv))
            AddUnique(BuildGnnNewsItem(u, h.Clave, h.Tipo, h.Contexto, news.Count, h.Civ));

        // 1. Mensajes MessageGNNEvent directos capturados en OnUniverseMessage
        foreach (var msg in _turnGnnMessages)
        {
            if (!IsGnnMessageRelevant(msg, localCiv.ID)) continue;
            var data = msg.GetGNNEventData();
            if (data == null) continue;
            AddUnique(BuildGnnNewsItem(u, data.GetEventKey(), data.GetEventTypeName(), data.GetGNNEventContext(), news.Count));
        }

        // 2. NotificationGNNEvent nuevas agregadas este turno (todos los eventos aleatorios, plagas, supernovas, cometas, virus, monstruos…)
        foreach (var notif in (localCiv.notifications ?? new()).OfType<NotificationGNNEvent>())
        {
            if (notif == null || notifsBefore.Contains(notif.id)) continue;
            AddUnique(BuildNewsFromNotification(u, notif, news.Count));
        }

        // El motor corta el Hyperspace Flux sin avisar si muere la civilización o la colonia que le colgó
        if (_gnnHabiaFlux && !u.isHyperspaceFluxActive() && news.All(n => n.EventKey != "gnn_event_hyperspace_flux_end"))
            AddUnique(BuildGnnNewsItem(u, "gnn_event_hyperspace_flux_end", "random", new GNNEvent.GNNEventContext(), news.Count));

        // 3. Guerras declaradas entre civilizaciones mayores ajenas (Universe.OnWarDeclared omite GNN con IsServer=true)
        var warsAfter = SnapshotWarPairs(u);
        foreach (var pair in warsAfter)
        {
            if (before.WarPairs.Contains(pair)) continue;
            if (pair.Item1 == localCiv.ID || pair.Item2 == localCiv.ID) continue;
            var civA = u.GetCivilizationByID(pair.Item1) as MajorCivilization;
            var civB = u.GetCivilizationByID(pair.Item2) as MajorCivilization;
            if (civA == null || civB == null || !civA.IsAlive || !civB.IsAlive) continue;
            var ctx = new GNNEvent.GNNEventContext(civA.race, civB.race);
            AddUnique(BuildGnnNewsItem(u, GNNEvent.GNN_EVENT_WAR_DECLARATION, "random", ctx, news.Count, civA, civB));
        }

        // 4. Imperios mayores derrotados este turno (respaldo si no llegó por MessageGNNEvent)
        foreach (var mc in u.MajorCivilizations)
        {
            // El que destruye el jugador no es noticia: su emperador se despide en persona (DiploIADespedida)
            if (before.AliveMajorCivIds.Contains(mc.ID) && !mc.IsAlive && mc.ID != localCiv.ID && mc.destroyedBy != localCiv.ID)
            {
                bool already = news.Any(n => n.EventKey == GNNEvent.GNN_EVENT_EMPIRE_DEFEAT && n.PrimaryCivId == mc.ID);
                if (!already)
                {
                    var ctx = new GNNEvent.GNNEventContext(mc.race);
                    AddUnique(BuildGnnNewsItem(u, GNNEvent.GNN_EVENT_EMPIRE_DEFEAT, "random", ctx, news.Count, mc, null));
                }
            }
        }

        // 5. Planetas independientes destruidos este turno: solo con atacante y si el jugador lo conoce a él o al planeta
        //    (IndependentCivilization.Destroy)
        foreach (var ic in u.Civilizations.OfType<IndependentCivilization>())
        {
            if (before.AliveIndepCivIds.Contains(ic.ID) && !ic.IsAlive && u.GetObject<Civilization>(ic.destroyedBy) is { } atacante
                && (atacante.ID == localCiv.ID || localCiv.HasRelationshipWith(atacante) || ic.HasMinorRelationshipWith(localCiv)))
            {
                var ctx = new GNNEvent.GNNEventContext(ic.race, atacante.race);
                AddUnique(BuildGnnNewsItem(u, "gnn_event_independent_planets_destruction", "random", ctx, news.Count, ic, atacante));
            }
        }

        // 6. Hitos de victoria científica y eventos únicos registrados en u.gnn.triggeredEventsOnce
        foreach (var mc in u.MajorCivilizations)
        {
            if (!mc.IsAlive) continue;
            before.SciVicState.TryGetValue(mc.ID, out var prev);
            bool firstNow = ReadCivBool(mc, "startedFirstSciVicBuilding");
            bool thirdNow = ReadCivBool(mc, "startedThirdSciVicBuilding");
            if (!prev.first && firstNow)
            {
                var ctx = new GNNEvent.GNNEventContext(mc.race);
                AddUnique(BuildGnnNewsItem(u, GNNEvent.GNN_EVENT_SCIENCE, "random", ctx, news.Count, mc, null));
            }
            if (!prev.third && thirdNow)
            {
                var ctx = new GNNEvent.GNNEventContext(mc.race);
                AddUnique(BuildGnnNewsItem(u, GNNEvent.GNN_EVENT_PATH_TO_SCIENTIFIC_VICTORY, "random", ctx, news.Count, mc, null));
            }
        }

        if (u.gnn?.triggeredEventsOnce != null)
        {
            foreach (var key in u.gnn.triggeredEventsOnce)
            {
                if (before.TriggeredOnceBefore.Contains(key)) continue;
                if (key == GNNEvent.GNN_EVENT_BIGGEST_EMPIRE)
                {
                    var biggest = u.LiveMajorCivs.OrderByDescending(c => c.colonies.Count).FirstOrDefault();
                    var ctx = new GNNEvent.GNNEventContext(biggest?.race);
                    AddUnique(BuildGnnNewsItem(u, GNNEvent.GNN_EVENT_BIGGEST_EMPIRE, "random", ctx, news.Count, biggest, null));
                }
                else if (key == GNNEvent.GNN_EVENT_ANTARAN_FIRST_SIGHTING)
                {
                    var ctx = new GNNEvent.GNNEventContext();
                    AddUnique(BuildGnnNewsItem(u, GNNEvent.GNN_EVENT_ANTARAN_FIRST_SIGHTING, "random", ctx, news.Count));
                }
            }
        }

        // 7. Rankings programados por turno (exacto a Universe.CheckGNNRankings, que el original omite con IsServer=true)
        string? featuredRankingKey = null;
        if (SerializedData<GNNRankings>.Has("gnn_rankings"))
        {
            var rankingTypes = SerializedData<GNNRankings>.Get("gnn_rankings").GetRankingTypeByTurn(u.turn);
            if (rankingTypes != null)
            {
                foreach (var rawType in rankingTypes)
                {
                    if (string.IsNullOrEmpty(rawType)) continue;
                    string rt = rawType.ToLowerInvariant();
                    bool isRankingCategory = rt is "diplomatic_affinity" or "economic_power" or "space_fleet_strenghts"
                        or "colonies_number" or "advanced_technology" or "empire_population";

                    if (isRankingCategory && u.LiveMajorCivs.Count <= 1) break;
                    if (rt == "diplomatic_affinity" && (u.galacticCouncil == null || u.galacticCouncil.lastVoteDate < 0)) break;
                    if (rt == "gnn_intro" && before.GnnTriggeredBefore) break;
                    if (rt == "economic_power" && !u.isISEActive) break;

                    var ctx = new GNNEvent.GNNEventContext();
                    var item = BuildGnnNewsItem(u, GNNEvent.GNN_EVENT_RANKINGS, rt, ctx, news.Count);
                    AddUnique(item);
                    if (item?.RankingCategoryKey != null && featuredRankingKey == null)
                        featuredRankingKey = item.RankingCategoryKey;
                }
            }
        }

        if (news.Count == 0 && featuredRankingKey == null)
            return null;

        var rankings = featuredRankingKey != null
            ? BuildGnnRankingsDto(u, localCiv, featuredRankingKey)
            : null;

        return new GnnBroadcastDto(
            Turn: u.turn,
            Year: u.CurrentYear,
            News: news,
            Rankings: rankings,
            TickerJokes: PickGnnTickerJokes(u, 4)
        );
    }

    // --- Construcción de noticias GNN desde GNNEvent ---

    private GnnNewsItemDto? BuildNewsFromNotification(Universe u, NotificationGNNEvent notif, int idx)
    {
        string notifKey = notif.GetNotificationType()?.key ?? string.Empty;
        if (string.IsNullOrEmpty(notifKey)) return null;

        string? eventKey = null;
        string eventType = "random";
        if (GnnNotifOverrides.TryGetValue(notifKey, out var ov))
        {
            eventKey = ov.eventKey;
            eventType = ov.eventType;
        }
        else
        {
            EnsureNotifToGnnMap();
            _notifToGnnEventMap!.TryGetValue(notifKey, out eventKey);
        }

        if (string.IsNullOrEmpty(eventKey) || !SerializedData<GNNEvent>.Has(eventKey))
            return null;

        var ctx = RebuildContextFromNotification(u, notif, out var civA, out var civB);
        if (GnnEsDeTodaLaGalaxia(notif)) (ctx, civA, civB) = (new GNNEvent.GNNEventContext(), null, null);
        var built = BuildGnnNewsItem(u, eventKey, eventType, ctx, idx, civA, civB);

        // Si el cuerpo quedó vacío o con placeholders sin resolver, respaldar con la descripción de la notificación
        if (built != null && (string.IsNullOrWhiteSpace(built.Body) || built.Body.Contains("{0}")))
        {
            string desc = string.Empty;
            try { desc = LocalizeOrRaw(notif.GetDescription() ?? string.Empty); } catch { }
            if (!string.IsNullOrWhiteSpace(desc))
                built = built with { Body = desc };
        }
        return built;
    }

    /// El Hyperspace Flux afecta a todos: el motor le cuelga una civilización y su capital al azar, que no vienen al caso.
    private static bool GnnEsDeTodaLaGalaxia(Notification n) =>
        n is NotificationGNNEvent g && g.GetNotificationType()?.key?.Contains("hyperspace_flux") == true;

    private GnnNewsItemDto? BuildGnnNewsItem(
        Universe u,
        string eventKey,
        string eventTypeName,
        GNNEvent.GNNEventContext? context,
        int idx,
        Civilization? primaryCiv = null,
        Civilization? secondaryCiv = null)
    {
        string keyLower = eventKey.ToLowerInvariant();
        if (!SerializedData<GNNEvent>.Has(keyLower))
            return null;

        var gnnEvent = SerializedData<GNNEvent>.Get(keyLower);
        GNNEvent.GNNEventType? evType = null;
        if (string.IsNullOrEmpty(eventTypeName) || eventTypeName == "random")
        {
            evType = gnnEvent.GetRandomEventType(new System.Random(u.turn * 397 ^ keyLower.GetHashCode() ^ idx));
        }
        else
        {
            evType = gnnEvent.getEventbyType(eventTypeName) ?? gnnEvent.GetRandomEventType(new System.Random(u.turn * 397 ^ idx));
        }

        var lang = Localization.Get().GetCurrentLanguage();
        var ctx = context ?? new GNNEvent.GNNEventContext();

        // Resolver civilizaciones involucradas si no vinieron explícitas
        if (primaryCiv == null && !string.IsNullOrEmpty(ctx.GetRaceNameKey()))
            primaryCiv = FindCivByRaceNameKey(u, ctx.GetRaceNameKey());
        if (secondaryCiv == null && !string.IsNullOrEmpty(ctx.GetOtherRaceNameKey()))
            secondaryCiv = FindCivByRaceNameKey(u, ctx.GetOtherRaceNameKey());

        // Titular (preferir headLine del step si existe, si no el del GNNEvent)
        string headKey = evType?.steps.Select(s => s.headLineKey).FirstOrDefault(k => !string.IsNullOrEmpty(k))
            ?? gnnEvent.headLineKey;
        string headline = FormatGnnText(GnnLocText(lang, headKey), ctx, lang);
        if (string.IsNullOrWhiteSpace(headline))
            headline = keyLower.Replace("gnn_event_", "").Replace('_', ' ').ToUpperInvariant();

        // Texto completo de los presentadores (unir los steps de la emisión)
        var bodyParts = new List<string>();
        string imageLabel = string.Empty;
        string? rankingType = null;
        string? rankingTitle = null;
        string? rankingSubtitle = null;

        if (evType != null)
        {
            foreach (var step in evType.steps)
            {
                if (!string.IsNullOrEmpty(step.textKey))
                {
                    string line = FormatGnnText(GnnLocText(lang, step.textKey), ctx, lang).Trim();
                    if (!string.IsNullOrEmpty(line))
                        bodyParts.Add(line);
                }
                if (string.IsNullOrEmpty(imageLabel) && !string.IsNullOrEmpty(step.imageLabel) && step.imageLabel != "empty")
                    imageLabel = step.imageLabel;
                if (string.IsNullOrEmpty(rankingType) && !string.IsNullOrEmpty(step.rankingType))
                {
                    rankingType = step.rankingType;
                    rankingTitle = GnnLocText(lang, step.rankingTitle);
                    rankingSubtitle = GnnLocText(lang, step.rankingSubtitle);
                }
            }
        }

        // Resolver etiquetas parametrizadas como "empire_defeat_{0}"
        if (!string.IsNullOrEmpty(imageLabel) && imageLabel.Contains("{0}"))
        {
            string raceFile = ctx.GetRaceFileName();
            if (string.IsNullOrEmpty(raceFile) && primaryCiv?.race != null)
                raceFile = primaryCiv.race.filename;
            imageLabel = StringEnrichment.Format(imageLabel, raceFile ?? string.Empty);
        }

        int? imageSwfId = ResolveGnnImageSwfId(imageLabel, keyLower);
        string body = string.Join(" ", bodyParts);

        string? primLogo = primaryCiv?.race != null
            ? (primaryCiv.race.logo ?? $"assets/races/{ResolveRaceAssetFolder(primaryCiv.race)}/logo.png")
            : null;
        string? secLogo = secondaryCiv?.race != null
            ? (secondaryCiv.race.logo ?? $"assets/races/{ResolveRaceAssetFolder(secondaryCiv.race)}/logo.png")
            : null;

        return new GnnNewsItemDto(
            Id: $"gnn:{u.turn}:{idx}:{keyLower}:{evType?.typeName ?? eventTypeName}",
            EventKey: keyLower,
            EventType: evType?.typeName ?? eventTypeName,
            Headline: headline,
            Body: body,
            Category: ClassifyGnnCategory(keyLower),
            ImageLabel: imageLabel,
            ImageSwfId: imageSwfId,
            PrimaryCivId: primaryCiv?.ID,
            PrimaryRaceName: primaryCiv != null ? LocalizeOrRaw(primaryCiv.Name) : (!string.IsNullOrEmpty(ctx.GetRaceNameLocalizated(lang)) ? ctx.GetRaceNameLocalizated(lang) : null),
            PrimaryColorHex: primaryCiv != null ? RaceColorHex(primaryCiv.race) : null,
            PrimaryLogoPath: primLogo,
            SecondaryCivId: secondaryCiv?.ID,
            SecondaryRaceName: secondaryCiv != null ? LocalizeOrRaw(secondaryCiv.Name) : (!string.IsNullOrEmpty(ctx.GetOtherRaceNameLocalizated(lang)) ? ctx.GetOtherRaceNameLocalizated(lang) : null),
            SecondaryColorHex: secondaryCiv != null ? RaceColorHex(secondaryCiv.race) : null,
            SecondaryLogoPath: secLogo,
            RankingCategoryKey: rankingType,
            RankingTitle: rankingTitle,
            RankingSubtitle: rankingSubtitle
        );
    }

    // --- Rankings galácticos (idéntico a GNNDirectorController.GetBestScoresByType) ---

    private GnnRankingsDto BuildGnnRankingsDto(Universe u, MajorCivilization localCiv, string? featuredCategoryKey)
    {
        var lang = Localization.Get().GetCurrentLanguage();
        var aliveMajors = u.MajorCivilizations.Where(c => c.IsAlive).ToList();

        GnnRankingCategoryDto BuildCat(string key, string label, string titleKey, string fallbackTitle, string subtitleKey, string fallbackSub, Func<MajorCivilization, int> scoreFn)
        {
            var ordered = aliveMajors
                .Select(c => (civ: c, score: SafeScore(c, scoreFn)))
                .OrderByDescending(x => x.score)
                .ThenBy(x => x.civ.Name)
                .ToList();

            var entries = new List<GnnRankingEntryDto>(ordered.Count);
            for (int i = 0; i < ordered.Count; i++)
            {
                var c = ordered[i].civ;
                bool isLocal = c.ID == localCiv.ID;
                bool hasContact = !GnnDesconocida(localCiv, c);
                string folder = hasContact ? ResolveRaceAssetFolder(c.race) : "UNKNOWN";
                entries.Add(new GnnRankingEntryDto(
                    Rank: i + 1,
                    CivId: c.ID,
                    Name: hasContact ? LocalizeOrRaw(c.Name) : ImperioDesconocido,
                    RaceKey: hasContact ? c.race?.key ?? "unknown" : "unknown",
                    RaceAssetFolder: folder,
                    ColorHex: hasContact ? RaceColorHex(c.race) : ColorDesconocido,
                    LogoPath: hasContact ? c.race?.logo ?? $"assets/races/{folder}/logo.png" : LogoDesconocido,
                    SwfEmblemId: hasContact ? ResolveRaceEmblemSwfId(c.race) : null,
                    Score: ordered[i].score,
                    IsLocal: isLocal,
                    HasContact: hasContact
                ));
            }

            string title = GnnLocText(lang, titleKey);
            if (string.IsNullOrWhiteSpace(title) || title == titleKey) title = fallbackTitle;
            string sub = GnnLocText(lang, subtitleKey);
            if (string.IsNullOrWhiteSpace(sub) || sub == subtitleKey) sub = fallbackSub;

            return new GnnRankingCategoryDto(key, label, title, sub, entries);
        }

        var categories = new List<GnnRankingCategoryDto>
        {
            BuildCat("SPACE_FLEET_STRENGHTS", "Military", "GNN_RANKINGS_SHORT_FLEET_STRENGHTS_TITLE", "Military Power",
                "GNN_RANKINGS_SHORT_FLEET_STRENGHTS_SUBTITLE", "Power:", c => c.GetScore().GetMilitaryScore()),
            BuildCat("ADVANCED_TECHNOLOGY", "Technology", "GNN_RANKINGS_SHORT_ADVANCED_TECHNOLOGY_TITLE", "Technology Power",
                "GNN_RANKINGS_SHORT_ADVANCED_TECHNOLOGY_SUBTITLE", "Technology Score:", c => c.GetScore().GetScientificScore()),
            BuildCat("EMPIRE_POPULATION", "Population", "GNN_RANKINGS_SHORT_EMPIRE_POPULATION_TITLE", "Empire Population",
                "GNN_RANKINGS_SHORT_EMPIRE_POPULATION_SUBTITLE", "Population:", c => c.GetScore().population),
            BuildCat("COLONIES_NUMBER", "Colonies", "GNN_RANKINGS_SHORT_COLONY_NUMBER_TITLE", "Number of Colonies",
                "GNN_RANKINGS_SHORT_COLONY_NUMBER_SUBTITLE", "Colonies:", c => c.GetScore().colonies),
            BuildCat("ECONOMIC_POWER", "Economy", "GNN_RANKINGS_SHORT_ECONOMIC_POWER_TITLE", "Gross Domestic Product",
                "GNN_RANKINGS_SHORT_ECONOMIC_POWER_SUBTITLE", "GDP:", c => c.GetScore().GetEconomicScore()),
            BuildCat("DIPLOMATIC_AFFINITY", "Diplomacy", "GNN_RANKINGS_SHORT_DIPLOMATIC_AFFINITY_TITLE", "Diplomatic Affinity",
                "GNN_RANKINGS_SHORT_DIPLOMATIC_AFFINITY_SUBTITLE", "Diplomatic Score:", c => c.GetScore().GetDiplomaticScore()),
            BuildCat("OVERALL_SCORE", "Overall", "FE_VICTORY_SCORE", "Galactic Standing",
                "FE_SCORE", "Total Score:", c => c.GetScore().GetTotalScore()),
        };

        string featured = !string.IsNullOrEmpty(featuredCategoryKey) && categories.Any(c => c.Key.Equals(featuredCategoryKey, StringComparison.OrdinalIgnoreCase))
            ? categories.First(c => c.Key.Equals(featuredCategoryKey, StringComparison.OrdinalIgnoreCase)).Key
            : "SPACE_FLEET_STRENGHTS";

        return new GnnRankingsDto(
            Turn: u.turn,
            Year: u.CurrentYear,
            FeaturedCategoryKey: featured,
            Categories: categories,
            TickerJokes: PickGnnTickerJokes(u, 4)
        );
    }

    // --- Razas que el jugador todavía no conoce ---
    // Las noticias de la GNN las nombran, como en el original; los rankings, la bolsa, Victory y los avisos no.

    private const string ImperioDesconocido = "Unknown Empire", ColorDesconocido = "#666666", LogoDesconocido = "assets/races/UNKNOWN/logo.png";

    private static bool GnnDesconocida(MajorCivilization? localCiv, Civilization? c) =>
        localCiv != null && c is MajorCivilization && c.ID != localCiv.ID && !localCiv.HasRelationshipWith(c);

    /// Cambia en un texto ya armado los nombres, imperios y gentilicios de las razas desconocidas.
    private static string GnnOcultar(Universe u, MajorCivilization localCiv, string texto)
    {
        if (string.IsNullOrEmpty(texto)) return texto;
        var ocultas = u.MajorCivilizations.Where(c => GnnDesconocida(localCiv, c)).ToList();
        if (ocultas.Count == 0) return texto;
        var lang = Localization.Get().GetCurrentLanguage();
        int vistas = 0;
        foreach (var c in ocultas)
        {
            var nombres = new[] { LocalizeOrRaw(c.Name), LocalizeOrRaw(c.race.empireName), LocalizeOrRaw(c.race.name) }
                .Concat(c.race.GetLocalizatedDemonyms(lang)).Where(n => !string.IsNullOrWhiteSpace(n)).Distinct().OrderByDescending(n => n.Length).Select(Regex.Escape);
            string nuevo = Regex.Replace(texto, $@"\b(?:{string.Join("|", nombres)})\b", ImperioDesconocido);
            if (nuevo != texto) vistas++;
            texto = nuevo;
        }
        if (vistas == 0) return texto;
        texto = Regex.Replace(texto, $@"\b([aA]) (?={ImperioDesconocido})", "$1n ");
        // Dos distintas en la misma noticia: «between the X and the Y», «the X battles against the Y»
        if (vistas > 1)
        {
            texto = Regex.Replace(texto, $@"\b(?:the )?{ImperioDesconocido} and (?:the )?{ImperioDesconocido}\b", "two Unknown Empires", RegexOptions.IgnoreCase);
            texto = Regex.Replace(texto, $@"\bagainst the {ImperioDesconocido}\b", $"against another {ImperioDesconocido}");
        }
        return char.ToUpperInvariant(texto[0]) + texto[1..];
    }

    // --- Helpers internos ---

    private static int SafeScore(MajorCivilization c, Func<MajorCivilization, int> fn)
    {
        try { return fn(c); } catch { return 0; }
    }

    private static HashSet<(int, int)> SnapshotWarPairs(Universe u)
    {
        var pairs = new HashSet<(int, int)>();
        var majors = u.MajorCivilizations.ToList();
        for (int i = 0; i < majors.Count; i++)
        {
            var a = majors[i];
            if (!a.IsAlive) continue;
            for (int j = i + 1; j < majors.Count; j++)
            {
                var b = majors[j];
                if (!b.IsAlive) continue;
                if (a.hostiles.Get(b.index) || b.hostiles.Get(a.index))
                {
                    int x = Math.Min(a.ID, b.ID);
                    int y = Math.Max(a.ID, b.ID);
                    pairs.Add((x, y));
                }
            }
        }
        return pairs;
    }

    private static bool ReadCivBool(Civilization c, string fieldName)
    {
        var f = typeof(Civilization).GetField(fieldName, BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public);
        return f?.GetValue(c) is bool b && b;
    }

    private static bool IsGnnMessageRelevant(MessageGNNEvent msg, int localCivId)
    {
        if (msg.alwaysNotifyGNN) return true;
        if (msg.GetTargetCivilizationID() == localCivId) return true;
        var f = typeof(MessageGNNEvent).GetField("targetCivsID", BindingFlags.Instance | BindingFlags.NonPublic);
        if (f?.GetValue(msg) is List<int> list && list.Contains(localCivId)) return true;
        return false;
    }

    private static void EnsureNotifToGnnMap()
    {
        if (_notifToGnnEventMap != null) return;
        _notifToGnnEventMap = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        try
        {
            var all = SerializedData<GNNEvent>.ToArray();
            foreach (var ev in all)
            {
                if (!string.IsNullOrEmpty(ev.notificationTypeName))
                    _notifToGnnEventMap.TryAdd(ev.notificationTypeName, ev.key);
            }
        }
        catch { }
    }

    private static GNNEvent.GNNEventContext RebuildContextFromNotification(
        Universe u, NotificationGNNEvent notif, out Civilization? civA, out Civilization? civB)
    {
        civA = null;
        civB = null;
        var ctx = new GNNEvent.GNNEventContext();
        try
        {
            var keysField = typeof(NotificationGNNEvent).GetField("contextKeys", BindingFlags.Instance | BindingFlags.NonPublic);
            var sufField = typeof(NotificationGNNEvent).GetField("colonyNameSuffixKey", BindingFlags.Instance | BindingFlags.NonPublic);
            var otherSufField = typeof(NotificationGNNEvent).GetField("otherColonyNameSuffixKey", BindingFlags.Instance | BindingFlags.NonPublic);

            if (keysField?.GetValue(notif) is List<string> keys && keys.Count >= 9)
            {
                civA = FindCivByRaceNameKey(u, keys[0]);
                civB = FindCivByRaceNameKey(u, keys[1]);
                if (civA?.race != null) ctx.SetRaceType(civA.race);
                if (civB?.race != null) ctx.SetOtherRaceType(civB.race);
                if (!string.IsNullOrEmpty(keys[4])) ctx.SetColonyNameKey(keys[4]);
                if (!string.IsNullOrEmpty(keys[5])) ctx.SetOtherColonyNameKey(keys[5]);
                if (!string.IsNullOrEmpty(keys[6])) ctx.SetStarNameKey(keys[6]);
                if (!string.IsNullOrEmpty(keys[7])) ctx.SetSpaceMosterNameKey(keys[7]);
                if (!string.IsNullOrEmpty(keys[8])) ctx.SetNumberContext(keys[8]);
            }
            if (sufField?.GetValue(notif) is string suf && !string.IsNullOrEmpty(suf))
                ctx.SetColonyNameSuffixKey(suf);
            if (otherSufField?.GetValue(notif) is string osuf && !string.IsNullOrEmpty(osuf))
                ctx.SetOtherColonyNameSuffixKey(osuf);
        }
        catch { }
        return ctx;
    }

    private static Civilization? FindCivByRaceNameKey(Universe u, string? raceNameKey)
    {
        if (string.IsNullOrEmpty(raceNameKey)) return null;
        return u.Civilizations.FirstOrDefault(c => c.race != null &&
            (c.race.name == raceNameKey || c.race.empireName == raceNameKey || c.race.key == raceNameKey));
    }

    private static string FormatGnnText(string text, GNNEvent.GNNEventContext context, Language language)
    {
        if (string.IsNullOrEmpty(text)) return string.Empty;
        try
        {
            var list = new List<string>
            {
                context.GetRaceNameLocalizated(language),
                context.GetOtherRaceNameLocalizated(language),
                context.GetEmpireNameLocalizated(language),
                context.GetOtherEmpireNameLocalizated(language),
                context.GetColonyNameLocalizated(language),
                context.GetOtherColonyNameLocalizated(language),
                context.GetStarNameLocalizated(language),
                context.GetSpaceMonsterNameLocalizated(language),
                context.GetNumberContext(),
            };
            var demonyms = context.GetLocalizatedDemonyms(language);
            if (demonyms != null) list.AddRange(demonyms);
            var otherDemonyms = context.GetOtherRaceLocalizatedDemonyms(language);
            if (otherDemonyms != null) list.AddRange(otherDemonyms);
            return StringEnrichment.Format(text, list.Cast<object>().ToArray());
        }
        catch
        {
            return text;
        }
    }

    private static string GnnLocText(Language lang, string? key)
    {
        if (string.IsNullOrEmpty(key)) return string.Empty;
        try
        {
            var t = lang.GetText(key);
            if (!string.IsNullOrEmpty(t) && t != key) return t;
        }
        catch { }
        return LocalizeOrRaw(key);
    }

    private static int? ResolveGnnImageSwfId(string imageLabel, string eventKey)
    {
        if (!string.IsNullOrEmpty(imageLabel) && GnnImageSwfIds.TryGetValue(imageLabel, out int id))
            return id;
        // Respaldo por tipo de evento si la etiqueta vino vacía
        if (eventKey.Contains("war_declaration")) return 85;
        if (eventKey.Contains("empire_defeat")) return 101;
        if (eventKey.Contains("plague")) return 147;
        if (eventKey.Contains("supernova")) return 157;
        if (eventKey.Contains("comet")) return 77;
        if (eventKey.Contains("pirates")) return 145;
        if (eventKey.Contains("monster")) return 133;
        if (eventKey.Contains("antaran")) return 175;
        if (eventKey.Contains("science")) return 151;
        return null;
    }

    private static int? ResolveRaceEmblemSwfId(RaceType? race)
    {
        if (race == null) return null;
        string key = (!string.IsNullOrEmpty(race.stereotype) ? race.stereotype : race.key) ?? string.Empty;
        if (key.Contains("_custom")) key = key.Substring(0, key.IndexOf("_custom", StringComparison.Ordinal));
        return GnnRaceEmblemSwfIds.TryGetValue(key, out int id) ? id : null;
    }

    private static string ClassifyGnnCategory(string eventKey)
    {
        if (eventKey == GNNEvent.GNN_EVENT_RANKINGS) return "ranking";
        if (eventKey.Contains("war") || eventKey.Contains("diplomacy") || eventKey.Contains("diplomatic")) return "diplomacy";
        if (eventKey.Contains("defeat") || eventKey.Contains("pirates") || eventKey.Contains("military")) return "military";
        if (eventKey.Contains("monster")) return "monster";
        if (eventKey.Contains("antaran") || eventKey.Contains("d_portal")) return "antaran";
        if (eventKey.Contains("growth") || eventKey.Contains("biggest_empire") || eventKey.Contains("victory") || eventKey.Contains("independent") || eventKey.Contains("orion")) return "empire";
        return "random_event";
    }

    private static List<string> PickGnnTickerJokes(Universe u, int count)
    {
        var lang = Localization.Get().GetCurrentLanguage();
        var pool = new List<string>();
        for (int i = 1; i <= 25; i++)
        {
            string k = $"GNN_BADJOKE_{i}";
            try
            {
                if (Localization.Get().HasKey(k))
                {
                    string txt = lang.GetText(k);
                    if (!string.IsNullOrWhiteSpace(txt) && txt != k)
                        pool.Add(txt.Trim());
                }
            }
            catch { }
        }
        // Algunos chistes nombran razas: los de una desconocida esperan
        if (u.GetLocalPlayerCivilization() is MajorCivilization yo) pool.RemoveAll(j => GnnOcultar(u, yo, j) != j);
        if (pool.Count == 0)
            pool.Add("Galactic News Network: Live across all known star systems.");

        var rng = new System.Random(u.turn * 7919 + 17);
        return pool.OrderBy(_ => rng.Next()).Take(count).ToList();
    }
}
