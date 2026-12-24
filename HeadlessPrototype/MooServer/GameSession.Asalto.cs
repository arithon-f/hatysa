using Backend.Civilizations;
using Backend.Core;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Leaders;
using Backend.Settlements;

namespace MooServer;

/// Asalto a una colonia o a una estructura de nodo (SWFCombatColony; una mina, un portal de salto o una base solo se bombardean): lo que la flota puede usar, el aviso que corresponde y el estado de partida.
/// Reason: por qué no se puede nada de momento. Ratings: «Rating: 60, Life: 1» de cada tropa (UCP).
public sealed record AssaultDto(int FleetId, int PlanetId, string Place, string BiomeKey, int OwnerCivId, string OwnerName, string OwnerColorHex,
    string OwnerLogo, string PlayerName, string PlayerColorHex, string PlayerLogo, bool CanLand, bool CanMind, bool CanDestroy, string? LandReason,
    string? Reason, CombatWarCheckDto? War, CombatWarCheckDto? Repulsive, List<string> Citizens, bool IsColony, string ShieldName, string MarinesIcon, string AttackerMarinesIcon,
    string TanksIcon, string? AttackerMarines, string? DefenderMarines, string? DefenderTanks, AssaultStateDto State,
    List<AssaultShipDto> Ships, string? Transport, bool PirateBase);

/// Nave atacante que se dibuja frente al blanco: su imagen y su clase de casco.
public sealed record AssaultShipDto(string Icon, string FlagType);

/// La colonia y la flota después de la secuencia pedida (ColonyAttackResult, que el original usa igual para mostrar cada paso antes
/// de mandar la orden). Steps: lo que pasó, en orden.
public sealed record AssaultStateDto(int Population, int Marines, int Tanks, int Structures, int Shield, int ShieldTotal, bool ShieldBlocks,
    int Explosive, int Biological, int Transports, int TroopsPerTransport, bool Captured, bool Destroyed, List<string> Lost, List<AssaultStepDto> Steps);
public sealed record AssaultStepDto(string What, bool OnAttacker, bool Landing);

