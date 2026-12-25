using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Diplomacy;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Settlements;
using Backend.Tactical;

namespace MooServer;

// Combate desde el panel de flota: elección de blanco (StageGalaxyView PickToAttack), aviso de guerra
// (SWFCombat.CheckAttackPopup), ataque automático y probabilidad de victoria (SWFFleetCompare).
// El combate se sigue resolviendo en automático (sin combate táctico).

/// Un blanco posible: flotas de un dueño, defensas orbitales, colonia del lugar (bombard, invade, mind, destroy) o Antares (antares).
/// Assault: estado de la colonia y lo que la flota puede usar contra ella.
public sealed record CombatTargetDto(string Kind, int? TargetFleetId, int? PlanetId, int TargetCivId, string Label,
    string OwnerName, string OwnerColorHex, string OwnerRaceFolder, bool Enabled, string? Reason, float VictoryChances, CombatWarCheckDto? War,
    CombatAssaultDto? Assault = null, string? Detail = null);

/// Aviso antes de atacar. Blocked: solo se puede cerrar. DeclaresWar: al aceptar se declara la guerra y se abre la audiencia.
public sealed record CombatWarCheckDto(bool Blocked, string Title, string Message, string YesLabel, string NoLabel,
    bool DeclaresWar, string Notice);

/// Cifras de SWFCombatColony. Population es null en un puesto sin colonia.
public sealed record CombatAssaultDto(int? Population, int Marines, int Tanks, int Structures, int Shield, int ShieldTotal, int ShieldBombs,
    int ExplosiveBombs, int BiologicalBombs, int Transports, int TroopsPerTransport);

/// Resultado de declarar la guerra al atacar: reacción del líder enemigo para la audiencia (ref. 40).
public sealed record CombatWarResult(int CivId, string ResponseText, string Notice);

/// Ships: las naves que pelean, que son todas las propias del lugar aunque se haya elegido solo una parte.
public sealed record CombatTargetsDto(int FleetId, string Title, List<CombatTargetDto> Targets, int Ships = 0);

public sealed record CombatFlagDto(string FlagType, int Count);

public sealed record CombatSideDto(int CivId, string Name, string ColorHex, string RaceFolder, int Attack, int Defense, List<CombatFlagDto> Flags);

/// SWFFleetCompare.Show: barra de probabilidad, ataque y defensa de cada lado y naves por clase de casco.
public sealed record VictoryChanceDto(int FleetId, int? TargetFleetId, int? PlanetId, float Chances, CombatSideDto You, CombatSideDto Enemy);

/// Un paso de la animación del resultado (SWFCombat.OnStep / SWFCombatFleet.OnTacticalStep), en el orden del motor.
/// OnAttacker: el paso afecta al atacante (CombatItem.isAttacker = isAttackerLoss). Identifier: plano de la nave o
/// COMBAT_RESULT_* del asalto. Health/Shield en 0…1 tras el paso (Shield −1 si el motor no lo trae).
/// Frame: cuadro del historial táctico (1 s cada uno, SWFCombatFleet.PumpData) o índice del evento.
/// Author: bomba que causó el paso del asalto (COMBAT_RESULT_NUCLEAR_BOMBS…). Invading: paso de la invasión (attackType 1).
public sealed record MpBattleStepDto(bool OnAttacker, string Identifier, int ShipId, float Health, float Shield, int Frame,
    string? Author, bool Invading);

public sealed partial class GameSession
{
    /// Pasos de un combate: con resolución táctica, el historial de daño agrupado por segundo como SWFCombatFleet.PumpData
    /// (último valor de cada nave en el cuadro); si no, MessageOnCombat.events, que en el autoresuelto estadístico
    /// (Fleet.cs, GameRandom con la semilla del combate) son las naves destruidas intercaladas entre bandos y en el
    /// asalto a colonia, ColonyAttackResult.destroyedSequence.
    private static List<MpBattleStepDto> CbBattleSteps(MessageOnCombat m)
    {
        var list = new List<MpBattleStepDto>();
        try
        {
            var history = m.tacticalResolution?.tacticalProcessedResult?.damage;
            if (history is { Count: > 0 })
            {
                int frame = 0, i = 0;
                var ordered = history.Where(d => float.IsFinite(d.time)).OrderBy(d => d.time).ToList();   // un tiempo NaN dejaría el bucle sin avanzar
                while (i < ordered.Count)
                {
                    frame++;
                    var byShip = new Dictionary<int, TacticalCombatResult.ProcessedResult.ProcessedDamageResult>();
                    var order = new List<int>();
                    for (; i < ordered.Count && ordered[i].time <= frame; i++)
                    {
                        if (!byShip.ContainsKey(ordered[i].shipID)) order.Add(ordered[i].shipID);
                        byShip[ordered[i].shipID] = ordered[i];
                    }
                    foreach (var id in order)
                    {
                        var d = byShip[id];
                        list.Add(new MpBattleStepDto(d.ownerID == m.attacker.civilizationID, d.blueprintID.ToString(), d.shipID,
                            Math.Clamp(d.health, 0f, 1f), Math.Clamp(d.shield, 0f, 1f), frame, null, false));
                    }
                }
                return list;
            }
            var events = m.tacticalResolution?.events ?? m.events;
            if (events == null) return list;
            for (int k = 0; k < events.Count; k++)
            {
                var e = events[k];
                list.Add(new MpBattleStepDto(e.isAttacker, e.identifier ?? "", e.uniqueID, Math.Clamp(e.health, 0f, 1f), -1f, k,
                    e.author?.identifier, e.attackType == 1));
            }
        }
        catch (Exception ex) { Console.Error.WriteLine($"[MooServer] battle steps failed: {ex.Message}"); }
        return list;
    }

