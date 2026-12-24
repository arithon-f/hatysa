using System.Reflection;
using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Espionage;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.RandomEvents;
using Backend.Research;
using Backend.Settlements;

namespace MooServer;

// Métodos JSON-RPC de la Fase 2 (Colony, Fleets, Known Planets).
// Todos los tipos y helpers de esta fase llevan prefijo F2.
public sealed partial class GameSession
{
    private partial bool TryDispatchFase2(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "colony_get_view":
                result = F2GetColonyView(Program.GetRequiredInt(p, "colonyId"));
                return true;

            case "colony_set_focus":
                result = F2SetColonyFocus(
                    Program.GetRequiredInt(p, "colonyId"),
                    F3RequireFocus(p));
                return true;

            case "colony_set_build_template":
                result = F2SetColonyBuildTemplate(
                    Program.GetRequiredInt(p, "colonyId"),
                    F3RequireBuildKey(p));
                return true;

            case "colony_set_autobuild":
                result = F2SetColonyAutobuild(
                    Program.GetRequiredInt(p, "colonyId"),
                    Program.GetBool(p, "enabled", false));
                return true;

            case "colony_set_auto_cleanup":
                result = F2SetColonyAutoCleanup(
                    Program.GetRequiredInt(p, "colonyId"),
                    Program.GetBool(p, "enabled", false));
                return true;

            case "colony_set_visible_queue":
                result = F2SetColonyVisibleQueue(
                    Program.GetRequiredInt(p, "colonyId"),
                    Program.GetBool(p, "enabled", true));
                return true;

            case "colony_move_worker":
                result = F2MoveColonyWorker(
                    Program.GetRequiredInt(p, "colonyId"),
                    Program.GetRequiredInt(p, "fromWorkType"),
                    Program.GetRequiredInt(p, "tileIndex"),
                    Program.GetRequiredInt(p, "toWorkType"),
                    Program.GetBool(p, "moveInBulk", false));
                return true;

            case "colony_scrap_structure":
                result = F2ScrapColonyStructure(
                    Program.GetRequiredInt(p, "colonyId"),
                    Program.GetString(p, "structureKey") ?? throw new ArgumentException("structureKey required"));
                return true;

            case "colony_preview_rename_system":
                result = F2PreviewRenameSystem(
                    Program.GetRequiredInt(p, "colonyId"),
                    Program.GetString(p, "newName") ?? string.Empty);
                return true;

            case "colony_rename_system":
                result = F2RenameSystem(
                    Program.GetRequiredInt(p, "colonyId"),
                    Program.GetString(p, "newName") ?? string.Empty);
                return true;

            case "fleets_get_list":
                result = F2GetFleetsList();
                return true;

            case "planets_get_known":
                result = F2GetKnownPlanets(
                    Program.GetBool(p, "onlyFlagged", false),
                    Program.GetString(p, "civFilterRaceKey"));
                return true;

            case "planets_set_flag":
                result = F2SetPlanetFlag(
                    Program.GetRequiredInt(p, "planetId"),
                    Program.GetBool(p, "flagged", true),
                    Program.GetBool(p, "onlyFlagged", false),
                    Program.GetString(p, "civFilterRaceKey"));
                return true;

            default:
                result = null;
                return false;
        }
    }

    // MARK: - Colony View & Mutations

    private F2ColonyViewDto F2GetColonyView(int colonyId)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        var col = u.GetObject<Colony>(colonyId) ?? throw new ArgumentException($"Colony {colonyId} not found.");
        var planet = col.ColonizedPlanet;
        bool isOwn = col.Owner.ID == localCiv.ID;
        if (isOwn) AdaColoniasNuevas(localCiv);   // GameSession.Adaptive.cs
        var starCivs = planet.homeStar.GetCivilizations().ToList();
        bool canRenameSystem = isOwn && starCivs.Count == 1 && starCivs[0].ID == localCiv.ID;
        string ownerFolder = ResolveRaceAssetFolder(col.Owner.race);
        string shipFolder = ResolveShipAssetFolder(col.Owner.race);

        // Ordenación idéntica a SWFPlanetBasis.RefreshPlanet()
        var playerColonies = localCiv.colonies
            .OrderBy(c => c.ColonizedPlanet.homeStar.Name, StringComparer.OrdinalIgnoreCase)
            .ThenBy(c => c.ColonizedPlanet.orbitIndex)
            .ToList();
        int colIdx = playerColonies.FindIndex(c => c.ID == col.ID);
        int? prevColId = null;
        int? nextColId = null;
        if (playerColonies.Count > 1 && colIdx >= 0)
        {
            prevColId = playerColonies[(colIdx - 1 + playerColonies.Count) % playerColonies.Count].ID;
            nextColId = playerColonies[(colIdx + 1) % playerColonies.Count].ID;
        }

        // Métricas superiores (exactas a SWFPlanet.UpdateColonyProductionValues)
        int netCredits = (int)((col.GetCreditOutput() - col.GetUpkeepValue()) * (1f - (col.IsBlockaded ? Colony.BLOCKADE_INCOME_HIT : 0f)));
        int marinesCount = (int)Math.Floor(col.MarinesCount);
        int marinesCap = (int)Math.Floor(col.GetMarinesCapacity());
        int securityLevel = F2GetSecurityLevel(col);
        int moralePct = (int)Math.Round(col.Morale * 100f);

        int pollution = (int)Math.Round((double)planet.Pollution);
        int pollutionCap = planet.Size?.pollutionCapacity ?? 300;
        float pollutionNet = col.GetPollutionProduced() - planet.GetPollutionAbsorption() - (float)Math.Floor(col.autoCleanupPollution);
        int pollutionDelta = (int)Math.Round(pollutionNet);
        // Lo que de verdad se limpia este turno en una colonia propia: no más de lo que hay y lo que se genera
        // (en una ajena el motor corrige por dificultad, y en una anomalía temporal no se limpia nada)
        var (_, genera, limpia) = ColCuentaContaminacion(col);
        int pollutionCleaned = !isOwn || col.inTimeAnomaly() ? 0 : (int)Math.Round(Math.Min(-limpia, genera + pollution));

        // Opciones de Autobuild Template y Colony Focus
        var abTemplates = new List<F2OptionDto>();
        var rawTemplates = SerializedData<AutoBuildQueue>.ToArray();
        for (int i = 0; i < rawTemplates.Length; i++)
        {
            abTemplates.Add(new F2OptionDto(i, LocalizeOrRaw(rawTemplates[i].name)));
        }

        var focusOptions = new List<F2OptionDto>
        {
            new((int)Colony.FocusType.Food, F2CleanLabel("FE_FOOD", "Food")),
            new((int)Colony.FocusType.Research, F2CleanLabel("FE_RESEARCH", "Research")),
            new((int)Colony.FocusType.Production, F2CleanLabel("FE_PRODUCTION", "Production")),
            new((int)Colony.FocusType.Balanced, F2CleanLabel("FE_BALANCED", "Balanced")),
            new((int)Colony.FocusType.CleanProduction, F2CleanLabel("FE_CLEAN_PRODUCTION", "Clean Production")),
            new((int)Colony.FocusType.ProductionEarly, F2CleanLabel("FE_GROWTH", "Growth")),
            new((int)Colony.FocusType.Manual, F2CleanLabel("FE_MANUAL", "Manual")),
        };

        // Investigación actual (o cura de plaga/supernova)
        int resPoints = (int)Math.Floor(col.GetResearchPoints());
        string resName = string.Empty;
        int resTurns = -1;
        float resProg = 0f;
        float resProj = 0f;

        var plagueEv = u.activeRandomEvents.OfType<PlagueEvent>().FirstOrDefault(r => r.targetCiv == col.Owner && r.targetColony == col);
        var supernovaEv = u.activeRandomEvents.OfType<SupernovaEvent>().FirstOrDefault(r => r.targetStar.GetColonies().Contains(col));
        if (plagueEv != null)
        {
            resName = LocalizeOrRaw(plagueEv.cureName);
            resTurns = plagueEv.ETA;
            resProg = plagueEv.Progress;
            resProj = plagueEv.ProjectedProgress;
        }
        else if (supernovaEv != null)
        {
            resName = LocalizeOrRaw(supernovaEv.cureName);
            resTurns = supernovaEv.ETA;
            resProg = supernovaEv.Progress;
            resProj = supernovaEv.ProjectedProgress;
        }
        else if (col.Owner.research?.CurrentResearch is Technology curTech)
        {
            resName = LocalizeOrRaw(col.Owner.research.GetCurrentResearchName());
            resTurns = col.Owner.GetTechResearchETA(curTech);
            resProg = col.Owner.GetTechCurrentProgress(curTech);
            resProj = col.Owner.GetTechProjectedProgress(curTech);
        }

        // Comida y crecimiento
        int foodDelta = (int)Math.Floor(col.TurnFoodDelta);
        float reqLife = col.GetRequiredLifePoints();
        float accLife = col.GetAccumulatedLifePoints();
        float foodProg = reqLife > 0.001f ? Math.Clamp(accLife / reqLife, 0f, 1f) : 0f;
        float foodProj = reqLife > 0.001f ? Math.Clamp((accLife + col.TurnFoodDelta) / reqLife, 0f, 1f) : 0f;
        int growthEta = col.GetPopulationGrowthETA();
        string foodStatus = col.Population >= col.MaxPopulation
            ? "Max Pop"
            : growthEta > 0
                ? "Growing"
                : growthEta < 0
                    ? "Starving"
                    : "Stagnant";

        // Producción actual y cola
        float prodFloat = col.GetProductionPoints();
        int prodPoints = (int)Math.Floor(prodFloat);
        var qItems = col.GetProductionQueueItems();
        var queueDtos = new List<F2QueueItemDto>();
        for (int i = 0; i < qItems.Count; i++)
        {
            var qi = qItems[i];
            var b = qi.Buildable;
            if (b == null) continue;
            string itemType = b switch
            {
                ColonyStructureType => "structure",
                ShipBlueprint or ShipMassProductionItem or ShipRaceProductionItem => "ship",
                ColonyProject => "project",
                _ => b.GetTypeAsString()
            };
            int quantity = ColaCantidadDe(b);
            int turns = i == 0 ? col.GetCurrentProductionETA() : qi.Item.GetProductionETADisplay(col);
            float prog = Math.Clamp(qi.Item.GetCurrentProductionProgress(col), 0f, 1f);
            float proj = Math.Clamp(qi.Item.GetFutureProductionProgress(col), 0f, 1f);
            int buyPrice = (int)Math.Ceiling(col.GetBuyingPrice(b));
            bool canBuy = i == 0 && col.CanBuy() && b.CanBuy();
            queueDtos.Add(new F2QueueItemDto(
                Index: i,
                ItemType: itemType,
                Key: b.GetIdentifierAsString(),
                BlueprintId: ColaDiseno(b),
                Name: ColaNombre(b),
                Icon: b.GetIcon(shipFolder, "holographic") ?? string.Empty,
                TurnsLeft: turns,
                Progress: prog,
                ProjectedProgress: proj,
                BuyoutCost: buyPrice,
                CanBuy: canBuy,
                IsBought: qi.Item.IsBought,
                IsRepeating: qi.isRepeating() && quantity == 1,
                Quantity: quantity,
                MaxQuantity: isOwn && !qi.Item.IsBought ? ColaMaximo(col, b, enMotor: true) : 1,
                Race: ColaRaza(b)?.key,
                RaceName: ColaRaza(b) is { } r ? LocalizeOrRaw(r.Name) : null
            ));
        }

        string curProdName = queueDtos.Count > 0
            ? (queueDtos[0].Quantity > 1 ? $"{queueDtos[0].Name} ×{queueDtos[0].Quantity}" : queueDtos[0].Name)
            : "Idle";
        int curProdTurns = queueDtos.Count > 0 ? queueDtos[0].TurnsLeft : -1;
        float curProdProg = queueDtos.Count > 0 ? queueDtos[0].Progress : 0f;
        float curProdProj = queueDtos.Count > 0 ? queueDtos[0].ProjectedProgress : 0f;

        // Slots de trabajadores (Research=2, Food=1, Production=0)
        var resSlots = F2BuildWorkerSlots(planet, col, ProductionSquare.SquareType.Research, ownerFolder);
        var foodSlots = F2BuildWorkerSlots(planet, col, ProductionSquare.SquareType.Food, ownerFolder);
        var prodSlots = F2BuildWorkerSlots(planet, col, ProductionSquare.SquareType.Industry, ownerFolder);

        // Planet Info
        int sizeLevel = planet.Size?.level ?? 3;
        int sizeRating = Math.Clamp(sizeLevel, 1, 5);
        string biomeClass = planet.Biome?.classType ?? string.Empty;
        int biomeRating = F2BiomeRating(biomeClass);
        string mineralKey = planet.MineralRichness?.key ?? string.Empty;
        int mineralRating = F2MineralRating(mineralKey);
        var specials = F2BuildPlanetSpecials(planet, planet.planetaryResources, tips: true);

        // Estructuras construidas
        var structures = col.GetStructures().Select(s => new F2StructureDto(
            Key: s.key,
            Name: LocalizeOrRaw(s.GetName()),
            Description: LocalizeOrRaw(s.GetDescription()),
            Icon: s.GetIcon(shipFolder, "holographic") ?? string.Empty,
            Upkeep: s.GetUpkeepValue(),
            ScrapValue: (int)Math.Round(s.GetScrapValue(col)),
            CanScrap: isOwn && s.CanBeScrapped() && !s.nonBuildable,
            Categories: s.GetStructureTypes()
        )).ToList();

        // Disponibles para construir
        var queuedKeys = queueDtos.Select(q => q.Key).ToHashSet();
        var availStructs = new List<F2BuildableDto>();
        var availShips = new List<F2BuildableDto>();
        var availProjs = new List<F2BuildableDto>();
        if (isOwn)
        {
            foreach (var s in col.GetAvailableStructures())
            {
                float cost = col.GetProductionCost(s);
                availStructs.Add(new F2BuildableDto(
                    "structure", s.key, null, LocalizeOrRaw(s.GetName()), LocalizeOrRaw(s.GetDescription()),
                    cost, s.GetUpkeepValue(), col.GetProductionETA(s),
                    s.GetIcon(shipFolder, "holographic") ?? string.Empty,
                    queuedKeys.Contains(s.GetIdentifierAsString()), s.GetStructureTypes()));
            }
            // Grupo (cancelado a medias): costo y turnos del grupo entero
            void nave(IBuildable b, int max, int group = 0) => availShips.Add(new F2BuildableDto(
                "ship", b.GetIdentifierAsString(), ColaDiseno(b), ColaNombre(b), LocalizeOrRaw(b.GetDescription()),
                col.GetProductionCost(b), b.GetUpkeepValue(), col.GetProductionETA(b),
                b.GetIcon(shipFolder, "holographic") ?? string.Empty,
                false, new[] { b.GetStructureType() },
                MaxBulkCount: max, Race: ColaRaza(b)?.key, Group: group, Progress: Math.Clamp(col.GetProductionProgress(b.GetIdentifierAsString()), 0f, 1f)));
            foreach (var g in ColaAbandonados(col)) nave(g, ColaDisponibles(col, g.Blueprint, g.GetPassengerRace()), g.GetPackSize());
            foreach (var b in col.GetAvailableShips())
            {
                if (ColaDiseno(b) is not int id || u.GetObject<ShipBlueprint>(id) is not { } bp) continue;
                int max = ColaDisponibles(col, bp, ColaRaza(b));
                if (max < 1 && bp.hull.civilianRequired) continue;   // los colonos que quedan ya van en naves de la cola
                nave(b, Math.Max(1, max));
            }
            foreach (var pr in col.GetAvailableProjects())
            {
                float cost = col.GetProductionCost(pr);
                availProjs.Add(new F2BuildableDto(
                    "project", pr.key, null, LocalizeOrRaw(pr.GetName()), LocalizeOrRaw(pr.GetDescription()),
                    cost, pr.GetUpkeepValue(), col.GetProductionETA(pr),
                    pr.GetIcon(shipFolder, "holographic") ?? string.Empty,
                    queuedKeys.Contains(pr.GetIdentifierAsString()), new[] { pr.GetStructureType() }));
            }
        }

        // Eventos activos de la colonia
        var events = F2BuildColonyEvents(planet, col);

        return ColaCombinar(col, shipFolder, new F2ColonyViewDto(
            Id: col.ID,
            PlanetId: planet.ID,
            StarId: planet.homeStar.ID,
            StarName: LocalizeOrRaw(planet.homeStar.Name),
            Name: LocalizeOrRaw(planet.Name),
            BiomeKey: planet.Biome?.key ?? "biome_terran",
            OwnerCivId: col.Owner.ID,
            OwnerRaceAssetFolder: ownerFolder,
            IsPlayerOwned: isOwn,
            CanRenameSystem: canRenameSystem,
            PrevColonyId: prevColId,
            NextColonyId: nextColId,
            ColonyIndex: colIdx,
            TotalPlayerColonies: playerColonies.Count,
            Population: col.Population,
            MaxPopulation: col.MaxPopulation,
            Strikers: col.Strikers,
            NetCredits: netCredits,
            MarinesCount: marinesCount,
            MarinesCapacity: marinesCap,
            SecurityLevel: securityLevel,
            MoralePercent: moralePct,
            Pollution: pollution,
            PollutionCapacity: pollutionCap,
            PollutionNetPerTurn: pollutionDelta,
            PollutionCleaned: pollutionCleaned,
            AutobuildTemplateIndex: col.buildKey,
            AutobuildTemplates: abTemplates,
            AutobuildReason: isOwn ? AdaMotivoActual(col) : null,
            Focus: (int)col.Focus,
            FocusOptions: focusOptions,
            ShowQueue: col.Owner.visibleQueue,
            UseAutobuild: col.Autobuild,
            AutoCleanup: col.isAutoCleanup,
            AutoCleanupActive: col.autoCleanupPollution > 0f,
            ResearchPoints: resPoints,
            CurrentResearchName: resName,
            CurrentResearchTurns: resTurns,
            CurrentResearchProgress: Math.Clamp(resProg, 0f, 1f),
            CurrentResearchProjectedProgress: Math.Clamp(resProj, 0f, 1f),
            ResearchSlots: resSlots,
            FoodNetDelta: foodDelta,
            FoodStatus: foodStatus,
            FoodGrowthTurns: growthEta,
            FoodGrowthProgress: foodProg,
            FoodGrowthProjectedProgress: foodProj,
            FoodSlots: foodSlots,
            ProductionPoints: prodPoints,
            ProductionRate: prodFloat,
            ProductionCarry: col.AccumProductionPoints,
            CurrentProductionName: curProdName,
            CurrentProductionTurns: curProdTurns,
            CurrentProductionProgress: curProdProg,
            CurrentProductionProjectedProgress: curProdProj,
            ProductionSlots: prodSlots,
            PlayerCredits: (int)localCiv.billionCredits,
            CanBuyCurrent: col.CanBuy(),
            Queue: queueDtos,
            AvailableStructures: availStructs,
            AvailableShips: availShips,
            AvailableProjects: availProjs,
            SizeName: LocalizeOrRaw(planet.Size?.name ?? "Medium"),
            SizeRating: sizeRating,
            BiomeName: LocalizeOrRaw(planet.Biome?.name ?? "Terran"),
            BiomeRating: biomeRating,
            MineralName: LocalizeOrRaw(planet.MineralRichness?.name ?? "Abundant"),
            MineralRating: mineralRating,
            Gravity: F2FormatGravity(planet.GetGravityLevel()),
            GravityBad: col.RequiresGravityGenerators(),
            Specials: specials,
            Structures: structures,
            Events: events
        ));
    }

    private F2ColonyViewDto F2SetColonyFocus(int colonyId, int focus)
    {
        var col = F2RequireOwnedColony(colonyId);
        ColaExigirSinRevuelta(col);
        var server = RequireServer();
        var action = new ActionChangeColonyFocus(col, (Colony.FocusType)focus);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return F2GetColonyView(colonyId);
    }

    private F2ColonyViewDto F2SetColonyBuildTemplate(int colonyId, int buildKey)
    {
        var col = F2RequireOwnedColony(colonyId);
        var server = RequireServer();
        var action = new ActionSetColonyBuildKey(col, buildKey);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return F2GetColonyView(colonyId);
    }

    private F2ColonyViewDto F2SetColonyAutobuild(int colonyId, bool enabled)
    {
        var col = F2RequireOwnedColony(colonyId);
        ColaExigirSinRevuelta(col);
        var server = RequireServer();
        var action = new SetAutobuildStatus(col.Owner.ID, col.ID, enabled);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return F2GetColonyView(colonyId);
    }

    private F2ColonyViewDto F2SetColonyAutoCleanup(int colonyId, bool enabled)
    {
        var col = F2RequireOwnedColony(colonyId);
        var server = RequireServer();
        var action = new ActionAutoCleanup(col, enabled);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return F2GetColonyView(colonyId);
    }

    private F2ColonyViewDto F2SetColonyVisibleQueue(int colonyId, bool enabled)
    {
        var col = F2RequireOwnedColony(colonyId);
        var server = RequireServer();
        var action = new ActionVisibleQueue(col.Owner.ID, enabled);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        if (!enabled) ColaExt(col.ID).Clear();   // como la cola del motor de esta colonia, que se vacía aquí abajo
        if (!enabled && col.ProductionQueue.Length > 1)
        {
            var cur = col.CurrentProductionItem?.Buildable;
            bool repite = col.CurrentProductionItem?.isRepeating() == true;
            var clear = new ClearQueue(col);
            clear.senderPlayerID = _localPlayerId;
            server.RunAndBroadcast(clear);
            if (col.CurrentProductionItem == null && cur != null)
            {
                GameAction? reAdd = cur switch
                {
                    ColonyStructureType st => new QueueStructure(col, st),
                    ShipBlueprint sb => new QueueShip(col, sb),
                    ShipMassProductionItem smp when smp.Blueprint != null =>
                        new QueueMassProduction(col, smp.Blueprint, smp.GetPackSize(), smp.GetPassengerRace()?.key ?? string.Empty),
                    ShipRaceProductionItem srp when srp.Blueprint != null && srp.Race != null =>
                        new QueueRaceShip(col, srp.Blueprint, srp.Race),
                    ColonyProject pr => new QueueProject(col, pr),
                    _ => null
                };
                if (reAdd != null)
                {
                    reAdd.senderPlayerID = _localPlayerId;
                    server.RunAndBroadcast(reAdd);
                    if (repite && col.CurrentProductionItem != null) ColaEnviar(new RepeatProduction(col, 0, true));
                }
            }
        }
        DrainNetworkPackets();
        return F2GetColonyView(colonyId);
    }

    private F2ColonyViewDto F2MoveColonyWorker(int colonyId, int fromWorkType, int tileIndex, int toWorkType, bool moveInBulk)
    {
        var col = F2RequireOwnedColony(colonyId);
        if (fromWorkType == toWorkType)
            return F2GetColonyView(colonyId);

        var from = (Colony.WorkType)fromWorkType;
        var to = (Colony.WorkType)toWorkType;
        var fromSqType = F2WorkTypeToSquareType(from);
        var toSqType = F2WorkTypeToSquareType(to);
        if (fromSqType == ProductionSquare.SquareType.None || toSqType == ProductionSquare.SquareType.None)
            return F2GetColonyView(colonyId);

        var grid = col.ColonizedPlanet.productionGrid;
        if (grid == null || !grid.SquareListContainer.TryGetValue(fromSqType, out var squares))
            return F2GetColonyView(colonyId);

        // Colony.RunAction ignora el movimiento durante una revuelta: mejor avisar que no hacer nada.
        if (col.IsInRevolt)
            throw new InvalidOperationException("Workers can't be reassigned while the colony is in revolt.");

        // Localizar el slot por su Index real (sin mezclar posición de lista con .Index).
        // Si ya no hay trabajador ahí (vista desactualizada), se rechaza en vez de mover a otro.
        int sqPos = squares.FindIndex(s => s.Index == tileIndex);
        if (sqPos < 0 || !squares[sqPos].HasWorker)
            throw new InvalidOperationException("That worker has already moved. Try again.");

        var citizens = grid.GetCitizensFrom(fromSqType);
        var targetOccupant = squares[sqPos].Occupant;
        int citizenPos = citizens.IndexOf(targetOccupant);
        if (citizenPos < 0)
            return F2GetColonyView(colonyId);

        // Resguardo si el destino tuviera más ocupantes que casillas disponibles (caso anómalo por degradación).
        int availTo = ProductionGrid.GetAvailableTiles(col.ColonizedPlanet, toSqType, col.Owner);
        int currentTo = grid.GetCitizenCount(toSqType);
        if (availTo > 0 && currentTo > availTo)
            return F2GetColonyView(colonyId);

        // En modo bulk, Colony.cs indexa GetCitizensFrom(fromSqType); en modo simple usa squares[tileIndex] y s.Index.
        bool useBulk = moveInBulk && citizenPos < citizens.Count - 1;
        int actionIdx;
        if (useBulk)
        {
            actionIdx = citizenPos;
        }
        else if (squares[sqPos].Index == sqPos)
        {
            actionIdx = sqPos;
        }
        else
        {
            // Si el grid no estuviera compactado y es el último ciudadano, bulk con citizenPos mueve solo ese.
            useBulk = true;
            actionIdx = citizenPos;
        }

        var server = RequireServer();
        var removeAction = new ActionUpdateProductionWorkers(col.ID, ActionUpdateProductionWorkers.Type.Remove, from, actionIdx, Colony.WorkType.None, useBulk);
        removeAction.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(removeAction);

        var moveAction = new ActionUpdateProductionWorkers(col.ID, ActionUpdateProductionWorkers.Type.Move, from, actionIdx, to, useBulk);
        moveAction.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(moveAction);

        DrainNetworkPackets();
        return F2GetColonyView(colonyId);
    }

    private F2RenameSystemPreviewDto F2PreviewRenameSystem(int colonyId, string newName)
    {
        var u = RequireUniverse();
        var col = F2RequireOwnedColony(colonyId);
        var planet = col.ColonizedPlanet;
        var star = planet.homeStar;

        // Mismo rechazo que F2RenameSystem: un sistema compartido no se renombra, así que tampoco se autoriza la vista previa
        var starCivs = star.GetCivilizations().ToList();
        if (starCivs.Count != 1 || starCivs[0].ID != RequireLocalCiv().ID)
            throw new InvalidOperationException("Cannot rename a system shared with another civilization.");

        string raw = (newName ?? string.Empty).Normalize(System.Text.NormalizationForm.FormC);
        string trimmed = raw.Trim();
        string normalized = trimmed.ToLowerInvariant();

        // Compara contra todas las estrellas del universo (salvo la propia), como SWFPopupRenameSystem.UpdateNames.
        bool nameExists = !string.IsNullOrEmpty(normalized) && u.Stars.Any(s =>
            s != star &&
            (s.Name ?? string.Empty).Normalize(System.Text.NormalizationForm.FormC).Trim().ToLowerInvariant() == normalized);

        string previewName = string.IsNullOrEmpty(trimmed)
            ? LocalizeOrRaw(planet.Name)
            : F2FormatPlanetPreview(planet, raw);

        bool canConfirm = !string.IsNullOrEmpty(trimmed) && !nameExists;

        return new F2RenameSystemPreviewDto(
            PreviewName: previewName,
            NameExists: nameExists,
            CanConfirm: canConfirm
        );
    }

    private F2ColonyViewDto F2RenameSystem(int colonyId, string newName)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        var col = F2RequireOwnedColony(colonyId);
        var planet = col.ColonizedPlanet;
        var star = planet.homeStar;

        var starCivs = star.GetCivilizations().ToList();
        if (starCivs.Count != 1 || starCivs[0].ID != localCiv.ID)
            throw new InvalidOperationException("Cannot rename a system shared with another civilization.");

        string cleaned = (newName ?? string.Empty).Normalize(System.Text.NormalizationForm.FormC).Trim();
        if (cleaned.Length > 15)
            cleaned = cleaned.Substring(0, 15).Trim();
        if (string.IsNullOrEmpty(cleaned))
            throw new ArgumentException("System name cannot be empty.");

        string normalized = cleaned.ToLowerInvariant();
        bool duplicate = u.Stars.Any(s =>
            s != star &&
            (s.Name ?? string.Empty).Normalize(System.Text.NormalizationForm.FormC).Trim().ToLowerInvariant() == normalized);
        if (duplicate)
            throw new InvalidOperationException("A system with that name already exists.");

        var server = RequireServer();
        var action = new ActionRenameSystem(cleaned, star.ID);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return F2GetColonyView(colonyId);
    }

    private F2ColonyViewDto F2ScrapColonyStructure(int colonyId, string structureKey)
    {
        var col = F2RequireOwnedColony(colonyId);
        ColaExigirSinRevuelta(col);
        var server = RequireServer();
        var st = SerializedData<ColonyStructureType>.Get(structureKey)
            ?? throw new ArgumentException($"Unknown structure: {structureKey}");
        var action = new ScrapStructure(col, st);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return F2GetColonyView(colonyId);
    }

    // MARK: - Fleets List

    private F2FleetsListDto F2GetFleetsList()
    {
        var localCiv = RequireLocalCiv();
        string shipFolder = ResolveShipAssetFolder(localCiv.race);
        string raceColorHex = RaceColorHex(localCiv.race);

        int totalAttack = 0;
        int totalDefense = 0;
        var rows = new List<F2FleetRowDto>();

        foreach (var fleet in localCiv.fleets)
        {
            if (fleet.IsDeleted() || fleet.Ships.Count == 0) continue;

            bool stationed = !fleet.InTransit() && !fleet.IsDeparting();
            var navNode = stationed ? fleet.orbiting : fleet.FinalDestination;
            if (navNode == null) continue;

            var star = navNode.GetStar();
            string locName = F2GetNavNodeName(navNode, localCiv);
            string locIcon = F2GetNavNodeIcon(navNode, localCiv);
            bool locExplored = F2IsNavNodeExplored(navNode, localCiv);

            string statusKey = F2GetFleetStatusKey(fleet);
            string statusLabel = F2CleanLabel(statusKey, statusKey switch
            {
                "FLEET_STATUS_ARRIVING" => "Arriving",
                "FLEET_STATUS_BLOCKADING" => "Blockading",
                "FLEET_STATUS_GUARDING" => "Guarding",
                "FLEET_STATUS_WORKING" => "Working",
                _ => "Stationed"
            });
            int eta = stationed ? -1 : fleet.GetRemainingETA();

            int fleetAttack = 0;
            int fleetDefense = 0;
            var shipGroups = new List<F2FleetShipGroupDto>();
            var countsByBp = fleet.GetShipsCountByBlueprints();
            foreach (var kv in countsByBp)
            {
                var bp = localCiv.knownBlueprints.Find(b => b.ID == kv.Key)
                    ?? fleet.Ships.FirstOrDefault(s => !s.IsDeleted() && s.blueprint?.ID == kv.Key)?.blueprint;
                if (bp == null) continue;
                int atk = (int)bp.GetAttackRating();
                int def = (int)bp.GetDefenseRating();
                fleetAttack += atk * kv.Value;
                fleetDefense += def * kv.Value;
                shipGroups.Add(new F2FleetShipGroupDto(
                    BlueprintId: kv.Key,
                    Name: LocalizeOrRaw(bp.GetName()),
                    HullName: LocalizeOrRaw(bp.hull?.GetName() ?? "Ship"),
                    Icon: bp.hull?.GetIcon(shipFolder, "holographic") ?? string.Empty,
                    Count: kv.Value,
                    Attack: atk,
                    Defense: def
                ));
            }

            totalAttack += fleetAttack;
            totalDefense += fleetDefense;

            string fleetKind = F2ResolveFleetKind(fleet);

            // Mismas reglas que la acción «upgrade» (FlActionsFor): diseño obsoleto y en órbita de un lugar que permite mejorar
            int upgradable = 0;
            float upgradeCost = 0f, affordableCost = 0f;   // de la más barata a la más cara: cuántas alcanzan con los créditos de hoy
            int affordable = 0;
            int damaged = fleet.Ships.Count(x => !x.IsDeleted() && x.hullIntegrity < 1f);
            try
            {
                if (!fleet.automaticPathActive && fleet.IsOrbitingValidSettlementForUpgrade())
                    foreach (float cost in fleet.Ships.Where(x => !x.IsDeleted() && x.blueprint?.blueprintUpgradedBy != null)
                        .Select(x => x.blueprint.GetUpgradeCost()).OrderBy(c => c))
                    {
                        upgradable++;
                        upgradeCost += cost;
                        if (upgradeCost <= localCiv.billionCredits) { affordable++; affordableCost = upgradeCost; }
                    }
            }
            catch { upgradable = affordable = 0; }

            rows.Add(new F2FleetRowDto(
                Id: fleet.ID,
                Name: fleet.ToStringShort(),
                StarId: star?.ID,
                LocationNodeId: navNode.ID,
                LocationName: locName,
                LocationDetail: F2NavNodeDetail(navNode, stationed, localCiv),
                LocationIcon: locIcon,
                LocationIsExplored: locExplored,
                Status: statusLabel,
                Eta: eta,
                Attack: fleetAttack,
                Defense: fleetDefense,
                FleetKind: fleetKind,
                ShipCount: fleet.Ships.Count(s => !s.IsDeleted()),
                Ships: shipGroups,
                UpgradableCount: upgradable,
                AffordableCount: affordable,
                AffordableCost: (int)Math.Ceiling(affordableCost),
                StatusKey: FlStatusKey(fleet),
                DamagedCount: damaged
            ));
        }

        return new F2FleetsListDto(
            TotalAttack: totalAttack,
            TotalDefense: totalDefense,
            PlayerRaceColorHex: raceColorHex,
            Fleets: rows
        );
    }

    // MARK: - Known Planets

    private F2KnownPlanetsDto F2GetKnownPlanets(bool onlyFlagged, string? civFilterRaceKey)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();

        // Civilizaciones mayores (excluye la local), idéntico a SWFKnownPlanets.FillCivsData()
        var civs = new List<F2KnownPlanetCivDto>();
        foreach (var mc in u.MajorCivilizations)
        {
            if (mc.IsLocal() || mc.ID == localCiv.ID) continue;
            bool hasContact = localCiv.HasRelationshipWith(mc);
            civs.Add(new F2KnownPlanetCivDto(
                RaceKey: mc.race?.key ?? string.Empty,
                Name: hasContact ? LocalizeOrRaw(mc.Name) : "UNKNOWN",
                ColorHex: hasContact ? RaceColorHex(mc.race) : "#666666",
                LogoIcon: hasContact ? (mc.race?.logo ?? $"assets/races/{ResolveRaceAssetFolder(mc.race)}/logo.png") : "assets/races/UNKNOWN/logo.png",
                HasContact: hasContact
            ));
        }

        var knownList = localCiv.GetKnownPlanets()
            .Where(p => (!p.HasColony || p.ColonyData.owner != localCiv)
                && p.Biome?.icon != null && !p.PlanetBase.IsAsteroidField()
                && localCiv.IsPlanetVisited(p.PlanetBase))
            .OrderByDescending(p => p.EstimateMaxPopulation())
            .ToList();

        // Distancia en turnos desde la capital (idéntico a SWFKnownPlanets.GetETAToCapital)
        Dictionary<NavigationNode, float>? etaMap = null;
        try
        {
            var mainCol = localCiv.GetMainColony();
            if (mainCol?.ColonizedPlanet != null)
            {
                float speed = localCiv.GetColonyTravelSpeed();
                if (speed > 0.001f)
                    etaMap = FleetHelper.GetETAToAll(localCiv, speed, mainCol.ColonizedPlanet);
            }
        }
        catch { etaMap = null; }

        // Planificador de colonización: turnos desde la colonia propia más cercana, a la velocidad de las naves colonia
        var nearestEta = new Dictionary<NavigationNode, float>();
        try
        {
            float colSpeed = localCiv.GetColonyTravelSpeed();
            if (colSpeed > 0.001f)
            {
                // Una sola búsqueda desde todas las colonias a la vez, con las reglas de paso de FleetHelper.GetETAToAll
                // (una por colonia tardaba más de 1 s en imperios grandes)
                var pend = new PriorityQueue<NavigationNode, float>();
                var origins = localCiv.Colonies.Where(c => c?.ColonizedPlanet != null).Select(c => (NavigationNode)c.ColonizedPlanet).ToHashSet();
                foreach (var o in origins) { nearestEta[o] = 0f; pend.Enqueue(o, 0f); }
                while (pend.TryDequeue(out var node, out float cost))
                {
                    if (cost > nearestEta[node] || node is Anomaly || !node.WasDiscovered(localCiv)) continue;
                    if (node is Planet && !origins.Contains(node)) continue;
                    foreach (var next in node.connections)
                    {
                        float c = cost + Fleet.CalcJumpETA(localCiv, node, next, colSpeed);
                        if (float.IsInfinity(c) || (nearestEta.TryGetValue(next, out float cur) && c >= cur)) continue;
                        nearestEta[next] = c;
                        pend.Enqueue(next, c);
                    }
                }
            }
        }
        catch { nearestEta.Clear(); }

        // Puntaje del asesor (Planet.GetRating) escalado 0–100 contra el mejor planeta que hoy se puede colonizar
        // (sin ninguno, contra el mejor conocido); los mejores que él, ocupados o no colonizables, quedan en 100.
        // Un planeta custodiado no se puede colonizar hoy: no sirve de referencia y su puntaje queda en un cuarto
        var colonizables = new HashSet<int>();
        var ratings = new Dictionary<int, float>();
        var guardias = knownList.ToDictionary(kp => kp.ID, kp => F2Guardia(kp, localCiv));
        foreach (var kp in knownList)
        {
            try { ratings[kp.ID] = kp.PlanetBase.GetRating(localCiv); } catch { ratings[kp.ID] = 0f; }
            try { if (F2Colonizable(kp, localCiv)) colonizables.Add(kp.ID); } catch { }
        }
        float bestRating = colonizables.Where(id => guardias[id] == null).Select(id => ratings[id]).DefaultIfEmpty(0f).Max();
        if (bestRating <= 0.001f) bestRating = ratings.Values.DefaultIfEmpty(0f).Max();

        var flaggedIds = localCiv.flaggedPlanets.Select(fp => fp.ID).ToHashSet();
        var rows = new List<F2KnownPlanetRowDto>();

        foreach (var kp in knownList)
        {
            bool isFlagged = flaggedIds.Contains(kp.ID);
            if (onlyFlagged && !isFlagged) continue;

            string? ownerRaceKey = kp.knownColony?.Owner?.race?.key;
            bool desconocido = GnnDesconocida(localCiv, kp.knownColony?.Owner);   // GameSession.Gnn.cs
            if (!string.IsNullOrEmpty(civFilterRaceKey))
            {
                if (!string.Equals(ownerRaceKey, civFilterRaceKey, StringComparison.OrdinalIgnoreCase))
                    continue;
            }

            int dist = -1;
            if (etaMap != null && etaMap.TryGetValue(kp.NavNode, out float etaVal) && etaVal > 0f && !float.IsInfinity(etaVal))
            {
                dist = (int)Math.Ceiling(etaVal);
            }

            int maxPop = (int)Math.Round(kp.EstimateMaxPopulation());
            int sizeLevel = kp.Size?.level ?? 3;
            int sizeRating = Math.Clamp(sizeLevel, 1, 5);
            int biomeRating = F2BiomeRating(kp.Biome?.classType ?? string.Empty);
            int mineralRating = F2MineralRating(kp.MineralRichness?.key ?? string.Empty);
            var specials = F2BuildPlanetSpecials(kp.PlanetBase, kp.PlanetaryResources);

            // Colonizable según lo que el jugador conoce
            bool colonizable = colonizables.Contains(kp.ID);
            int estPop = 0;
            try { estPop = (int)Math.Round(kp.PlanetBase.EstimateMaxPopulation(localCiv)); } catch { }
            int advisor = bestRating > 0.001f ? Math.Min(100, (int)Math.Round(100f * Math.Max(0f, ratings[kp.ID]) / bestRating)) : 0;
            if (guardias[kp.ID] != null) advisor /= 4;
            int nearEta = -1;
            if (!kp.HasColony && nearestEta.TryGetValue(kp.NavNode, out float ne) && ne > 0f)
                nearEta = Math.Max(1, (int)Math.Ceiling(ne));

            rows.Add(new F2KnownPlanetRowDto(
                Id: kp.ID,
                StarId: kp.HomeStar.ID,
                Name: LocalizeOrRaw(kp.Name),
                BiomeKey: kp.Biome?.key ?? "unknown",
                BiomeName: LocalizeOrRaw(kp.Biome?.name ?? "Unknown"),
                BiomeIcon: kp.Biome?.icon ?? string.Empty,
                BiomeRating: biomeRating,
                SizeName: LocalizeOrRaw(kp.Size?.name ?? "Medium"),
                SizeLevel: sizeLevel,
                SizeRating: sizeRating,
                ScaleFactor: kp.Size?.scaleFactor ?? 1f,
                MineralKey: kp.MineralRichness?.key ?? string.Empty,
                MineralName: LocalizeOrRaw(kp.MineralRichness?.name ?? "Abundant"),
                MineralRating: mineralRating,
                Gravity: F2FormatGravity(kp.GravityLevel),
                MaxPopulation: maxPop,
                Specials: specials,
                Distance: dist,
                IsFlagged: isFlagged,
                OwnerRaceKey: desconocido ? "unknown" : ownerRaceKey,
                OwnerName: desconocido ? ImperioDesconocido : kp.knownColony != null ? LocalizeOrRaw(kp.knownColony.Owner.Name) : null,
                OwnerLogoIcon: desconocido ? LogoDesconocido : kp.knownColony?.Owner?.race?.logo,
                OwnerColorHex: desconocido ? ColorDesconocido : kp.knownColony != null ? RaceColorHex(kp.knownColony.Owner.race) : null,
                ColonizableByPlayer: colonizable,
                AdvisorRating: advisor,
                EstimatedMaxPop: estPop,
                NearestColonyEta: nearEta,
                Guard: guardias[kp.ID]
            ));
        }

        return new F2KnownPlanetsDto(
            Civilizations: civs,
            Planets: rows
        );
    }

    /// Planet.IsColonizable mira si hay una colonia de verdad: fuera de los sensores delataría una que el jugador no ha visto.
    private static bool F2Colonizable(KnownPlanetData kp, MajorCivilization civ)
    {
        if (kp.HasColony) return false;
        if (kp.IsSourceInScanRangeBy(civ)) return kp.IsColonizable(civ);
        return kp.PlanetBase is not Satellite && kp.PlanetBase.IsSuitableForColony()
            && (kp.KnownSettlement == null || kp.KnownSettlement.Owner == civ);
    }

    /// Quién custodia un planeta según lo que el jugador sabe: las flotas que ve ahora o, sin sensores ahí, quién lo bloqueaba
    /// la última vez que lo vio (KnownNodeData.Blocker, que va en la partida).
    private static string? F2Guardia(KnownPlanetData kp, MajorCivilization civ)
    {
        if (kp.HasColony) return null;   // la base pirata ya lleva a su dueño en la fila
        var guardias = kp.IsSourceInScanRangeBy(civ)
            ? kp.PlanetBase.GetLocalFleets(civ).Where(f => !f.IsDeleted() && f.IsVisibleTo(civ) && f.HasMilitaryShips()).Select(f => f.owner).ToList()
            : new List<Civilization> { kp.Blocker };
        return guardias.Any(c => c is OrionCivilization) ? "Guardian"
            : guardias.Any(c => c is MonsterCivilization) ? "Monster"
            : guardias.Any(c => c is PirateCivilization) ? "Pirates" : null;
    }

    private F2KnownPlanetsDto F2SetPlanetFlag(int planetId, bool flagged, bool onlyFlagged, string? civFilterRaceKey)
    {
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        GameAction action = flagged
            ? new ActionFlagPlanet(localCiv.ID, planetId)
            : new ActionUnflagPlanet(localCiv.ID, planetId);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return F2GetKnownPlanets(onlyFlagged, civFilterRaceKey);
    }

    // MARK: - Private F2 Helpers

    private static readonly MethodInfo? F2GetMaxBulkCountMethod = typeof(Colony).GetMethod(
        "GetMaxBulkCount",
        BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public,
        null,
        new[] { typeof(ShipBlueprint), typeof(RaceType) },
        null);

    /// Máximo de naves en lote según el motor (Colony.GetMaxBulkCount; en 5X hasta 100). Puede devolver <= 0 si ya no queda población/marines.
    private static int F2RawMaxBulkCount(Colony col, ShipBlueprint bp, RaceType? passengerRace = null)
    {
        if (bp.hull == null || !bp.hull.allowMassProduction || bp.EmpireUnique) return 1;
        if (F2GetMaxBulkCountMethod != null)
        {
            try { return (int)F2GetMaxBulkCountMethod.Invoke(col, new object?[] { bp, passengerRace })!; }
            catch { }
        }
        return Math.Max(1, Colony.MAX_BULK_COUNT);
    }

    private static int F2MaxBulkCount(Colony col, ShipBlueprint bp, RaceType? passengerRace = null)
        => Math.Max(1, F2RawMaxBulkCount(col, bp, passengerRace));

    private Colony F2RequireOwnedColony(int colonyId)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        var col = u.GetObject<Colony>(colonyId) ?? throw new ArgumentException($"Colony {colonyId} not found.");
        if (col.Owner.ID != localCiv.ID)
            throw new InvalidOperationException("Cannot modify a colony you do not own.");
        return col;
    }

    private static int F2GetSecurityLevel(Colony col)
    {
        float r = col.GetSecurityRating();
        if (r == 0f) return 0;
        if (r < 0.2f) return 1;
        if (r < 0.4f) return 2;
        if (r < 0.6f) return 3;
        if (r < 0.8f) return 4;
        return 5;
    }

    private static ProductionSquare.SquareType F2WorkTypeToSquareType(Colony.WorkType wt) => wt switch
    {
        Colony.WorkType.Researcher => ProductionSquare.SquareType.Research,
        Colony.WorkType.Farmer => ProductionSquare.SquareType.Food,
        Colony.WorkType.Worker => ProductionSquare.SquareType.Industry,
        _ => ProductionSquare.SquareType.None
    };

    private static List<F2WorkerSlotDto> F2BuildWorkerSlots(Planet planet, Colony col, ProductionSquare.SquareType type, string ownerFolder)
    {
        var result = new List<F2WorkerSlotDto>();
        if (planet.productionGrid == null || !planet.productionGrid.SquareListContainer.TryGetValue(type, out var squares))
            return result;

        int workTypeInt = (int)type;
        int availTiles = ProductionGrid.GetAvailableTiles(planet, type, col.Owner);
        int limit = type == ProductionSquare.SquareType.Research ? Math.Min(squares.Count, col.Population) : squares.Count;

        for (int j = 0; j < limit; j++)
        {
            var sq = squares[j];
            bool available = j < availTiles;
            bool hasWorker = sq.HasWorker;
            bool isActive = sq.IsActiveWorker;
            float output = sq.Output;
            int rawOutput = sq.output;
            bool hasBonus = hasWorker && isActive && (output - MathF.Floor(output) > 0.01f);
            string workerFolder = sq.Occupant != null ? ResolveVoiceAssetFolder(sq.Occupant.Race) : ResolveVoiceAssetFolder(col.Owner.race);
            string spritePath = $"assets/planet/worker/{workerFolder}/{workTypeInt}{(isActive ? string.Empty : "_off")}.png";

            result.Add(new F2WorkerSlotDto(
                TileIndex: sq.Index,
                WorkType: workTypeInt,
                Available: available,
                HasWorker: hasWorker,
                IsActive: isActive,
                Output: output,
                RawOutput: rawOutput,
                HasBonus: hasBonus,
                Degraded: sq.Degraded && available,
                WorkerRaceFolder: workerFolder,
                WorkerSpritePath: spritePath
            ));
        }
        return result;
    }

    private static List<F2SpecialDto> F2BuildPlanetSpecials(Planet planet, Dictionary<PlanetaryResourceType, int> resources, bool tips = false)
    {
        var list = new List<F2SpecialDto>();
        if (resources != null)
        {
            foreach (var kv in resources)
            {
                if (kv.Key == null) continue;
                list.Add(new F2SpecialDto(
                    Name: LocalizeOrRaw(kv.Key.name),
                    Icon: kv.Key.icon ?? string.Empty,
                    Tip: tips ? F2SpecialTip(kv.Key, kv.Value) : null
                ));
            }
        }
        if (planet != null && planet.HasMoon())
        {
            string moonName = LocalizeOrRaw("UCP_EMPIRE_MANAGEMENT_MOON");
            if (moonName == "UCP_EMPIRE_MANAGEMENT_MOON" || string.IsNullOrWhiteSpace(moonName))
                moonName = "Moon";
            var tip = new BarraTip();
            tip.Push(BarLoc("UCP_MOON_TOOLTIP"));
            list.Add(new F2SpecialDto(Name: moonName, Icon: "assets/resources/moon.png", Tip: tips ? tip.Lines : null));
        }
        return list;
    }

    /// TooltipGenerator.GetTooltipPlanetaryResource: descripción y lo que suma.
    private static List<BarraLineaDto> F2SpecialTip(PlanetaryResourceType r, int count)
    {
        var t = new BarraTip();
        t.Push(BarLoc(r.description));
        var bonuses = new (string Key, float Value, string Unit)[]
        {
            ("CREDITS_COLOR_CODE", r.creditsBonus, ""), ("RESEARCH_COLOR_CODE", r.researchBonus, ""), ("%morale", r.moraleBonus * 100f, "%"),
            ("PRODUCTION_COLOR_CODE", r.productionBonus, ""), ("POPULATION_GROWTH_COLOR_CODE", r.populationGrowthPercentualBonus * 100f, "%"),
            ("FOOD_COLOR_CODE", r.foodBonus, ""),
        }.Where(b => b.Value != 0f && count > 0).ToList();
        if (bonuses.Count > 0) t.Separator();
        foreach (var (key, value, unit) in bonuses)
            t.Push(BarLoc(key), $"{(value > 0f ? "+" : "")}{value * count:0.##}{unit}");
        return t.Lines;
    }

    // SWFPlanet.FillColonyEvents: ícono, color, progreso, valor y tooltip localizado
    private static List<F2ColonyEventDto> F2BuildColonyEvents(Planet planet, Colony col)
    {
        const string red = "#D33723", green = "#A6E64B";
        var events = new List<F2ColonyEventDto>();
        void add(string icon, string color, float progress, string value, string tooltip, string label)
        {
            var runs = MpRich(tooltip);
            events.Add(new F2ColonyEventDto(icon, color, label, progress, value == "0" ? "" : value, MpPlain(runs), runs));
        }

        if (col.RequiresGravityGenerators())
        {
            string tol = col.Owner.GetRacialPerkValue("perk_gravity_tolerance") as string ?? string.Empty;
            float g = col.Owner.race.GetNaturalGravityProductionMultiplier(planet.GetGravityLevel(), tol) - 1f;
            if (g != 0f)
                add("assets/icons/gravity.png", g < 0f ? red : green, 0f, $"{g * 100f:0.#}%",
                    LocalizeOrRaw("TOOLTIP_COLONY_EVENT_GRAVITY_" + planet.GetGravityLevel().ToString().ToUpperInvariant()), "Gravity");
        }
        if (col.blockader != null)
            add("assets/icons/blockaded.png", red, 1f, "0", LocalizeOrRaw("UCP_TOOLTIP_COLONY_BLOCKADE"), "Blockaded");
        float foodOrig = planet.productionGrid.GetOriginalFoodOutput(), foodFinal = planet.productionGrid.GetFinalFoodOutput();
        if (foodOrig - foodFinal > 0f && foodOrig > 0f)
            add("assets/icons/pollution_food.png", red, 1f, $"{MathF.Round(foodFinal - foodOrig)}",
                F2Format("TOOLTIP_COLONY_EVENT_DEGRADED_FOOD", MathF.Round(foodOrig - foodFinal)), "Degraded food");
        if (col.Owner == planet.universe.GetLocalPlayerCivilization() && planet.IsRunningInminentDegradationEvent())
            add("assets/icons/pollution.png", red,
                Planet.TURNS_TO_DEGRADE_BY_POLLUTION <= 0 ? 1f : (float)(planet.DegradationEventTurnsElapsed / Planet.TURNS_TO_DEGRADE_BY_POLLUTION),
                $"{planet.DegradationEventTurnsRemaining}", F2Format("TOOLTIP_COLONY_EVENT_INMINENT_DEGRADATION", planet.DegradationEventTurnsRemaining), "Degradation");
        if (col.GetPlagueModifier() != 1f)
            add("assets/icons/plague.png", red, 1f, "0", LocalizeOrRaw("TOOLTIP_COLONY_EVENT_PLAGUE"), "Plague");
        if (col.isStarSupernova())
            add("assets/icons/supernova.png", "#FFFF00", 1f, "0", LocalizeOrRaw("TOOLTIP_SYSTEM_EVENT_SUPERNOVA"), "Supernova");
        if (col.inTimeAnomaly())
            add("assets/icons/time_anomaly.png", "#17C7F3", 1f, "0", LocalizeOrRaw("TOOLTIP_SYSTEM_EVENT_TIME_ANOMALY"), "Time anomaly");
        if (col.isCometDestination())
            add("assets/icons/comet.png", "#FFFFFF", 1f, "0", LocalizeOrRaw("TOOLTIP_SYSTEM_EVENT_COMET"), "Comet");
        if (col.GetPopulationGrowthMultiplierBonusFromEvents() != 0f)
            add("assets/icons/population_boost.png", green, 1f, "0", LocalizeOrRaw("TOOLTIP_COLONY_EVENT_POPULATION"), "Population boost");
        if (col.IsAssimilatingCitizens())
        {
            int eta = col.GetNextAssimilationETA();
            add("assets/icons/assimilation.png", "#A0A0A0", col.GetNextAssimilationCitizen()?.AssimilationProgress ?? 0f,
                eta <= 0 ? "-" : eta.ToString(), LocalizeOrRaw("TOOLTIP_COLONY_EVENT_ASSIMILATION"), "Assimilation");
        }
        if (col.IsInRevolt)
            add("assets/icons/revolt.png", red, 1f, "0", LocalizeOrRaw("TOOLTIP_COLONY_EVENT_REVOLT"), "Revolt");
        if (col.HasEffect(MissionEffect.SabotateResearch))
            add("assets/icons/icon_hacking.png", red, 1f, $"{col.GetEffectETA(MissionEffect.SabotateResearch)}", LocalizeOrRaw("TOOLTIP_COLONY_EVENT_HACKING"), "Hacking");
        if (col.HasEffect(MissionEffect.SabotageFoodSurplus))
            add("assets/icons/icon_famine.png", red, 1f, $"{col.GetEffectETA(MissionEffect.SabotageFoodSurplus)}", LocalizeOrRaw("TOOLTIP_COLONY_EVENT_FAMINE"), "Famine");
        if (col.HasEffect(MissionEffect.SabotageProduction))
            add("assets/icons/icon_strike.png", red, 1f, $"{col.GetEffectETA(MissionEffect.SabotageProduction)}", LocalizeOrRaw("TOOLTIP_COLONY_EVENT_STRIKE"), "Strike");
        return events;
    }

    private static string F2Format(string key, object arg)
    {
        try { return Localization.Format(key, arg); } catch { return LocalizeOrRaw(key); }
    }

    private static int F2BiomeRating(string classType) => classType switch
    {
        "PLANET_BIOME_CLASS_A" => 5,
        "PLANET_BIOME_CLASS_B" => 4,
        "PLANET_BIOME_CLASS_C" => 3,
        "PLANET_BIOME_CLASS_D" => 2,
        "PLANET_BIOME_CLASS_E" => 1,
        _ => 0
    };

    private static int F2MineralRating(string key) => key switch
    {
        "planetmineralrichness_ultra_poor" => 1,
        "planetmineralrichness_poor" => 2,
        "planetmineralrichness_abundant" => 3,
        "planetmineralrichness_rich" => 4,
        "planetmineralrichness_ultra_rich" => 5,
        _ => 3
    };

    private static string F2FormatGravity(GravityTable.GravityLevels level) => level switch
    {
        GravityTable.GravityLevels.Low => "Low",
        GravityTable.GravityLevels.High => "High",
        _ => "Normal"
    };

    private static string F2CleanLabel(string key, string fallback)
    {
        string raw = LocalizeOrRaw(key);
        return (string.IsNullOrWhiteSpace(raw) || raw == key) ? fallback : raw;
    }

    private static string F2FormatPlanetPreview(Planet planet, string newSystemName)
    {
        int idx = Math.Clamp(planet.planetIndex, 0, Planet.planetSuffixes.Length - 1);
        string suffixKey = Planet.planetSuffixes[idx];
        try
        {
            string formatted = Localization.Format(suffixKey, newSystemName);
            if (!string.IsNullOrWhiteSpace(formatted) && formatted != suffixKey)
                return formatted;
        }
        catch { }
        return newSystemName;
    }

    private static bool F2IsNavNodeExplored(NavigationNode navNode, Civilization localCiv)
    {
        if (navNode is Planet p)
            return localCiv.IsPlanetVisited(p);
        if (navNode is Star s)
            return s.WasDiscovered(localCiv);
        return true;
    }

    private static string F2GetNavNodeName(NavigationNode navNode, Civilization localCiv)
    {
        if (navNode is Warpgate wg)
        {
            return LocalizeOrRaw(wg.homeStar?.Name ?? string.Empty);
        }
        if (navNode is Anomaly)
            return F2CleanLabel("FE_ANOMALY", "Anomaly");
        if (navNode is Star)
            return LocalizeOrRaw(navNode.Name);
        if (navNode is Planet p)
        {
            if (localCiv.IsPlanetVisited(p))
                return LocalizeOrRaw(p.Name);
            return F2CleanLabel("PLANET_UNEXPLORED", "Unexplored");
        }
        return LocalizeOrRaw(navNode.Name);
    }

    /// Lo que falta para ubicar un punto de salto (FE_WARPGATE, «A to B», parece un viaje) o una anomalía, que no tiene nombre.
    private string F2NavNodeDetail(NavigationNode navNode, bool stationed, Civilization localCiv)
    {
        var star = navNode is Warpgate wg && stationed ? wg.GetConnectedStar()
            : navNode is Anomaly a ? RequireUniverse().stars.MinBy(s => (s.position - a.position).Length()) : null;
        if (star == null || !localCiv.IsStarNameKnown(star)) return string.Empty;
        return (navNode is Warpgate ? "Warp point to " : "Near ") + LocalizeOrRaw(star.Name);
    }

    private static string F2GetNavNodeIcon(NavigationNode navNode, Civilization localCiv)
    {
        if (navNode is Anomaly) return "assets/empire_management/anomaly.png";
        if (navNode is Warpgate) return "assets/empire_management/warpgate.png";
        if (navNode is Star) return "assets/empire_management/blackhole.png";
        if (navNode is Planet p)
        {
            if (localCiv.IsPlanetVisited(p) && !string.IsNullOrEmpty(p.Biome?.icon))
                return p.Biome.icon;
            return "assets/empire_management/unknown.png";
        }
        return string.Empty;
    }

    private static string F2GetFleetStatusKey(Fleet fleet)
    {
        if (fleet.InTransit() || fleet.IsDeparting()) return "FLEET_STATUS_ARRIVING";
        if (fleet.CheckStatusAll(FleetStatus.Guard))
            return fleet.IsBlockading() ? "FLEET_STATUS_BLOCKADING" : "FLEET_STATUS_GUARDING";
        if (fleet.GetWorkerShip() != null && fleet.GetWorkerShip().IsWorking())
            return "FLEET_STATUS_WORKING";
        return "FLEET_STATUS_STATIONED";
    }

    private static string F2ResolveFleetKind(Fleet fleet)
    {
        var active = fleet.Ships.Where(s => !s.IsDeleted()).ToList();
        if (fleet.GetWorkerShip() != null) return "worker";
        if (active.Any(s => s.blueprint?.CanColonize() == true)) return "colony";
        if (fleet.HasMilitaryShips()) return "military";
        return "scout";
    }
}

