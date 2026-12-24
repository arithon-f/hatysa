using System.Reflection;
using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Diplomacy;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Settlements;

namespace MooServer;

// Flotas: panel FleetControl (SWFFleetControl), órdenes de la barra de acciones, ruta estimada y movimiento.
// Sigue SWFFleetControl.cs, VisualFleet.cs, GalaxyFleetsManager.cs y GalaxyViewUserInput.cs del juego.

public sealed record FleetControlDto(
    int FleetId, int OwnerCivId, bool IsPlayerOwned, string OwnerTitle, string OwnerColorHex,
    string SelectedTitle, string Status, List<FleetTabDto> Tabs, int SelectedTab, FleetStatsDto Stats,
    List<FleetShipCardDto> Ships, bool CanSplit, List<FleetActionDto> Actions, List<int> SelectedShipIds,
    FleetRallyDto? Rally, float Speed, FleetRallyDto? RallyMarked = null);

/// Adónde manda RALLY (FlRallyTarget o el punto marcado) y en cuántos turnos llega la selección.
public sealed record FleetRallyDto(int NodeId, string Name, int Turns);

public sealed record FleetTabDto(int FleetId, string Label);

public sealed record FleetStatsDto(int Firepower, int NonMilitary, int Military, int Bombs, int Troops, int Attack, int Defense);

public sealed record FleetShipCardDto(int Id, string Name, string Icon, string FlagType, bool HasMovesLeft, bool Selected,
    float HullIntegrity, bool HasLeader, int BlueprintId, bool CanAttack, bool CarriesTroops, int Attack, int Defense, string? Colonists = null);

public sealed record FleetActionDto(string Id, string Icon, bool Enabled, string Tooltip, bool Separator, bool Supported);

public sealed record RouteNodeDto(int Id, string Kind, int? StarId, float X, float Y, int Eta);

/// Lugar de cada imperio alrededor de un objeto: cantidad de imperios con flotas y su índice fijo (clave = civId).
public sealed record FleetOrbitSlotsDto(int Count, Dictionary<string, int> Slots);

/// Nodo bloqueado o custodiado (NavigationNode.Blocker): el original lo marca con el BlockMarker rojo. Kind: planet | warpgate.
public sealed record MapBlockerDto(int NodeId, string Kind, int StarId, int BlockerCivId, bool Mine);

/// Here: no hay viaje porque la flota ya está ahí (aunque vaya de paso a otro lugar).
public sealed record FleetRouteDto(int FleetId, int TargetNodeId, bool CanTravel, int Turns, List<RouteNodeDto> Nodes,
    string TargetName = "", List<RoutePresenceDto>? Present = null, bool Here = false);

/// Flotas de un imperio que se ven en el sistema de destino. Attack es la misma cifra que muestra el panel de la flota.
public sealed record RoutePresenceDto(int CivId, string Owner, string ColorHex, int Ships, int Attack);

/// Alcance de una flota (FlPreviewRoute): turnos hasta cada estrella, a la velocidad de la nave más lenta elegida.
public sealed record FleetReachStarDto(int StarId, int Eta);

public sealed record FleetReachDto(int FleetId, List<FleetReachStarDto> Stars);

public sealed record TravelBlockedDialogDto(string Title, string Message, string HeaderImage, string ButtonLabel);

public sealed record FleetOrderResult(GalaxySnapshot Snapshot, int? FleetId, string? Message, List<CombatReportDto>? Combats = null,
    List<MpBattleDto>? Battles = null, TravelBlockedDialogDto? BlockedDialog = null,
    FleetOrderConfirmDto? Confirm = null, CombatWarCheckDto? War = null, int? WarCivId = null, EndGameDto? EndGame = null);

/// La orden pide confirmación antes de cumplirse (colonizar): se repite con confirmed = true.
public sealed record FleetOrderConfirmDto(string Title, string Message);

public sealed partial class GameSession
{
    // globals.yaml FLEET_ACTIONS (+ rally, que agrega UCP): ícono, tooltip y separador.
    private static readonly Dictionary<string, (string Icon, string Tooltip, bool Separator)> FlActions = new()
    {
        ["attack"] = ("assets/fleet_controls/attack.png", "FE_ATTACK", false),
        ["explore"] = ("assets/fleet_controls/autoexplore.png", "FE_AUTOEXPLORE", false),
        ["travel"] = ("assets/fleet_controls/goThrough.png", "FE_TRAVEL", false),
        ["antares"] = ("assets/fleet_controls/goThrough.png", "FE_TRAVEL", false),   // abre la ventana de ataque (combat_targets con antares)
        ["colonize"] = ("assets/fleet_controls/colonize.png", "FE_COLONIZE", false),
        ["build"] = ("assets/fleet_controls/build.png", "FE_BUILD", false),
        ["unload"] = ("assets/fleet_controls/unload.png", "FE_UNLOAD", false),
        ["guard"] = ("assets/fleet_controls/guard.png", "FE_GUARD", false),
        ["unguard"] = ("assets/fleet_controls/disengage.png", "FE_UNGUARD", false),
        ["block"] = ("assets/fleet_controls/guard.png", "FE_BLOCK", false),
        ["blockade"] = ("assets/fleet_controls/guard.png", "FE_BLOCKADE", false),
        ["disengage"] = ("assets/fleet_controls/disengage.png", "FE_DISENGAGE", false),
        ["rally"] = ("assets/fleet_controls/rally.png", "Rally", false),
        ["rally_marked"] = ("assets/icons/icon_rally.png", "Rally", false),
        ["skip"] = ("assets/fleet_controls/skip.png", "FE_SKIP", true),
        ["upgrade"] = ("assets/fleet_controls/retrofit.png", "FE_UPGRADE", false),
        ["sleep"] = ("assets/fleet_controls/sleep.png", "FE_SLEEP", false),
        ["scrap"] = ("assets/fleet_controls/scrap.png", "FE_SCRAP", false),
    };

    private static readonly string[] FlFleetLetters =
        { "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M", "N", "O", "P", "Q", "R", "S", "T", "U", "V", "W", "X", "Y", "Z" };

