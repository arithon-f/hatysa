using System.Text.Json;
using AI;
using Backend.Civilizations;
using Backend.Core;
using Backend.Diplomacy;
using Backend.Espionage;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Research;
using Backend.Settlements;

namespace MooServer;

// Métodos JSON-RPC de la Fase 3 (Empire Management, Research / Tech Tree, Diplomacy & Audience).
// Todos los DTOs y helpers en este archivo usan el prefijo F3.
public sealed partial class GameSession
{
    private partial bool TryDispatchFase3(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            // --- Empire Management ---
            case "empire_get_overview":
                result = F3GetEmpireOverview();
                return true;
            case "empire_set_tax":
                result = F3SetTaxLevel(Program.GetRequiredInt(p, "taxLevel"));
                return true;
            case "empire_set_empire_focus":
                result = F3SetEmpireFocus(F3RequireFocus(p));
                return true;
            case "empire_set_colony_focus":
                result = F3SetColonyFocus(Program.GetRequiredInt(p, "colonyId"), F3RequireFocus(p));
                return true;
            case "empire_set_colony_build_template":
                result = F3SetColonyBuildTemplate(Program.GetRequiredInt(p, "colonyId"), F3RequireBuildKey(p));
                return true;
            case "empire_set_all_build_templates":
                result = AdaTodasLasColonias(F3RequireBuildKey(p));   // GameSession.Adaptive.cs
                return true;
            case "empire_set_colony_autobuild":
                result = F3SetColonyAutobuild(Program.GetRequiredInt(p, "colonyId"), Program.GetBool(p, "enabled", false));
                return true;
            case "empire_set_colony_auto_cleanup":
                result = F3SetColonyAutoCleanup(Program.GetRequiredInt(p, "colonyId"), Program.GetBool(p, "enabled", false));
                return true;
            case "empire_toggle_colony_flag":
                result = F3ToggleColonyFlag(Program.GetRequiredInt(p, "colonyId"), Program.GetBool(p, "flagged", false));
                return true;
            case "empire_buy_production":
                result = F3EmpireBuyProduction(Program.GetRequiredInt(p, "colonyId"));
                return true;
            case "empire_troop_plan":
                result = TransPlan();   // GameSession.Transportes.cs
                return true;
            case "empire_build_transports":
                result = TransConstruir(Program.GetRequiredInt(p, "blueprintId"), Program.GetBool(p, "tradingOnly", false));
                return true;

            // --- Research & Tech Tree ---
            case "research_get_overview":
                _invApps.Clear();
                result = F3GetResearchOverview();
                return true;
            case "research_select":
                result = InvInvestigar(Program.GetString(p, "technologyKey") ?? throw new ArgumentException("technologyKey required"));
                return true;

            // --- Diplomacy & Audience ---
            case "diplomacy_get_overview":
                result = F3GetDiplomacyOverview();
                return true;
            case "diplomacy_get_audience":
                result = F3GetAudienceState(Program.GetRequiredInt(p, "targetCivId"));
                return true;
            case "diplomacy_declare_war":
                result = F3DeclareWar(Program.GetRequiredInt(p, "targetCivId"));
                return true;
            case "diplomacy_propose_deal":
                result = F3ProposeDeal(Program.GetRequiredInt(p, "targetCivId"), p);
                return true;
            case "diplomacy_send_declaration":
                result = F3SendDeclaration(
                    Program.GetRequiredInt(p, "targetCivId"),
                    Program.GetString(p, "declarationKey") ?? throw new ArgumentException("declarationKey required"));
                return true;
            case "diplomacy_break_treaty":
                result = F3BreakTreaty(
                    Program.GetRequiredInt(p, "targetCivId"),
                    Program.GetRequiredInt(p, "dealId"),
                    Program.GetString(p, "typeKey") ?? throw new ArgumentException("typeKey required"));
                return true;

            default:
                result = null;
                return false;
        }
    }

    // =========================================================================
    // MARK: - EMPIRE MANAGEMENT
    // =========================================================================

    private F3EmpireOverview F3GetEmpireOverview()
    {
        var u = RequireUniverse();
        var civ = RequireLocalCiv();

        string folder = ResolveRaceAssetFolder(civ.race);
        string shipFolder = ResolveShipAssetFolder(civ.race);
        string capitalName = civ.capitalColony != null
            ? LocalizeOrRaw(civ.capitalColony.ColonizedPlanet.Name)
            : (civ.homePlanet != null ? LocalizeOrRaw(civ.homePlanet.Name) : "None");

        int totalPop = civ.colonies.Sum(c => c.Population);
        int totalStrikers = civ.colonies.Sum(c => c.Strikers);
        float netIncome = civ.CalculateTotalIncome() + civ.CalculateTotalUpkeep();
        float researchOutput = civ.CalculateResearchPoints() + F3GetResearchTreatyIncome(civ);

        Technology? curTech = civ.HasActiveResearch ? civ.research?.CurrentResearch : null;
        string? curTechKey = curTech?.key;
        string? curTechName = curTech != null ? LocalizeOrRaw(civ.research!.GetCurrentResearchName()) : null;
        string? curTechIcon = curTech?.icon;
        int curTechEta = curTech != null ? civ.GetTechResearchETA(curTech) : 0;
        float curTechProg = curTech != null ? civ.GetTechCurrentProgress(curTech) : 0f;
        float curTechProj = curTech != null ? civ.GetTechProjectedProgress(curTech) : 0f;

        string bcSuffix = LocalizeOrRaw("FE_BC_PER_CITIZEN");
        if (string.IsNullOrWhiteSpace(bcSuffix) || bcSuffix == "FE_BC_PER_CITIZEN")
            bcSuffix = "BC PER POP. UNIT";

        var taxOptions = new List<F3Option>();
        for (int i = 0; i < 6; i++)
            taxOptions.Add(new F3Option(i, $"{i} {bcSuffix}"));

        var focusOptions = new List<F3Option>
        {
            new((int)Colony.FocusType.Balanced, F3CleanFocusLabel("FE_BALANCED", "Balanced")),
            new((int)Colony.FocusType.Food, F3CleanFocusLabel("FE_FOOD", "Food")),
            new((int)Colony.FocusType.Research, F3CleanFocusLabel("FE_RESEARCH", "Research")),
            new((int)Colony.FocusType.Production, F3CleanFocusLabel("FE_PRODUCTION", "Production")),
            new((int)Colony.FocusType.CleanProduction, F3CleanFocusLabel("FE_CLEAN_PRODUCTION", "Clean Production")),
            new((int)Colony.FocusType.ProductionEarly, F3CleanFocusLabel("FE_GROWTH", "Growth")),
            new((int)Colony.FocusType.Manual, F3CleanFocusLabel("FE_MANUAL", "Manual"))
        };

        var buildQueues = SerializedData<AutoBuildQueue>.ToArray();
        var autobuildTemplates = new List<F3Option>();
        for (int i = 0; i < buildQueues.Length; i++)
            autobuildTemplates.Add(new F3Option(i, LocalizeOrRaw(buildQueues[i].name)));

        var flaggedSet = civ.flaggedColonies?.Select(c => c.ID).ToHashSet() ?? new HashSet<int>();
        string workerIcon = $"assets/planet/worker/{ResolveVoiceAssetFolder(civ.race)}/1_off.png";

        var colonyRows = new List<F3EmpireColonyRow>();
        foreach (var col in civ.Colonies.OrderBy(c => c.TurnOfFoundation))
        {
            var planet = col.ColonizedPlanet;
            string biomeClass = LocalizeOrRaw(planet.Biome?.classType ?? "");
            string biomeName = LocalizeOrRaw(planet.Biome?.name ?? "");
            string biomeDisplay = string.IsNullOrEmpty(biomeClass) ? biomeName : $"{biomeClass} - {biomeName}";

            var specials = new List<string>();
            if (planet.planetaryResources != null)
            {
                foreach (var res in planet.planetaryResources.Keys)
                    specials.Add(LocalizeOrRaw(res.name));
            }
            if (planet.HasMoon())
            {
                string moonLbl = LocalizeOrRaw("UCP_EMPIRE_MANAGEMENT_MOON");
                specials.Add(moonLbl == "UCP_EMPIRE_MANAGEMENT_MOON" ? "Moon" : moonLbl);
            }

            float colNetCreditsF = (col.GetCreditOutput() - col.GetUpkeepValue()) * (1f - (col.IsBlockaded ? Colony.BLOCKADE_INCOME_HIT : 0f));
            int colNetCredits = (int)colNetCreditsF;
            int secPct = (int)MathF.Round(col.GetSecurityRating() * 100f);
            int moralePct = (int)MathF.Round(col.Morale * 100f);
            int polCap = Math.Max(1, planet.Size?.pollutionCapacity ?? 100);
            int polPct = (int)MathF.Floor((float)planet.Pollution / polCap * 100f);

            var curBuildable = col.GetCurrentProductionBuildable();
            var qItems = col.GetProductionQueueItems();
            var queuedThumbs = new List<F3EmpireQueueThumb>();
            for (int qi = 1; qi < qItems.Count; qi++)
            {
                var qb = qItems[qi].Buildable;
                if (qb == null) continue;
                queuedThumbs.Add(new F3EmpireQueueThumb(
                    Index: qi,
                    Name: F3BuildName(qb),
                    Icon: qb.GetIcon(shipFolder, "holographic") ?? string.Empty
                ));
            }

            int eta = col.GetCurrentProductionETA();
            bool canBuy = col.ProductionQueue.Length > 0 && col.CanBuy();
            bool isBought = col.GetCurrentProduction() != null && col.GetCurrentProduction().IsBought;
            float buyPrice = col.ProductionQueue.Length > 0 ? col.GetBuyingPrice(col.ProductionQueue[0].Buildable) : 0f;

            var warnings = new List<F3EmpireWarning>();
            if (col.RequiresGravityGenerators())
                warnings.Add(new F3EmpireWarning("assets/icons/gravity.png", "Gravity penalty"));
            if (col.blockader != null)
                warnings.Add(new F3EmpireWarning("assets/icons/blockaded.png", "Blockaded"));
            if (planet.IsPollutionOverRelevanceThreshold())
                warnings.Add(new F3EmpireWarning("assets/icons/pollution.png", "Pollution penalty"));
            if (col.GetPlagueModifier() != 1f)
                warnings.Add(new F3EmpireWarning("assets/icons/plague.png", "Plague"));
            if (col.IsAssimilatingCitizens())
                warnings.Add(new F3EmpireWarning("assets/icons/assimilation.png", "Assimilating"));
            if (col.IsInRevolt)
                warnings.Add(new F3EmpireWarning("assets/icons/revolt.png", "Revolt"));
            if (col.HasEffect(MissionEffect.SabotateResearch))
                warnings.Add(new F3EmpireWarning("assets/icons/icon_hacking.png", "Research sabotaged"));
            if (col.HasEffect(MissionEffect.SabotageFoodSurplus))
                warnings.Add(new F3EmpireWarning("assets/icons/icon_famine.png", "Food sabotaged"));
            if (col.HasEffect(MissionEffect.SabotageProduction))
                warnings.Add(new F3EmpireWarning("assets/icons/icon_strike.png", "Production sabotaged"));

            int polEta = col.GetPollutionETAToDowngradeBiome();
            var (threatCount, threatMinEta) = F3VisibleThreat(u, civ, planet);

            string focusLabel = focusOptions.FirstOrDefault(f => f.Id == (int)col.Focus)?.Label ?? col.Focus.ToString();
            string templateLabel = (col.buildKey >= 0 && col.buildKey < autobuildTemplates.Count)
                ? autobuildTemplates[col.buildKey].Label
                : "Default";

            colonyRows.Add(new F3EmpireColonyRow(
                ColonyId: col.ID,
                PlanetId: planet.ID,
                StarId: planet.homeStar.ID,
                Name: LocalizeOrRaw(planet.Name),
                BiomeKey: planet.Biome?.key ?? "unknown",
                BiomeIcon: planet.Biome?.icon ?? string.Empty,
                SizeName: LocalizeOrRaw(planet.Size?.name ?? ""),
                BiomeDisplay: biomeDisplay,
                RichnessName: LocalizeOrRaw(planet.MineralRichness?.name ?? ""),
                GravityName: planet.GetGravityLevel().ToString(),
                SpecialsText: string.Join(", ", specials),
                IsCapital: civ.capitalColony?.ID == col.ID,
                Population: col.Population,
                MaxPopulation: col.MaxPopulation,
                Strikers: col.Strikers,
                NetCredits: colNetCredits,
                MarinesCount: (int)MathF.Floor(col.MarinesCount),
                MarinesCapacity: (int)MathF.Floor(col.GetMarinesCapacity()),
                SecurityPercent: secPct,
                MoralePercent: moralePct,
                PollutionPercent: polPct,
                NetFood: (int)col.GetNetFoodPoints(),
                ResearchOutput: (int)col.GetResearchPoints(),
                ProductionOutput: (int)col.GetProductionPoints(),
                FocusId: (int)col.Focus,
                FocusLabel: focusLabel,
                BuildKey: col.buildKey,
                BuildTemplateName: templateLabel,
                Autobuild: col.Autobuild,
                IsFlagged: flaggedSet.Contains(col.ID),
                IsBlockaded: col.IsBlockaded,
                CurrentBuildName: curBuildable != null ? F3BuildName(curBuildable) : string.Empty,
                CurrentBuildIcon: curBuildable?.GetIcon(shipFolder, "holographic") ?? string.Empty,
                CurrentBuildEta: eta <= 0 ? "-" : eta.ToString(),
                CanBuyCurrent: canBuy,
                IsCurrentBought: isBought,
                BuyoutCost: (int)MathF.Ceiling(buyPrice),
                IsCurrentProject: curBuildable is ColonyProject,
                QueuedItems: queuedThumbs,
                Warnings: warnings,
                AutoCleanupActive: col.isAutoCleanup,
                PollutionDowngradeEta: polEta < 0 ? 0 : Math.Max(1, polEta),   // -1 = no acumula; 0 = ya en el tope → 1 turno
                PopGrowthEta: col.GetPopulationGrowthETA(),
                CurrentProdEta: Math.Max(0, eta),
                IsIdle: col.CurrentProductionItem == null,
                IsInRevolt: col.IsInRevolt,
                HostileThreatCount: threatCount,
                HostileThreatMinEta: threatMinEta
            ));
        }

        return new F3EmpireOverview(
            CivId: civ.ID,
            Name: LocalizeOrRaw(civ.Name),
            RaceKey: civ.race.key,
            RaceAssetFolder: folder,
            RaceLogoPath: civ.race.logo ?? string.Empty,
            ColorHex: RaceColorHex(civ.race),
            CapitalName: capitalName,
            Population: totalPop,
            Strikers: totalStrikers,
            WorkerIconPath: workerIcon,
            ColoniesCount: civ.Colonies.Count,
            Credits: (int)civ.billionCredits,
            NetIncome: (int)netIncome,
            TaxLevelIndex: (int)civ.taxation,
            TaxOptions: taxOptions,
            ResearchOutput: (int)MathF.Floor(researchOutput),
            CurrentResearchKey: curTechKey,
            CurrentResearchName: curTechName,
            CurrentResearchIcon: curTechIcon,
            CurrentResearchEta: curTechEta,
            CurrentResearchProgress: Math.Clamp(curTechProg, 0f, 1f),
            CurrentResearchProjected: Math.Clamp(curTechProj, 0f, 1f),
            EmpireFocusId: (int)civ.empireFocus,
            FocusOptions: focusOptions,
            AutobuildTemplates: autobuildTemplates,
            Colonies: colonyRows,
            IsStockExchangeActive: u.isISEActive
        );
    }

    /// «Titan II ×3», como en la cola de Colony; el motor escribe «Titan II x3».
    private static string F3BuildName(IBuildable b) => ColaNombre(b) + (ColaCantidadDe(b) is > 1 and var n ? $" ×{n}" : "");

    // Un valor fuera de la lista se guardaría en la colonia: el enfoque impide guardar la partida y la plantilla negativa revienta el fin de turno
    private static int F3RequireFocus(JsonElement? p)
    {
        int focus = Program.GetRequiredInt(p, "focus");
        if (!Enum.IsDefined((Colony.FocusType)focus) || (Colony.FocusType)focus == Colony.FocusType.Count) throw new ArgumentException($"Unknown focus: {focus}");
        return focus;
    }

    private static int F3RequireBuildKey(JsonElement? p)
    {
        int key = Program.GetRequiredInt(p, "buildKey");
        SerializedData<AutoBuildQueue>.ToArray(out var queues);
        if (key < 0 || key >= queues.Length) throw new ArgumentException($"Unknown build template: {key}");
        return key;
    }

    private F3EmpireOverview F3SetTaxLevel(int taxLevel)
    {
        var server = RequireServer();
        var civ = RequireLocalCiv();
        int clamped = Math.Clamp(taxLevel, 0, 5);
        var action = new SetTaxationLevel(civ.ID, (Civilization.TaxationLevels)clamped);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return F3GetEmpireOverview();
    }

    private F3EmpireOverview F3SetEmpireFocus(int focus)
    {
        var server = RequireServer();
        var civ = RequireLocalCiv();
        var action = new ActionChangeEmpireFocus(civ, (Colony.FocusType)focus);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return F3GetEmpireOverview();
    }

    private F3EmpireOverview F3SetColonyFocus(int colonyId, int focus)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var civ = RequireLocalCiv();
        var col = u.GetObject<Colony>(colonyId) ?? throw new ArgumentException($"Colony {colonyId} not found.");
        if (col.Owner.ID != civ.ID) throw new InvalidOperationException("Not your colony.");
        ColaExigirSinRevuelta(col);
        var action = new ActionChangeColonyFocus(col, (Colony.FocusType)focus);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return F3GetEmpireOverview();
    }

    private F3EmpireOverview F3SetColonyBuildTemplate(int colonyId, int buildKey)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var civ = RequireLocalCiv();
        var col = u.GetObject<Colony>(colonyId) ?? throw new ArgumentException($"Colony {colonyId} not found.");
        if (col.Owner.ID != civ.ID) throw new InvalidOperationException("Not your colony.");
        var action = new ActionSetColonyBuildKey(col, buildKey);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return F3GetEmpireOverview();
    }

    private F3EmpireOverview F3SetColonyAutobuild(int colonyId, bool enabled)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var civ = RequireLocalCiv();
        var col = u.GetObject<Colony>(colonyId) ?? throw new ArgumentException($"Colony {colonyId} not found.");
        if (col.Owner.ID != civ.ID) throw new InvalidOperationException("Not your colony.");
        ColaExigirSinRevuelta(col);
        var action = new SetAutobuildStatus(civ.ID, col.ID, enabled);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return F3GetEmpireOverview();
    }

    // Misma acción que F2SetColonyAutoCleanup (colony_set_auto_cleanup).
    private F3EmpireOverview F3SetColonyAutoCleanup(int colonyId, bool enabled)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var civ = RequireLocalCiv();
        var col = u.GetObject<Colony>(colonyId) ?? throw new ArgumentException($"Colony {colonyId} not found.");
        if (col.Owner.ID != civ.ID) throw new InvalidOperationException("Not your colony.");
        var action = new ActionAutoCleanup(col, enabled);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return F3GetEmpireOverview();
    }

    // Flotas hostiles con naves militares que el jugador ve en órbita o rumbo a la estrella, sus puntos de salto o el planeta
    // de la colonia. Solo GetVisibleHostileFleets (respeta niebla de guerra); el ETA sale de la
    // llegada registrada en GetIncomingFleets únicamente para esas flotas visibles (0 = en órbita).
    private static (int Count, int MinEta) F3VisibleThreat(Universe u, Civilization civ, Planet planet)
    {
        var seen = new HashSet<int>();
        int minEta = int.MaxValue;
        foreach (NavigationNode node in new NavigationNode[] { planet.homeStar, planet }.Concat(planet.homeStar.GetWarpgates()))
        {
            var incoming = new List<IncomingFleet>();
            node.GetIncomingFleets(ref incoming);
            foreach (var f in node.GetVisibleHostileFleets(civ).Concat(node == planet ? AntAtaques(u, civ).Where(x => x.Colonia.ColonizedPlanet == planet).Select(x => x.F) : []))
            {
                if (!f.HasMilitaryShips() || !seen.Add(f.ID)) continue;
                int fEta = 0;
                if (f.orbiting != node)
                {
                    var inc = incoming.FirstOrDefault(i => i.fleet.ID == f.ID);
                    fEta = f.owner is AntaranCivilization ? f.GetRemainingETA() : inc != null ? Math.Max(1, inc.turn - u.turn) : 1;   // como en Alerts
                }
                minEta = Math.Min(minEta, fEta);
            }
        }
        return (seen.Count, seen.Count > 0 ? minEta : 0);
    }

    private F3EmpireOverview F3ToggleColonyFlag(int colonyId, bool flagged)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var civ = RequireLocalCiv();
        var col = u.GetObject<Colony>(colonyId) ?? throw new ArgumentException($"Colony {colonyId} not found.");
        if (col.Owner.ID != civ.ID) throw new InvalidOperationException("Not your colony.");
        GameAction action = flagged
            ? new ActionFlagPlanet(civ.ID, col.ColonizedPlanet.ID)
            : new ActionUnflagPlanet(civ.ID, col.ColonizedPlanet.ID);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return F3GetEmpireOverview();
    }

    private F3EmpireOverview F3EmpireBuyProduction(int colonyId)
    {
        BuyProduction(colonyId);
        return F3GetEmpireOverview();
    }

    private static string F3CleanFocusLabel(string locKey, string fallback)
    {
        string s = LocalizeOrRaw(locKey);
        return (string.IsNullOrWhiteSpace(s) || s == locKey) ? fallback : s;
    }

    private static float F3GetResearchTreatyIncome(Civilization civ)
    {
        try
        {
            var m = typeof(DiplomacyComponent).GetMethod("GetResearchTreatyIncome",
                System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Public);
            if (m?.Invoke(civ.diplomacy, null) is float val) return val;
        }
        catch { }
        return 0f;
    }

    // =========================================================================
    // MARK: - RESEARCH & FULL TECHNOLOGY TREE
    // =========================================================================

    private F3ResearchOverview F3GetResearchOverview()
    {
        var u = RequireUniverse();
        var civ = RequireLocalCiv();
        var rc = civ.research;

        Technology? milRec = null, prodRec = null, sciRec = null, socRec = null;
        try
        {
            milRec = Advisor.GetResercheableRecommendation(civ, Advisor.ADVISOR_TYPE.MILITARY);
            prodRec = Advisor.GetResercheableRecommendation(civ, Advisor.ADVISOR_TYPE.ECONOMIC);
            sciRec = Advisor.GetResercheableRecommendation(civ, Advisor.ADVISOR_TYPE.SCIENTIFIC);
            socRec = Advisor.GetResercheableRecommendation(civ, Advisor.ADVISOR_TYPE.SOCIAL);
        }
        catch { }

        string advFolder = ResolveAdvisorAssetFolder(civ.race);
        string advisorPortrait = $"assets/advisor/{advFolder}/advisor_portrait/PORTRAIT.png";
        float resOutput = civ.CalculateResearchPoints() + F3GetResearchTreatyIncome(civ);
        var cola = InvVistaCola(rc, resOutput);   // plan y orden simulado (GameSession.Investigacion.cs)
        var futurePathKeys = cola.QueueKeys.ToList();
        var hechas = new HashSet<Technology>(rc.completedResearch);

        var allTechs = SerializedData<Technology>.ToArray()
            .Where(t => !t.isHiddenTech && !t.isTechTreeRoot)
            .ToArray();

        var visibleKeys = allTechs.Select(t => t.key).ToHashSet();
        var nodes = new List<F3TechNode>(allTechs.Length);

        foreach (var tech in allTechs)
        {
            TechState ts = rc.GetTechState(tech);
            string state = ts switch
            {
                TechState.STATE_COMPLETED => "completed",
                TechState.STATE_RESEARCHING => "researching",
                TechState.STATE_NORMAL => "available",
                _ => "locked"
            };

            float prog = rc.GetTechCurrentProgress(tech);
            float proj = tech.isFutureTech ? -1f : rc.GetTechProjectedProgress(tech, resOutput);
            int eta = tech.isFutureTech ? 0 : rc.GetTechResearchETA(tech, resOutput);
            var camino = ts == TechState.STATE_COMPLETED ? (Steps: 0, Turns: 0) : InvCamino(rc, tech, hechas, resOutput);
            bool isBranched = tech.IsBranchedNode();
            int selBranch = rc.branchesSelection.TryGetValue(tech, out var bIdx) ? bIdx : -1;

            var recs = new List<string>();
            if (tech == milRec) recs.Add("military");
            if (tech == prodRec) recs.Add("production");
            if (tech == sciRec) recs.Add("scientific");
            if (tech == socRec) recs.Add("social");

            var baseApps = new List<F3TechApp>();
            var branches = new List<F3TechBranch>();

            if (!isBranched)
            {
                foreach (var app in tech.GetUnlocks(civ, -1, includeBaseUnlocks: true))
                {
                    if (app != null) baseApps.Add(InvApp(app, civ));
                }
            }
            else
            {
                foreach (var app in tech.GetBaseUnlocks(civ))
                {
                    if (app != null) baseApps.Add(InvApp(app, civ));
                }
                for (int bi = 0; bi < tech.branches.Count; bi++)
                {
                    var bApps = new List<F3TechApp>();
                    foreach (var app in tech.GetUnlocks(civ, bi, includeBaseUnlocks: false))
                    {
                        if (app != null) bApps.Add(InvApp(app, civ));
                    }
                    bool known = rc.IsBranchKnown(tech, bi);
                    branches.Add(new F3TechBranch(bi, known, bApps));
                }
            }

            var reqKeys = tech.requires.Where(r => r != null && visibleKeys.Contains(r.key)).Select(r => r.key).ToList();
            var childKeys = tech.GetChildren().Where(c => c != null && visibleKeys.Contains(c.key)).Select(c => c.key).ToList();

            nodes.Add(new F3TechNode(
                Key: tech.key,
                Name: LocalizeOrRaw(tech.Name),
                Description: LocalizeOrRaw(tech.Description),
                Icon: tech.icon ?? string.Empty,
                X: tech.x,
                Y: tech.y,
                Cost: tech.GetCost(u),
                State: state,
                Progress: Math.Clamp(prog, 0f, 1f),
                ProjectedProgress: proj < 0 ? 0f : Math.Clamp(proj, 0f, 1f),
                TurnsLeft: eta,
                IsBranched: isBranched,
                SelectedBranch: selBranch,
                IsFutureTech: tech.isFutureTech,
                Requires: reqKeys,
                Children: childKeys,
                Recommendations: recs,
                BaseUnlocks: baseApps,
                Branches: branches,
                PathSteps: camino.Steps,
                PathTurns: camino.Turns
            ));
        }

        return new F3ResearchOverview(
            CurrentResearchKey: rc.CurrentResearch?.key,
            FutureResearchKey: rc.FutureResearch?.key,
            ResearchOutput: resOutput,
            StockPoints: rc.stockPoints,
            AdvisorRaceFolder: advFolder,
            AdvisorPortraitPath: advisorPortrait,
            FuturePathKeys: futurePathKeys,
            QueueKeys: cola.QueueKeys,
            Nodes: nodes,
            TargetKeys: cola.TargetKeys,
            QueueExact: cola.Exact,
            RemovalImpact: cola.RemovalImpact,
            Plan: cola.Plan,
            BranchRule: InvReglaRamas(civ)
        );
    }

    /// TechApplication.GetDescription agrega y quita el módulo en las listas de la raza y las deja en otro orden, que decide los empates al
    /// diseñar naves (GetBestModule). El cliente original lo hace sobre su copia del universo; aquí es la partida: se repone.
    private static string F3TechAppDescription(TechApplication app, Civilization civ)
    {
        var modulos = civ.knownShipModules.ToList();
        var conMods = civ.knownModulesWithModifiersEnabled.ToList();
        try { return app.GetDescription(civ); }
        finally
        {
            civ.knownShipModules.Clear();
            civ.knownShipModules.AddRange(modulos);
            civ.knownModulesWithModifiersEnabled.Clear();
            foreach (var m in conMods) civ.knownModulesWithModifiersEnabled.Add(m);
        }
    }

    private static F3TechApp F3BuildTechApp(TechApplication app, Civilization civ)
    {
        string name = string.Empty;
        string desc = string.Empty;
        string detailIcon = string.Empty;
        try { name = LocalizeOrRaw(app.GetName()); } catch { }
        if (string.IsNullOrWhiteSpace(name)) name = LocalizeOrRaw(app.name);
        try { desc = LocalizeOrRaw(F3TechAppDescription(app, civ)); } catch { }
        if (string.IsNullOrWhiteSpace(desc)) desc = LocalizeOrRaw(app.description);
        try { detailIcon = app.GetDescriptionIcon(civ.race?.filename) ?? string.Empty; } catch { }

        string category = app.type switch
        {
            TechApplication.TYPE_STRUCTURE => "structure",
            TechApplication.TYPE_SHIPHULL => "ship",
            TechApplication.TYPE_SHIPMODULE => "module",
            TechApplication.TYPE_SHIPMODULEMOD => "module",
            TechApplication.TYPE_MINIATURIZATION => "module",
            TechApplication.TYPE_COLONYPROJECT => "project",
            TechApplication.TYPE_TECHACHIEVEMENT => "achievement",
            TechApplication.TYPE_PLANETDEFENSE => "space_factory",
            _ => "other"
        };

        var tags = (app.tags ?? Array.Empty<TechApplication.ApplicationTags>())
            .Where(t => t != TechApplication.ApplicationTags.None)
            .Select(t => t.ToString())
            .ToList();

        return new F3TechApp(
            Key: app.key,
            Name: name,
            Description: desc,
            Icon: app.icon ?? string.Empty,
            DetailIcon: detailIcon,
            AppType: app.type ?? string.Empty,
            Category: category,
            Tags: tags,
            DescriptionRuns: MpRich(desc),
            PositiveRuns: MpEfectos(app, true),
            NegativeRuns: MpEfectos(app, false)
        );
    }

    // =========================================================================
    // MARK: - DIPLOMACY & AUDIENCE
    // =========================================================================

    private F3DiplomacyOverview F3GetDiplomacyOverview()
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();

        // Ordenar igual que SWFDiplomacy: local primero, luego conocidas, luego desconocidas
        var allMajors = u.MajorCivilizations.ToList();
        var ordered = new List<MajorCivilization>(allMajors.Count) { localCiv };
        foreach (var c in allMajors)
        {
            if (c.ID != localCiv.ID && localCiv.HasRelationshipWith(c))
                ordered.Add(c);
        }
        foreach (var c in allMajors)
        {
            if (!ordered.Contains(c))
                ordered.Add(c);
        }

        // Flotas visibles y colonias conocidas por raza
        var visibleFleetsByRace = new Dictionary<string, int>();
        try
        {
            foreach (var f in localCiv.GetFleetsInVisibilityRange())
            {
                if (f.owner != null && f.owner.IsMajorCivilization())
                {
                    string rk = f.owner.race.key;
                    visibleFleetsByRace[rk] = visibleFleetsByRace.GetValueOrDefault(rk) + 1;
                }
            }
        }
        catch { }

        var knownColoniesByRace = new Dictionary<string, int>();
        try
        {
            foreach (var kp in localCiv.GetKnownPlanets())
            {
                if (kp.knownColony?.Owner != null)
                {
                    string rk = kp.knownColony.Owner.race.key;
                    knownColoniesByRace[rk] = knownColoniesByRace.GetValueOrDefault(rk) + 1;
                }
            }
        }
        catch { }

        var races = new List<F3DiplomacyRace>(ordered.Count);
        foreach (var civ in ordered)
        {
            bool isLocal = civ.ID == localCiv.ID;
            bool hasContact = isLocal || localCiv.HasRelationshipWith(civ);
            string folder = hasContact ? ResolveRaceAssetFolder(civ.race) : "UNKNOWN";
            var rel = (!isLocal && hasContact) ? localCiv.GetRelationshipWith(civ) : null;
            var invRel = (!isLocal && hasContact) ? civ.GetRelationshipWith(localCiv) : null;

            string statusCode = "NEUTRAL";
            string statusLabel = "Neutral";
            float disposition = 0.5f;
            string toneLabel = string.Empty;
            bool hasClassified = isLocal;
            var activeTreaties = new List<F3ActiveTreaty>();

            if (!isLocal && hasContact && civ.IsAlive && rel != null)
            {
                var st = rel.GetDiplomaticStatus();
                statusCode = st.ToString();
                statusLabel = F3StatusLabel(st);
                var dispRel = invRel ?? rel;
                disposition = Math.Clamp((dispRel.GetCurrentDisposition() + 1f) * 0.5f, 0.05f, 1f);
                string toneKey = "FE_DIPLOMATIC_TONE_" + dispRel.GetDiplomaticTone();
                toneLabel = LocalizeOrRaw(toneKey);
                if (toneLabel == toneKey) toneLabel = dispRel.GetDiplomaticTone().ToString();

                hasClassified = dispRel.HasAcceptEmbassy() || localCiv.IsEmpireInfiltrated(civ.ID);
                activeTreaties = F3BuildActiveTreaties(rel, localCiv, civ);
            }
            else if (!civ.IsAlive)
            {
                statusCode = "ELIMINATED";
                statusLabel = "Eliminated";
                disposition = 0f;
            }

            string capitalName = !hasContact
                ? "UNKNOWN"
                : LocalizeOrRaw(civ.CapitalColony != null ? civ.CapitalColony.ColonizedPlanet.Name : civ.homePlanet?.Name ?? "Unknown");

            var traits = new List<F3RacialTrait>();
            if (hasContact && u.allowPerks)
            {
                try
                {
                    foreach (var kv in civ.race.GetBaseRacialPerks().Where(kv => kv.Value > 0))
                    {
                        var perk = kv.Key;
                        int lvl = kv.Value;
                        string icon = perk.GetLevelIcon(lvl) ?? string.Empty;
                        string param = perk.GetLevelDescriptionParameter(lvl);   // '+{0}%' de los rasgos
                        string pName = PartidaFmt(perk.GetLevelName(lvl), param);
                        string pDesc = PartidaFmt(perk.GetLevelDescription(lvl), param);
                        traits.Add(new F3RacialTrait(icon, pName, pDesc));
                    }
                }
                catch { }
            }

            // Grafo de relaciones de `civ` hacia las demás civilizaciones mayores
            var relations = new List<F3CivRelationEdge>();
            foreach (var other in ordered)
            {
                if (other.ID == civ.ID) continue;
                bool otherKnownByLocal = other.ID == localCiv.ID || localCiv.HasRelationshipWith(other);
                int relCode = 0;
                if (otherKnownByLocal && hasContact && civ.IsAlive && other.IsAlive && civ.HasRelationshipWith(other))
                {
                    if (civ.diplomacy.AlliedWith(other)) relCode = 1;
                    else if (civ.diplomacy.AtWarWith(other)) relCode = 3;
                    else relCode = 2;
                }
                string otherFolder = otherKnownByLocal ? ResolveRaceAssetFolder(other.race) : "UNKNOWN";
                relations.Add(new F3CivRelationEdge(
                    OtherCivId: other.ID,
                    OtherName: otherKnownByLocal ? LocalizeOrRaw(other.Name) : "UNKNOWN",
                    OtherRaceFolder: otherFolder,
                    OtherColorHex: otherKnownByLocal ? RaceColorHex(other.race) : "#8899AA",
                    OtherLogoPath: otherKnownByLocal ? (other.race.logo ?? string.Empty) : "assets/races/UNKNOWN/logo.png",
                    IsKnownByLocal: otherKnownByLocal,
                    RelationCode: relCode
                ));
            }

            string treatiesSummary = activeTreaties.Count == 0
                ? "NONE"
                : string.Join(", ", activeTreaties.Select(t => t.Name).Distinct());

            races.Add(new F3DiplomacyRace(
                CivId: civ.ID,
                Name: hasContact ? LocalizeOrRaw(civ.Name) : "UNKNOWN",
                RaceKey: civ.race.key,
                RaceAssetFolder: folder,
                ColorHex: hasContact ? RaceColorHex(civ.race) : "#555B66",
                LogoPath: hasContact ? (civ.race.logo ?? string.Empty) : "assets/races/UNKNOWN/logo.png",
                ThumbnailPath: hasContact ? (civ.race.thumbnail ?? $"assets/races/{folder}/thumbnail.png") : string.Empty,
                BigPortraitPath: hasContact ? $"assets/races/{folder}/thumbnail_big.png" : string.Empty,
                IsLocal: isLocal,
                IsAlive: civ.IsAlive,
                HasContact: hasContact,
                CanAudience: !isLocal && hasContact && civ.IsAlive,
                LeaderName: hasContact ? LocalizeOrRaw(civ.EmperorName) : "UNKNOWN",
                CapitalName: capitalName,
                DiplomaticStatus: statusCode,
                DiplomaticStatusLabel: statusLabel,
                Disposition: disposition,
                DispositionToneLabel: toneLabel,
                KnownColoniesCount: hasContact ? (isLocal ? civ.Colonies.Count : knownColoniesByRace.GetValueOrDefault(civ.race.key)) : 0,
                KnownFleetsCount: hasContact ? (isLocal ? civ.fleets.Count(f => !f.IsDeleted()) : visibleFleetsByRace.GetValueOrDefault(civ.race.key)) : 0,
                HasClassifiedInfo: hasClassified,
                TotalPopulation: hasClassified ? (int)MathF.Floor(civ.GetTotalPopulation()) : 0,
                TotalMarines: hasClassified ? (int)MathF.Floor(civ.GetTotalMarines()) : 0,
                Credits: hasClassified ? (int)civ.billionCredits : 0,
                TreatiesSummary: treatiesSummary,
                ActiveTreaties: activeTreaties,
                RacialTraits: traits,
                Relations: relations,
                CanDeclareWar: rel?.CanDeclareWar() ?? false
            ));
        }

        return new F3DiplomacyOverview(localCiv.ID, races, (bool)localCiv.GetRacialPerkValue("perk_diplomacy_repulse_treaties"));
    }

    private F3AudienceState F3GetAudienceState(int targetCivId, string? overrideDialog = null)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        var targetCiv = u.GetCivilizationByID(targetCivId) as MajorCivilization
            ?? throw new ArgumentException($"Major civilization {targetCivId} not found.");
        if (targetCiv.ID == localCiv.ID)
            throw new InvalidOperationException("Cannot hold an audience with yourself.");
        if (!localCiv.HasRelationshipWith(targetCiv))
            throw new InvalidOperationException($"No diplomatic contact with {targetCiv.Name}.");

        var rel = localCiv.GetRelationshipWith(targetCiv);
        var invRel = rel.GetInverseRelationship();

        string targetFolder = ResolveRaceAssetFolder(targetCiv.race);
        string localFolder = ResolveRaceAssetFolder(localCiv.race);

        // Known colonies & fleets
        int knownColonies = 0;
        try { knownColonies = localCiv.GetKnownPlanets().Count(kp => kp.knownColony?.Owner?.ID == targetCiv.ID); } catch { }
        int knownFleets = 0;
        try { knownFleets = localCiv.GetFleetsInVisibilityRange().Count(f => f.owner?.ID == targetCiv.ID); } catch { }

        bool hasClassified = invRel.HasAcceptEmbassy() || localCiv.IsEmpireInfiltrated(targetCiv.ID);
        float disposition = Math.Clamp((invRel.GetCurrentDisposition() + 1f) * 0.5f, 0.05f, 1f);
        string toneKey = "FE_DIPLOMATIC_TONE_" + invRel.GetDiplomaticTone();
        string toneLabel = LocalizeOrRaw(toneKey);
        if (toneLabel == toneKey) toneLabel = invRel.GetDiplomaticTone().ToString();

        var st = rel.GetDiplomaticStatus();
        string greeting = overrideDialog ?? DiploIASaludo(targetCiv, localCiv);

        var activeTreaties = F3BuildActiveTreaties(rel, localCiv, targetCiv);
        var breakable = new List<F3ActiveTreaty>();
        try
        {
            foreach (var item in rel.GetBreakableDealsItems())
            {
                breakable.Add(new F3ActiveTreaty(
                    DealId: item.GetDealParentID(),
                    TypeKey: F3DealItemTypeKey(item),
                    Name: F3DealItemDisplayName(item),
                    Description: DmDescripcion(item),
                    Icon: item.icon ?? string.Empty,
                    ParameterLegend: item.GetParameterLegend() ?? string.Empty,
                    IsBreakable: true,
                    BreakLabel: F3BreakLabel(item),
                    Direction: item.isSymmetric ? "both" : (item.fromID == localCiv.ID ? "giving" : "receiving")
                ));
            }
        }
        catch { }

        var declarations = new List<F3DeclarationOption>();
        if (!rel.IsAtWar)
        {
            foreach (var dec in rel.GetAvailableDeclarations())
            {
                if (dec is WarDeclaration) continue;
                string key = F3DealItemTypeKey(dec);
                bool avail = dec.IsAvailable(rel);
                string reason = avail ? string.Empty : string.Join(" ", dec.GetUnavailableReasons(rel).Select(LocalizeOrRaw));
                declarations.Add(new F3DeclarationOption(
                    Key: key,
                    Label: F3DealItemDisplayName(dec),
                    Description: DmDescripcion(dec),
                    Available: avail,
                    UnavailableReason: reason
                ));
            }
        }

        // Opciones de negociación: lado "offer" (tú ofreces = rel) y lado "demand" (ellos ofrecen = invRel)
        var offerOptions = F3BuildNegotiationOptions(rel, invRel, isOfferSide: true);
        var demandOptions = F3BuildNegotiationOptions(rel, invRel, isOfferSide: false);

        string capitalName = LocalizeOrRaw(targetCiv.CapitalColony != null ? targetCiv.CapitalColony.ColonizedPlanet.Name : targetCiv.homePlanet?.Name ?? "Unknown");

        return new F3AudienceState(
            TargetCivId: targetCiv.ID,
            TargetName: LocalizeOrRaw(targetCiv.Name),
            TargetRaceFolder: targetFolder,
            TargetColorHex: RaceColorHex(targetCiv.race),
            TargetLogoPath: targetCiv.race.logo ?? string.Empty,
            TargetBigPortraitPath: $"assets/races/{targetFolder}/thumbnail_big.png",
            LeaderName: LocalizeOrRaw(targetCiv.EmperorName),
            CapitalName: capitalName,
            KnownColoniesCount: knownColonies,
            KnownFleetsCount: knownFleets,
            HasClassifiedInfo: hasClassified,
            TotalPopulation: hasClassified ? (int)MathF.Floor(targetCiv.GetTotalPopulation()) : 0,
            TotalMarines: hasClassified ? (int)MathF.Floor(targetCiv.GetTotalMarines()) : 0,
            TargetCredits: (int)targetCiv.billionCredits,
            LocalCredits: (int)localCiv.billionCredits,
            LocalName: LocalizeOrRaw(localCiv.Name),
            LocalRaceFolder: localFolder,
            LocalColorHex: RaceColorHex(localCiv.race),
            LocalLogoPath: localCiv.race.logo ?? string.Empty,
            DiplomaticStatus: st.ToString(),
            DiplomaticStatusLabel: targetCiv.IsAlive ? F3StatusLabel(st) : "Eliminated",
            Disposition: disposition,
            DispositionToneLabel: toneLabel,
            IsAtWar: rel.IsAtWar,
            CanDeclareWar: rel.CanDeclareWar(),
            GreetingText: greeting,
            ActiveTreaties: activeTreaties,
            BreakableTreaties: breakable,
            Declarations: declarations,
            OfferOptions: offerOptions,
            DemandOptions: demandOptions,
            RepulsiveReason: DmMotivoRepulsivo(localCiv, targetCiv)
        );
    }

    private F3AudienceActionResult F3DeclareWar(int targetCivId)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var targetCiv = u.GetCivilizationByID(targetCivId) as MajorCivilization
            ?? throw new ArgumentException($"Major civilization {targetCivId} not found.");
        var rel = localCiv.GetRelationshipWith(targetCiv)
            ?? throw new InvalidOperationException("No relationship with target civilization.");
        if (!rel.CanDeclareWar())
            throw new InvalidOperationException("Cannot declare war on this civilization right now.");

        DrainNetworkPackets();
        var action = new ActionDeclareWar(rel, new WarDeclarationInformation(Relationship.WarDeclarationType.DEFAULT));
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();

        string reply = DiploIAReaccionGuerra(targetCiv, localCiv);
        return new F3AudienceActionResult(true, reply, F3GetAudienceState(targetCivId, reply));
    }

    private F3AudienceActionResult F3SendDeclaration(int targetCivId, string declarationKey)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var targetCiv = u.GetCivilizationByID(targetCivId) as MajorCivilization
            ?? throw new ArgumentException($"Major civilization {targetCivId} not found.");
        var rel = localCiv.GetRelationshipWith(targetCiv)
            ?? throw new InvalidOperationException("No relationship with target civilization.");
        var invRel = rel.GetInverseRelationship();

        DealItem decItem = declarationKey.ToLowerInvariant() switch
        {
            "espionage_warning" => new EspionageWarning(),
            "settlement_warning" => new SettlementWarning(),
            _ => throw new ArgumentException($"Unknown declaration: {declarationKey}")
        };

        var deal = new Deal(localCiv, targetCiv);
        if (!deal.TryToAddItem(rel, decItem, Deal.ItemSide.Demand))
            throw new InvalidOperationException("Declaration is not currently available.");

        return F3ExecuteDealProposal(server, localCiv, targetCiv, invRel, deal);
    }

    private F3AudienceActionResult F3ProposeDeal(int targetCivId, JsonElement? p)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var targetCiv = u.GetCivilizationByID(targetCivId) as MajorCivilization
            ?? throw new ArgumentException($"Major civilization {targetCivId} not found.");
        var rel = localCiv.GetRelationshipWith(targetCiv)
            ?? throw new InvalidOperationException("No relationship with target civilization.");
        var invRel = rel.GetInverseRelationship();

        var deal = F3BuildDeal(localCiv, targetCiv, rel, invRel, p, requireItems: true);
        return F3ExecuteDealProposal(server, localCiv, targetCiv, invRel, deal);
    }

    /// Arma el Deal de la mesa de negociación desde "offers" y "demands" ({typeKey, param}).
    private static Deal F3BuildDeal(MajorCivilization localCiv, MajorCivilization targetCiv, Relationship rel, Relationship invRel, JsonElement? p, bool requireItems)
    {
        var deal = new Deal(localCiv, targetCiv);

        if (p.HasValue && p.Value.TryGetProperty("offers", out var offersEl) && offersEl.ValueKind == JsonValueKind.Array)
        {
            foreach (var entry in offersEl.EnumerateArray())
            {
                string typeKey = entry.GetProperty("typeKey").GetString() ?? "";
                int param = entry.TryGetProperty("param", out var pv) && pv.TryGetInt32(out var pi) ? pi : -1;
                var item = F3InstantiateDealItem(typeKey, localCiv, targetCiv, param);
                F3RequireHeldPrisoner(item, rel);
                DmExigirPropio(item, rel, ajeno: false);
                F3RequireAvailableAmount(item, localCiv);
                if (!deal.TryToAddItem(rel, item, Deal.ItemSide.Offer))
                    throw new InvalidOperationException($"{F3DealItemDisplayName(item)} can't be added to this deal.");
            }
        }

        if (p.HasValue && p.Value.TryGetProperty("demands", out var demandsEl) && demandsEl.ValueKind == JsonValueKind.Array)
        {
            foreach (var entry in demandsEl.EnumerateArray())
            {
                string typeKey = entry.GetProperty("typeKey").GetString() ?? "";
                int param = entry.TryGetProperty("param", out var pv) && pv.TryGetInt32(out var pi) ? pi : -1;
                var item = F3InstantiateDealItem(typeKey, targetCiv, localCiv, param);
                F3RequireHeldPrisoner(item, invRel);
                DmExigirPropio(item, invRel, ajeno: true);
                F3RequireAvailableAmount(item, targetCiv);
                var side = item.isSymmetric ? Deal.ItemSide.Offer : Deal.ItemSide.Demand;
                if (!deal.TryToAddItem(rel, item, side))
                    throw new InvalidOperationException($"{F3DealItemDisplayName(item)} can't be added to this deal.");
            }
        }

        if (requireItems && !deal.GetItems().Any())
            throw new InvalidOperationException("Add at least one item to the trade table before proposing.");
        if (deal.GetItems().Count(i => i is TradeableResourceExchange) > 1)
            throw new InvalidOperationException("Only one resource can be exchanged per deal.");
        return deal;
    }

    private F3AudienceActionResult F3ExecuteDealProposal(Server server, MajorCivilization localCiv, MajorCivilization targetCiv, Relationship invRel, Deal deal)
    {
        var rel = localCiv.GetRelationshipWith(targetCiv);
        int acceptedBefore = rel.GetAcceptedDealsInDealHistory().Count();
        int activeBefore = rel.GetActiveDealItems().Count();

        DrainNetworkPackets();
        var action = new ActionProposeDeal(invRel, Relationship.DealProposalType.GENERIC, deal.GetOffer().ToList(), deal.GetDemand().ToList());
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        var packets = DrainNetworkPackets();

        int acceptedAfter = rel.GetAcceptedDealsInDealHistory().Count();
        int activeAfter = rel.GetActiveDealItems().Count();
        bool accepted = (acceptedAfter > acceptedBefore) || (activeAfter > activeBefore);

        var resp = packets.OfType<ActionResponseDeal>().FirstOrDefault();
        if (resp != null) accepted = resp.response;

        string reply = DiploIARespuestaTrato(targetCiv, localCiv, resp?.dealResponseType ?? Relationship.DealResponseType.GENERIC, accepted);
        if (string.IsNullOrWhiteSpace(reply))
        {
            reply = accepted
                ? "Very well. We accept your proposal."
                : "That is unacceptable. We decline your offer.";
        }

        string? cierre = DmCierreDeAudiencia(targetCiv, localCiv);
        if (!accepted && !string.IsNullOrWhiteSpace(cierre)) reply = cierre;
        return new F3AudienceActionResult(accepted, reply, F3GetAudienceState(targetCiv.ID, reply), HangUp: cierre != null);
    }

    private F3AudienceActionResult F3BreakTreaty(int targetCivId, int dealId, string typeKey)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var targetCiv = u.GetCivilizationByID(targetCivId) as MajorCivilization
            ?? throw new ArgumentException($"Major civilization {targetCivId} not found.");
        var rel = localCiv.GetRelationshipWith(targetCiv)
            ?? throw new InvalidOperationException("No relationship with target civilization.");

        var item = rel.GetBreakableDealsItems()
            .FirstOrDefault(d => d.GetDealParentID() == dealId && F3DealItemTypeKey(d) == typeKey)
            ?? rel.GetBreakableDealsItems().FirstOrDefault(d => F3DealItemTypeKey(d) == typeKey)
            ?? throw new InvalidOperationException($"Treaty {typeKey} not found among breakable treaties.");

        DrainNetworkPackets();
        var action = new ActionBreakPact(rel, item.GetType(), localCiv.ID, item.GetDealParentID());
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();

        string reply = DiploIAReaccionRuptura(targetCiv, localCiv);
        if (string.IsNullOrWhiteSpace(reply))
            reply = "You break your word? We will remember this.";

        return new F3AudienceActionResult(true, reply, F3GetAudienceState(targetCivId, reply));
    }

    private static DealItem F3InstantiateDealItem(string typeKey, MajorCivilization fromCiv, MajorCivilization toCiv, int param)
    {
        // Recursos comerciables: "resource:<key>", cantidad en param (el juego parte en 1).
        if (typeKey.StartsWith("resource:", StringComparison.Ordinal))
        {
            var res = SerializedData<PlanetaryResourceType>.Get(typeKey.Substring("resource:".Length))
                ?? throw new ArgumentException($"Unknown resource: {typeKey}");
            var tre = new TradeableResourceExchange(res);
            tre.SetParameter(Math.Max(1, param));
            return tre;
        }

        DealItem item = typeKey.ToLowerInvariant() switch
        {
            "credits_payment" => new CreditsPayment(Math.Max(1, param)),
            "long_term_payment" => new LongTermPayment(Math.Max(1, param)),
            "share_star_charts" => new ShareStarCharts(),
            "accept_embassy" => new AcceptEmbassy(fromCiv, toCiv),
            "trade_treaty" => new TradeTreaty(fromCiv, toCiv),
            "research_treaty" => new ResearchTreaty(fromCiv, toCiv),
            "non_aggression_pact" => new NonAggressionPact(),
            "open_borders" => new OpenBorders(),
            "defensive_pact" => new DefensivePact(),
            "cease_fire" => new CeaseFire(),
            "tech_app_trade" => F3CreateTechAppTrade(fromCiv, toCiv, param),
            "give_colony" => F3CreateGiveColony(param),
            "offensive_pact" => F3CreateOffensivePact(param),
            "espionage_warning" => new EspionageWarning(),
            "settlement_warning" => new SettlementWarning(),
            "gmf_shares_exchange" => new GMFSharesExchange(Math.Max(1, param)),
            "prisoner_exchange" => F3CreatePrisonerExchange(param),
            "vote_pact" => new VotePact(fromCiv, toCiv),
            _ => throw new ArgumentException($"Unsupported deal item: {typeKey}")
        };
        return item;
    }

    private static DealItem F3CreateTechAppTrade(MajorCivilization fromCiv, MajorCivilization toCiv, int techAppIndex)
    {
        var t = new TechAppTrade(fromCiv, toCiv);
        if (techAppIndex >= 0) t.SetParameter(techAppIndex);
        return t;
    }

    // Acciones del GMF y recursos: la cantidad no puede superar lo que tiene quien los entrega.
    private static void F3RequireAvailableAmount(DealItem item, MajorCivilization giver)
    {
        int available = item switch
        {
            GMFSharesExchange => GMFSharesExchange.GetAvailableQuantity(giver),
            TradeableResourceExchange tre => giver.GetAvailableTradeableResourceForTrading(tre.resource),
            _ => int.MaxValue
        };
        if (item.GetParameter() > available)
            throw new InvalidOperationException($"{F3DealItemDisplayName(item)}: only {Math.Max(0, available)} available.");
    }

    // El agente debe estar preso del lado que lo entrega; si no, ApplyImmediateEffect revienta al aceptar.
    private static void F3RequireHeldPrisoner(DealItem item, Relationship captorRel)
    {
        if (item is PrisonerExchange pe && !captorRel.GetCapturedAgents().Any(a => a != null && a.ID == pe.prisonerID))
            throw new InvalidOperationException("That agent is not held prisoner.");
    }

    // Como SWFAudience.AddDealItem: PrisonerExchange vacío más el ID del agente capturado.
    private static DealItem F3CreatePrisonerExchange(int agentId)
    {
        if (agentId <= 0) throw new ArgumentException("Choose a captured agent to exchange.");
        var pe = new PrisonerExchange();
        pe.SetParameter(agentId);
        return pe;
    }

    private static string F3PrisonerLabel(SpyAgent agent)
    {
        string name = LocalizeOrRaw(agent.Name);
        string tier = LocalizeOrRaw("UCP_SPY_TIER");
        if (string.IsNullOrWhiteSpace(tier) || tier == "UCP_SPY_TIER") return $"{name} (Tier {agent.AgentLevel})";
        try { return name + string.Format(tier, agent.AgentLevel.ToString()); }
        catch (FormatException) { return $"{name} (Tier {agent.AgentLevel})"; }
    }

    private static DealItem F3CreateGiveColony(int colonyId)
    {
        var g = new GiveColony();
        if (colonyId > 0) g.SetParameter(colonyId);
        return g;
    }

    private static DealItem F3CreateOffensivePact(int targetCivId)
    {
        var o = new OffensivePact();
        if (targetCivId > 0) o.SetParameter(targetCivId);
        return o;
    }

    private static List<F3NegotiationOption> F3BuildNegotiationOptions(Relationship rel, Relationship invRel, bool isOfferSide)
    {
        var sideRel = isOfferSide ? rel : invRel;
        var sideCiv = sideRel.owner;
        var list = new List<F3NegotiationOption>();

        var propositions = sideRel.GetAllPropositions();
        if (rel.IsAtWar)
            propositions.Insert(0, new CeaseFire());

        foreach (var item in propositions)
        {
            // Como SWFAudience.GetNegociations: en ambas listas, los recursos solo aparecen si el jugador los tiene
            // disponibles (el original evalúa siempre con la relación del jugador, también en la lista de la otra raza).
            if (item is TradeableResourceExchange && !item.IsAvailable(rel))
                continue;

            string typeKey = F3DealItemTypeKey(item);
            string label = F3DealItemDisplayName(item);
            string desc = DmDescripcion(item);

            var reasons = item.isSymmetric
                ? item.GetUnavailableReasons(rel)
                : item.GetUnavailableReasons(sideRel);
            var cleanReasons = reasons.Where(r => !string.IsNullOrWhiteSpace(r)).Select(LocalizeOrRaw).Distinct().ToList();
            bool available = cleanReasons.Count == 0;

            string paramKind = "none";
            int maxAmount = 0;
            var choices = new List<F3Option>();

            if (item is CreditsPayment)
            {
                paramKind = "credits";
                maxAmount = Math.Max(0, CreditsPayment.GetAvailableQuantity(sideCiv));
                if (maxAmount <= 0) available = false;
            }
            else if (item is LongTermPayment)
            {
                paramKind = "credits_per_turn";
                maxAmount = Math.Max(0, LongTermPayment.GetAvailableQuantity(sideCiv));
                if (maxAmount <= 0) available = false;
            }
            else if (item is TechAppTrade)
            {
                paramKind = "tech";
                try
                {
                    var allApps = SerializedData<TechApplication>.ToArray();
                    var shareable = sideRel.GetOwnerTechnologyApplicationToShare();
                    foreach (var app in shareable)
                    {
                        int idx = Array.FindIndex(allApps, a => a.key == app.key);
                        if (idx >= 0)
                            choices.Add(new F3Option(idx, LocalizeOrRaw(app.GetName()), DmEfectoTecnologia(app, sideCiv), DmClaseTecnologia(app)));
                    }
                    if (choices.Count == 0) available = false;
                }
                catch { available = false; }
            }
            else if (item is GiveColony)
            {
                paramKind = "colony";
                try
                {
                    var cols = DmColonias(sideRel, !isOfferSide);
                    foreach (var c in cols)
                        choices.Add(new F3Option(c.ID, LocalizeOrRaw(c.ColonizedPlanet.Name), isOfferSide ? $"Population {c.Population}" : ""));
                    if (choices.Count == 0) { available = false; if (cleanReasons.Count == 0) cleanReasons.Add(LocalizeOrRaw(DealItem.UNAVAILABLE_NOT_ENOUGH_COLONIES)); }
                }
                catch { available = false; }
            }
            else if (item is GMFSharesExchange)
            {
                paramKind = "amount";
                maxAmount = Math.Max(0, GMFSharesExchange.GetAvailableQuantity(sideCiv));
                if (maxAmount <= 0) available = false;
            }
            else if (item is TradeableResourceExchange tre)
            {
                paramKind = "amount";
                maxAmount = Math.Max(0, sideCiv.GetAvailableTradeableResourceForTrading(tre.resource));
                if (maxAmount <= 0) available = false;
            }
            else if (item is PrisonerExchange)
            {
                paramKind = "prisoner";
                try
                {
                    foreach (var agent in sideRel.GetCapturedAgents())
                        choices.Add(new F3Option(agent.ID, F3PrisonerLabel(agent)));
                    if (choices.Count == 0) available = false;
                }
                catch { available = false; }
            }
            else if (item is OffensivePact)
            {
                paramKind = "civ";
                try
                {
                    foreach (var c in sideRel.GetOwnerDeclareWarOnTargets())
                        choices.Add(new F3Option(c.ID, LocalizeOrRaw(c.Name)));
                    if (choices.Count == 0) available = false;
                }
                catch { available = false; }
            }

            list.Add(new F3NegotiationOption(
                TypeKey: typeKey,
                Label: label,
                Description: desc,
                Icon: item.icon ?? string.Empty,
                Available: available,
                UnavailableReason: string.Join(" ", cleanReasons),
                IsSymmetric: item.isSymmetric,
                ParamKind: paramKind,
                MaxAmount: maxAmount,
                Choices: choices,
                IsUniqueInDeal: item.isUniqueInDeal
            ));
        }

        return list;
    }

    // Algunos tratos no traen texto propio para terminarlos
    private static string F3BreakLabel(DealItem item)
    {
        string key = item.GetBreakKey(), label = LocalizeOrRaw(key);
        return string.IsNullOrWhiteSpace(label) || label == key ? $"Repeal {F3DealItemDisplayName(item)}" : label;
    }

    private static List<F3ActiveTreaty> F3BuildActiveTreaties(Relationship rel, MajorCivilization localCiv, MajorCivilization targetCiv)
    {
        var result = new List<F3ActiveTreaty>();
        try
        {
            foreach (var item in rel.GetActiveDealItems())
            {
                string dir = item.isSymmetric ? "both" : (item.fromID == localCiv.ID ? "giving" : "receiving");
                result.Add(new F3ActiveTreaty(
                    DealId: item.GetDealParentID(),
                    TypeKey: F3DealItemTypeKey(item),
                    Name: F3DealItemDisplayName(item),
                    Description: DmDescripcion(item),
                    Icon: item.icon ?? string.Empty,
                    ParameterLegend: item.GetParameterLegend() ?? string.Empty,
                    IsBreakable: item.isBreakable,
                    BreakLabel: F3BreakLabel(item),
                    Direction: dir
                ));
            }
        }
        catch { }
        return result;
    }

    private static string F3DealItemTypeKey(DealItem item) => item switch
    {
        CreditsPayment => "credits_payment",
        LongTermPayment => "long_term_payment",
        ShareStarCharts => "share_star_charts",
        AcceptEmbassy => "accept_embassy",
        TradeTreaty => "trade_treaty",
        ResearchTreaty => "research_treaty",
        NonAggressionPact => "non_aggression_pact",
        OpenBorders => "open_borders",
        DefensivePact => "defensive_pact",
        CeaseFire => "cease_fire",
        TechAppTrade => "tech_app_trade",
        GiveColony => "give_colony",
        OffensivePact => "offensive_pact",
        EspionageWarning => "espionage_warning",
        SettlementWarning => "settlement_warning",
        GMFSharesExchange => "gmf_shares_exchange",
        PrisonerExchange => "prisoner_exchange",
        VotePact => "vote_pact",
        TradeableResourceExchange tre => "resource:" + (tre.resource?.key ?? ""),
        _ => item.GetType().Name.ToLowerInvariant()
    };

    private static string F3DealItemDisplayName(DealItem item)
    {
        try
        {
            string raw = item.GetDealItemName();
            string loc = LocalizeOrRaw(raw);
            if (!string.IsNullOrWhiteSpace(loc) && loc != raw) return loc;
            if (!string.IsNullOrWhiteSpace(raw) && !raw.StartsWith("DEAL_ITEM_")) return raw;
        }
        catch { }

        return item switch
        {
            CreditsPayment => "Credits Payment",
            LongTermPayment => "Annual Tribute",
            ShareStarCharts => "Share Star Charts",
            AcceptEmbassy => "Accept Embassy",
            TradeTreaty => "Trade Treaty",
            ResearchTreaty => "Research Treaty",
            NonAggressionPact => "Non-Aggression Pact",
            OpenBorders => "Open Borders",
            DefensivePact => "Defensive Pact",
            CeaseFire => "Peace Treaty",
            TechAppTrade => "Exchange Technology",
            GiveColony => "Colony Cession",
            OffensivePact => "Declare War on",
            EspionageWarning => "Don't Spy on Us",
            SettlementWarning => "Don't Colonize Close to Us",
            GMFSharesExchange => "GMF Shares",
            PrisonerExchange => "Prisoner Exchange",
            TradeableResourceExchange => "Resource",
            _ => item.GetType().Name
        };
    }

    private static string F3StatusLabel(Relationship.DiplomaticStatus st) => st switch
    {
        Relationship.DiplomaticStatus.NEUTRAL => "Neutral",
        Relationship.DiplomaticStatus.ALLIED => "Allied",
        Relationship.DiplomaticStatus.ATWAR => "At War",
        Relationship.DiplomaticStatus.TRUCE => "Truce",
        Relationship.DiplomaticStatus.PEACE => "Peace",
        _ => st.ToString()
    };

    private static string F3GenerateAudienceDialog(MajorCivilization speaker, MajorCivilization listener, AudienceEvent.EventKey evKey, string tone, string contextKey = "DEFAULT")
    {
        try
        {
            var ae = SerializedData<AudienceEvent>.Get(evKey.ToString().ToLowerInvariant());
            if (ae != null)
            {
                string typeStr = tone.ToUpperInvariant() switch
                {
                    "FRIENDLY" or "CORDIAL" or "ALLY" or "WARM" => "FRIENDLY",
                    "HOSTILE" or "WAR" or "FURIOUS" or "ANGRY" or "UNEASY" or "UNEASE" or "TENSE" => "NEUTRAL",
                    "AFRAID" or "FEARFUL" => "AFRAID",
                    _ => "NEUTRAL"
                };
                // Tono del juego (UNEASE, RELAXED…): el tipo como AudienceEvent.GetTypeKey, igual que el original (antes, un tono
                // no amistoso caía en NEUTRAL, que el saludo no tiene, y salía el saludo amistoso)
                if (Enum.TryParse<Relationship.DiplomaticTone>(tone, true, out var dt)) typeStr = AudienceEvent.GetTypeKey(dt).ToString();
                if (evKey == AudienceEvent.EventKey.AUDIENCE_WAR_DECLARATION) typeStr = "HOSTILE";
                var byType = ae.GetByType(typeStr) ?? ae.GetByType("NEUTRAL") ?? ae.TypesToArray().FirstOrDefault();
                if (byType != null && byType.textKeys.Count > 0)
                {
                    string raceTag = ResolveVoiceAssetFolder(speaker.race).ToUpperInvariant();
                    // Como AudienceEvent.MakeDialogText: clave del contexto (FINE, UPDATE…) y, si su texto está vacío, DEFAULT
                    string tplKey = byType.GetTextByIdentifykey(contextKey);
                    if (contextKey != "DEFAULT" && !string.IsNullOrEmpty(tplKey))
                    {
                        string probeKey = StringEnrichment.Format(tplKey, raceTag);
                        string probe = LocalizeOrRaw(probeKey);
                        if (string.IsNullOrWhiteSpace(probe) || probe == probeKey) tplKey = byType.GetTextByIdentifykey("DEFAULT");
                    }
                    if (!string.IsNullOrEmpty(tplKey))
                    {
                        string locKey = StringEnrichment.Format(tplKey, raceTag);
                        string text = LocalizeOrRaw(locKey);
                        if (!string.IsNullOrWhiteSpace(text) && text != locKey)
                        {
                            while (true)
                            {
                                int a = text.IndexOf('[');
                                int b = a >= 0 ? text.IndexOf(']', a) : -1;
                                if (a < 0 || b < 0) break;
                                text = text.Remove(a, b - a + 1);
                            }
                            text = StringEnrichment.Format(text, LocalizeOrRaw(listener.Name)).Trim();
                            if (!string.IsNullOrWhiteSpace(text)) RegistrarVozAudiencia(text, speaker, evKey.ToString(), byType.typeKey.ToString());   // GameSession.Voces.cs
                            if (!string.IsNullOrWhiteSpace(text)) return text;
                        }
                    }
                }
            }
        }
        catch { }

        return evKey switch
        {
            AudienceEvent.EventKey.AUDIENCE_HELLO => "State your business. What do you want?",
            AudienceEvent.EventKey.AUDIENCE_ACCEPT => "We accept your terms.",
            AudienceEvent.EventKey.AUDIENCE_DECLINE => "We cannot agree to those terms.",
            AudienceEvent.EventKey.AUDIENCE_WAR_DECLARATION => "Then let war decide our fate.",
            _ => "Speak quickly."
        };
    }
}