// MARK: - DTOs de Fase 2

public sealed record F2OptionDto(int Id, string Label);

public sealed record F2SpecialDto(string Name, string Icon, List<BarraLineaDto>? Tip = null);

public sealed record F2ColonyEventDto(string Icon, string ColorHex, string Label, float Progress = 1f, string Value = "", string Tooltip = "",
    List<MpRunDto>? TooltipRuns = null);

public sealed record F2WorkerSlotDto(
    int TileIndex,
    int WorkType,
    bool Available,
    bool HasWorker,
    bool IsActive,
    float Output,
    int RawOutput,
    bool HasBonus,
    bool Degraded,
    string WorkerRaceFolder,
    string WorkerSpritePath
);

public sealed record F2QueueItemDto(
    int Index,
    string ItemType,
    string Key,
    int? BlueprintId,
    string Name,
    string Icon,
    int TurnsLeft,
    float Progress,
    float ProjectedProgress,
    int BuyoutCost,
    bool CanBuy,
    bool IsBought,
    bool IsRepeating,
    bool IsExtended = false,   // cola extendida del servidor (GameSession.Cola.cs), todavía fuera de la cola del motor
    int Quantity = 1,
    int MaxQuantity = 1,       // hasta cuántas naves se puede llevar este elemento (colony_set_quantity)
    string? Race = null,       // raza de los colonos que lleva (Civil Transport)
    string? RaceName = null    // su nombre, el que Name lleva entre paréntesis
);

