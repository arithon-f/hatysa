using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Research;
using Backend.Settlements;

namespace MooServer;

// Órdenes de flota con ventana propia: construir con la nave obrera (SWFBuildPopup.Fill(Ship)), mejorar naves
// (SWFShipUpgradePopup), desguazar (SWFFleetScrapPopup), viajar por agujero negro o portal antarano
// (VisualFleet.DoTurnActionTravelThrough*) y anomalías espaciales como destino de movimiento (StageGalaxyView).

public sealed record FleetBuildItemDto(string Key, string Kind, string Name, string Icon, List<MpRunDto> Description,
    List<List<MpRunDto>> Stats, int Eta, bool Available, bool InProgress, string? LockReason,
    string? WarningTitle, string? WarningMessage, string? WarningConfirm);

public sealed record FleetBuildOptionsDto(int FleetId, int WorkerShipId, string Title, List<FleetBuildItemDto> Items);

public sealed record FleetUpgradeModuleDto(string Icon, string Tag, string Name);

public sealed record FleetUpgradeItemDto(int BlueprintId, int Count, string Icon, string Name, string UpgradeName,
    float Cost, bool Affordable, List<int> ShipIds, List<FleetUpgradeModuleDto> OldModules, List<FleetUpgradeModuleDto> NewModules);

public sealed record FleetUpgradeOptionsDto(int FleetId, string Title, List<FleetUpgradeItemDto> Items, float TotalCost, float Credits, bool CanUpgradeAll);

public sealed record FleetScrapOptionsDto(int FleetId, int BlueprintId, string Title, string Icon, string HullName, string DesignName,
    int Count, float ScrapValue, float SupportCost, float TotalSupportCost, float SupportCapacity);

public sealed record MapAnomalyDto(int Id, float X, float Y, string Name, string Icon, int? NearStarId);

