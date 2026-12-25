using System.Text.Json;
using Backend;
using Backend.Civilizations;
using Backend.Core;
using Backend.Diplomacy;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Notifications;
using Backend.Research;
using Backend.Settlements;

namespace MooServer;

// Ronda de jugabilidad del mapa: planetas de todos los sistemas conocidos con su popup (SWFOverPlanetInfo) y su
// widget de colonia (PlanetColonyInfo/VisualColonyData), límite de cada sistema (StarVisual.OnWarpGateReveal),
// resultado de combates (SWFCombatFleet/SWFCombatColony), eventos de galaxia (MessageOnGalaxyEvent),
// investigación terminada (SWFResearchComplete/SWFResearchSelectBranch) y «What do you want for this?»
// (StageAudienceView.OnRequestFeedbackButton).

public sealed record MapaDto(List<MpSystemDto> Systems, List<MpPlanetDto> Planets, string WarpPointLabel, string UnexploredLabel,
    List<MpDevelopmentDto>? Developments = null);   // estructuras de nodo (GameSession.Objetos.cs)

/// Límite punteado del sistema: visible cuando se conoce alguno de sus warpgates. Radio y offsets en unidades de galaxia.
public sealed record MpSystemDto(int StarId, bool ShowBoundary, float BoundaryRadius, string TypeName, string Description,
    string Banner, List<MpWarpgateDto> Warpgates, List<MpStrengthDto>? Strength = null);

/// Fuerza de un imperio en un planeta o en todo el sistema: defensas orbitales y naves a la vista.
/// Known = false: el jugador sabe que hay `Bases` defensas, pero sus sensores no las ven ahora y no conoce sus números.
public sealed record MpStrengthDto(int CivId, string Name, string ColorHex, bool Mine, int Ships, int Bases, int Attack, int Defense, bool Known);

public sealed record MpWarpgateDto(int Id, float Dx, float Dy, bool Discovered, List<int> ToStarIds);

public sealed record MpPlanetDto(int Id, int StarId, string Name, int OrbitIndex, float OrbitDistance, float Angle, float Dx, float Dy,
    bool Explored, string BiomeKey, string SizeKey, bool IsAsteroid, bool IsGasGiant, bool IsAntaranRelic,
    MpPlanetHoverDto? Hover, MpColonyWidgetDto? Colony, List<MpStrengthDto>? Strength = null);

/// Contenido de SWFOverPlanetInfo.SetFocusedPlanet para un planeta explorado (null = «planeta desconocido»).
public sealed record MpPlanetHoverDto(string Name, bool IsAsteroid, bool IsAntaranRelic, string Description,
    string SizeName, int SizeLevel, string BiomeName, string BiomeClass, string MineralName, string MineralKey,
    string GravityText, bool GravityBad, string GravityIcon, List<MpHoverResourceDto> Resources, string Banner,
    string OwnerRaceName, string? OwnerColorHex, string OwnerLogo, int MaxPopulation);

public sealed record MpHoverResourceDto(string Icon, int Value, string Description, string Label, List<MpRunDto> DescriptionRuns);

/// Texto enriquecido del juego (%tokens de StringEnrichment y HTML de Flash) partido en tramos: texto, color o ícono.
public sealed record MpRunDto(string Text, string? Color = null, string? Icon = null);

/// PlanetColonyInfo: título con el color de la raza, población y producción (solo colonias propias) e íconos de estado.
public sealed record MpColonyWidgetDto(int ColonyId, int OwnerCivId, string OwnerColorHex, string Name, bool IsOwn, bool IsCapital,
    bool Blockaded, int Population, int PopEta, float PopProgress, float PopProgressNext,
    bool IsBuilding, int ProdEta, float ProdProgress, float ProdProgressNext, string ProdKind, string ProdName,
    float Pollution, List<string> Icons,
    string? PopTooltipTitle = null, List<string>? PopTooltipLines = null,
    string? ProdTooltipTitle = null, List<string>? ProdTooltipLines = null, List<MpLandmarkDto>? Landmarks = null,
    int? ExportsTo = null,   // planeta al que manda su producción (GameSession.Obras.cs)
    string? BlockadedBy = null);

/// Defensa o edificio único que el jugador sabe que hay en una colonia, para la tarjeta del planeta.
public sealed record MpLandmarkDto(string Name, bool Defense);

// --- Combate ---

public sealed record MpBattleDto(long CombatId, string Kind, int NodeId, int? StarId, string LocationName,
    bool PlayerInvolved, bool PlayerIsAttacker, bool PlayerWon, bool AttackerWon, bool IsStatistical, float VictoryChances,
    string ResultTitle, string ResultText, MpBattleSideDto Attacker, MpBattleSideDto Defender, MpColonyAssaultDto? Colony,
    List<MpBattleStepDto>? Steps = null,   // GameSession.Combate.cs: pasos para animar el daño
    bool Retreated = false);   // GameSession.Retirada.cs

public sealed record MpBattleSideDto(int CivId, string Name, string ColorHex, string Logo, string FleetLabel, int ShipCount,
    int ShipsLost, float MilitaryPower, List<MpBattleGroupDto> Groups, List<MpColonyItemDto> Items);

public sealed record MpBattleGroupDto(int BlueprintId, string Name, string FlagType, string Icon, List<MpBattleShipDto> Ships,
    List<string>? Weapons = null);   // «laser_cannon:TacticalLaser»: para animar cada disparo como el arma que lleva

/// Salud y escudo en 0…1 (absolutos, como Ship.hullIntegrity); EndShield viene del historial táctico o es 1 si la nave tiene escudo.
public sealed record MpBattleShipDto(int Id, float StartHealth, float EndHealth, bool Destroyed, bool HasShield, float EndShield);

/// Health: solo COMBAT_RESULT_SHIELD, fracción final del escudo planetario (SWFCombatColony.PushCombatData).
public sealed record MpColonyItemDto(string Identifier, string Label, string Image, int Quantity, int Lost, float? Health);

public sealed record MpColonyAssaultDto(bool Invasion, bool ColonyDestroyed, bool ColonyInvaded, bool PlanetDestroyed,
    int NuclearBombsUsed, int BiologicalBombsUsed, int TroopTransportsUsed, int PopulationRemaining, List<string> DestroyedStructures,
    string? StructureIcon = null,   // la estructura de un punto de salto: ahí no hay planeta que mostrar
    string? StructurePrefab = null,   // modelo de la estructura de nodo atacada, en un planeta o en un punto de salto (vacío si estaba en obra)
    List<AssaultShipDto>? Ships = null, string? Transport = null, bool PirateBase = false);   // en el motor es una colonia, pero nadie vive ahí

/// Ícono animado del mapa (SWFGalaxyEvents) para combates ajenos visibles y colonizaciones ajenas.
public sealed record MpGalaxyEventDto(string Type, int NodeId, int? StarId, string ColorA, string ColorB, bool Success);

// --- Investigación ---

public sealed record MpResearchCompletedDto(int NotificationId, string TechKey, string TechName, string Title, string Subtitle,
    int Branch, bool NeedsBranchSelection, string BranchTitle, List<MpResearchAppDto> Apps, List<MpResearchBranchDto> BranchChoices,
    bool ShipUpgradesAvailable, bool HasCurrentResearch, string Origin = "normal", bool Obtained = false);   // Obtained: no salió de la investigación propia (GameSession.Hallazgos.cs)

public sealed record MpResearchAppDto(string Key, string Name, string Icon, string DetailIcon, string Hologram, string Description,
    List<string> Positives, List<string> Negatives, List<MpRunDto> DescriptionRuns, List<List<MpRunDto>> PositiveRuns, List<List<MpRunDto>> NegativeRuns);

public sealed record MpResearchBranchDto(int BranchIndex, MpResearchAppDto App);

