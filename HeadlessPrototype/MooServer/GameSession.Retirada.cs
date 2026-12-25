using System.Diagnostics;
using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Settlements;

namespace MooServer;

/// Una IA ataca una flota del jugador que puede retirarse (SWFCombatFleet antes del combate, botón RETREAT).
/// Destination nulo: hay varias salidas y el motor elige una al azar (Fleet.GetRetreatNavNode).
/// CanRetreat falso: solo se puede dirigir la batalla o dejar que se pelee sola (TacOferta, en GameSession.Tactico.cs).
public sealed record RetreatOfferDto(int Id, MpBattleDto Battle, string Odds, string? Destination, int Turns, bool CanRetreat = true, bool Defenses = false);

// Pausa de la etapa IA por un ataque a una flota propia. El turno se reanuda con battle_retreat_answer, y la batalla se
// pelea siempre: retirarse es pelearla con retreatedBattle, y las naves saltan pasados los 50 s de COOLDOWN_RETREAT.
public sealed partial class GameSession
{
    // Ataques de la IA al jugador sin resolver, en orden de llegada; cada uno conserva su AILock
    private readonly Queue<ActionFleetAttackRequest> _ataques = new();
    private (Universe U, RetreatOfferDto Dto, HashSet<int> NotifsBefore, GnnTurnSnapshot GnnBefore)? _retirada;
    private (Universe U, int Id, bool Retreat, EndTurnResult Res)? _retiradaUltima;
    private bool _retiradaSinPreguntar;   // end_turn forzó el cierre: lo que queda del turno se pelea
    private int _retiradaNextId = 1;
    private readonly HashSet<MessageOnCombat> _combatesRetirados = new(ReferenceEqualityComparer.Instance);

    private bool RetiradaPendiente(Universe u) => _retirada is { } r && ReferenceEquals(r.U, u);

    private void RetiradaAlIniciarTurno()
    {
        _ataques.Clear();
        _combatesRetirados.Clear();
        _retirada = null;
        _retiradaSinPreguntar = false;
    }

    private partial bool TryDispatchRetirada(string method, JsonElement? p, out object? result)
    {
        result = null;
        if (method != "battle_retreat_answer") return false;
        var u = RequireUniverse();
        int id = Program.GetRequiredInt(p, "id");
        if (p is not { ValueKind: JsonValueKind.Object } obj || !obj.TryGetProperty("retreat", out var r) || r.ValueKind is not (JsonValueKind.True or JsonValueKind.False))
            throw new ArgumentException("retreat required");
        bool retreat = r.GetBoolean();
        // Repetición de la última respuesta (se perdió la del RPC): el mismo resultado, sin pelear otra vez
        if (_retiradaUltima is { } prev && ReferenceEquals(prev.U, u) && prev.Id == id && prev.Res.Turn == u.turn)
        {
            if (prev.Retreat != retreat) throw new InvalidOperationException("That attack has already been answered.");
            result = prev.Res;
            return true;
        }
        FinPartidaNegarOrden(method);
        if (!RetiradaPendiente(u)) throw new InvalidOperationException("No attack is waiting for an answer.");
        if (_retirada!.Value.Dto.Id != id) throw new InvalidOperationException("That attack is no longer pending.");
        if (retreat && !_retirada.Value.Dto.CanRetreat) throw new InvalidOperationException("That fleet can't retreat.");
        var res = RetiradaResponder(retreat, Program.GetBool(p, "revealAll", false));
        _retiradaUltima = (u, id, retreat, res);
        result = res;
        return true;
    }