    private partial bool TryDispatchCombate(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "combat_targets":
                result = CbTargets(Program.GetRequiredInt(p, "fleetId"), FlIntList(p, "shipIds"), Program.GetBool(p, "antares", false));
                return true;
            case "combat_compare":
                result = CbCompare(Program.GetRequiredInt(p, "fleetId"), FlIntList(p, "shipIds"),
                    Program.GetNullableInt(p, "targetFleetId"), Program.GetNullableInt(p, "planetId"));
                return true;
            case "combat_attack":
                result = CbAttack(Program.GetRequiredInt(p, "fleetId"), FlIntList(p, "shipIds"),
                    Program.GetString(p, "kind") ?? throw new ArgumentException("kind required"),
                    Program.GetNullableInt(p, "targetFleetId"), Program.GetBool(p, "revealAll", false),
                    Program.GetString(p, "sequence"));
                return true;
            case "assault_open":   // GameSession.Asalto.cs
                result = AsOpen(Program.GetNullableInt(p, "fleetId"), Program.GetNullableInt(p, "planetId"));
                return true;
            case "assault_preview":
                result = AsPreview(Program.GetRequiredInt(p, "fleetId"), Program.GetString(p, "sequence") ?? "");
                return true;
            case "combat_declare_war":
                result = CbDeclareWar(Program.GetRequiredInt(p, "targetCivId"));
                return true;
            default:
                result = null;
                return false;
        }
    }

    /// Guerra declarada por un ataque (Fleet.RunActionAttack*: SendWarDeclaration automática) y la reacción del líder
    /// (MessageAudienceFrontend con WarDeclarationReactionType: AUDIENCE_REACT_TO_ATTACK_EXTERNAL, contexto ATTACK).
    private CombatWarResult CbDeclareWar(int targetCivId)
    {
        var localCiv = RequireLocalCiv();
        var target = RequireUniverse().GetCivilizationByID(targetCivId) as MajorCivilization
            ?? throw new ArgumentException($"Major civilization {targetCivId} not found.");
        var rel = localCiv.GetRelationshipWith(target) ?? throw new InvalidOperationException("No relationship with that civilization.");
        if (!rel.IsAtWar)
        {
            if (!rel.CanDeclareWar()) throw new InvalidOperationException($"You can't declare war on the {target.Name} right now.");
            DrainNetworkPackets();
            FlRun(new ActionDeclareWar(rel, new WarDeclarationInformation(Relationship.WarDeclarationType.DEFAULT, automaticDeclaration: true)));
        }
        var invRel = rel.GetInverseRelationship();
        string reply = F3GenerateAudienceDialog(target, localCiv, AudienceEvent.EventKey.AUDIENCE_REACT_TO_ATTACK_EXTERNAL,
            invRel.GetDiplomaticTone().ToString(), "ATTACK");
        return new CombatWarResult(target.ID, reply, CbWarNotice(target));
    }

    // --- Blancos ---

    private CombatTargetsDto CbTargets(int fleetId, List<int> shipIds, bool antares = false)
    {
        var localCiv = RequireLocalCiv();
        var fleet = FlRequireFleet(fleetId);
        if (fleet.owner.ID != localCiv.ID) throw new InvalidOperationException("That fleet isn't yours.");
        fleet.RefreshFleetStatus();
        var node = fleet.orbiting;
        var list = new List<CombatTargetDto>();
        if (node == null) return new CombatTargetsDto(fleetId, LocalizeOrRaw("FE_ATTACK").ToUpperInvariant(), list);
        if (!FlCanSplit(fleet)) shipIds = new List<int>();
        var sel = FlSelectedShips(fleet, shipIds, out _);
        var bps = FleetHelper.ExtractBlueprints(sel);
        var status = FleetHelper.CollectStatusFlagsAll(sel);
        var settlement = node.GetSettlement();
        // Los blancos dependen de las naves elegidas, pero CbAttack manda al grupo entero (como el juego): la probabilidad es la suya
        var fighting = fleet.GetFleetGroup().SelectMany(f => f.Ships).Where(s => !s.IsDeleted()).ToList();

        if (antares)
        {
            if (CbAntaresTarget(fleet, bps, fighting) is { } t) list.Add(t);
            return new CombatTargetsDto(fleetId, LocalizeOrRaw("FE_ATTACK").ToUpperInvariant(), list, fighting.Count);
        }

        // Flotas enemigas visibles, una entrada por dueño (ActionFleetAttack ataca al grupo entero)
        if (FleetHelper.HasActionAttackAtNode(localCiv, node, bps))
        {
            foreach (var g in fleet.GetCombatableFleets().Where(f => !f.IsDeleted() && f.Ships.Any(s => !s.IsDeleted()) && f.IsVisibleTo(localCiv))
                         .GroupBy(f => f.owner.ID))
            {
                var target = g.OrderBy(f => f.ID).First();
                var owner = target.owner;
                int ships = g.Sum(f => f.Ships.Count(s => !s.IsDeleted()));
                var ownSettlement = settlement != null && settlement.Owner.ID == owner.ID ? settlement : null;
                list.Add(CbTarget("fleet", target.ID, null, owner, CbFleetTitle(owner, ships), true, null,
                    CbChances(fighting, g.SelectMany(f => f.Ships).Where(s => !s.IsDeleted()).ToList(), ownSettlement, localCiv),
                    CbWarCheck(localCiv, owner, ownSettlement)) with { Detail = CbShipList(g.SelectMany(f => f.Ships)) });
            }
        }
        // Una colonia propia en revuelta se retoma como una ajena (Settlement.IsVulnerable)
        if (settlement != null && (settlement.Owner.ID != localCiv.ID || settlement.IsVulnerable(localCiv)))
        {
            var owner = settlement.Owner;
            string place = LocalizeOrRaw(settlement.Placement.Name).ToUpperInvariant();
            var war = CbWarCheck(localCiv, owner, settlement);
            int? planetId = settlement.Placement.ID;
            // Defensas orbitales (con las flotas que las defienden): van primero, que es lo que se viene a atacar
            if (FleetHelper.HasActionAttackOrbitalDefensesAtNode(localCiv, node, bps))
            {
                var defenders = settlement.GetDefendingFleets().SelectMany(f => f.Ships).Where(s => !s.IsDeleted()).ToList();
                list.Insert(0, CbTarget("defenses", null, planetId, owner, $"{place} DEFENSES", true, null,
                    CbChances(fighting, defenders, settlement, localCiv), war));
            }
            war = CbWarCheck(localCiv, owner, settlement, assault: true);
            var assault = CbAssault(fleet, settlement);
            // Bombardeo e invasión: solo con la colonia vulnerable (sin defensas ni flotas que la cubran)
            // Fleet.RunActionAttackSettlement ignora la orden si otra raza bloquea la colonia
            bool held = settlement is Colony { IsBlockaded: true } col0 && col0.blockader != localCiv;
            if (FleetHelper.HasActionBombardSettlementAtNode(localCiv, node, bps))
            {
                bool done = FleetHelper.CheckStatus(status, FleetStatus.AlreadyBombed);
                list.Add(CbTarget("bombard", null, planetId, owner, $"{LocalizeOrRaw("FE_BOMBARD").ToUpperInvariant()} {place}",
                    !done && !held, done ? "This fleet has already bombarded this turn." : held ? "Another empire holds the blockade here." : null, -1f, war, assault));
            }
            else if (FleetHelper.HasAnyWithProperty(bps, ShipBlueprint.Property.BOMBARD))
            {
                list.Add(CbTarget("bombard", null, planetId, owner, $"{LocalizeOrRaw("FE_BOMBARD").ToUpperInvariant()} {place}",
                    false, "Destroy the orbital defenses and the fleets on guard first.", -1f, war));
            }
            bool transports = bps.Any(b => b.CanTransportMarines());
            bool mind = FleetHelper.HasActionMindControl(localCiv, node, bps);
            if ((transports || mind) && FleetHelper.HasActionInvadeSettlementAtNode(localCiv, node, bps))
            {
                bool done = FleetHelper.CheckStatus(status, FleetStatus.AlreadyInvaded);
                // Con escudo, el asalto (SWFCombatColony) primero lo baja a bombazos: cada bomba quita un punto
                bool shield = assault.ShieldBombs > assault.ExplosiveBombs + assault.BiologicalBombs;
                string? reason = done ? "This fleet has already invaded this turn." : held ? "Another empire holds the blockade here."
                    : shield ? "The planetary shield blocks landing, and this fleet lacks enough bombs to bring it down." : null;
                if (transports)
                    list.Add(CbTarget("invade", null, planetId, owner, $"{LocalizeOrRaw("FE_INVADE").ToUpperInvariant()} {place}",
                        reason == null, reason, -1f, war, assault));
                if (mind)
                    list.Add(CbTarget("mind", null, planetId, owner, $"{LocalizeOrRaw("FE_MIND_CONTROL").ToUpperInvariant()} {place}",
                        reason == null, reason, -1f, war, assault));
            }
            else if (transports && settlement is Colony && owner.IsMajorCivilization())
            {
                list.Add(CbTarget("invade", null, planetId, owner, $"{LocalizeOrRaw("FE_INVADE").ToUpperInvariant()} {place}",
                    false, "Destroy the orbital defenses and the fleets on guard first.", -1f, war));
            }
            // Convertidor estelar. SWFCombat lo ofrece en la ventana del asalto, o sea con la colonia ya vulnerable (la acción no lo comprueba)
            if (FleetHelper.HasActionDestroyPlanet(localCiv, node, bps) && settlement.IsVulnerable(localCiv) && !held)
            {
                bool done = FleetHelper.CheckStatus(status, FleetStatus.AlreadyBombed);
                list.Add(CbTarget("destroy", null, planetId, owner, $"DESTROY {place}", !done,
                    done ? "This fleet has already attacked here this turn." : null, -1f, war, assault));
            }
        }
        return new CombatTargetsDto(fleetId, LocalizeOrRaw("FE_ATTACK").ToUpperInvariant(), list, fighting.Count);
    }

    private static CombatTargetDto CbTarget(string kind, int? fleetId, int? planetId, Civilization owner, string label,
        bool enabled, string? reason, float chances, CombatWarCheckDto? war, CombatAssaultDto? assault = null) =>
        new(kind, fleetId, planetId, owner.ID, label, CbCivName(owner), RaceColorHex(owner.race), ResolveRaceAssetFolder(owner.race),
            enabled, reason, chances, war, assault);

    /// Antares desde el portal, contra las naves que crea AntaranCivilization.OnActionAttackAntares.
    private CombatTargetDto? CbAntaresTarget(Fleet fleet, List<ShipBlueprint> bps, List<Ship> fighting)
    {
        var u = RequireUniverse();
        if (!FleetHelper.HasActionTravelThroughAntaranPortal(fleet.orbiting) || !u.IsVictoryConditionActive(Universe.VictoryType.Antarans)
            || !FleetHelper.HasAnyWithProperty(bps, ShipBlueprint.Property.ATTACK) || u.GetAntaranCivilization() is not { } antarans) return null;
        var enemy = antarans.GetDefensiveBlueprints().Select(b => new Ship { owner = antarans, blueprint = b }).ToList();
        return CbTarget("antares", null, null, antarans, CbFleetTitle(antarans, enemy.Count), true, null, CbChances(fighting, enemy, null, antarans), null);
    }

    private static CombatAssaultDto CbAssault(Fleet fleet, Settlement settlement)
    {
        var colony = settlement as Colony;
        var carriers = FleetCombatHelper.GetAllFleetTransports(fleet);
        // ColonyAttackResult.Invade usa la capacidad del primer transporte para todos
        int troops = carriers.Count > 0 && FlInfantryCapacity != null ? (int)FlInfantryCapacity.Invoke(fleet.owner, new object[] { carriers[0].blueprint })! : 0;
        return new CombatAssaultDto(colony?.Population, (int)(colony?.MarinesCount ?? 0), (int)(colony?.ArmorCount ?? 0), settlement.GetStructures().Count,
            colony?.GetCurrentShield() ?? 0, colony?.GetTotalShield() ?? 0, colony?.IsShieldBlockingInvasion() == true ? colony.GetCurrentShield() : 0,
            FleetCombatHelper.GetAllFleetBombs(fleet, ColonyAttackType.NuclearBomb).Count,
            FleetCombatHelper.GetAllFleetBombs(fleet, ColonyAttackType.BiologicalBomb).Count, carriers.Count, troops);
    }

    private static string CbCivName(Civilization civ)
    {
        try { return LocalizeOrRaw(civ.race?.Name ?? civ.Name); } catch { return civ.Name; }
    }

    /// «2 Stinger, 1 Scout»: los diseños de esas naves, de más fuerte a más débil; tres como mucho.
    private static string CbShipList(IEnumerable<Ship> ships)
    {
        var designs = ships.Where(s => !s.IsDeleted()).GroupBy(s => LocalizeOrRaw(s.blueprint.GetName()))
            .OrderByDescending(g => g.Sum(s => s.blueprint.GetAttackRating())).ThenBy(g => g.Key, StringComparer.Ordinal).ToList();
        return string.Join(", ", designs.Take(3).Select(g => $"{g.Count()} {g.Key}")) + (designs.Count > 3 ? " and others" : "");
    }

    /// Mismo título que el panel de una flota ajena (FE_FLEET_RACE_*, guardianes, monstruos).
    private static string CbFleetTitle(Civilization owner, int ships) =>
        (owner is OrionCivilization ? LocalizeOrRaw("FE_FLEET_GUARDIAN")
            : owner is MonsterCivilization ? LocalizeOrRaw("FE_FLEET_SPACE_MONSTER")
            : FlFormat(ships != 1 ? "FE_FLEET_RACE_PLURAL" : "FE_FLEET_RACE_SINGULAR", owner.race.Name)).ToUpperInvariant();

    // --- Aviso de guerra (SWFCombat.CheckAttackPopup) ---

    private static CombatWarCheckDto CbBlocked(string titleKey, string msgKey) =>
        new(true, LocalizeOrRaw(titleKey), LocalizeOrRaw(msgKey), LocalizeOrRaw("FE_CLOSE"), LocalizeOrRaw("FE_CLOSE"), false, "");

    /// Bombas biológicas o convertidor estelar (FE_WARNING_REPULSIVE_ACTION): este aviso ocupa el lugar del de guerra.
    private static CombatWarCheckDto CbRepulsive(CombatWarCheckDto? war)
    {
        if (war is { Blocked: true }) return war;
        bool declares = war?.DeclaresWar == true;
        string text = MpPlain(MpRich(LocalizeOrRaw("FE_WARNING_REPULSIVE_ACTION_MESSAGE")));
        if (!declares) text = text.Replace(" and constitutes a declaration of war", "");
        return new(false, LocalizeOrRaw("FE_WARNING_REPULSIVE_ACTION_TITLE"), text, LocalizeOrRaw("FE_YES"), LocalizeOrRaw("FE_NO"),
            declares, war?.Notice ?? "");
    }

    /// SWFFleetControl.BlockadingForeignSettlement: tregua y pacto de no agresión lo impiden; si implica guerra, se pregunta.
    private static CombatWarCheckDto? CbBlockadeCheck(MajorCivilization me, MajorCivilization victim, Settlement settlement)
    {
        var rel = me.GetRelationshipWith(victim);
        if (rel == null || rel.IsAtWar) return null;
        if (rel.HasTruce()) return CbBlocked("FE_POPUP_TITLE_ATTACK_ON_TRUCE_TITLE", "FE_POPUP_TITLE_ATTACK_ON_TRUCE_MESSAGE");
        if (rel.HasNonAggressionPact()) return CbBlocked("FE_POPUP_TITLE_ATTACK_NON_AGGRESSION_TITLE", "FE_POPUP_TITLE_ATTACK_NON_AGGRESSION_MESSAGE");
        if (!rel.AttackImpliesWarDeclaration(settlement)) return null;
        if (!rel.CanDeclareWar()) throw new InvalidOperationException($"You can't declare war on the {victim.Name} right now.");
        return new CombatWarCheckDto(false, LocalizeOrRaw("FE_POPUP_TITLE_HOSTILE_ACTION"), FlFormat("FE_ATTACK_WARNING", victim.Name),
            LocalizeOrRaw("FE_YES"), LocalizeOrRaw("FE_NO"), true, CbWarNotice(victim));
    }

    /// assault: bombardeo, desembarco o destrucción de la colonia, que el original no permite con un pacto de no agresión.
    private CombatWarCheckDto? CbWarCheck(MajorCivilization me, Civilization defender, Settlement? settlement, bool assault = false)
    {
        string yes = LocalizeOrRaw("FE_YES"), no = LocalizeOrRaw("FE_NO"), close = LocalizeOrRaw("FE_CLOSE");
        if (defender is IndependentCivilization ind)
        {
            string home = "";
            try { home = LocalizeOrRaw(ind.GetMainColony()?.Placement?.Name ?? ""); } catch { }
            return new CombatWarCheckDto(false, LocalizeOrRaw("FE_POPUP_TITLE_INDEPENDENT_CIV_WARNING"),
                FlFormat("FE_ATTACK_WARNING_INDEPENDENT_CIV", ind.Name, home), yes, no, false, "");
        }
        if (defender is not MajorCivilization major || major.ID == me.ID) return null;
        var rel = major.GetRelationshipWith(me);
        if (rel == null || rel.IsAtWar) return null;
        if (rel.HasTruce()) return CbBlocked("FE_POPUP_TITLE_ATTACK_ON_TRUCE_TITLE", "FE_POPUP_TITLE_ATTACK_ON_TRUCE_MESSAGE");
        if (assault && rel.HasNonAggressionPact())
            return CbBlocked("FE_POPUP_TITLE_ATTACK_NON_AGGRESSION_TITLE", "FE_POPUP_TITLE_ATTACK_NON_AGGRESSION_MESSAGE");
        bool claimed = settlement != null && major.claimedStars != null && major.claimedStars.Contains(settlement.Placement.GetStar());
        if (rel.IsAllied && claimed) return CbBlocked("FE_POPUP_TITLE_ATTACK_ALLIANCE_TITLE", "FE_POPUP_TITLE_ATTACK_ALLIANCE_MESSAGE");
        if (rel.HasOpenBorders() && claimed) return CbBlocked("FE_POPUP_TITLE_ATTACK_OPEN_BORDERS_TITLE", "FE_POPUP_TITLE_ATTACK_OPEN_BORDERS_MESSAGE");
        var mine = me.GetRelationshipWith(major);
        // SWFCombat.CheckAttackPopup: sin pactos, solo avisa si el ataque implica guerra (Relationship.AttackImpliesWarDeclaration:
        // la colonia atacada es de esa civ); una flota en un nodo sin asentamiento suyo se ataca sin declarar guerra (#9)
        if (mine != null && !rel.HasDefensivePact() && !rel.HasNonAggressionPact() && !mine.AttackImpliesWarDeclaration(settlement))
            return null;
        if (mine == null || !mine.CanDeclareWar())
            return new CombatWarCheckDto(true, LocalizeOrRaw("FE_POPUP_TITLE_HOSTILE_ACTION"),
                $"You can't declare war on the {major.Name} right now.", close, close, false, "");
        string msg = rel.HasDefensivePact() ? FlFormat("FE_ATTACK_WARNING_DEFENSIVE_PACT", major.Name)
            : rel.HasNonAggressionPact() ? FlFormat("FE_ATTACK_WARNING_NON_AGGRESSION_PACT", major.Name)
            : FlFormat("FE_ATTACK_WARNING", major.Name);
        return new CombatWarCheckDto(false, LocalizeOrRaw("FE_POPUP_TITLE_HOSTILE_ACTION"), msg, yes, no, true, CbWarNotice(major));
    }

    /// Descripción de audience_react_to_attack_external («You are now at war with the Psilon.»), como AudienceEventData.
    private static string CbWarNotice(MajorCivilization speaker)
    {
        try
        {
            var ae = SerializedData<AudienceEvent>.Get("audience_react_to_attack_external");
            string key = ae?.GetDescriptionTextByIdentifykey("DEFAULT") ?? "";
            if (!string.IsNullOrEmpty(key))
            {
                string raceTag = ResolveVoiceAssetFolder(speaker.race).ToUpperInvariant();
                string locKey = StringEnrichment.Format(key, raceTag);
                string text = LocalizeOrRaw(locKey);
                if (!string.IsNullOrWhiteSpace(text) && text != locKey)
                {
                    text = StringEnrichment.Format(text, speaker.race.Name, "");
                    int a = text.IndexOf('['), b = a >= 0 ? text.IndexOf(']', a) : -1;
                    if (a >= 0 && b > a) text = text.Remove(a, b - a + 1);
                    if (!string.IsNullOrWhiteSpace(text)) return text.Trim();
                }
            }
        }
        catch { }
        return $"You are now at war with the {speaker.race.Name}.";
    }

    // --- Probabilidad de victoria (SWFFleetCompare) ---

    /// FleetCombatHelper.GetChancesAgainst con las defensas orbitales del lado que corresponda; −1 si no hay con qué pelear.
    private static float CbChances(List<Ship> mine, List<Ship> enemy, Settlement? settlement, Civilization localCiv)
    {
        try
        {
            if (mine.Count == 0) return -1f;
            if (settlement != null && settlement.Owner.ID != localCiv.ID && settlement.HasOrbitalDefenses())
                enemy = FleetCombatHelper.AddOrbitalDefensesToShips(settlement.Placement, ref enemy, settlement.Owner);
            if (enemy.Count == 0) return 1f;
            return FleetCombatHelper.GetChancesAgainst(mine, enemy);
        }
        catch { return -1f; }
    }

    private VictoryChanceDto CbCompare(int fleetId, List<int> shipIds, int? targetFleetId, int? planetId)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        var fleet = FlRequireFleet(fleetId);
        if (fleet.owner.ID != localCiv.ID) throw new InvalidOperationException("That fleet isn't yours.");
        if (!FlCanSplit(fleet)) shipIds = new List<int>();
        var src = FlSelectedShips(fleet, shipIds, out _);

        Civilization dstCiv;
        NavigationNode? node;
        Settlement? settlement;
        var dst = new List<ShipInfo>();
        if (targetFleetId is int tid)
        {
            // ReportFleetHovering: las naves de las flotas de ese ícono; la colonia del lugar si es del enemigo o propia
            var target = FlRequireFleet(tid);
            if (target.owner.ID == localCiv.ID) throw new InvalidOperationException("That fleet is yours.");
            dstCiv = target.owner;
            node = target.orbiting;
            var group = node != null ? node.GetOrbitingFleets(dstCiv) : FlSiblingFleets(target);
            foreach (var f in group.Where(f => !f.IsDeleted() && (f == target || f.IsVisibleTo(localCiv))))
                dst.AddRange(f.Ships.Where(s => !s.IsDeleted()).Select(s => new ShipInfo(s)));
            settlement = node?.GetSettlement();
            if (settlement != null && settlement.Owner.ID != dstCiv.ID && settlement.Owner.ID != localCiv.ID) settlement = null;
        }
        else if (planetId is int pid)
        {
            // ReportSettlementHovering: las flotas del dueño de la colonia que la orbitan
            node = u.GetObject<NavigationNode>(pid) ?? throw new ArgumentException($"Node {pid} not found.");
            settlement = node.GetSettlement() ?? throw new InvalidOperationException("There is no colony there.");
            dstCiv = settlement.Owner;
            if (dstCiv.ID == localCiv.ID) throw new InvalidOperationException("That colony is yours.");
            foreach (var f in node.GetOrbitingFleets(dstCiv).Where(f => !f.IsDeleted() && FlVisibleOnMap(f, localCiv)))
                dst.AddRange(f.Ships.Where(s => !s.IsDeleted()).Select(s => new ShipInfo(s)));
        }
        else throw new ArgumentException("targetFleetId or planetId required");

        // Si el blanco está en otro nodo, suman las flotas propias que ya están ahí
        var srcList = src.ToList();
        if (node != null && fleet.orbiting != null && fleet.orbiting.ID != node.ID)
            foreach (var f in node.GetOrbitingFleets(localCiv).Where(f => !f.IsDeleted()))
                srcList.AddRange(f.Ships.Where(s => !s.IsDeleted() && srcList.All(x => x.ID != s.ID)).Select(s => new ShipInfo(s)));

        var srcBps = FleetHelper.ExtractBlueprints(srcList);
        var dstBps = FleetHelper.ExtractBlueprints(dst);
        bool ownDef = settlement != null && settlement.Owner.ID == localCiv.ID && settlement.HasOrbitalDefenses();
        bool enemyDef = settlement != null && settlement.Owner.ID == dstCiv.ID && settlement.HasOrbitalDefenses();
        if (ownDef) srcBps.AddRange(settlement!.GetOrbitalDefenses().Select(s => s.blueprint));
        if (enemyDef) dstBps.AddRange(settlement!.GetOrbitalDefenses().Select(s => s.blueprint));

        int atk = 0, def = 0, eAtk = 0, eDef = 0;
        foreach (var bp in srcBps) { atk += (int)bp.GetAttackRating(dstCiv, srcList); def += (int)bp.GetDefenseRating(); }
        foreach (var bp in dstBps)
        {
            bool amoeba = bp.hull.key == "hull_amoeba";
            eAtk += (int)bp.GetAttackRating(amoeba ? null : localCiv, amoeba ? null : dst);
            eDef += (int)bp.GetDefenseRating();
        }

        var ships = srcList.Select(s => s.Reference).ToList();
        var ships2 = dst.Select(s => s.Reference).ToList();
        if (ownDef) ships = FleetCombatHelper.AddOrbitalDefensesToShips(settlement!.Placement, ref ships, localCiv);
        if (enemyDef) ships2 = FleetCombatHelper.AddOrbitalDefensesToShips(settlement!.Placement, ref ships2, dstCiv);
        float chances = ships.Count == 0 ? 0f : ships2.Count == 0 ? 1f : FleetCombatHelper.GetChancesAgainst(ships, ships2);

        return new VictoryChanceDto(fleetId, targetFleetId, planetId, chances,
            new CombatSideDto(localCiv.ID, LocalizeOrRaw("FE_YOU"), RaceColorHex(localCiv.race), ResolveRaceAssetFolder(localCiv.race), atk, def, CbFlags(srcBps)),
            new CombatSideDto(dstCiv.ID, CbCivName(dstCiv).ToUpperInvariant(), RaceColorHex(dstCiv.race), ResolveRaceAssetFolder(dstCiv.race), eAtk, eDef, CbFlags(dstBps)));
    }

    /// PopulateBlueprintsFlags: estructuras, naves armadas por clase de casco (desc) y civiles.
    private static List<CombatFlagDto> CbFlags(List<ShipBlueprint> bps)
    {
        var list = new List<CombatFlagDto>();
        int structures = bps.Count(b => b.hull.isStructure);
        if (structures > 0) list.Add(new CombatFlagDto("structure", structures));
        foreach (var g in bps.Where(b => !b.hull.isStructure && !b.hull.isUnarmed).GroupBy(b => b.hull.key)
                     .OrderByDescending(g => g.First().hull.hullClass).ThenByDescending(g => g.First().hull.weaponSlots))
            list.Add(new CombatFlagDto(g.First().hull.flagType ?? "", g.Count()));
        int civilians = bps.Count(b => b.hull.isUnarmed);
        if (civilians > 0) list.Add(new CombatFlagDto("civilian", civilians));
        return list;
    }

    // --- Autoresuelto (simulación táctica) ---

    /// Botón AUTO-RESOLVE del original (SWFCombatFleet.OnSimulateClick): ActionFleetAttack con tacticalCombat y
    /// tacticalSimulate. El constructor ya lo deja estadístico si un lado no tiene naves armadas.
    /// retreat = botón RETREAT del que defiende (OnRetreatClick).
    internal static ActionFleetAttack CbAutoResolveAction(List<Fleet> attackers, List<Fleet>? defenders, TacticalProfile profile, bool retreat = false) =>
        new(attackers, defenders ?? new List<Fleet>(), profile, tacticalCombat: true, tacticalDebug: false, tacticalSimulate: true,
            iaCombat: false, retreatedBattle: retreat);

    /// Corre el autoresuelto. La simulación es síncrona (TacticalRealtime.Run hace ticks hasta HasBattleEnded); si se
    /// agota o falla, el motor mismo cae a la resolución estadística (couldntResolveBattle → RunAndBroadcast con
    /// tacticalCombat = false). Si la excepción escapa hasta aquí, se repite la misma acción (misma semilla) como
    /// estadística, como hace el motor. El tiempo y cualquier caída a la estadística quedan en el log.
    private void CbRunAutoResolve(Server server, ActionFleetAttack action)
    {
        bool tactical = action.tacticalCombat;
        int before = _turnCombats.Count;
        var sw = System.Diagnostics.Stopwatch.StartNew();
        try
        {
            server.RunAndBroadcast(action);
        }
        catch (Exception ex) when (tactical)
        {
            Console.Error.WriteLine($"[combate] la simulación táctica falló ({ex.GetType().Name}: {ex.Message}); se resuelve con la estadística");
            // Universe.AttackFleet deja u.battlefield (y su TacticalRealtime en la lista estática) si la simulación cae a medias;
            // Battlefield.Destroy() hace Dispose del TacticalRealtime y borra los objetos tácticos.
            try { RequireUniverse().battlefield?.Destroy(); } catch (Exception e2) { Console.Error.WriteLine($"[combate] no se pudo limpiar el campo táctico: {e2.Message}"); }
            RequireUniverse().battlefield = null;
            action.tacticalCombat = false;
            action.tacticalSimulate = false;
            server.RunAndBroadcast(action);
        }
        sw.Stop();
        var nuevos = _turnCombats.Skip(before).Where(m => !m.isPreCombat && m.combatType != MessageCombatType.InvalidatedCombat).ToList();
        bool conHistorial = nuevos.Any(m => m.tacticalResolution?.tacticalProcessedResult?.damage is { Count: > 0 });
        string modo = !tactical ? "estadístico (sin naves armadas en un lado)"
            : conHistorial ? "táctico simulado"
            : "estadístico (la simulación táctica no resolvió)";
        Console.Error.WriteLine($"[combate] autoresuelto {modo} en {sw.ElapsedMilliseconds} ms");
    }

    // --- Ataque ---

    private Fleet CbFlotaQueAtaca(int fleetId)
    {
        var fleet = FlRequireFleet(fleetId);
        if (fleet.owner.ID != RequireLocalCiv().ID) throw new InvalidOperationException("That fleet isn't yours.");
        if (fleet.automaticPathActive) throw new InvalidOperationException("That fleet can't take orders right now.");
        return fleet;
    }

    /// La flota y el blanco de un ataque, si todavía se puede dar la orden.
    private (Fleet Fleet, CombatTargetDto Target) CbValidarAtaque(int fleetId, List<int> shipIds, string kind, int? targetFleetId)
    {
        var fleet = CbFlotaQueAtaca(fleetId);
        var target = CbTargets(fleetId, shipIds, kind == "antares").Targets.FirstOrDefault(t => t.Kind == kind && (kind != "fleet" || t.TargetFleetId == targetFleetId))
            ?? throw new InvalidOperationException("That target isn't available any more.");
        if (!target.Enabled) throw new InvalidOperationException(target.Reason ?? "That target isn't available right now.");
        if (target.War is { Blocked: true } w) throw new InvalidOperationException(w.Message);
        return (fleet, target);
    }

    private FleetOrderResult CbAttack(int fleetId, List<int> shipIds, string kind, int? targetFleetId, bool revealAll, string? sequence = null)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var fleet = CbFlotaQueAtaca(fleetId);
        // La pantalla de asalto manda la secuencia que mostró (GameSession.Asalto.cs)
        var assault = kind == "assault" ? AsSequence(fleetId, sequence ?? "").Item3 : null;
        var target = assault != null ? null : CbValidarAtaque(fleetId, shipIds, kind, targetFleetId).Target;
        var keep = fleet.Ships.Where(s => !s.IsDeleted()).Select(s => s.ID).ToList();
        var planet = fleet.orbiting as Planet;
        bool enRevuelta = planet?.Colony is { IsInRevolt: true } propia && propia.Owner.ID == localCiv.ID;

        GameAction action = kind switch
        {
            "fleet" => CbAutoResolveAction(fleet.GetFleetGroup(), u.GetObject<Fleet>(target!.TargetFleetId!.Value)?.GetFleetGroup(), default),
            // VisualFleet.DoTurnActionAttack(Settlement): pelea con las defensas y las flotas que cubren la colonia
            "defenses" => CbAutoResolveAction(fleet.GetFleetGroup(), fleet.orbiting!.GetSettlement()!.GetDefendingFleets(), default),
            "assault" => new ActionAttackSettlement(fleet, assault!),
            "destroy" => new DestroyPlanet(fleet.GetFleetGroup().First(f => f.CanDestroyPlanets())),
            "antares" => new ActionAttackAntares(u.GetAntaranCivilization(), fleet),
            _ => throw new ArgumentException($"Unknown target kind {kind}.")
        };
        _turnCombats.Clear();
        DrainNetworkPackets();
        action.senderPlayerID = _localPlayerId;
        if (action is ActionFleetAttack fa) CbRunAutoResolve(server, fa);
        else server.RunAndBroadcast(action);
        // Al retomar una colonia propia el motor falla al buscar tecnología que capturar del dueño (es el mismo) y se salta la experiencia de los líderes
        if (kind == "assault" && enRevuelta && planet?.Colony is { IsInRevolt: false }) fleet.OnGroundCombatFinished(planet.Colony);
        // OnActionAttackAntares solo crea a los defensores; la batalla la lanza el cliente original, sin retirada
        if (kind == "antares")
            CbRunAutoResolve(server, CbAutoResolveAction(fleet.GetFleetGroup(), u.GetAntaranCivilization().GetDefendFleets(), new TacticalProfile(canRetreat: false)));
        return CbCerrarAtaque(u, localCiv, fleet, keep, kind, planet, revealAll);
    }

    /// Lo que sigue a la batalla, la haya resuelto el motor o el jugador (GameSession.Tactico.cs).
    private FleetOrderResult CbCerrarAtaque(Universe u, MajorCivilization localCiv, Fleet fleet, List<int> keep, string kind, Planet? planet, bool revealAll)
    {
        if (kind == "antares") AntEncolar(u, u.GetAntaranCivilization().IsDefeated() ? AudienceEvent.EventKey.ANTARAN_ANTARAN_DEFEATED : AudienceEvent.EventKey.ANTARAN_PLAYER_DEFEATED);
        u.ProcessMessages();
        DrainNetworkPackets();

        var reports = MpCombatReports(u, localCiv);
        var battles = MpBattles(u, localCiv);
        string? msg = kind == "destroy" && planet?.IsAsteroidField() == true ? $"{LocalizeOrRaw(planet.Name).ToUpperInvariant()} was destroyed."
            : battles.Count == 0 ? "The attack had no effect." : null;
        return new FleetOrderResult(GetGalaxySnapshot(revealAll), FlFleetHolding(keep, fleet), msg, reports, battles,
            EndGame: kind == "antares" ? FinPartidaTrasOrden(u, localCiv) : null);
    }
}