// =========================================================================
// MARK: - FASE 3 DTO RECORDS
// =========================================================================

public sealed record F3Option(int Id, string Label, string Caption = "", string Kind = "");

public sealed record F3EmpireOverview(
    int CivId,
    string Name,
    string RaceKey,
    string RaceAssetFolder,
    string RaceLogoPath,
    string ColorHex,
    string CapitalName,
    int Population,
    int Strikers,
    string WorkerIconPath,
    int ColoniesCount,
    int Credits,
    int NetIncome,
    int TaxLevelIndex,
    List<F3Option> TaxOptions,
    int ResearchOutput,
    string? CurrentResearchKey,
    string? CurrentResearchName,
    string? CurrentResearchIcon,
    int CurrentResearchEta,
    float CurrentResearchProgress,
    float CurrentResearchProjected,
    int EmpireFocusId,
    List<F3Option> FocusOptions,
    List<F3Option> AutobuildTemplates,
    List<F3EmpireColonyRow> Colonies,
    bool IsStockExchangeActive = false
);

public sealed record F3EmpireColonyRow(
    int ColonyId,
    int PlanetId,
    int StarId,
    string Name,
    string BiomeKey,
    string BiomeIcon,
    string SizeName,
    string BiomeDisplay,
    string RichnessName,
    string GravityName,
    string SpecialsText,
    bool IsCapital,
    int Population,
    int MaxPopulation,
    int Strikers,
    int NetCredits,
    int MarinesCount,
    int MarinesCapacity,
    int SecurityPercent,
    int MoralePercent,
    int PollutionPercent,
    int NetFood,
    int ResearchOutput,
    int ProductionOutput,
    int FocusId,
    string FocusLabel,
    int BuildKey,
    string BuildTemplateName,
    bool Autobuild,
    bool IsFlagged,
    bool IsBlockaded,
    string CurrentBuildName,
    string CurrentBuildIcon,
    string CurrentBuildEta,
    bool CanBuyCurrent,
    bool IsCurrentBought,
    int BuyoutCost,
    bool IsCurrentProject,
    List<F3EmpireQueueThumb> QueuedItems,
    List<F3EmpireWarning> Warnings,
    bool AutoCleanupActive = false,
    int PollutionDowngradeEta = 0,
    int PopGrowthEta = 0,
    int CurrentProdEta = 0,
    bool IsIdle = false,
    bool IsInRevolt = false,
    int HostileThreatCount = 0,
    int HostileThreatMinEta = 0
);