    private EndTurnResult RetiradaResponder(bool retreat, bool revealAll)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var ctx = _retirada!.Value;
        _retirada = null;
        Console.Error.WriteLine($"[retirada] {ctx.Dto.Battle.LocationName}: {(retreat ? "se retira" : "pelea")}");
        AtaqueResolver(u, server, _ataques.Dequeue(), retreat);
        return EndTurnEtapaIA(u, server, RequireLocalCiv(), ctx.NotifsBefore, ctx.GnnBefore, Stopwatch.StartNew(), revealAll);
    }

    /// Solo pruebas (MOO_FORZAR_ATAQUE): en el primer fin de turno, la mayor flota de cada uno de los dos rivales más fuertes
    /// salta junto a una flota armada del jugador y la ataca, con el mismo pedido de T_Engage. "misma" manda los
    /// dos ataques a la misma flota.
    private Universe? _ataqueForzado;
    private void AtaqueForzar(Universe u, Server server, MajorCivilization civ)
    {
        string? modo = Environment.GetEnvironmentVariable("MOO_FORZAR_ATAQUE");
        if (string.IsNullOrEmpty(modo) || ReferenceEquals(_ataqueForzado, u)) return;
        _ataqueForzado = u;
        int Naves(Fleet f) => f.IsDeleted() || f.orbiting == null ? 0 : f.Ships.Count(s => !s.IsDeleted() && s.blueprint.CanAttack());
        var defensas = civ.fleets.Where(f => Naves(f) > 0).OrderByDescending(Naves).ToList();
        var rivales = u.Civilizations.OfType<MajorCivilization>().Where(c => c.ID != civ.ID && c.HasRelationshipWith(civ) && !c.GetRelationshipWith(civ).HasTruce())
            .Select(c => c.fleets.OrderByDescending(Naves).FirstOrDefault()).Where(f => f != null && Naves(f) > 0).OrderByDescending(f => Naves(f!)).Take(2).ToList();
        for (int i = 0; i < rivales.Count && defensas.Count > 0; i++)
        {
            var atk = rivales[i]!;
            var def = defensas[modo == "misma" ? 0 : Math.Min(i, defensas.Count - 1)];
            atk.Teleport(def.orbiting, atk.orbiting);
            _ataques.Enqueue(new ActionFleetAttackRequest(atk, def, u.PushAILock(civ.ID), null));
            Console.Error.WriteLine($"[retirada] MOO_FORZAR_ATAQUE: {atk.owner.Name} ({Naves(atk)}) ataca en {def.orbiting.Name} ({Naves(def)})");
        }
        if (_ataques.Count > 0) server.SetState(ServerState.AIStageLocked);
    }

    /// Pelea los ataques en cola hasta el primero en que el jugador puede retirarse: ese pausa el turno.
    private EndTurnResult? AtaquesAtender(Universe u, Server server, MajorCivilization localCiv, HashSet<int> notifsBefore,
        GnnTurnSnapshot gnnBefore, Stopwatch sw, bool revealAll)
    {
        while (_ataques.TryPeek(out var req))
        {
            RetreatOfferDto? dto = null;
            if (!_retiradaSinPreguntar)
            {
                try { dto = RetiradaOferta(u, localCiv, req) ?? TacOferta(u, localCiv, req); }
                catch (Exception ex) { Console.Error.WriteLine($"[retirada] no se pudo ofrecer: {ex.Message}; se pelea"); }
            }
            if (dto == null)
            {
                AtaqueResolver(u, server, _ataques.Dequeue(), retreat: false);
                continue;
            }
            _retirada = (u, dto, notifsBefore, gnnBefore);
            Console.Error.WriteLine($"[retirada] turno {u.turn} en pausa: {dto.Battle.Attacker.Name} ataca en {dto.Battle.LocationName} ({dto.Odds})");
            sw.Stop();
            var snapshot = GetGalaxySnapshot(revealAll);
            var pausa = new EndTurnResult(u.turn, u.CurrentYear, sw.ElapsedMilliseconds, new List<CombatReportDto>(),
                snapshot.Notifications, snapshot,
                AiDiplomacy: DiploIAAvisosDelTurno(),   // la declaración de guerra va antes que el ataque que explica
                Retreat: dto);
            PausaGuardar(u, pausa);
            return pausa;
        }
        return null;
    }

    private void AtaqueResolver(Universe u, Server server, ActionFleetAttackRequest req, bool retreat)
    {
        var atkFleet = u.GetObject<Fleet>(req.fleetID);
        var defFleet = req.targetFleet > 0 ? u.GetObject<Fleet>(req.targetFleet) : null;
        int before = _turnCombats.Count;
        try
        {
            if (atkFleet != null && !atkFleet.IsDeleted())
                CbRunAutoResolve(server, CbAutoResolveAction(atkFleet.GetFleetGroup(), defFleet?.GetFleetGroup(), req.tacticalProfile, retreat));
        }
        finally
        {
            // Si el autoresuelto lanza, el servidor no puede quedar en AIStageLocked con el turno a medias
            if (req.AILockID > 0) u.PopAILock(req.AILockID);
        }
        if (retreat) _combatesRetirados.UnionWith(_turnCombats.Skip(before).Where(m => !m.isPreCombat));
    }

    /// Las condiciones del botón RETREAT (CanTactical, el jugador defiende con una flota) y, además, que la retirada
    /// tenga adónde ir: sin salida el motor deja las naves en el lugar de la batalla.
    private RetreatOfferDto? RetiradaOferta(Universe u, MajorCivilization civ, ActionFleetAttackRequest req)
    {
        if (u.GetObject<Fleet>(req.fleetID) is not { } atk || atk.IsDeleted() || atk.orbiting == null) return null;
        if (req.targetFleet <= 0 || u.GetObject<Fleet>(req.targetFleet) is not { } def || def.IsDeleted()
            || def.owner.ID != civ.ID || def.orbiting != atk.orbiting) return null;
        var atacantes = atk.GetFleetGroup();
        var flotas = def.GetFleetGroup().Where(f => f.Ships.Any(s => !s.IsDeleted())).ToList();
        if (!FleetCombatHelper.HasAttackingShip(atacantes) || !FleetCombatHelper.HasAttackingShip(flotas)) return null;
        // TacticalFaction.canRetreat: con un disipador de distorsión enemigo ninguna nave puede saltar
        if (atacantes.SelectMany(f => f.Ships).Any(s => !s.IsDeleted() && s.blueprint.HasSpecialModule("shipmodule_warp_dissipater"))) return null;

        // Battlefield.RetreatPlayer también manda saltar a las defensas orbitales, que no pueden: la simulación no termina nunca
        // y el motor cae a la estadística, que pelea la batalla entera
        var lugar = atk.GetOrbitingSettlement();
        if (lugar?.Owner.ID == civ.ID && lugar.HasOrbitalDefenses()) return null;

        var node = lugar?.Placement ?? def.orbiting;
        var salidas = flotas.Select(f => RetiradaSalidas(f, node)).ToList();
        if (salidas.Any(s => s.Count == 0)) return null;
        var destinos = salidas.SelectMany(s => s).Distinct().ToList();
        string? destino = null;
        int turnos = 0;
        if (destinos.Count == 1)
        {
            destino = FlKnownName(destinos[0], civ);
            turnos = flotas.Max(f => FlPreviewRoute(f.ID, destinos[0].ID, new List<int>()).Turns);
        }
        return RetiradaDto(u, civ, req, atk, def, destino, turnos, canRetreat: true);
    }

    private RetreatOfferDto RetiradaDto(Universe u, MajorCivilization civ, ActionFleetAttackRequest req, Fleet atk, Fleet? def, string? destino, int turnos, bool canRetreat, bool defenses = false)
    {
        var msg = u.GenerateCombatMessage(atk, def, isPreCombat: true, req.AILockID, req.tacticalProfile);
        var battle = MpBuildBattle(u, civ, msg, involved: true);
        return new RetreatOfferDto(_retiradaNextId++, battle, RetiradaTextoProbabilidad(battle.VictoryChances), destino, turnos, canRetreat, defenses);
    }

    /// Fleet.GetRetreatNavNode sin sortear: los nodos entre los que el motor elegirá.
    private static List<NavigationNode> RetiradaSalidas(Fleet f, NavigationNode battleNode)
    {
        IEnumerable<NavigationNode> nodos;
        if (f.lastNode != null && f.lastNode != battleNode) nodos = new[] { f.lastNode };
        else
        {
            nodos = f.orbiting.connections.Where(n => n is not Planet { Colony: not null } && n is not Anomaly).ToList();
            if (!nodos.Any()) nodos = f.orbiting.connections;
        }
        return nodos.Where(n => n.ID != battleNode.ID && f.CanTravelTo(n, bUseKnownData: false, 0f)).ToList();
    }

    /// SWFCombatFleet.GetChancesText: la palabra del juego para la probabilidad.
    private static string RetiradaTextoProbabilidad(float chances)
    {
        var links = LinkTable.Get();
        int mejor = -1, umbral = -1;
        for (int i = 0; i < int.Parse(links.GetLink("chances_count")); i++)
        {
            int min = int.Parse(links.GetLink("chances_" + i));
            if (chances * 100f >= min && min >= umbral) (mejor, umbral) = (i, min);
        }
        return LocalizeOrRaw(links.GetLink("chances_" + mejor, 1));
    }
}