public sealed record F2BuildableDto(
    string ItemType,
    string Key,
    int? BlueprintId,
    string Name,
    string Description,
    float Cost,
    float Upkeep,
    int TurnsEstimate,
    string Icon,
    bool AlreadyQueued,
    int[]? Categories = null,   // Colony.BuildingType del original (0 Production, 1 Food, 2 Research, 3 Credits, 4 Morale, 5 Military, 6 Pollution)
    int MaxBulkCount = 1,
    string? Race = null,        // raza de los colonos que lleva (Civil Transport)
    int Group = 0,              // grupo cancelado que conserva lo ya producido: de cuántas naves; 0 si es una nave suelta
    float Progress = 0f         // lo ya producido, si se retoma
);

public sealed record F2StructureDto(
    string Key,
    string Name,
    string Description,
    string Icon,
    float Upkeep,
    int ScrapValue,
    bool CanScrap,
    int[]? Categories = null    // las mismas de F2BuildableDto
);

public sealed record F2RenameSystemPreviewDto(
    string PreviewName,
    bool NameExists,
    bool CanConfirm
);

public sealed record F2ColonyViewDto(
    int Id,
    int PlanetId,
    int StarId,
    string StarName,
    string Name,
    string BiomeKey,
    int OwnerCivId,
    string OwnerRaceAssetFolder,
    bool IsPlayerOwned,
    bool CanRenameSystem,
    int? PrevColonyId,
    int? NextColonyId,
    int ColonyIndex,
    int TotalPlayerColonies,
    int Population,
    int MaxPopulation,
    int Strikers,
    int NetCredits,
    int MarinesCount,
    int MarinesCapacity,
    int SecurityLevel,
    int MoralePercent,
    int Pollution,
    int PollutionCapacity,
    int PollutionNetPerTurn,
    int PollutionCleaned,
    int AutobuildTemplateIndex,
    List<F2OptionDto> AutobuildTemplates,
    string? AutobuildReason,
    int Focus,
    List<F2OptionDto> FocusOptions,
    bool ShowQueue,
    bool UseAutobuild,
    bool AutoCleanup,
    bool AutoCleanupActive,
    int ResearchPoints,
    string CurrentResearchName,
    int CurrentResearchTurns,
    float CurrentResearchProgress,
    float CurrentResearchProjectedProgress,
    List<F2WorkerSlotDto> ResearchSlots,
    int FoodNetDelta,
    string FoodStatus,
    int FoodGrowthTurns,
    float FoodGrowthProgress,
    float FoodGrowthProjectedProgress,
    List<F2WorkerSlotDto> FoodSlots,
    int ProductionPoints,
    // Sin redondear y lo que sobró del elemento anterior: con esto el motor calcula los turnos
    float ProductionRate,
    float ProductionCarry,
    string CurrentProductionName,
    int CurrentProductionTurns,
    float CurrentProductionProgress,
    float CurrentProductionProjectedProgress,
    List<F2WorkerSlotDto> ProductionSlots,
    int PlayerCredits,
    bool CanBuyCurrent,
    List<F2QueueItemDto> Queue,
    List<F2BuildableDto> AvailableStructures,
    List<F2BuildableDto> AvailableShips,
    List<F2BuildableDto> AvailableProjects,
    string SizeName,
    int SizeRating,
    string BiomeName,
    int BiomeRating,
    string MineralName,
    int MineralRating,
    string Gravity,
    bool GravityBad,
    List<F2SpecialDto> Specials,
    List<F2StructureDto> Structures,
    List<F2ColonyEventDto> Events
);