public sealed record F3EmpireQueueThumb(int Index, string Name, string Icon);

public sealed record F3EmpireWarning(string Icon, string Tooltip);

public sealed record F3ResearchOverview(
    string? CurrentResearchKey,
    string? FutureResearchKey,
    float ResearchOutput,
    float StockPoints,
    string AdvisorRaceFolder,
    string AdvisorPortraitPath,
    List<string> FuturePathKeys,
    List<string> QueueKeys,
    List<F3TechNode> Nodes,
    List<string>? TargetKeys = null,
    int QueueExact = -1,
    Dictionary<string, List<string>>? RemovalImpact = null,
    List<F3PlanGoal>? Plan = null,
    string BranchRule = "one"
);

public sealed record F3TechNode(
    string Key,
    string Name,
    string Description,
    string Icon,
    int X,
    int Y,
    uint Cost,
    string State,
    float Progress,
    float ProjectedProgress,
    int TurnsLeft,
    bool IsBranched,
    int SelectedBranch,
    bool IsFutureTech,
    List<string> Requires,
    List<string> Children,
    List<string> Recommendations,
    List<F3TechApp> BaseUnlocks,
    List<F3TechBranch> Branches,
    int PathSteps = 0,
    int PathTurns = 0
);

public sealed record F3TechBranch(int BranchIndex, bool IsKnown, List<F3TechApp> Apps);