    private partial bool TryDispatchFlotas(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "fleet_control":
                result = FlGetFleetControl(Program.GetRequiredInt(p, "fleetId"), FlIntList(p, "shipIds"), Program.GetBool(p, "revealAll", false));
                return true;
            case "fleet_action":
                result = FlFleetAction(Program.GetRequiredInt(p, "fleetId"),
                    Program.GetString(p, "action") ?? throw new ArgumentException("action required"),
                    FlIntList(p, "shipIds"), Program.GetBool(p, "revealAll", false), Program.GetBool(p, "confirmed", false));
                return true;
            case "fleet_preview_route":
                result = FlRouteCard(FlPreviewRoute(Program.GetRequiredInt(p, "fleetId"), Program.GetRequiredInt(p, "targetNodeId"), FlIntList(p, "shipIds")));
                return true;
            case "fleet_force_move":
            {
                // Botón MOVE de la barra inferior (SWFEmpireBottomBar.OnMOveBtnClicked)
                FlRun(new ForceFleetMovement(RequireLocalCiv().ID));
                result = new FleetOrderResult(GetGalaxySnapshot(Program.GetBool(p, "revealAll", false)), null, null);
                return true;
            }
            case "fleet_orbit_slots":
            {
                // GalaxyUtils.GetFleetCapableCivilizations + GetFixedCivilizationOrbitIndex: cada imperio tiene su lugar fijo
                // alrededor de la estrella (GalaxyFleetsManager.GetOrbitingPosition) y de los demás objetos (StarSystemFleetsManager).
                // El total (Count) es el de la lista del motor, sin Orion cuando hay monstruos; Orion entra igual en el diccionario como
                // alias del índice de los monstruos, porque GetFixedCivilizationOrbitIndex le asigna ese lugar.
                var u = RequireUniverse();
                var civs = GalaxyUtils.GetFleetCapableCivilizations(u);
                var slots = civs.Concat(u.Civilizations.Where(c => c is not IndependentCivilization && !civs.Contains(c)))
                    .OrderBy(c => c.index)
                    .ToDictionary(c => c.ID.ToString(), c => GalaxyUtils.GetFixedCivilizationOrbitIndex(c, civs));
                result = new FleetOrbitSlotsDto(civs.Count, slots);
                return true;
            }
            case "map_blockers":
            {
                // StageGalaxyView.UpdateNavigationNodeBlockingState: nodos con bloqueador según lo que la civilización local conoce
                var civ = RequireLocalCiv();
                var u = RequireUniverse();
                // Lo propio se lee del nodo real: el dato conocido (KnownNodeData) se refresca recién con el turno
                result = civ.GetKnownNodes()
                    .Select(k => (Node: u.GetObject(k.ID) as NavigationNode, Known: k.Blocker, Visible: k.IsVisible()))
                    .Where(t => t.Node is Planet or Warpgate && t.Node.Root is Star)
                    // Custodia propia: del nodo real. Si lo conocido era mío pero ya no lo es, el bloqueador actual solo se
                    // revela con el nodo a la vista (sensores); fuera de ellos no se filtra nada de la niebla de guerra.
                    .Select(t => (t.Node, Blocker: t.Node!.Blocker == civ ? civ : t.Known == civ ? (t.Visible ? t.Node.Blocker : null) : t.Known))
                    .Where(t => t.Blocker != null)
                    .Select(t => new MapBlockerDto(t.Node!.ID, t.Node is Warpgate ? "warpgate" : "planet", t.Node.Root.ID, t.Blocker!.ID, t.Blocker.ID == civ.ID))
                    .ToList();
                return true;
            }
            case "localize":
                result = (Program.GetString(p, "keys") ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries)
                    .ToDictionary(k => k, k => LocalizeOrRaw(k));
                return true;
            case "fleet_reach":
                result = FlReach(Program.GetRequiredInt(p, "fleetId"), FlIntList(p, "shipIds"));
                return true;
            case "set_rally_point":
                result = FlSetRally(Program.GetRequiredInt(p, "planetId"), Program.GetBool(p, "revealAll", false));
                return true;
            case "fleet_explore_all_scouts":
                result = FlExploreAllScouts(Program.GetBool(p, "revealAll", false));
                return true;
            case "fleet_move":
                result = FlMoveFleet(Program.GetRequiredInt(p, "fleetId"), Program.GetRequiredInt(p, "targetNodeId"),
                    FlIntList(p, "shipIds"), Program.GetBool(p, "revealAll", false));
                return true;
            default:
                result = null;
                return false;
        }
    }

    private static List<int> FlIntList(JsonElement? p, string name)
    {
        var list = new List<int>();
        if (p.HasValue && p.Value.ValueKind == JsonValueKind.Object && p.Value.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.Array)
            foreach (var e in v.EnumerateArray())
                if (e.TryGetInt32(out int i)) list.Add(i);
        return list;
    }

    // --- Selección ---

    /// Predicado de visibilidad del mapa (el mismo que filtra snapshot.fleets): flotas propias o ajenas que los sensores ven ahora.
    /// revealAll es la revelación explícita de depuración y solo la pasan las consultas que la reciben por RPC.
    private static bool FlVisibleOnMap(Fleet fleet, Civilization viewer, bool revealAll = false)
        => revealAll || fleet.owner.ID == viewer.ID || fleet.IsVisibleTo(viewer);

    private Fleet FlRequireFleet(int fleetId, bool revealAll = false)
    {
        var fleet = RequireUniverse().GetObject<Fleet>(fleetId);
        if (fleet == null || fleet.IsDeleted() || fleet.Ships.Count(s => !s.IsDeleted()) == 0)
            throw new InvalidOperationException("That fleet no longer exists.");
        // Una flota ajena fuera del escáner no se puede seleccionar por ID (no revela sus naves ni sus hermanas)
        if (!FlVisibleOnMap(fleet, RequireLocalCiv(), revealAll))
            throw new InvalidOperationException("That fleet is out of sensor range.");
        return fleet;
    }

    /// Naves elegidas como ShipInfo. Vacío o con IDs viejos = toda la flota (como SelectedShips del juego).
    private static List<ShipInfo> FlSelectedShips(Fleet fleet, List<int> shipIds, out List<ShipInfo> all, bool strict = false)
    {
        all = fleet.Ships.Where(s => !s.IsDeleted()).Select(s => new ShipInfo(s)).ToList();
        if (shipIds.Count == 0) return all;
        var sel = all.Where(s => shipIds.Contains(s.ID)).ToList();
        // En una orden, una selección vieja (p. ej. un segundo clic tras separar naves) no debe caer en «toda la flota»
        if (strict && sel.Count != shipIds.Distinct().Count())
            throw new InvalidOperationException("The fleet changed. Select the ships again.");
        return sel.Count == 0 ? all : sel;
    }

    /// Como canBeSplited del panel: en órbita y no en una anomalía.
    private static bool FlCanSplit(Fleet fleet) => fleet.orbiting != null && !(fleet.orbiting is Anomaly);

    /// Flotas del mismo dueño que comparten ícono: en órbita, el mismo sistema; en tránsito, la misma posición.
    private List<Fleet> FlSiblingFleets(Fleet fleet, bool revealAll = false)
    {
        var owner = fleet.owner;
        var root = fleet.orbiting?.Root;
        var viewer = RequireLocalCiv();
        return owner.fleets.Where(f => !f.IsDeleted() && f.Ships.Any(s => !s.IsDeleted())
            && FlVisibleOnMap(f, viewer, revealAll) && (f == fleet ||
                (root != null && f.orbiting != null && f.orbiting.Root == root) ||
                (root == null && f.orbiting == null && f.LastDepartedNode == fleet.LastDepartedNode && f.NextDestination == fleet.NextDestination
                    && (f.Position - fleet.Position).Length() < 0.01f)))
            .OrderBy(f => f.ID).ToList();
    }

    // --- Panel ---

    private FleetControlDto FlGetFleetControl(int fleetId, List<int> shipIds, bool revealAll = false)
    {
        var localCiv = RequireLocalCiv();
        var fleet = FlRequireFleet(fleetId, revealAll);
        fleet.RefreshFleetStatus();
        bool isOwn = fleet.owner.ID == localCiv.ID;
        bool canSplit = FlCanSplit(fleet);
        if (!isOwn || !canSplit) shipIds = new List<int>();
        var selected = FlSelectedShips(fleet, shipIds, out var all);

        var siblings = FlSiblingFleets(fleet, revealAll);
        string fleetWord = LocalizeOrRaw("GLOBAL_FLEET");
        var tabs = siblings.Select((f, i) => new FleetTabDto(f.ID,
            (fleetWord + " " + string.Concat(Enumerable.Repeat(FlFleetLetters[0], i / FlFleetLetters.Length)) + FlFleetLetters[i % FlFleetLetters.Length]).ToUpperInvariant())).ToList();

        string ownerTitle = fleet.owner is OrionCivilization ? LocalizeOrRaw("FE_FLEET_GUARDIAN")
            : fleet.owner is MonsterCivilization ? LocalizeOrRaw("FE_FLEET_SPACE_MONSTER")
            : FlFormat(all.Count != 1 ? "FE_FLEET_RACE_PLURAL" : "FE_FLEET_RACE_SINGULAR", fleet.owner.race.Name);

        // Orden de SWFFleetControl.FlashString_ParseShips
        var sorted = all.ToList();
        sorted.Sort((m1, m2) =>
        {
            int c = m2.Blueprint.hull.hullClass.CompareTo(m1.Blueprint.hull.hullClass);
            if (c != 0) return c;
            c = string.Compare(FlShipName(m1), FlShipName(m2), StringComparison.Ordinal);
            if (c != 0) return c;
            c = (m2.Leader != null ? 1 : 0).CompareTo(m1.Leader != null ? 1 : 0);
            if (c != 0) return c;
            return m2.HullIntegrity.CompareTo(m1.HullIntegrity);
        });
        string shipFolder = ResolveShipAssetFolder(fleet.owner.race);
        var cards = sorted.Select(s => new FleetShipCardDto(
            s.ID, FlShipName(s), s.Blueprint.GetIcon(shipFolder, "holographic") ?? string.Empty, s.Blueprint.hull.flagType ?? string.Empty,
            s.HasMovementsLeft(), shipIds.Contains(s.ID), s.HullIntegrity,
            s.HasLeader() && !s.Leader.IsTravelling, s.Blueprint.ID, s.Blueprint.HasProperty(ShipBlueprint.Property.ATTACK),
            s.Blueprint.HasProperty(ShipBlueprint.Property.INVADE), (int)s.Blueprint.GetAttackRating(), (int)s.Blueprint.GetDefenseRating(),
            s.Blueprint.CanTransportCivilians() && s.Reference.Passenger?.Race is { } r ? LocalizeOrRaw(r.Name) : null)).ToList();
        FleetRallyDto? rallyTo(NavigationNode? node)
        {
            if (!isOwn || node == null) return null;
            var route = FlPreviewRoute(fleetId, node.ID, shipIds);
            return route.CanTravel ? new FleetRallyDto(node.ID, node is Anomaly ? LocalizeOrRaw("FE_ANOMALY") : LocalizeOrRaw(node.Name), route.Turns) : null;
        }

        return new FleetControlDto(
            FleetId: fleet.ID, OwnerCivId: fleet.owner.ID, IsPlayerOwned: isOwn,
            OwnerTitle: ownerTitle.ToUpperInvariant(), OwnerColorHex: RaceColorHex(fleet.owner.race),
            SelectedTitle: LocalizeOrRaw("FE_SELECTED_FLEET"), Status: FlStatusText(fleet, localCiv),
            Tabs: tabs, SelectedTab: Math.Max(0, siblings.IndexOf(fleet)), Stats: FlStats(selected, localCiv),
            Ships: cards, CanSplit: canSplit && isOwn, Actions: isOwn ? FlActionsFor(fleet, selected, all, localCiv) : new List<FleetActionDto>(),
            SelectedShipIds: all.Where(s => shipIds.Contains(s.ID)).Select(s => s.ID).ToList(),
            Rally: rallyTo(FlRallyTarget(fleet)), Speed: isOwn ? GalaxyUtils.GetMinTravelSpeed(selected) : 0f, RallyMarked: rallyTo(FlMarkedRally(fleet)));
    }

    /// ShipInfo.get_Name: nombre del diseño, más la raza de los colonos si es un carguero.
    private static string FlShipName(ShipInfo s)
    {
        var bp = s.Reference.blueprint;
        string text = LocalizeOrRaw(bp.GetName());
        var race = s.Reference.Passenger?.Race;
        if (bp.CanTransportCivilians() && race != null) text += FlFormat("SHIPICON_FREIGHTER_RACE_APPEND", race.Name);
        return text;
    }

    private static string FlFormat(string key, params object[] args)
    {
        try { return Localization.Format(key, args); } catch { return string.Join(" ", args); }
    }

    /// FlashString_ParseSelectedFleetInfo: estado o «En route to X».
    private static string FlStatusText(Fleet fleet, Civilization localCiv)
    {
        bool hasDest = fleet.travelPath.Count > 1;
        if (!hasDest)
        {
            string key = fleet.CheckStatusAny(FleetStatus.Sleep) ? "FE_SLEEPING"
                : fleet.CheckStatusAny(FleetStatus.Skipping) ? "FE_SKIPPED"
                : fleet.CheckStatusAny(FleetStatus.Working) ? "FE_WORKING"
                : fleet.CheckStatusAny(FleetStatus.Guard) ? "FE_GUARDING"
                : fleet.CheckStatusAny(FleetStatus.AutoExplore) ? "Exploring"
                : !fleet.CanMoveAny() ? "FE_NO_MOVES"
                : "FE_READY";
            return LocalizeOrRaw(key);
        }
        return LocalizeOrRaw("FE_TRAVELLING_TO") + " "
            + FlKnownName(fleet.owner.ID != localCiv.ID ? fleet.NextDestination : fleet.travelPath[fleet.travelPath.Count - 1], localCiv);
    }

    /// Nombre de un destino según lo que la civilización sabe de él.
    private static string FlKnownName(NavigationNode? node, Civilization localCiv)
    {
        if (node is Warpgate)
            node = node.Root is Star st && localCiv.IsStarNameKnown(st) ? node.Root : null;
        else if (node is Planet pl && !localCiv.IsPlanetVisited(pl))
            node = null;
        return node is Anomaly ? LocalizeOrRaw("FE_ANOMALY") : node != null ? LocalizeOrRaw(node.Name) : LocalizeOrRaw("FE_UNKNOWN");
    }

    /// Completa la ruta con el nombre del destino y las flotas que se ven en ese sistema (tarjeta bajo el mouse).
    private FleetRouteDto FlRouteCard(FleetRouteDto route)
    {
        var u = RequireUniverse();
        var civ = RequireLocalCiv();
        var node = u.GetObject<NavigationNode>(route.TargetNodeId);
        if (node == null) return route;
        var star = node.GetStar();
        string name = node is Star s && !civ.IsStarNameKnown(s) ? LocalizeOrRaw("FE_UNKNOWN") : FlKnownName(node, civ);
        var present = star == null ? new List<RoutePresenceDto>() : u.Civilizations
            .Select(c => (Civ: c, Ships: c.fleets.Where(f => !f.IsDeleted() && f.ID != route.FleetId && f.orbiting?.GetStar() == star && FlVisibleOnMap(f, civ))
                .SelectMany(f => f.Ships).Where(x => !x.IsDeleted()).ToList()))
            .Where(t => t.Ships.Count > 0)
            .Select(t => new RoutePresenceDto(t.Civ.ID, t.Civ.Name, RaceColorHex(t.Civ.race), t.Ships.Count, t.Ships.Sum(x => (int)x.blueprint.GetAttackRating())))
            .OrderByDescending(r => r.Attack).ToList();
        return route with { TargetName = name, Present = present };
    }

    private static readonly MethodInfo? FlInfantryCapacity = typeof(Civilization).GetMethod("GetTransportInfantryCapacity",
        BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public, null, new[] { typeof(ShipBlueprint) }, null);

    private static FleetStatsDto FlStats(List<ShipInfo> selected, Civilization localCiv)
    {
        var bps = FleetHelper.ExtractBlueprints(selected);
        var military = FleetHelper.CollectWithProperty(bps, ShipBlueprint.Property.MILITARY);
        var invaders = FleetHelper.CollectWithProperty(bps, ShipBlueprint.Property.INVADE);
        int troops = 0;
        foreach (var bp in invaders)
            troops += FlInfantryCapacity != null ? (int)FlInfantryCapacity.Invoke(localCiv, new object[] { bp })! : bp.hull.marinesRequired;
        int attack = 0, defense = 0;
        foreach (var bp in bps)
        {
            attack += (int)bp.GetAttackRating();
            defense += (int)bp.GetDefenseRating();
        }
        return new FleetStatsDto(
            Firepower: (int)FleetCombatHelper.GetBlueprintsMilitaryFirepower(bps),
            NonMilitary: bps.Count - military.Count, Military: military.Count,
            Bombs: FleetCombatHelper.GetBombsCount(bps, ColonyAttackType.AnyBomb),
            Troops: troops, Attack: attack, Defense: defense);
    }

    /// FlashString_ParseFleetActions, con las mismas condiciones del juego.
    private List<FleetActionDto> FlActionsFor(Fleet fleet, List<ShipInfo> sel, List<ShipInfo> all, Civilization civ)
    {
        var node = fleet.orbiting;
        bool own = true;
        bool notMoved = !FleetHelper.HasAnyStatusFlag(sel, FleetStatus.AlreadyMoved);
        bool hasDest = fleet.travelPath.Count > 1;
        bool interstellar = fleet.InTransit() && fleet.LastDepartedNode != null && fleet.NextDestination != null
            && Fleet.IsInterstellarTravel(fleet.LastDepartedNode, fleet.NextDestination);
        bool locked = fleet.automaticPathActive;
        var bps = FleetHelper.ExtractBlueprints(sel);
        bool canFight = own && FleetHelper.HasAnyWithProperty(bps, (ShipBlueprint.Property)28);
        bool canAttackProp = own && FleetHelper.HasAnyWithProperty(bps, ShipBlueprint.Property.ATTACK);
        bool attackEnabled = canFight && FleetHelper.HasActionEngageCombatAtNode(fleet.owner, node, bps, FleetHelper.CollectStatusFlagsAll(sel));
        bool guarding = FleetHelper.HasAnyStatusFlag(sel, FleetStatus.Guard);
        bool notGuardingOwn = own && !guarding;
        bool block = canAttackProp && FleetHelper.HasActionBlockAtNode(fleet.owner, node);
        bool blockade = canAttackProp && FleetHelper.HasActionBlockadeAtNode(fleet.owner, node);
        bool guard = own && !block && !blockade && FleetHelper.HasActionGuard(fleet.owner, node);
        bool sleepEnabled = own && !fleet.CheckStatusAll(FleetStatus.Sleep) && !fleet.CheckStatusAll(FleetStatus.Guard) && !locked && !interstellar;
        bool blackHole = own && FleetHelper.HasActionTravelThroughBlackHole(node);
        bool sleeping = fleet.CheckStatusAny(FleetStatus.Sleep);
        bool skipping = fleet.CheckStatusAny(FleetStatus.Skipping);
        bool skipEnabled = own && notMoved && !hasDest && !skipping && !sleeping && !guarding && !interstellar && !locked;
        bool colonize = own && FleetHelper.HasAnyWithProperty(bps, ShipBlueprint.Property.COLONIZE);
        bool colonizeEnabled = colonize && FleetHelper.HasActionColonizeAtNode(fleet.owner, node, bps);
        bool build = own && FleetHelper.HasAnyWithProperty(bps, ShipBlueprint.Property.BUILD);
        bool buildEnabled = build && FleetHelper.HasActionBuildAtNode(fleet.owner, node, bps);
        bool unload = own && FleetHelper.HasAnyWithProperty(bps, ShipBlueprint.Property.POPULATE);
        bool unloadEnabled = unload && FleetHelper.HasActionUnshipPopulationAtNode(fleet.owner, node, bps);
        bool explore = own && FleetHelper.HasAnyWithProperty(bps, ShipBlueprint.Property.AUTOEXPLORE);
        bool exploreEnabled = explore && !civ.HasExploredEverything();   // también en una ruta automática (viaje a una anomalía): la termina y espera
        string? stopExploring = !FleetHelper.HasAnyStatusFlag(sel, FleetStatus.AutoExplore) ? null
            : locked ? "Finish this trip, then wait for new orders." : node == null ? "Finish this jump, then wait for new orders." : "Wait here for new orders.";
        bool upgrade = own && bps.Any(b => b.blueprintUpgradedBy != null);
        bool upgradeEnabled = upgrade && fleet.IsOrbitingValidSettlementForUpgrade();
        var ships = sel.Select(s => s.Reference).ToList();
        bool scrap = own && ships.Count > 0;
        bool scrapEnabled = scrap && FleetHelper.GetShipsCountByBlueprint(ships[0].blueprint, ships) == ships.Count;
        bool portal = own && FleetHelper.HasActionTravelThroughAntaranPortal(node);
        bool portalEnabled = portal && RequireUniverse().IsVictoryConditionActive(Universe.VictoryType.Antarans) && FleetHelper.HasAnyWithProperty(bps, ShipBlueprint.Property.ATTACK);
        bool rallyEnabled = own && FlRallyTarget(fleet) != null && !locked;
        // El botón abre la elección de blanco (GameSession.Combate.cs): flotas, defensas, bombardeo o invasión
        bool attackSupported = node != null && !locked;

        var list = new List<FleetActionDto>();
        // detail: línea extra del tooltip (costo, o el motivo cuando está deshabilitado)
        void Add(string id, bool available, bool enabled, bool supported = true, string? detail = null)
        {
            if (!available || !FlActions.TryGetValue(id, out var info)) return;
            string text = LocalizeOrRaw(info.Tooltip);
            text = text.ToUpperInvariant();
            if (!enabled) text += ": " + LocalizeOrRaw("FE_UNAVAILABLE_ACTION");
            if (!string.IsNullOrEmpty(detail)) text += "\n" + detail;
            list.Add(new FleetActionDto(id, info.Icon, enabled, text, info.Separator, supported));
        }
        Add("attack", canFight, attackEnabled && !locked, attackSupported);
        Add("explore", explore, exploreEnabled, detail: stopExploring);   // con detalle, el botón es para dejar de explorar
        Add("travel", blackHole, blackHole && notMoved && !locked, detail: notMoved
            ? "Jump to the linked wormhole." : "The fleet has already moved this turn.");
        Add("antares", portal && !blackHole, portalEnabled && !locked, detail: "Attack Antares through the portal.");
        Add("colonize", colonize, colonizeEnabled);
        Add("build", build, buildEnabled && !locked, detail: buildEnabled ? null : "There is nothing this Space Factory can build here.");
        Add("unload", unload, unloadEnabled, detail: unload ? FlUnloadDetail(node, unloadEnabled) : null);
        Add("block", block && !guarding, !locked);
        Add("blockade", blockade && !guarding, !locked);
        Add("guard", guard && !guarding, !locked);
        Add("unguard", guard && guarding, !locked);
        Add("disengage", (block || blockade) && guarding, !locked);
        Add("guard", notGuardingOwn && !guard && !block && !blockade, false);
        Add("rally", own, rallyEnabled);
        Add("rally_marked", own && civ.lastPlanetDestination != null && civ.lastPlanetDestination != node, FlMarkedRally(fleet) != null && !locked);
        Add("skip", own, skipEnabled);
        // Siempre a la vista, aunque no se pueda: el detalle dice por qué (la ventana deja mejorar solo algunas, así que basta pagar una)
        var upCosts = sel.Select(s => s.Reference.blueprint).Where(b => b.blueprintUpgradedBy != null).Select(b => b.GetUpgradeCost()).ToList();
        bool upFunds = upgrade && upCosts.Min() <= civ.billionCredits;
        Add("upgrade", own, upgradeEnabled && upFunds && !locked, detail: !upgrade ? "There is no newer design for these ships."
            : !upgradeEnabled ? "Ships can only be refitted in orbit of one of your colonies or a station that allows it."
            : locked ? "This fleet is following an automatic route."
            : upFunds ? $"{FlNum(upCosts.Sum())} BC to refit all of them. You have {FlNum(civ.billionCredits)} BC."
            : $"It takes {FlNum(MathF.Ceiling(upCosts.Min()))} BC to refit one of them. You have {FlNum(civ.billionCredits)} BC.");
        Add("sleep", own, sleepEnabled);
        Add("scrap", scrap, scrapEnabled && !locked, detail: scrapEnabled
            ? $"Returns {FlNum(ships[0].blueprint.GetScrapValue() * ships.Count)} BC." : "Select ships of a single design to scrap them.");
        return list;
    }

    private static string FlNum(float v) => MathF.Floor(v).ToString("N0", System.Globalization.CultureInfo.InvariantCulture);

    /// validRallyPoint: último destino de flota (o de planeta) alcanzable.
    private static NavigationNode? FlRallyTarget(Fleet fleet)
    {
        var dest = fleet.owner.lastFleetDestination;
        if (dest != null && fleet.CanTravelTo(dest)) return dest;
        dest = fleet.owner.lastPlanetDestination;
        if (dest != null && fleet.CanTravelTo(dest)) return dest;
        return null;
    }

    /// El punto de reunión permanente de UCP (SWFFleetControl.OnMouseUpRally con Ctrl), si se puede llegar.
    private static NavigationNode? FlMarkedRally(Fleet fleet) =>
        fleet.owner.lastPlanetDestination is { } dest && dest != fleet.orbiting && fleet.CanTravelTo(dest) ? dest : null;

    /// GalaxyViewUserInput.SelectFocusedPlanet con Ctrl: marca una colonia propia, o la desmarca si ya era esa. -1 lo quita.
    /// Solo colonias: el alfiler del mapa va en su cartel, y en una avanzada no se vería.
    private GalaxySnapshot FlSetRally(int planetId, bool revealAll)
    {
        var civ = RequireLocalCiv();
        if (planetId != -1 && (RequireUniverse().GetObject<Planet>(planetId) is not { Colony: { } c } || c.Owner.ID != civ.ID))
            throw new InvalidOperationException("The rally point must be one of your colonies.");
        FlRun(new ActionRallyPoint(civ.ID, civ.lastPlanetDestination?.ID == planetId ? -1 : planetId, fleetRoute: false));
        return GetGalaxySnapshot(revealAll);
    }

    /// Por qué no se puede desembarcar aquí, o cuántos colonos caben.
    private static string FlUnloadDetail(NavigationNode? node, bool enabled)
    {
        if (!enabled) return "Colonists can only land on one of your own colonies.";
        var col = ((Planet)node!).Colony;
        int libres = col.MaxPopulation - col.Population;
        return libres > 0 ? $"{LocalizeOrRaw(col.Placement.Name)} has room for {libres} more." : $"{LocalizeOrRaw(col.Placement.Name)} is full.";
    }

    /// Desembarca en orden hasta llenar la colonia; el motor ignora las que no caben.
    private string FlUnload(Fleet fleet, List<ShipInfo> sel)
    {
        var colony = (fleet.orbiting as Planet)?.Colony ?? throw new InvalidOperationException("There is no colony here.");
        string name = LocalizeOrRaw(colony.Placement.Name);
        if (colony.Population >= colony.MaxPopulation)
            throw new InvalidOperationException(FlFormat("NODE_DEVELOPMENT_INVALID_UNLOAD_DESCRIPTION", name));
        var ships = sel.Select(s => s.Reference).Where(s => !s.IsDeleted() && s.blueprint.CanTransportCivilians()).ToList();
        int antes = colony.Population;
        foreach (var s in ships.Take(colony.MaxPopulation - antes))
            FlRun(new ActionUnshipPopulation(colony, fleet, s));
        int n = colony.Population - antes, quedan = ships.Count - n;
        return $"{n} {(n == 1 ? "colonist" : "colonists")} landed on {name}. Population {colony.Population} of {colony.MaxPopulation}."
            + (quedan > 0 ? $" It is full: {quedan} {(quedan == 1 ? "transport stays" : "transports stay")} in orbit." : "");
    }

    // --- Órdenes ---

    private void FlRun(GameAction action)
    {
        action.senderPlayerID = _localPlayerId;
        RequireServer().RunAndBroadcast(action);
        DrainNetworkPackets();
    }

    private FleetOrderResult FlFleetAction(int fleetId, string actionId, List<int> shipIds, bool revealAll, bool confirmed = false)
    {
        var localCiv = RequireLocalCiv();
        var fleet = FlRequireFleet(fleetId);
        if (fleet.owner.ID != localCiv.ID) throw new InvalidOperationException("That fleet isn't yours.");
        fleet.RefreshFleetStatus();
        // Fuera de órbita no se separan naves: una selección parcial no debe convertirse en «toda la flota»
        if (!FlCanSplit(fleet) && shipIds.Count > 0 && fleet.Ships.Any(s => !s.IsDeleted() && !shipIds.Contains(s.ID)))
            throw new InvalidOperationException("This fleet can't be split here. Select the whole fleet.");
        var sel = FlSelectedShips(fleet, shipIds, out var all, strict: true);
        var dto = FlActionsFor(fleet, sel, all, localCiv).FirstOrDefault(a => a.Id == actionId && a.Enabled)
            ?? throw new InvalidOperationException("That order isn't available right now.");
        if (!dto.Supported) throw new InvalidOperationException("This order isn't available in the native port yet.");
        var keep = sel.Select(s => s.ID).ToList();
        string? message = null;

        switch (actionId)
        {
            case "skip":
                FlRun(new ActionFleetFlags(fleet, FleetStatus.Skipping, sel));
                break;
            case "sleep":
                FlRun(new ActionFleetFlags(fleet, FleetStatus.Sleep, sel));
                break;
            case "unguard":
            case "disengage":
                FlRun(new ActionBlockNode(fleet, false, sel));
                break;
            case "guard":
            case "block":
            case "blockade":
                if (FlBlockadeWar(fleet, sel, localCiv) is { } war)
                    return new FleetOrderResult(GetGalaxySnapshot(revealAll), fleet.ID, null, War: war, WarCivId: fleet.orbiting!.GetSettlement()!.Owner.ID);
                FlRun(new ActionBlockNode(fleet, true, sel));
                break;
            case "explore":
            {
                bool on = FleetHelper.HasAnyStatusFlag(sel, FleetStatus.AutoExplore);
                var ships = FleetHelper.CollectWithProperty(sel, ShipBlueprint.Property.AUTOEXPLORE);
                ships = FleetHelper.CollectWithStatus(ships, FleetStatus.AutoExplore, on);
                FlRun(new ActionAutoExplore(fleet, !on, ships));
                break;
            }
            case "colonize":
                if (!confirmed && FlColonizeConfirm(fleet, localCiv) is { } confirm)
                    return new FleetOrderResult(GetGalaxySnapshot(revealAll), fleet.ID, null, Confirm: confirm);
                message = FlColonize(fleet, localCiv);
                break;
            case "travel":
                message = OrTravel(fleet, sel);
                break;
            // Abren su ventana (GameSession.Ordenes.cs): fleet_build_options, fleet_upgrade_options, fleet_scrap_options
            case "build":
            case "upgrade":
            case "scrap":
                throw new InvalidOperationException($"Use fleet_{actionId}_options to choose what to do.");
            case "unload":
                message = FlUnload(fleet, sel);
                break;
            case "rally":
            case "rally_marked":
            {
                var dest = (actionId == "rally" ? FlRallyTarget(fleet) : FlMarkedRally(fleet)) ?? throw new InvalidOperationException("There is no rally point to go to.");
                FlRun(new ActionFleetMoveShips(fleet, dest, sel, bUseKnownData: true));
                keep = sel.Select(s => s.ID).ToList();   // el panel sigue a las que se mandaron
                break;
            }
            case "attack":
            {
                // Sin la elección de blanco del juego (PickToAttack): ataca a la primera flota enemiga del lugar, en combate automático.
                var targets = fleet.GetCombatableFleets().Where(f => !f.IsDeleted()).ToList();
                if (targets.Count == 0) throw new InvalidOperationException("There is no enemy fleet to attack here.");
                // Como SWFCombat.CheckAttackPopup: sin la ventana de confirmación, solo se ataca a quien ya es hostil
                var target = targets.FirstOrDefault(f => FlAttackBlocker(localCiv, f) == null)
                    ?? throw new InvalidOperationException(FlAttackBlocker(localCiv, targets[0])!);
                var reports = AttackFleetAuto(fleet.ID, target.ID);
                var battles = MpBattles(RequireUniverse(), localCiv);
                return new FleetOrderResult(GetGalaxySnapshot(revealAll), FlFleetHolding(keep, fleet), null, reports, battles);
            }
            default:
                throw new InvalidOperationException("This order isn't available in the native port yet.");
        }
        return new FleetOrderResult(GetGalaxySnapshot(revealAll), FlFleetHolding(keep, fleet), message);
    }

    /// Motivo por el que atacar a esa flota pediría confirmación o está prohibido (tregua, pactos, declarar guerra); null si es hostil.
    private string? FlAttackBlocker(Civilization localCiv, Fleet target)
    {
        if (target.owner is not MajorCivilization major || localCiv is not MajorCivilization mine) return null;
        var rel = major.GetRelationshipWith(mine);
        if (rel == null || rel.IsAtWar) return null;
        if (rel.HasTruce()) return LocalizeOrRaw("FE_POPUP_TITLE_ATTACK_ON_TRUCE_MESSAGE");
        string key = rel.HasDefensivePact() ? "FE_ATTACK_WARNING_DEFENSIVE_PACT"
            : rel.HasNonAggressionPact() ? "FE_ATTACK_WARNING_NON_AGGRESSION_PACT" : "FE_ATTACK_WARNING";
        return FlFormat(key, major.Name) + " Declare war from Diplomacy first.";
    }

    /// Aviso antes de bloquear una colonia o una estructura ajena; con uno, la orden no se cumple (el cliente declara la guerra y la repite).
    /// En una estructura el motor declara la guerra sin preguntar (Fleet.DoGuardNode), salvo que siga en obra.
    private static CombatWarCheckDto? FlBlockadeWar(Fleet fleet, List<ShipInfo> sel, MajorCivilization localCiv)
    {
        if (fleet.orbiting is not { } node || node.GetSettlement() is not { Owner: MajorCivilization victim } settlement || victim.ID == localCiv.ID
            || !FleetHelper.HasAnyWithProperty(sel, ShipBlueprint.Property.ATTACK)) return null;
        bool estructura = !FleetHelper.HasActionBlockadeAtNode(localCiv, node) && FleetHelper.HasActionBlockAtNode(localCiv, node)
            && FleetHelper.areFleetsMine(node.OrbitingFleets.ToList(), localCiv)
            && !(settlement is NodeDevelopment d && d.IsBuildingOnHold() && !d.IsUpgrading())
            && localCiv.GetRelationshipWith(victim)?.AttackImpliesWarDeclaration(settlement) == true;
        return estructura || FleetHelper.HasActionBlockadeAtNode(localCiv, node) ? CbBlockadeCheck(localCiv, victim, settlement) : null;
    }

    /// OnMouseUpColonize: romper la promesa de no colonizar o destruir la base propia del planeta pide confirmación.
    private FleetOrderConfirmDto? FlColonizeConfirm(Fleet fleet, MajorCivilization localCiv)
    {
        var planet = fleet.orbiting as Planet ?? throw new InvalidOperationException("The fleet must orbit a planet to colonize it.");
        FleetOrderConfirmDto Ask(string key, string civ) => new(MpPlain(MpRich(LocalizeOrRaw("FE_POPUP_TITLE_WARNING_" + key))),
            MpPlain(MpRich(FlFormat("FE_POPUP_MESSAGE_WARNING_" + key, LocalizeOrRaw(planet.Name), civ))));
        var pact = RequireUniverse().MajorCivilizations.FirstOrDefault(m => localCiv.HasRelationshipWith(m)
            && localCiv.GetRelationshipWith(m).OwnerPromiseNotColonize() && m.CheckIfPlanetWouldBeUnderNonSettlementPact(planet));
        if (pact != null) return Ask("BREAK_NOT_COLONIZE", pact.Name);
        return planet.Settlement is NodeDevelopment && planet.Settlement.Owner.ID == localCiv.ID
            ? Ask("COLONIZE_DESTROY_SETTLEMENT", localCiv.Name) : null;
    }

    private string? FlColonize(Fleet fleet, MajorCivilization localCiv)
    {
        var planet = fleet.orbiting as Planet ?? throw new InvalidOperationException("The fleet must orbit a planet to colonize it.");
        if (planet.Settlement != null && planet.Settlement.Owner.ID != localCiv.ID)
            throw new InvalidOperationException("That planet is already settled.");
        var ship = fleet.GetColonyShip() ?? throw new InvalidOperationException("The fleet has no colony ship.");
        FlRun(new ActionColonize(ship, planet));
        return planet.HasColony(localCiv) ? $"{LocalizeOrRaw(planet.Name)} colonized." : null;
    }

    /// La flota que ahora tiene esas naves (las órdenes fusionan, dividen o borran flotas).
    private int? FlFleetHolding(List<int> shipIds, Fleet original)
    {
        var u = RequireUniverse();
        foreach (int id in shipIds)
        {
            var ship = u.GetObject<Ship>(id);
            if (ship == null || ship.IsDeleted()) continue;
            var f = ship.owner?.fleets.FirstOrDefault(fl => !fl.IsDeleted() && fl.Ships.Contains(ship));
            if (f != null) return f.ID;
        }
        return original.IsDeleted() || original.Ships.All(s => s.IsDeleted()) ? null : original.ID;
    }

    // --- Ruta y movimiento ---

    private static string FlNodeKind(NavigationNode n) => n switch
    {
        Star => "star",
        Planet => "planet",
        Warpgate => "warpgate",
        Anomaly => "anomaly",
        _ => "other"
    };

    private static RouteNodeDto FlNode(NavigationNode n, int eta) =>
        new(n.ID, FlNodeKind(n), n.GetStar()?.ID, n.Position.x, n.Position.y, eta);

    /// Ruta restante de una flota en viaje, con turnos acumulados (para dibujarla en el mapa).
    private static List<RouteNodeDto> FlRemainingRoute(Fleet fleet)
    {
        var list = new List<RouteNodeDto>();
        if (!fleet.InTransit() || fleet.travelPath.Count < 2) return list;
        int eta = fleet.GetCurrentJumpRemainingETA();
        var times = fleet.EstimateTravelTimes(fleet.travelPath);
        for (int i = fleet.lastPathNodeIndex + 1; i < fleet.travelPath.Count; i++)
        {
            var n = fleet.travelPath[i];
            if (i > fleet.lastPathNodeIndex + 1 && times.TryGetValue(n, out int t)) eta += t;
            list.Add(FlNode(n, eta));
        }
        return list;
    }

    private static bool FlCanTravelSafe(Fleet fleet, NavigationNode dest)
    {
        try { return fleet.CanTravelTo(dest); }
        catch { return false; }
    }

    private static string FlPopupText(string key, string fallback)
    {
        string raw = LocalizeOrRaw(key);
        if (string.IsNullOrWhiteSpace(raw) || raw == key) return fallback;
        string clean = MpPlain(MpRich(raw));
        return string.IsNullOrWhiteSpace(clean) ? fallback : clean;
    }

    private static string FlPopupFormat(string key, string fallback, params object[] args)
    {
        string raw = FlFormat(key, args);
        if (string.IsNullOrWhiteSpace(raw) || raw == key) return fallback;
        string clean = MpPlain(MpRich(raw));
        return string.IsNullOrWhiteSpace(clean) ? fallback : clean;
    }

    /// Diálogo en juego cuando una flota no puede viajar a un destino (GalaxyFleetsManager / StarSystemFleetsManager).
    private TravelBlockedDialogDto FlBuildTravelBlockedDialog(Fleet fleet, NavigationNode dest)
    {
        string doneLabel = FlPopupText("POPUP_DONE_BUTTON", "Done");
        var src = fleet.orbiting ?? fleet.LastDepartedNode;
        if (RequireUniverse().isHyperspaceFluxActive() && !fleet.ignoreHyperspaceFlux()
            && src != null && Fleet.IsInterstellarTravel(src, dest))
        {
            return new TravelBlockedDialogDto(
                Title: FlPopupText("HYPERSPACE_FLUX_TITLE", "Hyperspace Flux"),
                Message: FlPopupText("HYPERSPACE_FLUX_DESCRIPTION",
                    "Ships cannot travel between stars until the flux ends."),
                HeaderImage: "assets/popup_headers/hyperspace_flux.png",
                ButtonLabel: doneLabel);
        }

        PathResult pathResult = PathResult.InvalidPath;
        Civilization? blocker = null;
        try { pathResult = fleet.VerifyTravelForFleetTo(dest, out blocker); }
        catch { pathResult = PathResult.InvalidPath; }

        switch (pathResult)
        {
            case PathResult.BlockedByAdvancedWarpgate:
                return new TravelBlockedDialogDto(
                    Title: FlPopupText("LOCKED_WORMHOLE_POPUP_TITLE", "Unstable Wormhole"),
                    Message: FlPopupText("LOCKED_WORMHOLE_POPUP_DESCRIPTION",
                        "This route passes through an unstable wormhole that requires advanced warp technology."),
                    HeaderImage: "assets/popup_headers/unstable_wormhole.png",
                    ButtonLabel: doneLabel);

            case PathResult.BlockedByShips:
            case PathResult.BlockedByBorder:
            {
                string openBorders = FlPopupText(new OpenBorders().GetDealItemName(), "Open Borders");
                string msg = blocker != null
                    ? FlPopupFormat("LOCKED_BLOCKADED_POPUP_DESCRIPTION",
                        $"The {blocker.Name} are blocking this route. Negotiate {openBorders} or clear the blockade to pass.",
                        blocker.Name, openBorders)
                    : "This route is currently blockaded.";
                return new TravelBlockedDialogDto(
                    Title: FlPopupText("LOCKED_BLOCKADED_POPUP_TITLE", "Route Blockaded"),
                    Message: msg,
                    HeaderImage: "assets/popup_headers/blocked_wormhole.png",
                    ButtonLabel: doneLabel);
            }

            default:
            {
                string destName = (dest is Star s && !fleet.owner.IsStarNameKnown(s) ? LocalizeOrRaw("FE_UNKNOWN") : FlKnownName(dest, fleet.owner)).ToUpperInvariant();
                return new TravelBlockedDialogDto(
                    Title: "Route Unavailable",
                    Message: $"This fleet cannot reach {destName} from its current position.",
                    HeaderImage: "assets/popup_headers/generic.png",
                    ButtonLabel: doneLabel);
            }
        }
    }

    /// ShowEstimatedTravelPath: ruta y turnos con la velocidad de la nave más lenta elegida.
    private FleetRouteDto FlPreviewRoute(int fleetId, int targetNodeId, List<int> shipIds)
    {
        var localCiv = RequireLocalCiv();
        var fleet = FlRequireFleet(fleetId);
        var none = new FleetRouteDto(fleetId, targetNodeId, false, 0, new List<RouteNodeDto>());
        var dest = RequireUniverse().GetObject<NavigationNode>(targetNodeId);
        if (dest == null) return none;
        if (fleet.owner.ID != localCiv.ID) return none;
        if (dest == fleet.orbiting) return none with { Here = true };
        if (fleet.automaticPathActive) return none;
        if (fleet.orbiting != null && dest == fleet.orbiting.Root && fleet.orbiting is Star) return none;
        if (!FlCanTravelSafe(fleet, dest)) return none;
        if (!FlCanSplit(fleet)) shipIds = new List<int>();
        var sel = FlSelectedShips(fleet, shipIds, out _);
        float speed = GalaxyUtils.GetMinTravelSpeed(sel);
        if (speed <= 0f) return none;
        var path = fleet.PlotPath(dest, bIgnoreAdvancedWarpgates: false, bIgnoreBlocks: false, bUseKnownData: true, 0f);
        // Ruta de un solo nodo hacia su propia estrella: ya llegó, salvo la detenida en un punto de salto, que no puede entrar más
        if (path == null || path.Count < 2) return none with { Here = path?.Count == 1 && fleet.orbiting is (Planet or Star) };
        var times = Fleet.EstimateTravelTimes(fleet.owner, path, speed);
        var nodes = new List<RouteNodeDto> { FlNode(path[0], 0) };
        int eta = 0;
        bool midJump = fleet.orbiting == null && fleet.InTransit() && path[1] == fleet.NextDestination;
        for (int i = 1; i < path.Count; i++)
        {
            if (i == 1 && midJump) eta += Math.Max(1, fleet.GetCurrentJumpRemainingETA());
            else if (times.TryGetValue(path[i], out int t) && t > 0) eta += t;
            nodes.Add(FlNode(path[i], eta));
        }
        return new FleetRouteDto(fleetId, targetNodeId, true, eta, nodes);
    }

    /// Estrellas a las que la flota puede ir y en cuántos turnos: la misma ruta y el mismo número que FlPreviewRoute, así que
    /// quedan fuera las que cierran un bloqueo, una frontera, un portal o el flujo del hiperespacio.
    private FleetReachDto FlReach(int fleetId, List<int> shipIds)
    {
        var localCiv = RequireLocalCiv();
        var fleet = FlRequireFleet(fleetId);
        var stars = new List<FleetReachStarDto>();
        if (fleet.owner.ID == localCiv.ID && !fleet.automaticPathActive)
        {
            var here = fleet.orbiting?.GetStar();
            foreach (var star in RequireUniverse().stars)
            {
                if (star == here || !star.WasDiscovered(localCiv)) continue;
                var r = FlPreviewRoute(fleetId, star.ID, shipIds);
                if (r.CanTravel && r.Turns > 0) stars.Add(new FleetReachStarDto(star.ID, r.Turns));
            }
        }
        return new FleetReachDto(fleetId, stars.OrderBy(s => s.Eta).ToList());
    }

    /// Exploración automática para todas las flotas propias ociosas con exploradores (la misma orden que la acción «explore»).
    private FleetOrderResult FlExploreAllScouts(bool revealAll)
    {
        var localCiv = RequireLocalCiv();
        int sent = 0;
        if (!localCiv.HasExploredEverything())
            foreach (var fleet in localCiv.fleets.ToList())
            {
                if (fleet.IsDeleted() || !fleet.Ships.Any(s => !s.IsDeleted())) continue;
                fleet.RefreshFleetStatus();
                if (FlStatusKey(fleet) is not ("ready" or "skipped" or "no_moves") || fleet.travelPath.Count > 1) continue;
                var all = fleet.Ships.Where(s => !s.IsDeleted()).Select(s => new ShipInfo(s)).ToList();
                if (!FlActionsFor(fleet, all, all, localCiv).Any(a => a.Id == "explore" && a.Enabled)) continue;
                var ships = FleetHelper.CollectWithProperty(all, ShipBlueprint.Property.AUTOEXPLORE);
                ships = FleetHelper.CollectWithStatus(ships, FleetStatus.AutoExplore, false);
                if (ships.Count == 0) continue;
                FlRun(new ActionAutoExplore(fleet, true, ships));
                sent++;
            }
        string msg = sent > 0 ? $"{sent} scout fleet{(sent == 1 ? "" : "s")} sent to explore." : "No scout is waiting for orders.";
        return new FleetOrderResult(GetGalaxySnapshot(revealAll), null, msg);
    }

    /// Clic derecho en un destino: ActionFleetMoveShips + ActionRallyPoint, como GalaxyFleetsManager.TryMoveFleetsToDestiny.
    private FleetOrderResult FlMoveFleet(int fleetId, int targetNodeId, List<int> shipIds, bool revealAll)
    {
        var localCiv = RequireLocalCiv();
        var fleet = FlRequireFleet(fleetId);
        if (fleet.owner.ID != localCiv.ID) throw new InvalidOperationException("That fleet isn't yours.");
        if (fleet.automaticPathActive) throw new InvalidOperationException("That fleet can't take orders right now.");
        var dest = RequireUniverse().GetObject<NavigationNode>(targetNodeId) ?? throw new ArgumentException($"Node {targetNodeId} not found.");
        if (dest == fleet.orbiting) return new FleetOrderResult(GetGalaxySnapshot(revealAll), fleet.ID, null);
        // Fuera de órbita no se separan naves: una selección parcial no debe convertirse en «toda la flota»
        if (!FlCanSplit(fleet) && shipIds.Count > 0 && fleet.Ships.Any(s => !s.IsDeleted() && !shipIds.Contains(s.ID)))
            throw new InvalidOperationException("This fleet can't be split here. Select the whole fleet.");
        var sel = FlSelectedShips(fleet, shipIds, out _, strict: true);
        if (!FlCanTravelSafe(fleet, dest))
            return new FleetOrderResult(GetGalaxySnapshot(revealAll), fleet.ID, null, BlockedDialog: FlBuildTravelBlockedDialog(fleet, dest));
        // Al mandar solo una parte, el panel sigue a las naves que se mandaron
        var sent = sel.Select(s => s.ID).ToList();
        FlRun(new ActionFleetMoveShips(fleet, dest, sel, bUseKnownData: true));
        FlRun(new ActionRallyPoint(fleet.owner.ID, dest.ID, fleetRoute: true));
        return new FleetOrderResult(GetGalaxySnapshot(revealAll), FlFleetHolding(sent, fleet), null);
    }
}

public sealed partial class GameSession
{
    /// Estado corto para el mapa (ícono y botón de flota ociosa).
    private static string FlStatusKey(Fleet fleet)
    {
        if (fleet.InTransit()) return "travelling";
        if (fleet.CheckStatusAny(FleetStatus.AutoExplore)) return "exploring";
        if (fleet.CheckStatusAny(FleetStatus.Sleep)) return "sleeping";
        if (fleet.CheckStatusAny(FleetStatus.Skipping)) return "skipped";
        if (fleet.CheckStatusAny(FleetStatus.Working)) return "working";
        if (fleet.CheckStatusAny(FleetStatus.Guard)) return "guarding";
        return fleet.CanMoveAny() ? "ready" : "no_moves";
    }
}