public sealed partial class GameSession
{
    /// Flota propia que puede asaltar la colonia del lugar: la pedida, o la primera que esté ahí. Null si no hay nada que asaltar.
    private AssaultDto? AsOpen(int? fleetId, int? planetId)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        var fleet = fleetId is { } id ? FlRequireFleet(id)
            : (u.GetObject(planetId ?? -1) as NavigationNode)?.GetOrbitingFleets(localCiv).FirstOrDefault(f => !f.IsDeleted() && f.Ships.Any(s => !s.IsDeleted()));
        if (fleet == null || fleet.owner.ID != localCiv.ID || fleet.orbiting is not { } node || node.GetSettlement() is not { } settlement
            || !settlement.IsVulnerable(localCiv)) return null;   // de las propias, solo una colonia en revuelta
        fleet.RefreshFleetStatus();
        var ships = fleet.GetFleetGroup().SelectMany(f => f.Ships).Where(s => !s.IsDeleted()).ToList();
        var info = new List<ShipInfo>();
        FleetHelper.AddShipsToShipInfoList(ref info, ships);
        var bps = FleetHelper.ExtractBlueprints(info);
        var status = FleetHelper.CollectStatusFlagsAll(info);
        var owner = settlement.Owner;
        var colony = settlement as Colony;
        var planet = node as Planet;   // un portal de salto está en un Warpgate
        // Fleet.RunActionAttackSettlement ignora la orden si otra raza bloquea la colonia
        bool held = colony is { IsBlockaded: true } && colony.blockader != localCiv;
        var a = CbAssault(fleet, settlement);
        bool landed = FleetHelper.CheckStatus(status, FleetStatus.AlreadyInvaded), bombed = FleetHelper.CheckStatus(status, FleetStatus.AlreadyBombed);
        bool people = colony != null && owner.IsMajorCivilization();   // piratas e independientes solo se bombardean
        bool land = people && a.Transports > 0 && !landed && !held;
        bool mind = people && !landed && !held && FleetHelper.HasActionMindControl(localCiv, node, bps);
        bool destroy = !bombed && !held && FleetHelper.HasActionDestroyPlanet(localCiv, node, bps);
        int bombs = held ? 0 : a.ExplosiveBombs + a.BiologicalBombs;
        if (bombs == 0 && !land && !mind && !destroy && !bombed && !landed && !held) return null;
        string? reason = held ? "Another empire holds the blockade here." : bombs > 0 || land || mind || destroy ? null
            : "This fleet has already attacked here this turn.";
        var war = CbWarCheck(localCiv, owner, settlement, assault: true);
        // Bonos de líder de Fleet.AttackSettlement
        float attack = 1f + FleetHelper.GetLeaderBonus(node.GetOrbitingFleets(localCiv), LeaderBonus.TYPE_GROUND_COMBAT_ATTACK) / 100f;
        float defense = 1f + (colony?.GetLeaderBonusValue(LeaderBonus.TYPE_GROUND_COMBAT_DEFENSE, 0f) ?? 0f) / 100f;
        string Rating(float rating, float life) => $"Rating: {rating * 100f:0}, Life: {life:0}";
        string Unit(string what, bool upgraded) => $"assets/combat/COMBAT_RESULT_{what}{(upgraded ? "_UPGRADED" : "")}_UNIT.png";
        return new AssaultDto(fleet.ID, node.ID, LocalizeOrRaw(node.Name).ToUpperInvariant(), planet?.biome?.key ?? "", owner.ID, owner.ID == localCiv.ID ? "Rebels" : CbCivName(owner), RaceColorHex(owner.race),
            owner.race?.logo ?? "", CbCivName(localCiv), RaceColorHex(localCiv.race), localCiv.race.logo ?? "",
            land, mind, destroy, people && a.Transports > 0 && landed ? "Troops have already landed this turn." : null, reason, war, CbRepulsive(war),
            (colony?.GetCitizenRaces() ?? []).Select(r => $"assets/planet/worker/{r}/civilian.png").ToList(), colony != null,
            LocalizeOrRaw(colony?.GetShieldName() ?? ""), Unit("MARINES", owner.HasUpgradedInfantry), Unit("MARINES", localCiv.HasUpgradedInfantry), Unit("ARMOR", owner.HasUpgradedArmor),
            land ? Rating(localCiv.GetInfantryCombatRating() * attack, localCiv.GetInfantryHitPoints()) : null,
            people ? Rating(owner.GetInfantryCombatRating() * defense, owner.GetInfantryHitPoints()) : null,
            people ? Rating(owner.GetArmorCombatRating() * defense, owner.GetArmorHitPoints()) : null, AsState(fleet, settlement, [], held),
            AsShips(fleet.GetFleetGroup(), localCiv), AsTransport(localCiv), owner is PirateCivilization);
    }

    /// Las naves que se dibujan en el ataque: primero las que llevan bombas, de más fuerte a más débil. Los transportes van aparte.
    private static List<AssaultShipDto> AsShips(IEnumerable<Fleet> fleets, Civilization civ) =>
        fleets.SelectMany(f => f.Ships).Where(s => !s.IsDeleted() && !s.blueprint.CanTransportMarines() && !s.blueprint.hull.isUnarmed)
            .OrderByDescending(s => s.blueprint.HasProperty(ShipBlueprint.Property.BOMBARD)).ThenByDescending(s => s.blueprint.GetAttackRating()).ThenBy(s => s.ID).Take(9)
            .Select(s => new AssaultShipDto(s.blueprint.GetIcon(ResolveShipAssetFolder(civ.race), "holographic") ?? "", s.blueprint.hull.flagType ?? "")).ToList();

    /// Imagen del transporte de tropas de la raza (los que desembarcan ya no existen al mostrar el resultado).
    private static string? AsTransport(Civilization civ)
    {
        SerializedData<ShipHullType>.ToArray(out var hulls);
        return hulls.FirstOrDefault(h => h.marinesRequired > 0)?.icon?.Replace("%civ%", ResolveShipAssetFolder(civ.race)).Replace("%type%", "holographic");
    }

    /// SWFCombatColony.AttackColony(isTest: true): el sorteo depende de la flota, la colonia y el turno, así que la orden repite lo mostrado.
    private AssaultStateDto AsState(Fleet fleet, Settlement settlement, List<ColonyAttackType> seq, bool held)
    {
        var r = new ColonyAttackResult(fleet, seq);
        var colony = settlement as Colony;
        var a = CbAssault(fleet, settlement);
        return new AssaultStateDto(r.defenderPopulationRemaining, r.defenderInfantryRemaining, r.defenderArmorRemaining,
            a.Structures - r.destroyedStructures.Count, r.finalShieldPoints, r.totalShieldPoints, r.finalShieldPoints > 0 && colony?.IsShieldBlockingInvasion() == true,
            held ? 0 : r.nuclearBombs.Count, held ? 0 : r.biologicalBombs.Count, r.troopTransports, a.TroopsPerTransport, r.colonyInvaded, r.colonyDestroyed,
            r.destroyedStructures.Where(s => s.key != ColonyStructureType.WORK_IN_PROGRESS).Select(s => LocalizeOrRaw(s.GetName())).ToList(),
            r.destroyedSequence.Where(e => !e.identifier.EndsWith("_BOMBS")).Select(e => new AssaultStepDto(e.identifier, e.isAttacker, e.attackType == 1)).ToList());
    }

    private AssaultStateDto AsPreview(int fleetId, string sequence)
    {
        var (fleet, settlement, seq) = AsSequence(fleetId, sequence);
        return AsState(fleet, settlement, seq, held: false);
    }

    /// «n» explosiva, «b» biológica, «t» transporte, «m» control mental. Comprueba que la flota pueda usar cada cosa.
    private (Fleet, Settlement, List<ColonyAttackType>) AsSequence(int fleetId, string sequence)
    {
        var open = AsOpen(fleetId, null) ?? throw new InvalidOperationException("There is nothing left to attack here.");
        if (open.Reason != null) throw new InvalidOperationException(open.Reason);
        if (open.War is { Blocked: true } w) throw new InvalidOperationException(w.Message);
        int Count(char c) => sequence.Count(x => x == c);
        if (Count('n') > open.State.Explosive || Count('b') > open.State.Biological || Count('t') > (open.CanLand ? open.State.Transports : 0) || Count('m') > (open.CanMind ? 1 : 0))
            throw new InvalidOperationException("The fleet doesn't carry that much.");
        var fleet = FlRequireFleet(fleetId);
        return (fleet, fleet.GetOrbitingSettlement(), sequence.Select(c => c switch
        {
            'n' => ColonyAttackType.NuclearBomb,
            'b' => ColonyAttackType.BiologicalBomb,
            't' => ColonyAttackType.TroopTransport,
            'm' => ColonyAttackType.MindAttack,
            _ => throw new ArgumentException($"Unknown attack {c}.")
        }).ToList());
    }

    /// Solo pruebas (MOO_FORZAR_ASALTO = portal | mina | obra | colonia | defensas | pirata). Al cargar, lleva la flota propia con más bombas a una
    /// estructura ajena sin defensas en un punto de salto, en un planeta o a medio construir, o a una colonia con defensas y naves.
    private Universe? _asaltoForzado;
    private void AsaltoForzar(Universe u, MajorCivilization civ)
    {
        if (Environment.GetEnvironmentVariable("MOO_FORZAR_ASALTO") is not { Length: > 0 } modo || ReferenceEquals(_asaltoForzado, u)) return;
        _asaltoForzado = u;
        var flota = civ.fleets.Where(f => !f.IsDeleted() && f.orbiting != null).MaxBy(f => FleetCombatHelper.GetAllFleetBombs(f, ColonyAttackType.NuclearBomb).Count)!;
        var nodos = u.Stars.SelectMany(s => s.GetPlanets().Cast<NavigationNode>().Concat(s.GetWarpgates()))
            .Where(n => n.GetSettlement() is { } st && st.Owner.ID != civ.ID && st.Owner is MajorCivilization && CbWarCheck(civ, st.Owner, st, assault: true) is not { Blocked: true }).ToList();
        bool Sirve(NavigationNode n)
        {
            var st = n.GetSettlement();
            bool obra = st is NodeDevelopment d && d.GetBuildedStructure() == null;
            return modo switch
            {
                "portal" => n is Warpgate && !obra && st.IsVulnerable(civ),
                "mina" => n is Planet && st is NodeDevelopment && !obra && st.IsVulnerable(civ),
                "obra" => obra && st.IsVulnerable(civ),
                "colonia" => st is Colony && st.IsVulnerable(civ),
                _ => st is Colony && st.HasOrbitalDefenses() && n.GetOrbitingFleets(st.Owner).Any(f => f.IsVisibleTo(civ))
            };
        }
        var destino = nodos.FirstOrDefault(Sirve);
        if (destino == null && modo == "obra")
        {
            destino = nodos.FirstOrDefault(n => n.GetSettlement() is NodeDevelopment d && d.IsVulnerable(civ));
            destino?.GetSettlement().structures.Clear();
        }
        if (modo == "pirata" && u.Civilizations.OfType<PirateCivilization>().FirstOrDefault() is { } piratas)
        {
            var campo = u.Stars.SelectMany(s => s.GetPlanets()).First(n => n.IsSuitableForPirateBase() && n.WasExploredBy(civ));
            if (piratas.AddPirateBase(civ, campo)) destino = campo;
            foreach (var f in campo.GetOrbitingFleets(piratas).ToList()) f.Teleport(u.Stars.Last().GetWarpgates().First(), campo);   // sin escolta, para atacar la base
        }
        if (destino != null) flota.Teleport(destino, flota.orbiting);
        Console.Error.WriteLine($"[asalto] MOO_FORZAR_ASALTO={modo}: flota {flota.ID} en {destino?.Name ?? "ninguna parte"} ({destino?.ID}), {nodos.Count(n => n.GetSettlement() is NodeDevelopment)} estructuras ajenas");
    }
}