public sealed record F3TechApp(
    string Key,
    string Name,
    string Description,
    string Icon,
    string DetailIcon,
    string AppType,
    string Category,
    List<string> Tags,
    List<MpRunDto> DescriptionRuns,
    List<List<MpRunDto>> PositiveRuns,
    List<List<MpRunDto>> NegativeRuns
);

public sealed record F3DiplomacyOverview(int LocalCivId, List<F3DiplomacyRace> Races,
    bool LocalRepulsive = false);

public sealed record F3DiplomacyRace(
    int CivId,
    string Name,
    string RaceKey,
    string RaceAssetFolder,
    string ColorHex,
    string LogoPath,
    string ThumbnailPath,
    string BigPortraitPath,
    bool IsLocal,
    bool IsAlive,
    bool HasContact,
    bool CanAudience,
    string LeaderName,
    string CapitalName,
    string DiplomaticStatus,
    string DiplomaticStatusLabel,
    float Disposition,
    string DispositionToneLabel,
    int KnownColoniesCount,
    int KnownFleetsCount,
    bool HasClassifiedInfo,
    int TotalPopulation,
    int TotalMarines,
    int Credits,
    string TreatiesSummary,
    List<F3ActiveTreaty> ActiveTreaties,
    List<F3RacialTrait> RacialTraits,
    List<F3CivRelationEdge> Relations,
    bool CanDeclareWar
);