// --- Diplomacia ---

public sealed record MpDealItemDto(string Side, string TypeKey, int Param, string Label);

public sealed record MpFeedbackResult(bool Responded, bool Accepted, bool DealUpdated, List<MpDealItemDto> Offers, List<MpDealItemDto> Demands,
    string ResponseText, F3AudienceState Audience);

public sealed partial class GameSession
{
    private readonly List<MessageOnPlanetColonized> _turnColonizations = new();

    private partial bool TryDispatchMapa(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "research_completed":
                result = MpResearchCompleted(Program.GetInt(p, "notificationId", -1));
                return true;
            case "research_select_branch":
            {
                var civ = RequireLocalCiv();
                var tech = SerializedData<Technology>.Get(Program.GetString(p, "technologyKey") ?? throw new ArgumentException("technologyKey required"))
                    ?? throw new ArgumentException("Unknown technology.");
                int branch = Program.GetRequiredInt(p, "branch");
                int nid = Program.GetRequiredInt(p, "notificationId");
                // Como Civilization.RunActionSelectNodeBranch, pero validando antes de ejecutar nada
                var rc = civ.research;
                var n = (civ.notifications ?? new()).OfType<NotificationResearchCompleted>().FirstOrDefault(x => x.id == nid);
                if (n == null || n.tierName != tech.key)
                    throw new InvalidOperationException("That research notification doesn't match this technology.");
                var node = rc.availableTechnologies.FirstOrDefault(t => t.technology == tech);
                if (rc.completedResearch.Contains(tech) || rc.CurrentResearch != tech || node == null || !node.IsComplete(RequireUniverse())
                    || !tech.IsBranchedNode() || rc.GetSelectedBranch(tech) != -1)
                    throw new InvalidOperationException("That technology isn't waiting for a branch choice.");
                if (!rc.GetAvailableBranches(tech).Contains(branch))
                    throw new InvalidOperationException("That branch isn't available.");
                FlRun(new ActionSelectNodeBranch(tech, branch, civ.ID));
                result = MpResearchCompleted(nid);
                return true;
            }
            case "notification_dismiss":
            {
                int id = Program.GetRequiredInt(p, "id");
                var n = RequireLocalCiv().notifications?.FirstOrDefault(x => x != null && x.id == id);
                if (n != null) n.show = false;
                result = BuildNotifications(RequireLocalCiv());
                return true;
            }
            case "diplomacy_request_feedback":
                result = MpRequestFeedback(Program.GetRequiredInt(p, "targetCivId"), p);
                return true;
            default:
                result = null;
                return false;
        }
    }

    // =========================================================================
    // MARK: - Mapa: sistemas y planetas
    // =========================================================================

    private MapaDto MpBuildMap(Universe u, MajorCivilization civ, bool revealAll)
    {
        bool omniscient = revealAll || u.showAllPlanets || civ.IsOmniscient();
        var known = civ.GetKnownPlanets().ToDictionary(k => k.ID);

        var systems = new List<MpSystemDto>();
        var planets = new List<MpPlanetDto>();
        foreach (var star in u.Stars)
        {
            bool starDiscovered = revealAll || star.WasDiscovered(civ);
            var wgs = new List<MpWarpgateDto>();
            float radius = 0f;
            foreach (var wg in star.GetWarpgates())
            {
                float dx = wg.position.x - star.position.x, dy = wg.position.y - star.position.y;
                if (radius == 0f) radius = MathF.Sqrt(dx * dx + dy * dy);
                bool disc = revealAll || wg.WasDiscovered(civ);
                var ends = wg.GetAllInterstelarEndPoints().ToList();
                var to = ends.Where(e => revealAll || MpEndKnown(wg, e, ends, civ)).Select(e => e.GetStar()).Where(s => s != null).Select(s => s!.ID).Distinct().ToList();
                wgs.Add(new MpWarpgateDto(wg.ID, dx, dy, disc, to));
            }
            if (!starDiscovered && !wgs.Any(w => w.Discovered)) continue;

            string typeName = star.starType?.name ?? string.Empty;
            systems.Add(new MpSystemDto(star.ID, wgs.Any(w => w.Discovered), radius,
                LocalizeOrRaw(typeName), LocalizeOrRaw(star.starType?.description), "assets/empire_management/banner_" + typeName + ".png", wgs,
                MpStrength(star.GetPlanets().Cast<NavigationNode>().Concat(star.GetWarpgates()).Append(star), civ, revealAll)));

            if (!starDiscovered) continue;
            foreach (var planet in star.GetPlanets())
            {
                if (!revealAll && !planet.WasDiscovered(civ) && !known.ContainsKey(planet.ID)) continue;
                known.TryGetValue(planet.ID, out var kp);
                // SWFOverPlanetInfo.Initialize: explorado = planeta conocido que la civ ya visitó (o vista omnisciente)
                bool explored = omniscient || (kp != null && planet.WasExploredBy(civ));
                planets.Add(new MpPlanetDto(
                    Id: planet.ID,
                    StarId: star.ID,
                    Name: LocalizeOrRaw(planet.Name),
                    OrbitIndex: planet.orbitIndex,
                    OrbitDistance: planet.orbitDistance,
                    Angle: planet.angle,
                    Dx: planet.position.x - star.position.x,
                    Dy: planet.position.y - star.position.y,
                    Explored: explored,
                    BiomeKey: explored ? ((kp?.Biome ?? planet.biome)?.key ?? "unknown") : "unknown",   // el bioma conocido, como en el popup
                    SizeKey: explored ? (planet.Size?.key ?? "unknown") : "unknown",
                    IsAsteroid: planet.IsAsteroidField(),
                    IsGasGiant: explored && planet.IsGasGiant(),
                    IsAntaranRelic: planet.IsAntaranRelic(),
                    Hover: explored ? MpPlanetHover(planet, kp, civ) : null,
                    Colony: MpColonyWidget(planet, kp, civ, revealAll),
                    Strength: MpStrength(new[] { planet }, civ, revealAll)));
            }
        }
        return new MapaDto(systems, planets, LocalizeOrRaw("WARP_POINT"), LocalizeOrRaw("PLANET_UNEXPLORED"), MpDevelopments(u, civ, revealAll));
    }

    /// La ruta existe, pero ninguno de sus pares de puntos de salto está disponible todavía (falta la navegación avanzada).
    private static bool MpLaneLocked(Star a, Star b, Civilization civ)
    {
        bool any = false;
        foreach (var wg in a.GetWarpgates())
            foreach (var e in wg.GetAllInterstelarEndPoints().OfType<Warpgate>().Where(e => e.GetStar() == b))
            {
                if (wg.IsAvailableTo(civ) && e.IsAvailableTo(civ)) return false;
                any = true;
            }
        return any;
    }

    /// Dueño de la estructura espacial terminada que el jugador conoce en ese planeta o campo de asteroides.
    private static Civilization? MpStructureOwner(Planet planet, MajorCivilization civ, bool revealAll)
    {
        var real = planet.Settlement as NodeDevelopment;
        if (real != null && (revealAll || real.Owner?.ID == civ.ID)) return real.GetBuildedStructure() != null ? real.Owner : null;
        var node = civ.GetKnownNode(planet);
        if (node?.KnownSettlement is not KnownDevelopmentData kd || kd.finishedStructure == null) return null;
        return node.IsVisible() && real?.ID != kd.ID ? null : kd.Owner;
    }

    /// Defensas orbitales y naves de cada imperio en esos lugares, solo con lo que el jugador ve o recuerda.
    private static List<MpStrengthDto>? MpStrength(IEnumerable<NavigationNode> nodes, MajorCivilization civ, bool revealAll)
    {
        var by = new Dictionary<int, (Civilization Civ, int Ships, int Bases, int Atk, int Def, bool Known)>();
        void Add(Civilization c, int ships, int bases, IEnumerable<ShipBlueprint> bps, bool known)
        {
            var v = by.TryGetValue(c.ID, out var p) ? p : (Civ: c, Ships: 0, Bases: 0, Atk: 0, Def: 0, Known: true);
            var list = bps.ToList();
            by[c.ID] = (c, v.Ships + ships, v.Bases + bases, v.Atk + list.Sum(b => (int)b.GetAttackRating()), v.Def + list.Sum(b => (int)b.GetDefenseRating()), v.Known && known);
        }
        foreach (var node in nodes)
        {
            foreach (var f in node.OrbitingFleets.Where(f => !f.IsDeleted() && FlVisibleOnMap(f, civ, revealAll)))
            {
                var ships = f.Ships.Where(s => !s.IsDeleted() && s.blueprint != null).ToList();
                if (ships.Count > 0) Add(f.owner, ships.Count, 0, ships.Select(s => s.blueprint), true);
            }
            var set = node.GetSettlement();
            var known = civ.GetKnownNode(node);
            if (set?.Owner != null && (revealAll || set.Owner.ID == civ.ID || (known != null && known.IsVisible() && known.MustRevealSettlement())))
            {
                var def = set.GetOrbitalDefenses();
                if (def.Count > 0) Add(set.Owner, 0, def.Count, def.Select(s => s.blueprint), true);
            }
            else if (known?.KnownSettlement is KnownColonyData kc && kc.Owner != null)
            {
                int n = kc.Structures.Count(s => s.CanDefend());
                if (n > 0) Add(kc.Owner, 0, n, Enumerable.Empty<ShipBlueprint>(), false);
            }
        }
        return by.Count == 0 ? null : by.Values.OrderByDescending(v => v.Civ.ID == civ.ID).ThenByDescending(v => v.Atk + v.Def)
            .Select(v => new MpStrengthDto(v.Civ.ID, CbCivName(v.Civ), RaceColorHex(v.Civ.race), v.Civ.ID == civ.ID, v.Ships, v.Bases, v.Atk, v.Def, v.Known)).ToList();
    }

    /// ¿El jugador ve la ruta a→b? Como StageGalaxyView.OnNodeDiscovered: ambos warpgates descubiertos y no es un enlace
    /// de portal de salto entre dos jumpgates del mismo dueño.
    private static bool MpLaneKnown(Star a, Star b, Civilization civ)
    {
        foreach (var wg in a.GetWarpgates())
        {
            var ends = wg.GetAllInterstelarEndPoints().ToList();
            if (ends.Any(e => e.GetStar() == b && MpEndKnown(wg, e, ends, civ))) return true;
        }
        return false;
    }

    private static bool MpEndKnown(Warpgate wg, NavigationNode e, List<NavigationNode> ends, Civilization civ) =>
        e is Warpgate && wg.WasDiscovered(civ) && e.WasDiscovered(civ)
        && (!wg.HasJumpGate() || !e.HasJumpGate() || wg.JumpGateOwner() != e.JumpGateOwner() || ends.Count(m => m == e) > 1);

    private static MpPlanetHoverDto MpPlanetHover(Planet planet, KnownPlanetData? kp, MajorCivilization civ)
    {
        string name = LocalizeOrRaw(kp?.Name ?? planet.Name);
        if (planet.IsAntaranRelic())
            return new MpPlanetHoverDto(LocalizeOrRaw("FE_ANTARAN_RELIC_PLANET_NAME"), false, true, LocalizeOrRaw("FE_ANTARAN_RELIC_PLANET_DESCRIPTION"),
                "", 0, "", "", "", "", "", false, "", new(), planet.biome?.banner ?? "", "", null, "", 0);
        if (planet.IsAsteroidField())
            return new MpPlanetHoverDto(name, true, false, "", "", 0, "", "", "", "", "", false, "", new(), "", "", null, "", 0);

        var size = kp?.Size ?? planet.Size;
        var biome = kp?.Biome ?? planet.biome;
        var mineral = kp?.MineralRichness ?? planet.MineralRichness;
        var gravity = kp?.GravityLevel ?? planet.GetGravityLevel();
        string tolerance = civ.GetRacialPerkValue("perk_gravity_tolerance") as string ?? string.Empty;
        bool gravityBad = civ.race.GetNaturalGravityProductionMultiplier(gravity, tolerance) != 1f;

        var resources = new List<MpHoverResourceDto>();
        var res = kp?.PlanetaryResources ?? planet.planetaryResources;
        if (res.Count > 0)
        {
            // El original muestra solo el último recurso de la lista
            var last = res.Last();
            var runs = MpRich(LocalizeOrRaw(last.Key.description));
            resources.Add(new MpHoverResourceDto(last.Key.icon ?? "", last.Value, MpPlain(runs), LocalizeOrRaw(last.Key.name).ToUpperInvariant(), runs));
        }
        if (planet.HasMoon())
        {
            var runs = MpRich(LocalizeOrRaw("UCP_MOON_TOOLTIP"));
            resources.Add(new MpHoverResourceDto("assets/resources/moon.png", 1, MpPlain(runs), LocalizeOrRaw("UCP_EMPIRE_MANAGEMENT_MOON").ToUpperInvariant(), runs));
        }

        Civilization? owner = kp != null ? (kp.HasColony ? kp.ColonyData.Owner : null) : planet.Colony?.Owner;
        int maxPop = 0;
        try { maxPop = (int)Math.Round(kp != null ? kp.EstimateMaxPopulation() : planet.EstimateMaxPopulation(civ)); } catch { }

        return new MpPlanetHoverDto(name, false, false, "",
            LocalizeOrRaw(size?.name), size?.level ?? 0, LocalizeOrRaw(biome?.name), biome?.classType ?? "",
            LocalizeOrRaw(mineral?.name), mineral?.key ?? "",
            LocalizeOrRaw("FE_GRAVITY_" + gravity), gravityBad, "assets/racial_traits/gravity_" + gravity.ToString().ToLowerInvariant() + ".png",
            resources, biome?.banner ?? "",
            owner?.race?.Name ?? "", owner != null ? RaceColorHex(owner.race) : null, owner?.race?.logo ?? "", maxPop);
    }

    private MpColonyWidgetDto? MpColonyWidget(Planet planet, KnownPlanetData? kp, MajorCivilization civ, bool revealAll)
    {
        var col = planet.Colony;
        bool own = col?.Owner?.ID == civ.ID;
        // La ajena, por lo conocido: si la destruyeron lejos de los sensores, sigue ahí hasta que el jugador lo vea
        var kc = own || revealAll ? null : kp is { HasColony: true } ? kp.ColonyData : null;
        if (kc == null ? col == null || !own && !revealAll : col == null && kc.Owner.ID == civ.ID) return null;

        var owner = kc?.Owner ?? col!.Owner!;
        var structures = kc != null ? kc.Structures.ToList() : col!.structures.ToList();
        var blockader = kc != null ? kc.blockader : col!.blockader;
        bool revolt = kc?.IsInRevolt ?? col!.IsInRevolt;
        bool capital = ColonyStructureType.Contains(structures, "structure_capitol");

        int popEta = 0, prodEta = 0;
        float popProg = 0, popNext = 0, prodProg = 0, prodNext = 0, pollution = 0;
        bool building = false;
        string prodKind = "", prodName = "";
        string? popTooltipTitle = null, prodTooltipTitle = null;
        List<string>? popTooltipLines = null, prodTooltipLines = null;

        static string FmtNum(float v) => v.ToString("0.#", System.Globalization.CultureInfo.InvariantCulture);
        static string FmtSigned(float v) =>
            v >= 0.05f ? "+" + v.ToString("0.#", System.Globalization.CultureInfo.InvariantCulture)
            : v <= -0.05f ? v.ToString("0.#", System.Globalization.CultureInfo.InvariantCulture)
            : "0";
        static string BuildableDisplayName(IBuildable? buildable)
        {
            if (buildable == null) return "";
            if (buildable is ShipMassProductionItem smp)
            {
                return $"{ColaNombre(smp)} ×{smp.GetPackSize()}";
            }
            return LocalizeOrRaw(buildable.GetName());
        }

        if (own)
        {
            popEta = col!.GetPopulationGrowthETA();
            float req = col.GetRequiredLifePoints(), acc = col.GetAccumulatedLifePoints();
            popProg = req > 0 ? acc / req : 0;
            popNext = req > 0 ? (acc + col.TurnFoodDelta) / req : 0;

            // TOOLTIP_COLONY_WIDGET1 (TooltipGenerator.GetTooltipColonyWidgetPopulation) + food & growth progress
            try
            {
                int maxPop = col.MaxPopulation;
                popTooltipTitle = $"POPULATION ({col.Population}/{maxPop})";
                var lines = new List<string>();
                float nonLithoShare = col.GetNonLithovorePopulationShare();
                float lithoGrowth = col.GetLithovorePopulationLifePoints();
                if (nonLithoShare > 0.01f)
                    lines.Add($"Food: {FmtSigned(col.TurnFoodDelta)}/turn");
                if (lithoGrowth > 0.01f)
                    lines.Add($"Lithovore growth: +{FmtNum(lithoGrowth)}/turn");

                if (col.Population >= maxPop)
                {
                    lines.Add("Population at maximum");
                }
                else if (popEta < 0)
                {
                    int turns = -popEta;
                    lines.Add($"Starvation in {turns} {(turns == 1 ? "turn" : "turns")}");
                    if (req > 0.01f)
                        lines.Add($"Food reserve: {FmtNum(Math.Max(0f, acc))} / {FmtNum(req)}");
                }
                else if (popEta > 0)
                {
                    lines.Add($"Next colonist in {popEta} {(popEta == 1 ? "turn" : "turns")}");
                    if (req > 0.01f)
                    {
                        int pct = (int)Math.Round(Math.Clamp(acc / req, 0f, 1f) * 100f);
                        lines.Add($"Growth: {FmtNum(Math.Max(0f, acc))} / {FmtNum(req)} ({pct}%)");
                    }
                }
                else
                {
                    lines.Add("Stagnant");
                }

                float mult = col.GetTotalPopulationGrowthMultiplier();
                if (mult > 0.001f && MathF.Abs(mult - 1f) > 0.01f)
                {
                    int bonusPct = (int)Math.Round((1f / mult - 1f) * 100f);
                    if (bonusPct != 0)
                        lines.Add($"Growth modifier: {(bonusPct > 0 ? "+" : "")}{bonusPct}%");
                }
                if (col.GetPlagueModifier() != 1f)
                    lines.Add("Plague active");
                if (col.inTimeAnomaly())
                    lines.Add("Frozen in time anomaly");

                popTooltipLines = lines;
            }
            catch { }

            building = col.GetQueueLength() > 0;
            if (building)
            {
                prodEta = col.GetCurrentProductionETA();
                prodProg = col.GetProductionProgress();
                prodNext = col.GetNextProductionProgress();
                var curItem = col.GetCurrentProduction();
                var b = curItem?.Buildable ?? col.GetCurrentProductionBuildable();
                prodKind = b switch
                {
                    ColonyStructureType => "structure",
                    ShipMassProductionItem or ShipRaceProductionItem or ShipBlueprint => "ship",
                    ColonyProject => "project",
                    _ => ""
                };
                try { prodName = BuildableDisplayName(b); } catch { }

                // TOOLTIP_COLONY_WIDGET2 (TooltipGenerator.GetTooltipColonyWidgetProduction) + progress & queue
                try
                {
                    prodTooltipTitle = !string.IsNullOrEmpty(prodName) ? prodName.ToUpperInvariant() : "PRODUCTION";
                    var lines = new List<string>();
                    string kindLabel = prodKind switch
                    {
                        "structure" => "Structure",
                        "ship" => "Ship",
                        "project" => "Project",
                        _ => "Production"
                    };
                    bool isBought = curItem?.IsBought == true;
                    lines.Add(isBought ? $"{kindLabel} (Bought)" : kindLabel);

                    float prodPerTurn = col.GetProductionPoints();
                    float prodCost = b != null ? col.GetProductionCost(b) : 0f;
                    if (prodCost > 0.01f)
                    {
                        float done = isBought ? prodCost : Math.Clamp(curItem?.Stockpile ?? (prodProg * prodCost), 0f, prodCost);
                        lines.Add($"Production: {FmtNum(done)} / {FmtNum(prodCost)} (+{FmtNum(prodPerTurn)}/turn)");
                    }
                    else if (prodKind == "project")
                    {
                        lines.Add($"Production: +{FmtNum(prodPerTurn)}/turn (Repeating)");
                    }
                    else
                    {
                        lines.Add($"Production: +{FmtNum(prodPerTurn)}/turn");
                    }

                    if (isBought)
                        lines.Add("Completes next turn");
                    else if (prodEta > 0 && prodEta < 999)
                        lines.Add($"{prodEta} {(prodEta == 1 ? "turn" : "turns")} remaining");
                    else if (prodCost <= 0.01f && prodKind == "project")
                        lines.Add("Continuous project");
                    else
                        lines.Add("Stalled (no production)");

                    var qItems = col.GetProductionQueueItems();
                    int extCount = ReferenceEquals(_colaUniverse, _universe) && _colaExt.TryGetValue(col.ID, out var extList)
                        ? extList.Count
                        : 0;
                    int remainingQueued = Math.Max(0, qItems.Count - 1) + extCount;
                    if (remainingQueued > 0)
                    {
                        string nextName = qItems.Count > 1 ? BuildableDisplayName(qItems[1].Buildable) : "";
                        if (!string.IsNullOrEmpty(nextName))
                            lines.Add(remainingQueued == 1 ? $"Next: {nextName}" : $"Next: {nextName} (+{remainingQueued - 1} more)");
                        else
                            lines.Add($"Queued: {remainingQueued} more");
                    }

                    prodTooltipLines = lines;
                }
                catch { }
            }
            if (planet.IsPollutionOverRelevanceThreshold() && planet.Size != null && planet.Size.pollutionCapacity > 0)
                pollution = planet.Pollution / (float)planet.Size.pollutionCapacity;
        }

        // PlanetColonyInfo.SetupIcons (sin el espía)
        var icons = new List<string>();
        if (civ.lastPlanetDestination != null && civ.lastPlanetDestination == planet) icons.Add("assets/icons/icon_rally.png");
        if (capital) icons.Add("assets/icons/capitol.png");
        if (revolt) icons.Add("assets/icons/revolt.png");
        if (blockader != null) icons.Add("assets/icons/blockade.png");
        if (structures.Any(s => s.CanDefend() && s.shipTemplate != null)) icons.Add("assets/icons/icon_starbase.png");
        if (own && col!.RequiresGravityGenerators()) icons.Add("assets/icons/gravityBad.png");
        if (own && col!.GetPopulationGrowthMultiplierBonusFromEvents() != 0f) icons.Add("assets/icons/populationGrowth.png");
        if (own && popEta < 0) icons.Add("assets/icons/starvation.png");
        if (own && col!.GetPlagueModifier() != 1f) icons.Add("assets/icons/plague_small.png");
        if (own && col!.isCometDestination()) icons.Add("assets/icons/comet_small.png");
        if (own && col!.inTimeAnomaly()) icons.Add("assets/icons/time_anomaly_small.png");
        if (own && col!.isStarSupernova()) icons.Add("assets/icons/supernova_small.png");
        if (structures.Any(s => (s.systemUnique || s.empireUnique) && s.key != "structure_capitol")) icons.Add("assets/icons/icon_system_unique.png");
        if (own && Settlement.CanProvideHyperJump(structures)) icons.Add("assets/icons/jumpgate.png");

        var landmarks = structures.Select(s => (s, defense: s.CanDefend() || s.planetDefense > 0 || s.allowGroundDefense || s.blocksInvasion || s.key == "structure_artemis_system_net"))
            .Where(x => x.defense || x.s.systemUnique || x.s.empireUnique || x.s.generatesJumpConnection || x.s.fleetSupportBonus > 0f)
            .OrderBy(x => x.defense ? 0 : 1).ThenByDescending(x => x.s.cost)
            .Select(x => new MpLandmarkDto(LocalizeOrRaw(x.s.GetName()), x.defense)).ToList();

        return new MpColonyWidgetDto(kc?.ID ?? col!.ID, owner.ID, RaceColorHex(owner.race), LocalizeOrRaw(planet.Name), own, capital,
            blockader != null, kc?.CurrentPopulation ?? col!.Population, popEta, popProg, popNext,
            building, prodEta, prodProg, prodNext, prodKind, prodName, pollution, icons,
            popTooltipTitle, popTooltipLines, prodTooltipTitle, prodTooltipLines, landmarks,
            own && col != null ? ObraExporta(col) : null,
            blockader == null ? null : blockader == civ ? "you" : GnnDesconocida(civ as MajorCivilization, blockader) ? "an unknown empire" : "the " + LocalizeOrRaw(blockader.Name));
    }

    // =========================================================================
    // MARK: - Combates y eventos de galaxia
    // =========================================================================

    /// Un resultado por combate (el último mensaje de cada combatID), ignorando los previos al combate y los que el jugador no ve.
    /// Es el criterio de `battles` y de `combats` (BuildCombatReport).
    private List<MessageOnCombat> MpCombatesVisibles(MajorCivilization civ)
    {
        var list = new List<MessageOnCombat>();
        var byId = new Dictionary<long, MessageOnCombat>();
        var order = new List<long>();
        long anon = -1000;
        foreach (var m in _turnCombats)
        {
            if (m.combatType == MessageCombatType.InvalidatedCombat) continue;
            long key = m.combatID >= 0 ? m.combatID : anon--;
            if (!byId.ContainsKey(key)) order.Add(key);
            if (!byId.TryGetValue(key, out var prev) || !m.isPreCombat || prev.isPreCombat) byId[key] = m;
        }
        foreach (var key in order)
        {
            var m = byId[key];
            bool involved = m.attacker.civilizationID == civ.ID || m.defender.civilizationID == civ.ID;
            if (involved || revealVisibility(m, civ)) list.Add(m);
        }
        return list;

        static bool revealVisibility(MessageOnCombat m, Civilization c)
        {
            try { return m.visibility != null && m.visibility.Get(c.index); } catch { return false; }
        }
    }

    private List<CombatReportDto> MpCombatReports(Universe u, MajorCivilization civ) =>
        MpCombatesVisibles(civ).Select(m => BuildCombatReport(u, m)).ToList();

    private List<MpBattleDto> MpBattles(Universe u, MajorCivilization civ)
    {
        var list = new List<MpBattleDto>();
        foreach (var m in MpCombatesVisibles(civ))
        {
            bool involved = m.attacker.civilizationID == civ.ID || m.defender.civilizationID == civ.ID;
            try
            {
                var b = MpBuildBattle(u, civ, m, involved);
                var propio = (MpBattleDto x) => m.attacker.civilizationID == civ.ID ? x.Attacker : x.Defender;
                // Retirada cumplida: el jugador la pidió, perdió el lugar y le quedaron naves
                list.Add(b with { Retreated = _combatesRetirados.Contains(m) && !b.PlayerWon && propio(b).ShipsLost < propio(b).ShipCount });
            }
            catch (Exception ex) { Console.Error.WriteLine($"[MooServer] battle report failed: {ex.Message}"); }
        }
        return list;
    }

    private static MpBattleDto MpBuildBattle(Universe u, MajorCivilization civ, MessageOnCombat m, bool involved)
    {
        var atkCiv = u.GetObject<Civilization>(m.attacker.civilizationID);
        var defCiv = u.GetObject<Civilization>(m.defender.civilizationID);
        var node = u.GetObject<NavigationNode>(m.targetNavNode);
        var star = node?.GetStar();
        bool playerAtk = m.attacker.civilizationID == civ.ID;
        bool attackerWon = MpAttackerWon(m);
        bool won = involved && (attackerWon == playerAtk);
        // SWFCombatFleet.OnMessage(MessageTacticalBattleEnded): un combate táctico (o simulado entre IA) trae sus bajas aparte
        var events = m.tacticalResolution?.events ?? m.events;
        var damage = new Dictionary<int, (float Health, float Shield)>();
        foreach (var d in m.tacticalResolution?.tacticalProcessedResult?.damage ?? new())
            damage[d.shipID] = (d.health, d.shield);
        bool colony = m.combatType == MessageCombatType.AttackColony && m.attackColonyResult != null;

        string loc = LocalizeOrRaw(node?.Name ?? star?.Name ?? "");
        if (node is Star s0 && s0.IsAntaranPortal()) loc = LocalizeOrRaw(AntaranCivilization.ANTARES_KEY_NAME);

        string title = involved ? LocalizeOrRaw(won ? "FE_YOU_WON" : "FE_YOU_LOST") : "";
        string text = "";
        MpColonyAssaultDto? assault = null;
        if (colony)
        {
            var r = m.attackColonyResult!;
            bool invasion = r.colonyInvaded || (r.troopTransportsUsed > 0 && !r.colonyDestroyed);
            // Una estructura de nodo no tiene población entre lo que defiende
            var built = (r.destroyedStructures ?? new()).LastOrDefault(st => st != null && st.key != ColonyStructureType.WORK_IN_PROGRESS) ?? (node?.GetSettlement() as NodeDevelopment)?.GetBuildedStructure();
            bool development = !m.defender.items.Any(i => i.identifier == "COMBAT_RESULT_POPULATION");
            var fleets = involved && node != null && atkCiv != null ? node.GetOrbitingFleets(atkCiv).Where(f => !f.IsDeleted() && (atkCiv == civ || f.IsVisibleTo(civ))) : [];
            assault = new MpColonyAssaultDto(invasion, r.colonyDestroyed, r.colonyInvaded, r.planetDestroyed,
                r.nuclearBombsUsed, r.biologicalBombsUsed, r.troopTransportsUsed, r.defenderPopulationRemaining,
                (r.destroyedStructures ?? new()).Where(st => st != null && st.key != ColonyStructureType.WORK_IN_PROGRESS).Select(st => LocalizeOrRaw(st.GetName()) is { Length: > 0 } nm ? nm : st.key).ToList(),
                // La que sigue en pie si fallaron todas las bombas; a medio construir, vacío (el motor le pone el ícono del sonar)
                node is Warpgate ? (r.destroyedStructures ?? new()).LastOrDefault(st => st != null && st.key != ColonyStructureType.WORK_IN_PROGRESS)?.icon
                    ?? (node.GetSettlement() as NodeDevelopment)?.GetBuildedStructure()?.icon ?? "" : null,
                development ? built?.GetStructurePrefab(defCiv?.race?.filename ?? "") ?? "" : null, atkCiv != null ? AsShips(fleets, atkCiv) : null, involved && atkCiv != null ? AsTransport(atkCiv) : null, defCiv is PirateCivilization);
            if (involved)
            {
                // SWFCombatColony.OnCombatEnded
                string k = "FE_COMBAT_RESULT_" + (invasion ? "INVADE_" : "BOMBARD_") + (playerAtk ? "PLAYER_ATTACKING_" : "PLAYER_DEFENDING_") + (won ? "WON" : "LOST");
                var rival = playerAtk ? defCiv : atkCiv;
                try { text = string.Format(LocalizeOrRaw(k), civ.Name, rival?.Name ?? "", atkCiv?.Name ?? "", defCiv?.Name ?? ""); }
                catch { text = LocalizeOrRaw(k); }
                text = GnnOcultar(u, civ, text);
                if (defCiv is PirateCivilization) text = r.colonyDestroyed || r.planetDestroyed ? $"The pirate base at {loc} was destroyed." : $"The pirate base at {loc} still stands.";
                // Una colonia propia en revuelta: el texto del juego diría que un imperio se aplasta a sí mismo
                if (atkCiv == defCiv) text = r.colonyDestroyed || r.planetDestroyed ? $"{loc} was destroyed, and the revolt with it." : won ? $"The revolt on {loc} is over." : $"The rebels still hold {loc}.";
            }
        }

        float chances = m.victoryChances < 0 ? -1f : (playerAtk || !involved ? m.victoryChances : 1f - m.victoryChances);
        return new MpBattleDto(m.combatID, colony ? "colony" : "fleet", m.targetNavNode, star?.ID, loc,
            involved, playerAtk, won, attackerWon, m.isStatistical, chances, title, text,
            Ocultar(MpBattleSide(u, m.attacker, events, damage, true, colony)), Ocultar(MpBattleSide(u, m.defender, events, damage, false, colony)) is var def && atkCiv != null && atkCiv == defCiv ? def with { Name = "Rebels" } : def,
            assault, involved ? CbBattleSteps(m) : new List<MpBattleStepDto>());

        // Una batalla ajena solo da para el aviso (nombres, lugar, bajas): sin naves ni pasos, que la app no abre (PostTurnBattleView)
        MpBattleSideDto Ocultar(MpBattleSideDto side)
        {
            if (GnnDesconocida(civ, u.GetObject<Civilization>(side.CivId)))   // GameSession.Gnn.cs
                side = side with { Name = ImperioDesconocido, ColorHex = ColorDesconocido, Logo = LogoDesconocido };
            return involved ? side : side with { Groups = new List<MpBattleGroupDto>(), Items = new List<MpColonyItemDto>() };
        }
    }

    private static bool MpAttackerWon(MessageOnCombat m) =>
        m.tacticalResolution != null ? m.tacticalResolution.winnerCivID == m.attacker.civilizationID : m.attackerWon;

    private static MpBattleSideDto MpBattleSide(Universe u, CombatItemContainer c, List<CombatItem>? events,
        Dictionary<int, (float Health, float Shield)> damage, bool isAttacker, bool colony)
    {
        var civ = u.GetObject<Civilization>(c.civilizationID);
        string folder = ResolveShipAssetFolder(civ?.race);
        events ??= new();
        var mine = events.Where(e => e.isAttacker == isAttacker).ToList();

        var groups = new List<MpBattleGroupDto>();
        var items = new List<MpColonyItemDto>();
        int lostTotal = 0;
        foreach (var g in c.items.GroupBy(i => i.identifier))
        {
            int.TryParse(g.Key, out int bpId);
            var bp = bpId > 0 ? u.GetObject<ShipBlueprint>(bpId) : null;
            if (bp == null)
            {
                // Combate contra colonia: población, escudo, marines, blindados, bombas…
                int qty = g.Sum(i => i.quantity);
                var hits = mine.Where(e => e.identifier == g.Key).ToList();
                if (g.Key == "COMBAT_RESULT_SHIELD")
                {
                    // ColonyAttackResult: cada impacto al escudo solo baja su fracción; se pierde cuando llega a cero
                    float shield = hits.Count > 0 ? hits[^1].health : g.First().health;
                    items.Add(new MpColonyItemDto(g.Key, LocalizeOrRaw(c.GetExtraInfo("SHIELD_NAME") ?? "").ToUpperInvariant(), "assets/combat/" + g.Key + ".png", qty,
                        hits.Count > 0 && shield <= 0f ? qty : 0, shield));
                    continue;
                }
                int lost = hits.Sum(e => Math.Max(1, e.quantity));
                items.Add(new MpColonyItemDto(g.Key, LocalizeOrRaw(g.Key).ToUpperInvariant(), "assets/combat/" + g.Key + ".png", qty, Math.Min(lost, qty), null));
                continue;
            }
            // Daño por nave: último evento con su uniqueID; los informes estadísticos sin ID restan naves del grupo
            var ships = new List<MpBattleShipDto>();
            int anonymousLosses = mine.Where(e => e.identifier == g.Key && e.uniqueID < 0).Sum(e => Math.Max(1, e.quantity));
            foreach (var item in g)
            {
                for (int q = 0; q < Math.Max(1, item.quantity); q++)
                {
                    float end = item.health;
                    float shield = bp.shield != null ? 1f : 0f;
                    var last = item.uniqueID >= 0 ? mine.LastOrDefault(e => e.uniqueID == item.uniqueID) : null;
                    if (last != null) end = last.health;
                    bool dead = end <= 0f && last != null;
                    if (!dead && item.uniqueID >= 0 && damage.TryGetValue(item.uniqueID, out var dmg))
                    {
                        end = dmg.Health;
                        shield = dmg.Shield;
                        dead = end <= 0f;
                    }
                    if (!dead && anonymousLosses > 0) { dead = true; end = 0f; anonymousLosses--; }
                    if (dead) { lostTotal++; shield = 0f; }
                    ships.Add(new MpBattleShipDto(item.uniqueID, item.health, Math.Max(0f, end), dead, bp.shield != null, Math.Clamp(shield, 0f, 1f)));
                }
            }
            groups.Add(new MpBattleGroupDto(bpId, LocalizeOrRaw(bp.GetName()), bp.hull?.flagType ?? "", bp.GetIcon(folder, "holographic") ?? "", ships,
                bp.weapons.Select(w => w.module?.weaponType).Where(w => !string.IsNullOrEmpty(w?.className)).Select(w => $"{w!.key.Replace("weapontype_", "")}:{w.className}").Distinct().ToList()));
        }

        int count = c.items.Where(i => int.TryParse(i.identifier, out _)).Sum(i => Math.Max(1, i.quantity));
        string label = colony && groups.Count == 0 ? "" : StringEnrichmentSafe(count <= 1 ? "FE_COMBAT_FLEET" : "FE_COMBAT_FLEETS", count);
        return new MpBattleSideDto(c.civilizationID, civ?.race?.Name ?? civ?.Name ?? "", civ != null ? RaceColorHex(civ.race) : "#8899AA",
            civ?.race?.logo ?? "", label, count, lostTotal, c.militaryPower, groups, items);
    }

    private static string StringEnrichmentSafe(string key, int n)
    {
        try { return StringEnrichment.Format(LocalizeOrRaw(key), n); } catch { return $"{n}"; }
    }

    /// VisualActionsSequencer.AIAdvancedCameraFocusCheck: ícono en el mapa para combates ajenos visibles y colonizaciones ajenas.
    private List<MpGalaxyEventDto> MpGalaxyEvents(Universe u, MajorCivilization civ, List<MpBattleDto> battles)
    {
        var list = new List<MpGalaxyEventDto>();
        string Color(Civilization c) => GnnDesconocida(civ, c) ? ColorDesconocido : RaceColorHex(c.race);
        foreach (var m in _turnCombats)
        {
            if (m.isPreCombat || m.combatType == MessageCombatType.InvalidatedCombat) continue;
            var atk = u.GetObject<Civilization>(m.attacker.civilizationID);
            var def = u.GetObject<Civilization>(m.defender.civilizationID);
            if (atk == null || def == null || atk.ID == civ.ID || def.ID == civ.ID) continue;
            bool visible;
            try { visible = m.visibility != null && m.visibility.Get(civ.index); } catch { visible = false; }
            if (!visible || atk is not MajorCivilization) continue;
            if (!(def is MajorCivilization || def is IndependentCivilization || def is OrionCivilization || def is MonsterCivilization)) continue;
            var r = m.attackColonyResult;
            string type = m.combatType == MessageCombatType.AttackFleet ? "Fleet"
                : (r != null && r.troopTransportsUsed > 0 && !r.colonyDestroyed) ? "Invasion"
                : (r != null && r.biologicalBombsUsed > 0) ? "BiologicalBombardment" : "NuclearBombardment";
            bool success = MpAttackerWon(m) || (r != null && (r.colonyDestroyed || r.colonyInvaded));
            var node = u.GetObject<NavigationNode>(m.targetNavNode);
            list.Add(new MpGalaxyEventDto(type, m.targetNavNode, node?.GetStar()?.ID, Color(atk), Color(def), success));
        }
        foreach (var c in _turnColonizations)
        {
            if (c.owner == null || c.owner.ID == civ.ID || c.PlanetChanged == null) continue;
            bool visible;
            try { visible = c.IsVisibleBy(civ); } catch { visible = false; }
            if (!visible) continue;
            list.Add(new MpGalaxyEventDto("Colonization", c.PlanetChanged.ID, c.PlanetChanged.GetStar()?.ID, Color(c.owner), "", true));
        }
        return list;
    }

    // =========================================================================
    // MARK: - Investigación terminada
    // =========================================================================

    /// SWFResearchComplete.TechShowingChanged (y SWFResearchSelectBranch si falta elegir rama) para la notificación pedida
    /// o la más reciente.
    private MpResearchCompletedDto? MpResearchCompleted(int notificationId)
    {
        var civ = RequireLocalCiv();
        var notifs = (civ.notifications ?? new()).OfType<NotificationResearchCompleted>().ToList();
        var n = notificationId > 0 ? notifs.FirstOrDefault(x => x.id == notificationId) : null;
        if (notificationId <= 0)
        {
            // Sin id (barra NEXT TURN): primero la tecnología que espera elegir rama, aunque su aviso ya esté oculto
            var cur = civ.research.CurrentResearch;
            if (cur != null && cur.IsBranchedNode() && civ.research.GetSelectedBranch(cur) == -1)
                n = notifs.LastOrDefault(x => x.tierName == cur.key);
            n ??= notifs.LastOrDefault(x => x.show);
        }
        if (n == null) return null;
        var tech = SerializedData<Technology>.Get(n.tierName);
        if (tech == null) return null;
        var rc = civ.research;
        // Tras SWFResearchSelectBranch la notificación sigue con branch -1: la rama efectiva es la elegida
        int branch = n.branch >= 0 ? n.branch : rc.GetSelectedBranch(tech);

        var appKeys = n.techAppKeys != null && n.techAppKeys.Count > 0
            ? n.techAppKeys
            : tech.GetUnlocks(civ, branch, rc.completedResearch.Contains(tech), baseUnlocksLast: true).Select(a => a.key).ToList();
        bool forceUpgrade = false;
        var apps = new List<MpResearchAppDto>();
        foreach (var key in appKeys)
        {
            var app = SerializedData<TechApplication>.Get(key);
            if (app == null) continue;
            if (app.ShouldForceAutoUpgrade()) forceUpgrade = true;
            apps.Add(MpResearchApp(app, civ));
        }
        bool upgrades = forceUpgrade && civ.knownBlueprints.Any(sb => !sb.isObsolete && sb.isPreview && (sb.isUpgraded || (sb.sugestedUpgrade != null && sb.sugestedUpgrade.upgraded)));

        // StageResearchView: rama sin elegir en un nodo ramificado → pantalla de selección de rama
        var branches = new List<MpResearchBranchDto>();
        int selected = rc.GetSelectedBranch(tech);
        bool obtenida = HallEsPropio(n) || n.GetNewTechOrigin() != ResearchComponent.NewTechOrigin.NORMAL;   // ya trae su aplicación: nada que elegir
        bool needsBranch = !obtenida && tech.IsBranchedNode() && selected == -1 && rc.GetAvailableBranches(tech).Count > 1;
        if (needsBranch)
        {
            foreach (int bi in rc.GetAvailableBranches(tech))
            {
                var first = tech.branches[bi].unlocks.FirstOrDefault();
                if (first != null) branches.Add(new MpResearchBranchDto(bi, MpResearchApp(first, civ)));
            }
        }

        var (tKey, sKey) = n.GetNewTechOrigin() switch
        {
            ResearchComponent.NewTechOrigin.DIPLOMACY => ("FE_DISCOVERY_TITLE_TRADE", "FE_DISCOVERY_DESCRIPTION_TRADE"),
            ResearchComponent.NewTechOrigin.ANOMALY => ("FE_DISCOVERY_TITLE_ANOMALY", "FE_DISCOVERY_DESCRIPTION_ANOMALY"),
            ResearchComponent.NewTechOrigin.ORION => ("FE_DISCOVERY_TITLE_ORION", "FE_DISCOVERY_DESCRIPTION_ORION"),
            ResearchComponent.NewTechOrigin.STOLEN => ("FE_DISCOVERY_TITLE_ESPIONAGE", "FE_DISCOVERY_DESCRIPTION_ESPIONAGE"),
            ResearchComponent.NewTechOrigin.SALVAGE => ("FE_DISCOVERY_TITLE_SALVAGE", "FE_DISCOVERY_DESCRIPTION_SALVAGE"),
            _ => ("FE_RESEARCH_COMPLETE_EXCLAMATION", "FE_RESEARCH_COMPLETE_SUBTITLE")
        };
        string subtitle = LocalizeOrRaw(sKey);
        // Una captura o un líder: el título del aviso lo cuenta (GameSession.Hallazgos.cs)
        if (n.GetNewTechOrigin() is ResearchComponent.NewTechOrigin.SALVAGE or ResearchComponent.NewTechOrigin.ANOMALY && n.title != LocalizeOrRaw("NOTIFICATION_RESEARCH_COMPLETED_TITLE"))
            subtitle = n.title;
        // Robada, capturada o comprada: se nombra la aplicación obtenida, como en su fila (NovDestino)
        string techName = obtenida && apps.Count == 1 && n.GetNewTechOrigin() != ResearchComponent.NewTechOrigin.NORMAL ? apps[0].Name : LocalizeOrRaw(tech.Name);
        string branchTitle = "";
        try { branchTitle = Localization.Format("FE_TECHNOLOGY_COMPLETED", techName); } catch { }

        return new MpResearchCompletedDto(n.id, tech.key, techName, LocalizeOrRaw(tKey), subtitle, branch,
            needsBranch, branchTitle, apps, branches, upgrades, rc.CurrentResearch != null, n.GetNewTechOrigin().ToString().ToLowerInvariant(), obtenida);
    }

    /// Efectos (o costos) reales de una aplicación, como los lista SWFResearchComplete. Solo lee los datos del juego.
    private static List<List<MpRunDto>> MpEfectos(TechApplication app, bool positivos)
    {
        try { return (app.GetStats(positivos) ?? new()).Where(s => !string.IsNullOrWhiteSpace(s)).Select(s => MpRich(LocalizeOrRaw(s))).ToList(); }
        catch { return new(); }
    }

    private static MpResearchAppDto MpResearchApp(TechApplication app, Civilization civ)
    {
        string name = "", desc = "", detail = "";
        try { name = LocalizeOrRaw(app.GetName()); } catch { }
        try { desc = LocalizeOrRaw(F3TechAppDescription(app, civ)); } catch { }
        try { detail = app.GetDescriptionIcon(civ.race?.filename) ?? ""; } catch { }
        var descRuns = MpRich(desc);
        var pos = MpEfectos(app, true);
        var neg = MpEfectos(app, false);
        return new MpResearchAppDto(app.key, name, app.icon ?? "", detail, app.hologram ?? "", MpPlain(descRuns),
            pos.Select(MpPlain).ToList(), neg.Select(MpPlain).ToList(), descRuns, pos, neg);
    }

    // =========================================================================
    // MARK: - Diplomacia: «What do you want for this?»
    // =========================================================================

    private MpFeedbackResult MpRequestFeedback(int targetCivId, JsonElement? p)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var targetCiv = u.GetCivilizationByID(targetCivId) as MajorCivilization
            ?? throw new ArgumentException($"Major civilization {targetCivId} not found.");
        var rel = localCiv.GetRelationshipWith(targetCiv)
            ?? throw new InvalidOperationException("No relationship with target civilization.");
        var invRel = rel.GetInverseRelationship();

        var deal = F3BuildDeal(localCiv, targetCiv, rel, invRel, p, requireItems: false);

        // StageAudienceView.OnRequestFeedbackButton → SendP2P: la IA (servidor) responde con ActionFeedbackResponse
        DrainNetworkPackets();
        var action = new ActionRequestFeedback(invRel, deal.GetOffer(), deal.GetDemand(), localCiv.ID, targetCiv.ID)
        {
            broadcast = false,
            immediate = false,
            senderPlayerID = _localPlayerId
        };
        server.RunAndBroadcast(action);
        // RunAndBroadcast ya ejecuta la acción (broadcast=false solo evita reenviarla): no se repite.
        // Solo cuenta la respuesta de esta audiencia (emisor y receptor del trato = las dos civilizaciones).
        var resp = DrainNetworkPackets().OfType<ActionFeedbackResponse>().LastOrDefault(r =>
            (r.dealSenderID == localCiv.ID && r.dealReceiverID == targetCiv.ID) || (r.dealSenderID == targetCiv.ID && r.dealReceiverID == localCiv.ID));

        bool accepted = resp?.response ?? false;
        bool updated = resp?.dealUpdated ?? false;
        var offers = new List<MpDealItemDto>();
        var demands = new List<MpDealItemDto>();
        if (resp != null)
        {
            offers.AddRange(resp.offer.Select(i => MpDealItem("offer", i)));
            demands.AddRange(resp.demand.Select(i => MpDealItem("demand", i)));
        }
        else
        {
            offers.AddRange(deal.GetOffer().Select(i => MpDealItem("offer", i)));
            demands.AddRange(deal.GetDemand().Select(i => MpDealItem("demand", i)));
        }

        // Sin respuesta no hay rechazo que mostrar: se devuelve la propuesta intacta y el diálogo actual
        if (resp == null)
            return new MpFeedbackResult(false, false, false, offers, demands, "", F3GetAudienceState(targetCiv.ID));

        // MessageAudienceFrontend.CreateAudienceEventDataFromDealAction
        var evKey = accepted || updated ? AudienceEvent.EventKey.AUDIENCE_MAKE_OFFER : AudienceEvent.EventKey.AUDIENCE_NO_OFFER;
        string ctx = updated ? "UPDATE" : accepted ? "FINE" : "DEFAULT";
        string reply = F3GenerateAudienceDialog(targetCiv, localCiv, evKey, invRel.GetDiplomaticTone().ToString(), ctx);
        // El motor contesta si agregaría algo, no si aceptaría: Accepted es el veredicto del trato tal como lo armó el jugador
        bool aceptaria = deal.GetOffer().Any() ? accepted && !updated : DmAceptariaDemanda(targetCiv, localCiv, deal.GetDemand().ToList());
        return new MpFeedbackResult(true, aceptaria, updated, offers, demands, reply, F3GetAudienceState(targetCiv.ID, reply));
    }

    private static MpDealItemDto MpDealItem(string side, DealItem item)
    {
        int param = -1;
        try { param = item.GetParameter(); } catch { }
        string label = F3DealItemDisplayName(item);
        return new MpDealItemDto(side, F3DealItemTypeKey(item), param, label);
    }

    // =========================================================================
    // MARK: - Texto enriquecido
    // =========================================================================

    private static readonly System.Text.RegularExpressions.Regex MpHtmlToken = new(
        @"<img[^>]*src='([^']*)'[^>]*>|<font[^>]*color='(#[0-9A-Fa-f]{3,8})'[^>]*>|</font>|<br\s*/?>|<[^>]+>|[^<]+",
        System.Text.RegularExpressions.RegexOptions.Compiled | System.Text.RegularExpressions.RegexOptions.IgnoreCase);

    private static readonly System.Text.RegularExpressions.Regex MpTechLink = new(
        @"%TechLink([A-Za-z0-9_]+)%TechLink",
        System.Text.RegularExpressions.RegexOptions.Compiled | System.Text.RegularExpressions.RegexOptions.IgnoreCase);

    /// StringEnrichment.Parse (%production → ícono + texto coloreado) y luego el HTML de Flash a tramos.
    internal static List<MpRunDto> MpRich(string? text)
    {
        var runs = new List<MpRunDto>();
        if (string.IsNullOrEmpty(text)) return runs;
        string html = text;
        if (html.Contains("%TechLink", StringComparison.OrdinalIgnoreCase))
        {
            html = MpTechLink.Replace(html, m =>
            {
                string key = m.Groups[1].Value;
                if (SerializedData<TechApplication>.Has(key))
                    return LocalizeOrRaw(SerializedData<TechApplication>.Get(key).GetName());
                if (SerializedData<Technology>.Has(key))
                    return LocalizeOrRaw(SerializedData<Technology>.Get(key).Name);
                return LocalizeOrRaw(key);
            });
        }
        if (html.Contains('%'))
        {
            try { html = StringEnrichment.Get().Parse(html); } catch { }
        }
        var colors = new Stack<string>();
        foreach (System.Text.RegularExpressions.Match m in MpHtmlToken.Matches(html))
        {
            string t = m.Value;
            if (m.Groups[1].Success)
            {
                string src = m.Groups[1].Value.Replace("img://", "");
                int i = src.IndexOf("/StreamingAssets/", StringComparison.Ordinal);
                if (i >= 0) src = src.Substring(i + "/StreamingAssets/".Length);
                runs.Add(new MpRunDto("", null, src));
            }
            else if (m.Groups[2].Success) colors.Push(m.Groups[2].Value.ToUpperInvariant());
            else if (t.Equals("</font>", StringComparison.OrdinalIgnoreCase)) { if (colors.Count > 0) colors.Pop(); }
            else if (t.StartsWith("<br", StringComparison.OrdinalIgnoreCase)) runs.Add(new MpRunDto("\n"));
            else if (t.StartsWith("<")) { }
            else
            {
                string plain = System.Net.WebUtility.HtmlDecode(t).Replace('\u00a0', ' ');
                string? c = colors.Count > 0 ? colors.Peek() : null;
                if (runs.Count > 0 && runs[^1].Icon == null && runs[^1].Color == c) runs[^1] = runs[^1] with { Text = runs[^1].Text + plain };
                else runs.Add(new MpRunDto(plain, c));
            }
        }
        return runs;
    }

    /// Sin los íconos, que dejaban un hueco: «reduces  Credits», «(- Production)».
    internal static string MpPlain(List<MpRunDto> runs) =>
        System.Text.RegularExpressions.Regex.Replace(string.Concat(runs.Select(r => r.Text)), @"(?<=\S) {2,}(?=\S)", " ").Replace("(- ", "(\u2212").Trim();
}