public sealed partial class GameSession
{
    private partial bool TryDispatchOrdenes(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "fleet_build_options":
                result = OrBuildOptions(Program.GetRequiredInt(p, "fleetId"));
                return true;
            case "fleet_build":
                result = OrBuild(Program.GetRequiredInt(p, "fleetId"), Program.GetString(p, "key") ?? throw new ArgumentException("key required"),
                    Program.GetBool(p, "revealAll", false));
                return true;
            case "fleet_upgrade_options":
                result = OrUpgradeOptions(Program.GetRequiredInt(p, "fleetId"), FlIntList(p, "shipIds"));
                return true;
            case "fleet_upgrade":
                result = OrUpgrade(Program.GetRequiredInt(p, "fleetId"), FlIntList(p, "shipIds"), Program.GetNullableInt(p, "blueprintId"),
                    Program.GetBool(p, "revealAll", false));
                return true;
            case "fleet_scrap_options":
                result = OrScrapOptions(Program.GetRequiredInt(p, "fleetId"), FlIntList(p, "shipIds"));
                return true;
            case "fleet_scrap":
                result = OrScrap(Program.GetRequiredInt(p, "fleetId"), FlIntList(p, "shipIds"), Program.GetRequiredInt(p, "quantity"),
                    Program.GetBool(p, "revealAll", false));
                return true;
            case "map_anomalies":
                result = OrAnomalies(Program.GetBool(p, "revealAll", false));
                return true;
            default:
                result = null;
                return false;
        }
    }

    /// Flota propia, con la acción `actionId` habilitada para esa selección (mismas reglas que el panel).
    private (Fleet Fleet, List<ShipInfo> Sel, MajorCivilization Civ) OrRequireAction(int fleetId, List<int> shipIds, string actionId)
    {
        var civ = RequireLocalCiv();
        var fleet = FlRequireFleet(fleetId);
        if (fleet.owner.ID != civ.ID) throw new InvalidOperationException("That fleet isn't yours.");
        fleet.RefreshFleetStatus();
        if (!FlCanSplit(fleet)) shipIds = new List<int>();
        var sel = FlSelectedShips(fleet, shipIds, out var all, strict: true);
        if (!FlActionsFor(fleet, sel, all, civ).Any(a => a.Id == actionId && a.Enabled))
            throw new InvalidOperationException("That order isn't available right now.");
        return (fleet, sel, civ);
    }

    // --- Construir (nave obrera) ---

    private static string OrPlaceName(CelestialBody body) => body is Warpgate wg
        ? FlFormat("FE_WARPGATE", LocalizeOrRaw(wg.homeStar.Name), LocalizeOrRaw(wg.GetConnectedStar()?.Name ?? ""))
        : LocalizeOrRaw(body.Name);

    /// SWFBuildPopup.Fill(Ship): estructuras y proyectos disponibles en el cuerpo que orbita, y los bloqueados con su motivo.
    private FleetBuildOptionsDto OrBuildOptions(int fleetId)
    {
        var (fleet, _, civ) = OrRequireAction(fleetId, new List<int>(), "build");
        var worker = fleet.GetWorkerShip() ?? throw new InvalidOperationException("The fleet has no construction ship.");
        var body = fleet.orbiting as CelestialBody ?? throw new InvalidOperationException("The fleet must orbit something to build.");
        var forWorker = body.GetStructuresForWorker(worker);
        var available = forWorker[StructureState.AVAILABLE].ToList();
        SerializedData<ColonyStructureType>.ToArray(out var structs);
        SerializedData<ColonyProject>.ToArray(out var projects);
        var node = body.GetSettlement() as NodeDevelopment;
        var locked = new List<IBuildable>();
        locked.AddRange(structs.Where(s => !s.nonBuildable && s.requiresWorker && s.workingStatus).Distinct());
        locked.AddRange(projects.Where(pr => pr.requiresWorker).Distinct());
        foreach (var b in available) locked.Remove(b);
        // Sobre una base ya construida solo se ofrecen sus mejoras
        if (node != null && node.structures.Any(s => !s.nonBuildable))
        {
            available.RemoveAll(b => b is ColonyStructureType cs && !node.structures.Any(t => !t.nonBuildable && cs.IsUpgrade(t)));
            locked.Clear();
        }
        available = available.OrderByDescending(b => b.GetStructureType()).ToList();

        var items = new List<FleetBuildItemDto>();
        foreach (var b in available)
        {
            bool inProgress = node?.structureInProgress?.Buildable == b;
            items.Add(OrBuildItem(b, body, worker, civ, true, inProgress, worker.GetProductionETA(b, useAccumPoints: inProgress)));
        }
        foreach (var b in locked)
            items.Add(OrBuildItem(b, body, worker, civ, false, false, worker.GetProductionETA(b)));
        string title = LocalizeOrRaw("FE_BUILD_AT") + " " + OrPlaceName(body);
        return new FleetBuildOptionsDto(fleet.ID, worker.ID, title.ToUpperInvariant(), items);
    }

    private FleetBuildItemDto OrBuildItem(IBuildable b, CelestialBody body, Ship worker, Civilization civ, bool available, bool inProgress, int eta)
    {
        var cs = b as ColonyStructureType;
        var pr = b as ColonyProject;
        string key = b.GetIdentifierAsString();
        string? reason = null;
        bool incompatible = (cs != null && ((cs.requiresWarpGate && body is not Warpgate) || (!cs.requiresWarpGate && body is Warpgate)
                || (!cs.requiresWarpGate && body is Planet && !cs.IsCompatible(body, worker.owner))))
            || (pr != null && (body is not Planet || !pr.IsCompatible(body)))
            || (cs != null && cs.requiresColonyInSystem && !body.GetStar().GetColonies(worker.owner).Any());
        if (!available)
        {
            var tech = ResearchComponent.FindUnlockingTechnology(key, civ, out _);
            if (tech != null && !civ.research.completedResearch.Contains(tech)) reason = LocalizeOrRaw(tech.Name);
            else if (incompatible) reason = LocalizeOrRaw("FE_INCOMPATIBLE_LOCATION");
            else reason = LocalizeOrRaw("FE_UNAVAILABLE_ACTION");
        }
        // Avisos de SWFBuildPopup.OnBuildItem: compresión de gas sobre una base y cambio de la estructura en obra
        string? wTitle = null, wMsg = null, wOk = null;
        if (available && body.Settlement != null)
        {
            if (pr != null && !string.IsNullOrEmpty(pr.resultingBiome) && body.Settlement.GetStructures()[0].key != "structure_work_in_progress"
                && body is Planet planet)
            {
                wTitle = LocalizeOrRaw("NODE_DEVELOPMENT_GAS_COMPRESSION_TITLE");
                wMsg = FlFormat("NODE_DEVELOPMENT_GAS_COMPRESSION_DESCRIPTION", LocalizeOrRaw(body.Settlement.GetStructures()[0].GetName()),
                    LocalizeOrRaw(planet.Biome.name));
                wOk = LocalizeOrRaw("POPUP_CONTINUE_BUTTON");
            }
            else if (body.Settlement is NodeDevelopment nd && nd.structureInProgress?.Buildable is ColonyStructureType wip && wip.key != key)
            {
                wTitle = LocalizeOrRaw("NODE_DEVELOPMENT_STRUCTURE_CHANGED_TITLE");
                wMsg = FlFormat("NODE_DEVELOPMENT_STRUCTURE_CHANGED_DESCRIPTION", LocalizeOrRaw(b.GetName()), LocalizeOrRaw(wip.GetName()));
                wOk = LocalizeOrRaw("FE_BUILD");
            }
        }
        List<List<MpRunDto>> stats;
        try { stats = (b.GetStats(false) ?? new()).Where(s => !string.IsNullOrWhiteSpace(s)).Select(s => MpRich(LocalizeOrRaw(s))).ToList(); }
        catch { stats = new(); }
        string desc = "";
        try { desc = LocalizeOrRaw(b.GetDescription()); } catch { }
        return new FleetBuildItemDto(key, pr != null ? "project" : "structure", LocalizeOrRaw(b.GetName()),
            b.GetIcon(ResolveShipAssetFolder(civ.race), "holographic") ?? string.Empty, MpRich(desc), stats, eta, available, inProgress, reason, wTitle, wMsg, wOk);
    }

    /// ActionWorkerBuild: la nave obrera empieza (o continúa) la obra en el cuerpo que orbita.
    private FleetOrderResult OrBuild(int fleetId, string key, bool revealAll)
    {
        var (fleet, _, civ) = OrRequireAction(fleetId, new List<int>(), "build");
        var worker = fleet.GetWorkerShip() ?? throw new InvalidOperationException("The fleet has no construction ship.");
        var body = fleet.orbiting as CelestialBody ?? throw new InvalidOperationException("The fleet must orbit something to build.");
        var b = body.GetStructuresForWorker(worker)[StructureState.AVAILABLE].FirstOrDefault(s => s.GetIdentifierAsString() == key)
            ?? throw new InvalidOperationException("That can't be built here.");
        if (body.Settlement is NodeDevelopment nd && nd.workingShip != null && nd.workingShip != worker && !nd.workingShip.IsDeleted()
            && nd.structureInProgress?.Buildable.GetIdentifierAsString() == key)
            throw new InvalidOperationException("Another ship is already working here.");
        FlRun(new ActionWorkerBuild(worker, body, key));
        string msg = $"{LocalizeOrRaw(b.GetName())}: {LocalizeOrRaw("FE_WORKING")}";
        return new FleetOrderResult(GetGalaxySnapshot(revealAll), FlFleetHolding(new List<int> { worker.ID }, fleet), msg);
    }

    // --- Mejorar ---

    private static List<FleetUpgradeModuleDto> OrModules(IEnumerable<(ShipModule? Module, string Tag)> mods) =>
        mods.Where(m => m.Module != null)
            .Select(m => new FleetUpgradeModuleDto(m.Module!.icon ?? "", m.Tag, OrModuleName(m.Module!))).ToList();

    private static string OrModuleName(ShipModule m)
    {
        try { return LocalizeOrRaw(m.GetName()); } catch { return m.key ?? ""; }
    }

    /// UIStateShipUpgradePopup.ShowUpgradePopup: naves elegidas con diseño obsoleto, agrupadas por diseño, con costo y módulos.
    private FleetUpgradeOptionsDto OrUpgradeOptions(int fleetId, List<int> shipIds)
    {
        var (fleet, sel, civ) = OrRequireAction(fleetId, shipIds, "upgrade");
        string folder = ResolveShipAssetFolder(civ.race);
        var items = new List<FleetUpgradeItemDto>();
        float total = 0f;
        foreach (var g in sel.Select(s => s.Reference).Where(s => s.blueprint.blueprintUpgradedBy != null).GroupBy(s => s.blueprint.ID))
        {
            var bp = g.First().blueprint;
            var final = bp.FinalUpgrade;
            float cost = bp.GetUpgradeCost() * g.Count();
            total += cost;
            var oldMods = new List<(ShipModule?, string)>();
            var newMods = new List<(ShipModule?, string)>();
            foreach (var m in bp.GetUpgradedModules(final))
            {
                if (m.previousModule != null) oldMods.Add((m.previousModule, "none"));
                if (m.newModule != null)
                    newMods.Add((m.newModule, m.previousModule == null ? "new" : m.newModule.key != m.previousModule.key ? "moduleUpgrade" : ""));
            }
            var w = bp.GetUpgradedWeapons(final, regenerate: true);
            if (w.hasChanged)
            {
                foreach (var ow in w.oldWeapons) oldMods.Add((ow.module, "none"));
                foreach (var nw in w.newWeapons)
                {
                    var same = w.oldWeapons.Find(o => o.module.key == nw.module.key);
                    string tag = same != null ? (nw.count > same.count ? "quantityUpgrade" : "")
                        : w.oldWeapons.Find(o => o.module.subType == nw.module.subType) == null ? "new" : "moduleUpgrade";
                    newMods.Add((nw.module, tag));
                }
            }
            items.Add(new FleetUpgradeItemDto(bp.ID, g.Count(), bp.GetIcon(folder, "holographic") ?? "", LocalizeOrRaw(bp.GetName()),
                LocalizeOrRaw(final.GetName()), cost, cost <= civ.billionCredits, g.Select(s => s.ID).ToList(), OrModules(oldMods), OrModules(newMods)));
        }
        return new FleetUpgradeOptionsDto(fleet.ID, LocalizeOrRaw("FE_UPGRADE").ToUpperInvariant(), items, total, civ.billionCredits,
            items.Count > 0 && total <= civ.billionCredits);
    }

    /// ActionUpgradeShips: un diseño (blueprintId) o todos los de la selección (OnUpgradeAllClicked).
    private FleetOrderResult OrUpgrade(int fleetId, List<int> shipIds, int? blueprintId, bool revealAll)
    {
        var opts = OrUpgradeOptions(fleetId, shipIds);
        var chosen = opts.Items.Where(i => blueprintId == null || i.BlueprintId == blueprintId).ToList();
        if (chosen.Count == 0) throw new InvalidOperationException("Those ships have nothing to upgrade.");
        float cost = chosen.Sum(i => i.Cost);
        if (cost > opts.Credits) throw new InvalidOperationException("You don't have enough credits for this upgrade.");
        var ids = chosen.SelectMany(i => i.ShipIds).ToList();
        var civ = RequireLocalCiv();
        var fleet = FlRequireFleet(fleetId);
        FlRun(new ActionUpgradeShips(civ, ids, selectAfterUpgrade: true));
        string msg = string.Join(", ", chosen.Select(i => $"{i.Count}× {i.Name} → {i.UpgradeName}"));
        return new FleetOrderResult(GetGalaxySnapshot(revealAll), FlFleetHolding(ids, fleet), msg);
    }

    // --- Desguazar ---

    /// SWFFleetScrapPopup.Fill: diseño de la primera nave elegida (todas deben compartirlo), valor y apoyo de flota.
    private FleetScrapOptionsDto OrScrapOptions(int fleetId, List<int> shipIds)
    {
        var (fleet, sel, civ) = OrRequireAction(fleetId, shipIds, "scrap");
        var bp = sel[0].Reference.blueprint;
        string folder = ResolveShipAssetFolder(civ.race);
        return new FleetScrapOptionsDto(fleet.ID, bp.ID, (LocalizeOrRaw("FE_SCRAPING") + " " + LocalizeOrRaw(bp.GetName())).ToUpperInvariant(),
            bp.hull.GetIcon(folder, "holographic") ?? "", LocalizeOrRaw(bp.hull.GetName()), LocalizeOrRaw(bp.GetName()),
            sel.Count, bp.GetScrapValue(), bp.GetSupportCost(), civ.CalculateTotalFleetSupportCost(), civ.CalculateFleetSupport(addPerkBonus: true));
    }

    /// ActionScrapShip(civ, fleet, diseño, cantidad), como OnPopupConfirmed.
    private FleetOrderResult OrScrap(int fleetId, List<int> shipIds, int quantity, bool revealAll)
    {
        var opts = OrScrapOptions(fleetId, shipIds);
        if (quantity < 1 || quantity > opts.Count) throw new InvalidOperationException("Choose how many ships to scrap.");
        var civ = RequireLocalCiv();
        var fleet = FlRequireFleet(fleetId);
        var survivors = fleet.Ships.Where(s => !s.IsDeleted()).Select(s => s.ID).ToList();
        // El motor desguaza las primeras de ese diseño: las elegidas pasan adelante
        var orden = fleet.Ships.OrderBy(s => shipIds.Contains(s.ID) ? 0 : 1).ToList();
        var naves = (List<Ship>)typeof(Fleet).GetField("ships", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)!.GetValue(fleet)!;
        naves.Clear();
        naves.AddRange(orden);
        FlRun(new ActionScrapShip(civ, fleet.ID, opts.BlueprintId, quantity));
        string msg = $"{quantity}× {opts.DesignName} scrapped, {FlNum(opts.ScrapValue * quantity)} BC returned.";
        return new FleetOrderResult(GetGalaxySnapshot(revealAll), FlFleetHolding(survivors, fleet), msg);
    }

    // --- Viajar por un agujero negro (el portal antarano es un ataque: GameSession.Combate.cs, blanco «antares») ---

    /// OnMouseUpTravel (StarSystemFleetsManager): al otro agujero negro conectado.
    private string? OrTravel(Fleet fleet, List<ShipInfo> sel)
    {
        if (fleet.orbiting is Star star && star.IsBlackHole())
        {
            var dest = star.connections.FirstOrDefault(c => c is Star s && s.IsBlackHole())
                ?? throw new InvalidOperationException("This wormhole leads nowhere.");
            if (!fleet.CanTravelTo(dest)) throw new InvalidOperationException($"The fleet can't reach {LocalizeOrRaw(dest.Name).ToUpperInvariant()}.");
            FlRun(new ActionFleetMoveShips(fleet, dest, sel, bUseKnownData: true));
            FlRun(new ActionRallyPoint(fleet.owner.ID, dest.ID, fleetRoute: true));
            return null;
        }
        throw new InvalidOperationException("There is nothing to travel through here.");
    }

    // --- Anomalías ---

    /// Anomalías conocidas y no recogidas (StageGalaxyView: knownAnomalies, omnisciencia o showAnomalies).
    private List<MapAnomalyDto> OrAnomalies(bool revealAll)
    {
        var u = RequireUniverse();
        var civ = RequireLocalCiv();
        bool all = revealAll || civ.IsOmniscient() || u.showAnomalies;
        return u.anomalies.Where(a => !a.IsDeleted() && !a.consumed && (all || civ.knownAnomalies.Any(k => k.ID == a.ID)))
            .Select(a =>
            {
                var near = u.stars.OrderBy(s => (s.position - a.position).Length()).FirstOrDefault();
                return new MapAnomalyDto(a.ID, a.position.x, a.position.y, LocalizeOrRaw("FE_ANOMALY"), "assets/empire_management/anomaly.png", near?.ID);
            }).ToList();
    }
}