public sealed record F3RacialTrait(string Icon, string Name, string Description);

public sealed record F3ActiveTreaty(
    int DealId,
    string TypeKey,
    string Name,
    string Description,
    string Icon,
    string ParameterLegend,
    bool IsBreakable,
    string BreakLabel,
    string Direction
);

public sealed record F3CivRelationEdge(
    int OtherCivId,
    string OtherName,
    string OtherRaceFolder,
    string OtherColorHex,
    string OtherLogoPath,
    bool IsKnownByLocal,
    int RelationCode
);

public sealed record F3AudienceState(
    int TargetCivId,
    string TargetName,
    string TargetRaceFolder,
    string TargetColorHex,
    string TargetLogoPath,
    string TargetBigPortraitPath,
    string LeaderName,
    string CapitalName,
    int KnownColoniesCount,
    int KnownFleetsCount,
    bool HasClassifiedInfo,
    int TotalPopulation,
    int TotalMarines,
    int TargetCredits,
    int LocalCredits,
    string LocalName,
    string LocalRaceFolder,
    string LocalColorHex,
    string LocalLogoPath,
    string DiplomaticStatus,
    string DiplomaticStatusLabel,
    float Disposition,
    string DispositionToneLabel,
    bool IsAtWar,
    bool CanDeclareWar,
    string GreetingText,
    List<F3ActiveTreaty> ActiveTreaties,
    List<F3ActiveTreaty> BreakableTreaties,
    List<F3DeclarationOption> Declarations,
    List<F3NegotiationOption> OfferOptions,
    List<F3NegotiationOption> DemandOptions,
    string RepulsiveReason = ""
);

public sealed record F3DeclarationOption(
    string Key,
    string Label,
    string Description,
    bool Available,
    string UnavailableReason
);

public sealed record F3NegotiationOption(
    string TypeKey,
    string Label,
    string Description,
    string Icon,
    bool Available,
    string UnavailableReason,
    bool IsSymmetric,
    string ParamKind,
    int MaxAmount,
    List<F3Option> Choices,
    bool IsUniqueInDeal
);

public sealed record F3AudienceActionResult(
    bool Accepted,
    string ResponseText,
    F3AudienceState Audience,
    bool HangUp = false          // la IA cerró la audiencia (AUDIENCE_END_SESSION)
);