public sealed record F2FleetShipGroupDto(
    int BlueprintId,
    string Name,
    string HullName,
    string Icon,
    int Count,
    int Attack,
    int Defense
);

public sealed record F2FleetRowDto(
    int Id,
    string Name,
    int? StarId,
    int LocationNodeId,
    string LocationName,
    string LocationDetail,
    string LocationIcon,
    bool LocationIsExplored,
    string Status,
    int Eta,
    int Attack,
    int Defense,
    string FleetKind,
    int ShipCount,
    List<F2FleetShipGroupDto> Ships,
    int UpgradableCount = 0,
    int AffordableCount = 0,
    int AffordableCost = 0,
    string StatusKey = "",
    int DamagedCount = 0
);

public sealed record F2FleetsListDto(
    int TotalAttack,
    int TotalDefense,
    string PlayerRaceColorHex,
    List<F2FleetRowDto> Fleets
);

public sealed record F2KnownPlanetCivDto(
    string RaceKey,
    string Name,
    string ColorHex,
    string LogoIcon,
    bool HasContact
);

public sealed record F2KnownPlanetRowDto(
    int Id,
    int StarId,
    string Name,
    string BiomeKey,
    string BiomeName,
    string BiomeIcon,
    int BiomeRating,
    string SizeName,
    int SizeLevel,
    int SizeRating,
    float ScaleFactor,
    string MineralKey,
    string MineralName,
    int MineralRating,
    string Gravity,
    int MaxPopulation,
    List<F2SpecialDto> Specials,
    int Distance,
    bool IsFlagged,
    string? OwnerRaceKey,
    string? OwnerName,
    string? OwnerLogoIcon,
    string? OwnerColorHex,
    bool ColonizableByPlayer = false,
    int AdvisorRating = 0,
    int EstimatedMaxPop = 0,
    int NearestColonyEta = -1,
    string? Guard = null   // quién lo custodia, para «Guardian in orbit»
);

public sealed record F2KnownPlanetsDto(
    List<F2KnownPlanetCivDto> Civilizations,
    List<F2KnownPlanetRowDto> Planets
);
