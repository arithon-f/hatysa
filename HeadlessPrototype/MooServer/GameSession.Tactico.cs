using System.Diagnostics;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Text.Json.Serialization;
using Backend.Civilizations;
using Backend.Core;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Settlements;
using Backend.Tactical;
using GameCore.Utils;

namespace MooServer;

// Batalla táctica que dirige el jugador. La pelea el motor (Battlefield y TacticalRealtime) igual que en el autoresuelto,
// pero sin tacticalSimulate: el cliente pide cuántos ticks de 33 ms avanzar y manda las órdenes, que entran como las
// mismas acciones que emitía la interfaz original. El cliente lleva el dibujo a partir de los cuadros.
//
// Mientras hay una batalla abierta, ExigirTurnoAbierto solo deja pasar lecturas y tactical_*. Si el motor falla a mitad de
// camino, el ataque se vuelve a pelear en automático desde el principio: la batalla no toca el universo hasta terminar.

public sealed record TacPlaceDto(string Name, int NodeId, string NodeKind, int? StarId, string StarType, string Scenario,
    int? PlanetId, string? Biome, bool HasColony);

public sealed record TacSideDto(int Side, int CivId, string Name, string Race, string ColorHex, bool IsPlayer, bool CanRetreat);

/// Arcs: centro y ancho en grados respecto del rumbo de la nave. Ammo −1: sin límite. Damage: por disparo completo de un cañón.
public sealed record TacWeaponDto(int Index, string Key, string Name, string Icon, string Class, string Model, int Count,
    int Facing, double[][] Arcs, double Range, double Cooldown, double DamageMin, double DamageMax, int Ammo,
    bool PointDefense, bool Bomb, List<string> Mods);

/// Targeting: none | self | ship | space | direction.
public sealed record TacSpecialDto(string Key, string Name, string Icon, string Category, string Targeting, bool Passive,
    bool WholeSquadron, double Range, double Area, double Cooldown, double Duration);

public sealed record TacDesignDto(int Id, int Side, string Name, string Race, string Model, string Prefab, string Hull, int HullClass,
    string FlagType, bool Structure, bool Unarmed, double[] Size, double VisualScale, int Decal, double MaxHull, double MaxShield, double MaxSpeed,
    double[]? ShieldOffset, double[]? ShieldSize, double[]? HullOffset, double[]? HullSize, double[][] FirePoints,
    List<TacWeaponDto> Weapons, List<TacSpecialDto> Specials, string Icon);

/// Parte fija de un objeto del campo, que se manda una sola vez al aparecer. Kind: ship | fighter | drone | shot | beam | obstacle | nebula | mine.
public sealed record TacObjectDto(int Id, string Kind, int Side)
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public int? Design { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public int? Squadron { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public int? ShipId { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Leader { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public int? Owner { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public int? Target { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Class { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Model { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Weapon { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public List<string>? Mods { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public double[]? Pos { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public double[]? To { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public double[]? Scale { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public double? Area { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public double? Duration { get; init; }
}

/// Weapons: [índice, enfriamiento restante, encendida 0/1, munición] del arma de la nave líder. Solo los escuadrones propios
/// traen órdenes, armas y especiales.
public sealed record TacSquadronDto(int Id, int Side, bool Fighters, int Lead, List<int> Ships, string Formation, int? Target, bool Cloaked)
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Order { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Profile { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public bool? AutoFormation { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public bool? CeaseFire { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public double? Speed { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public double[]? Range { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public double[][]? Path { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public double[][]? Weapons { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public List<TacSpecialStateDto>? Specials { get; init; }
}

public sealed record TacSpecialStateDto(string Key, double Cooldown, int Ready, bool AutoCast, bool CanUse);

public sealed record TacEventDto(string Type)
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public int? Ship { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public int? Squadron { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public bool? On { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public double[]? To { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Key { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Text { get; init; }
}

public sealed record TacRemovedDto(int Id, string Reason);

/// Ships: [id, x, y, z, yaw, pitch, casco 0..1, escudo 0..1, estados, matriz]. Shots: [id, x, y, z, yaw, pitch, estado].
/// Beams: [id, ox, oy, oz, ex, ey, ez, estado, pulso 0/1]. Obstacles: [id, x, y, z, yaw, pitch], solo los que se movieron.
/// Hits: [proyectil, atacante, blanco, banderas, daño al escudo, daño al casco, x, y, z].
public sealed record TacFrameDto(int Tick, double Time, string State, int? WinnerSide, bool AdmiralAi, double RetreatIn,
    List<double[]> Ships, List<double[]> Shots, List<double[]> Beams, List<double[]> Obstacles, List<double[]> Hits,
    List<TacObjectDto> Created, List<TacRemovedDto> Removed, List<TacDesignDto> Designs, List<TacEventDto> Events,
    List<TacSquadronDto>? Squadrons);

public sealed record TacFormationDto(string Key, string Name, string Description, string Icon, int MinShips);

public sealed record TacSetupDto(int BattleId, string Kind, int PlayerSide, int TickMs, double Radius, double MoveRadius, double RetreatCooldown,
    TacPlaceDto Place, List<TacSideDto> Sides, List<TacFormationDto> Formations, List<string> Profiles, TacFrameDto Frame);

/// Cierre: Order para los ataques propios (lo mismo que combat_attack) o Turn para los de la IA (lo mismo que battle_retreat_answer).
/// Aborted: el motor falló y el ataque se peleó en automático desde el principio.
public sealed record TacOutcomeDto(int BattleId, bool Aborted, FleetOrderResult? Order, EndTurnResult? Turn);

public sealed record TacRejectedDto(int Index, string Reason);

public sealed record TacStepDto(double Ms, TacFrameDto? Frame, List<TacRejectedDto> Rejected, TacOutcomeDto? Outcome);

public sealed record TacStartDto(TacSetupDto? Setup, TacOutcomeDto? Outcome);

/// Battle y Odds: los dos lados y la probabilidad, para preguntar antes de un ataque propio (el de la IA ya los trae en su oferta).
public sealed record TacCheckDto(bool CanCommand, string? Reason, MpBattleDto? Battle = null, string? Odds = null);

public sealed partial class GameSession
{
    private const int TacMaxTicks = 300;
    private const int TacTicksTrasElFin = 100;   // hull.tacticalVictoryDelay: lo que el original deja correr para ver las explosiones
    private const int TacTicksEscuadrones = 6;   // los escuadrones (enfriamientos, órdenes) van cada 0,2 s o al cambiar algo

    private sealed class TacBatalla
    {
        public required int Id;
        public required Universe U;
        public required Battlefield B;
        public required TaskForce Yo;
        public required ActionFleetAttack Accion;
        public required Func<bool, TacOutcomeDto> Cerrar;   // arma la respuesta y suelta lo que la batalla retenía
        public int Tick, TicksTrasFin;
        public bool ReenviarEscuadrones = true;
        public readonly HashSet<int> Vistos = new();
        public readonly Dictionary<ShipBlueprint, int> Disenos = new(ReferenceEqualityComparer.Instance);
        public readonly Dictionary<int, Vec3> Obstaculos = new();
        // Lo que se junta entre dos cuadros
        public List<TacObjectDto> Creados = new();
        public List<TacRemovedDto> Quitados = new();
        public List<TacDesignDto> DisenosNuevos = new();
        public List<TacEventDto> Eventos = new();
        public List<double[]> Golpes = new();
        public HashSet<int> Pulsos = new();
    }

    private TacBatalla? _tac;
    private (Universe U, TacOutcomeDto Res)? _tacUltima;
    private int _tacNextId = 1;
    private bool _tacOfrecer;   // tactical_config: pausar también los ataques de los que no hay retirada

    private bool TacticoEnCurso => _tac is { } t && ReferenceEquals(t.U, _universe);

    // De lo que admite una pausa del turno, lo que con una batalla abierta sí tocaría el turno suspendido
    private static readonly HashSet<string> TacNoAdmitidos = new()
        { "end_turn", "turn_end", "council_vote", "ai_diplomacy_respond", "ai_diplomacy_counter", "battle_retreat_answer" };

    private void TacticoExigir(string method)
    {
        if (TacticoEnCurso && !method.StartsWith("tactical_", StringComparison.Ordinal) && (!_metodosEnPausa.Contains(method) || TacNoAdmitidos.Contains(method)))
            throw new InvalidOperationException("A battle is in progress. Finish it or auto-resolve it first.");
    }

    private partial bool TryDispatchTactico(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "tactical_config":
                _tacOfrecer = Program.GetBool(p, "offerDefenses", _tacOfrecer);
                result = new { offerDefenses = _tacOfrecer };
                return true;
            case "tactical_check": result = TacComprobar(p); return true;
            case "tactical_start": result = TacIniciar(p); return true;
            case "tactical_setup": result = TacSetup(TacRequerir(p)); return true;
            case "tactical_step": result = TacPaso(p); return true;
            case "tactical_auto": result = TacUltima(p) ?? TacAutoresolver(TacRequerir(p)); return true;
            case "tactical_finish": result = TacUltima(p) ?? TacTerminar(TacRequerir(p)); return true;
            default: result = null; return false;
        }
    }

    private TacBatalla TacRequerir(JsonElement? p)
    {
        if (!TacticoEnCurso) throw new InvalidOperationException("There is no battle in progress.");
        if (Program.GetNullableInt(p, "battleId") is { } id && id != _tac!.Id) throw new InvalidOperationException("That battle is already over.");
        return _tac!;
    }

    /// La respuesta del cierre se perdió y el cliente lo repite: el mismo resultado.
    private TacOutcomeDto? TacUltima(JsonElement? p) =>
        !TacticoEnCurso && _tacUltima is { } x && ReferenceEquals(x.U, _universe) && Program.GetNullableInt(p, "battleId") == x.Res.BattleId ? x.Res : null;

    // --- Inicio ---

    private sealed record TacPedido(List<Fleet> Atacantes, List<Fleet> Defensores, Settlement? Colonia, Fleet? Flota, string Kind, ActionFleetAttackRequest? Req);

    /// Los mismos blancos y avisos que combat_attack, o el ataque de la IA que tiene el turno en pausa ({ retreatId }).
    private TacPedido TacPreparar(JsonElement? p)
    {
        var u = RequireUniverse();
        if (Program.GetNullableInt(p, "retreatId") is { } rid)
        {
            if (!RetiradaPendiente(u) || _retirada!.Value.Dto.Id != rid) throw new InvalidOperationException("That attack is no longer pending.");
            var req = _ataques.Peek();
            var atk = u.GetObject<Fleet>(req.fleetID);
            var def = req.targetFleet > 0 ? u.GetObject<Fleet>(req.targetFleet) : null;
            return new TacPedido(atk.GetFleetGroup(), def?.GetFleetGroup() ?? new(), atk.GetOrbitingSettlement(), null, "defense", req);
        }
        if (RequireServer().GetState() != ServerState.PlayersStage) throw new InvalidOperationException("A vote, proposal or attack is pending: answer it before giving orders.");
        string kind = Program.GetString(p, "kind") ?? throw new ArgumentException("kind required");
        if (kind is not ("fleet" or "defenses" or "antares")) throw new InvalidOperationException("That attack isn't a fleet battle.");
        var (fleet, target) = CbValidarAtaque(Program.GetRequiredInt(p, "fleetId"), FlIntList(p, "shipIds"), kind, Program.GetNullableInt(p, "targetFleetId"));
        var colonia = kind == "antares" ? null : fleet.GetOrbitingSettlement();
        var defensores = kind == "fleet" ? u.GetObject<Fleet>(target.TargetFleetId!.Value)?.GetFleetGroup() ?? new()
            : kind == "defenses" ? fleet.orbiting!.GetSettlement()!.GetDefendingFleets() : new List<Fleet>();
        return new TacPedido(fleet.GetFleetGroup(), defensores, colonia, fleet, kind, null);
    }

    /// Sin naves armadas en un lado no hay nada que dirigir: el original lo resuelve con la estadística (ActionFleetAttack).
    private static string? TacImpedimento(TacPedido x)
    {
        if (x.Kind == "antares") return null;
        bool armados(List<Fleet> f) => FleetCombatHelper.HasAttackingShip(f);
        bool defensas = x.Colonia != null && x.Colonia.Owner.ID != x.Atacantes[0].owner.ID && x.Colonia.HasOrbitalDefenses();
        return armados(x.Atacantes) && (armados(x.Defensores) || defensas) ? null
            : "One side has no armed ships, so there is no battle to command.";
    }

    /// Un ataque de la IA sin retirada posible, por ejemplo a una colonia con defensas orbitales: el turno solo se detiene si el
    /// cliente pidió poder dirigirlos (tactical_config). Sin eso se pelea solo, como siempre.
    private RetreatOfferDto? TacOferta(Universe u, MajorCivilization civ, ActionFleetAttackRequest req)
    {
        if (!_tacOfrecer || u.GetObject<Fleet>(req.fleetID) is not { } atk || atk.IsDeleted() || atk.orbiting == null) return null;
        var def = req.targetFleet > 0 ? u.GetObject<Fleet>(req.targetFleet) : null;
        var colonia = atk.GetOrbitingSettlement();
        if (def != null ? def.IsDeleted() || def.owner.ID != civ.ID || def.orbiting != atk.orbiting : colonia?.Owner.ID != civ.ID) return null;
        if (TacImpedimento(new TacPedido(atk.GetFleetGroup(), def?.GetFleetGroup() ?? new(), colonia, null, "defense", req)) != null) return null;
        return RetiradaDto(u, civ, req, atk, def, null, 0, canRetreat: false, defenses: colonia?.Owner.ID == civ.ID && colonia.HasOrbitalDefenses());
    }

    private TacCheckDto TacComprobar(JsonElement? p)
    {
        try
        {
            var x = TacPreparar(p);
            if (TacImpedimento(x) is { } no) return new TacCheckDto(false, no);
            if (x.Kind is not ("fleet" or "defenses")) return new TacCheckDto(true, null);
            var u = RequireUniverse();
            var battle = MpBuildBattle(u, RequireLocalCiv(), u.GenerateCombatMessage(x.Flota!, x.Kind == "fleet" ? x.Defensores.FirstOrDefault() : null, isPreCombat: true), involved: true);
            return new TacCheckDto(true, null, battle, RetiradaTextoProbabilidad(battle.VictoryChances));
        }
        catch (InvalidOperationException ex) { return new TacCheckDto(false, ex.Message); }
    }

    private TacStartDto TacIniciar(JsonElement? p)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        if (TacticoEnCurso) throw new InvalidOperationException("A battle is already in progress.");
        var x = TacPreparar(p);
        if (TacImpedimento(x) is { } no) throw new InvalidOperationException(no);
        bool revealAll = Program.GetBool(p, "revealAll", false);
        int id = _tacNextId++;
        Func<bool, TacOutcomeDto> cerrar;
        ActionFleetAttack accion;

        if (x.Req is { } req)
        {
            // Como RetiradaResponder: el ataque sale de la cola y conserva su AILock hasta que la batalla termine
            var ctx = _retirada!.Value;
            _ataques.Dequeue();
            _retirada = null;
            int antes = _turnCombats.Count;
            accion = TacAccion(x.Atacantes, x.Defensores, req.tacticalProfile);
            cerrar = aborted =>
            {
                if (req.AILockID > 0) u.PopAILock(req.AILockID);
                if (_tac?.Yo.retreatedShips.Count > 0) _combatesRetirados.UnionWith(_turnCombats.Skip(antes).Where(m => !m.isPreCombat));
                _tac = null;
                return new TacOutcomeDto(id, aborted, null,
                    EndTurnEtapaIA(u, server, RequireLocalCiv(), ctx.NotifsBefore, ctx.GnnBefore, Stopwatch.StartNew(), revealAll));
            };
        }
        else
        {
            var fleet = x.Flota!;
            var keep = fleet.Ships.Where(s => !s.IsDeleted()).Select(s => s.ID).ToList();
            _turnCombats.Clear();
            DrainNetworkPackets();
            if (x.Kind == "antares")
                server.RunAndBroadcast(new ActionAttackAntares(u.GetAntaranCivilization(), fleet) { senderPlayerID = _localPlayerId });
            accion = x.Kind == "antares"
                ? TacAccion(fleet.GetFleetGroup(), u.GetAntaranCivilization().GetDefendFleets(), new TacticalProfile(canRetreat: false))
                : TacAccion(x.Atacantes, x.Defensores, default!);
            cerrar = aborted =>
            {
                if (_tac?.Yo.retreatedShips.Count > 0) _combatesRetirados.UnionWith(_turnCombats.Where(m => !m.isPreCombat));
                _tac = null;
                return new TacOutcomeDto(id, aborted, CbCerrarAtaque(u, localCiv, fleet, keep, x.Kind, null, revealAll), null);
            };
        }

        // Batallas que otra partida dejó a medias en la lista estática del motor
        foreach (var vieja in TacticalRealtime.battles.ToList()) vieja.Dispose();
        TacticalShip.DISABLE_AVOIDANCE = false;
        u.battlefield = null;   // un autoresuelto que se agotó deja aquí su campo ya destruido
        server.RunAndBroadcast(accion);
        DrainNetworkPackets();
        if (u.battlefield is not { } b)   // el motor no pudo armar el campo y ya lo resolvió con la estadística
            return new TacStartDto(null, TacGuardar(u, cerrar(true)));
        _tac = new TacBatalla { Id = id, U = u, B = b, Yo = b.GetPlayerTaskForce(_localPlayerId), Accion = accion, Cerrar = cerrar };
        try
        {
            // El original manda las dos seguidas al terminar de cargar: el despliegue lo elige el motor
            TacMandar(new ActionTacticalDeployEnded(new Dictionary<int, Vec3>()));
            TacMandar(new ActionTacticalIntroEnded(Program.GetBool(p, "admiralAi", false)));
            if (b.battleState != Battlefield.BattleState.Fight) throw new InvalidOperationException($"la batalla quedó en {b.battleState}");
            Console.Error.WriteLine($"[tactico] batalla {id} en {b.battleNode.Name}: {b.ships[0].Count} contra {b.ships[1].Count}");
            return new TacStartDto(TacSetup(_tac), null);
        }
        catch (Exception ex) { return new TacStartDto(null, TacAbortar(ex)); }
    }

    /// El botón FIGHT del original: igual que el autoresuelto, sin tacticalSimulate.
    private ActionFleetAttack TacAccion(List<Fleet> atacantes, List<Fleet> defensores, TacticalProfile profile) =>
        new(atacantes, defensores, profile, tacticalCombat: true, tacticalDebug: false, tacticalSimulate: false, iaCombat: false, retreatedBattle: false)
        { senderPlayerID = _localPlayerId };

    private void TacMandar(GameAction action)
    {
        action.senderPlayerID = _localPlayerId;
        TacConEscenario(() => RequireServer().RunAndBroadcast(action));
        DrainNetworkPackets();
    }

    // TacticalSquadron.RunOrder refresca la pantalla del original al cambiar de perfil: sin un GameStage la orden falla para
    // siempre. Se le da uno vacío (GetStage devuelve null) solo mientras corre el motor táctico.
    private static readonly FieldInfo TacStageField = typeof(GameStage).GetField("instance", BindingFlags.Static | BindingFlags.NonPublic)!;
    private static readonly GameStage TacStageVacio = TacCrearStage();
    private static GameStage TacCrearStage()
    {
        var s = (GameStage)RuntimeHelpers.GetUninitializedObject(typeof(GameStage));
        typeof(GameStage).GetField("stages", BindingFlags.Instance | BindingFlags.NonPublic)!.SetValue(s, new Dictionary<Type, Stage>());
        return s;
    }

    private static void TacConEscenario(Action a)
    {
        object? antes = TacStageField.GetValue(null);
        TacStageField.SetValue(null, TacStageVacio);
        try { a(); }
        finally { TacStageField.SetValue(null, antes); }
    }

    // --- Avance ---

    private TacStepDto TacPaso(JsonElement? p)
    {
        var t = TacRequerir(p);
        int ticks = Math.Clamp(Program.GetInt(p, "ticks", 1), 0, TacMaxTicks);
        var sw = Stopwatch.StartNew();
        var rechazadas = new List<TacRejectedDto>();
        try
        {
            if (p is { ValueKind: JsonValueKind.Object } o && o.TryGetProperty("orders", out var orders) && orders.ValueKind == JsonValueKind.Array)
            {
                int i = 0;
                foreach (var orden in orders.EnumerateArray())
                {
                    // Una orden mal escrita (un null donde va un número) se rechaza: no puede costar la batalla
                    string? motivo;
                    try { motivo = TacOrden(t, orden); }
                    catch (Exception ex) { Console.Error.WriteLine($"[tactico] orden {orden} rechazada: {ex}"); motivo = "That order couldn't be given."; }
                    if (motivo != null) rechazadas.Add(new TacRejectedDto(i, motivo));
                    i++;
                }
                if (i > 0) t.ReenviarEscuadrones = true;
            }
            for (int i = 0; i < ticks; i++)
            {
                if (t.B.HasBattleEnded() && ++t.TicksTrasFin > TacTicksTrasElFin) break;
                // TacticalOrderDefend suma el centro de la formación custodiada, que ya está en coordenadas del campo, a la
                // posición de su líder, y manda la escolta a otra parte: con la caja centrada en cero va adonde debe
                foreach (var q in t.Yo.squads)
                    if (q.squadronDefended is { } c) c.formationBox = new Box2D(new Vec2(0, 0), 0, 0);
                bool capitanes = TacAlmirante(t);
                TacConEscenario(() => TacticalRealtime.TickBattles(t.U));
                if (capitanes && !TacAlmirante(t)) TacSoltarCapitanes(t);
                t.Tick++;
                if (Environment.GetEnvironmentVariable("MOO_FORZAR_FALLA_TACTICA") == t.Tick.ToString()) throw new InvalidOperationException("falla forzada");   // solo pruebas
                TacRecoger(t);
            }
            DrainNetworkPackets();
            var frame = TacCuadro(t);
            return new TacStepDto(R(sw.Elapsed.TotalMilliseconds, 3), frame, rechazadas, null);
        }
        catch (Exception ex) { return new TacStepDto(R(sw.Elapsed.TotalMilliseconds, 3), null, rechazadas, TacAbortar(ex)); }
    }

    // --- Cierre ---

    private TacOutcomeDto TacGuardar(Universe u, TacOutcomeDto res)
    {
        _tacUltima = (u, res);
        return res;
    }

    /// Batalla terminada: el motor aplica el resultado (ActionTacticalBattleEnded → ActionTacticalBattleResolution).
    private TacOutcomeDto TacTerminar(TacBatalla t)
    {
        if (!t.B.HasBattleEnded()) throw new InvalidOperationException("The battle isn't over yet.");
        return TacAplicar(t, new ActionTacticalBattleEnded(RequireLocalCiv().ID));
    }

    /// Lo que queda lo pelea el motor de corrido, con el almirante de la computadora también en el lado del jugador.
    private TacOutcomeDto TacAutoresolver(TacBatalla t)
    {
        if (t.B.HasBattleEnded()) return TacTerminar(t);
        t.B.internalTurn = 0;   // el tope de la simulación (27.000 ticks) cuenta desde aquí
        return TacAplicar(t, new ActionTacticalEndSimulated());
    }

    private TacOutcomeDto TacAplicar(TacBatalla t, GameAction fin)
    {
        int antes = _turnCombats.Count;
        try { TacMandar(fin); }
        catch (Exception ex) { Console.Error.WriteLine($"[tactico] el cierre falló: {ex}"); }
        // Si no llegó el informe del combate, el resultado no se aplicó
        if (!_turnCombats.Skip(antes).Any(m => !m.isPreCombat)) return TacAbortar(new InvalidOperationException("el motor no aplicó el resultado"));
        TacLimpiar(t);
        t.U.ProcessMessages();
        DrainNetworkPackets();
        return TacGuardar(t.U, t.Cerrar(false));
    }

    private static void TacLimpiar(TacBatalla t)
    {
        if (t.U.battlefield == null) return;
        try { t.U.battlefield.Destroy(); } catch (Exception ex) { Console.Error.WriteLine($"[tactico] no se pudo limpiar el campo: {ex.Message}"); }
        t.U.battlefield = null;
    }

    /// El motor falló: el ataque se pelea en automático desde el principio, con las mismas flotas.
    private TacOutcomeDto TacAbortar(Exception ex)
    {
        var t = _tac!;
        Console.Error.WriteLine($"[tactico] batalla {t.Id} abortada en el tick {t.Tick}; se resuelve en automático: {ex}");
        TacLimpiar(t);
        List<Fleet> Flotas(List<int> ids) => ids.Select(i => t.U.GetObject<Fleet>(i)).Where(f => f != null && !f.IsDeleted()).ToList();
        var auto = CbAutoResolveAction(Flotas(t.Accion.fleetIDs), Flotas(t.Accion.targetFleetIDs), t.Accion.tacticalProfile);
        auto.senderPlayerID = _localPlayerId;
        try { CbRunAutoResolve(RequireServer(), auto); }
        catch (Exception e2) { Console.Error.WriteLine($"[tactico] tampoco se pudo resolver en automático: {e2}"); }
        t.U.ProcessMessages();
        DrainNetworkPackets();
        return TacGuardar(t.U, t.Cerrar(true));
    }

    // --- Órdenes ---

    /// Una orden del jugador, con la misma acción que mandaba la interfaz original. Devuelve por qué no se pudo dar.
    private string? TacOrden(TacBatalla t, JsonElement o)
    {
        var b = t.B;
        string tipo = Program.GetString(o, "type") ?? "";
        if (b.battleState != Battlefield.BattleState.Fight) return "The battle is over.";
        if (tipo == "admiral")
        {
            bool on = Program.GetBool(o, "on", true);
            if (on != TacAlmirante(t)) TacMandar(new ActionTacticalUserOrder(new List<int>(), new TacticalOrderToggleAdmiral(t.Yo), false));
            return null;
        }
        if (tipo == "autocast_all")
        {
            TacMandar(new ActionTacticalUserOrder(new List<int>(), new TacticalAdmiralOrderForceAutocast(t.Yo, Program.GetBool(o, "on", true)), false));
            return null;
        }

        // Naves propias que admiten órdenes; las bajas se descartan porque ProcessSquadronUserOrder falla con un id que ya no existe
        var pedidos = FlIntList(o, "ships").Concat(FlIntList(o, "squadrons").SelectMany(q => b.GetObject<TacticalSquadron>(q)?.ships.Select(s => s.ID) ?? [])).Distinct();
        var naves = pedidos.Select(i => b.GetObject<TacticalShip>(i))
            .Where(s => s != null && s is not TacticalFighter && s.ownerForce == t.Yo && !s.HasState(TacticalObject.State.IgnoreUserOrder)).ToList();
        if (naves.Count == 0) return "None of those ships can take orders.";
        var escuadrones = naves.Select(s => s.ownerSquadron).Distinct().ToList();
        bool enqueue = Program.GetBool(o, "enqueue", false);

        void Mandar(TacticalOrder orden, bool cola = false) => TacMandar(new ActionTacticalUserOrder(naves.Select(s => s.ID).ToList(), orden, cola));
        double? Num(string k) => o.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : null;
        Vec3? Punto() => Num("x") is { } x && Num("z") is { } z ? new Vec3((float)x, 0f, (float)z) : null;
        var blanco = Program.GetNullableInt(o, "target") is { } tid ? b.GetObject<TacticalShip>(tid) : null;
        bool enemigo = blanco != null && blanco.ownerForce.side != t.Yo.side && !blanco.HasState(TacticalObject.State.Untargeteable);

        switch (tipo)
        {
            case "move":
                if (Punto() is not { } destino) return "A destination is required.";
                naves.RemoveAll(s => !s.CanMove());
                if (naves.Count == 0) return "Those ships can't move.";
                float tope = TacRadio(b) + 12.5f;   // GroundIntersect y TacticalOverlay: el borde del campo
                if (destino.Length() > tope) destino = destino.Normal() * tope;
                Mandar(new TacticalOrderMove(destino), enqueue);
                return null;
            case "attack":
            case "flank":
                if (!enemigo) return "That target can't be attacked.";
                naves.RemoveAll(s => s.blueprint.hull.isUnarmed || s.weapons.Count == 0);
                if (naves.Count == 0) return "Those ships have no weapons.";
                int? arma = Program.GetNullableInt(o, "weapon");
                if (arma is { } w && naves.Any(s => w < 0 || w >= s.weapons.Count)) return "Those ships don't have that weapon.";
                if (tipo == "attack")
                    Mandar(new TacticalOrderAttack(blanco!.ownerSquadron, blanco, arma == null && Program.GetBool(o, "focus", false), arma), enqueue);
                else   // ángulo desde el que se ataca, respecto del rumbo del blanco: 0 de frente, 180 por detrás
                    Mandar(new TacticalOrderAttackAngle(blanco!.ownerSquadron, new Rot2((float)((Num("angle") ?? 180) * Math.PI / 180 + Math.PI)).Direction(), blanco), enqueue);
                return null;
            case "hold":
                Mandar(new TacticalOrderHoldPosition());
                return null;
            case "guard":
                if (blanco == null || blanco.ownerForce != t.Yo || blanco is TacticalFighter) return "That squadron can't be guarded.";
                if (escuadrones.Contains(blanco.ownerSquadron)) return "A squadron can't guard itself.";
                // El constructor guarda la nave líder y el motor busca un escuadrón con ese id: se corrige aquí
                Mandar(new TacticalOrderDefend(blanco.ownerSquadron) { targetID = blanco.ownerSquadron.ID });
                return null;
            case "speed":
                Mandar(new TacticalOrderChangeSpeed(Math.Max(float.Epsilon, (float)Math.Clamp(Num("value") ?? 1, 0, 1))));
                return null;
            case "match_speed":
                Mandar(new TacticalOrderMatchSpeed());
                return null;
            case "cease_fire":
                Mandar(new TacticalOrderToggleCeaseFire());
                return null;
            case "range":
                // Una orden de distancia sin correr se pierde al llegar otra (IsUnique): el mínimo y el máximo van por separado
                if (Num("min") is null == Num("max") is null) return "Set either the minimum or the maximum range.";
                Mandar(Num("min") is { } min ? new TacticalOrderAttackRange((float)Math.Max(0, min), TacticalOrderAttackRange.Type.MINIMUM)
                    : new TacticalOrderAttackRange((float)Math.Max(0, Num("max")!.Value), TacticalOrderAttackRange.Type.MAXIMUM));
                return null;
            case "formation":
                string f = Program.GetString(o, "key") ?? "";
                if (f == "automatic") { Mandar(new TacticalOrderToggleAutoFormation()); return null; }
                var ft = TacticalFormationType.availableFormationTypes.FirstOrDefault(q => q.key == f);
                if (ft == null) return "That formation doesn't exist.";
                if (escuadrones.All(q => q.ships.Count < ft.minimunShips)) return $"That formation needs at least {ft.minimunShips} ships.";
                Mandar(new TacticalOrderChangeFormation(ft));
                return null;
            case "profile":
                string perfil = Program.GetString(o, "key") ?? "";
                if (!TacPerfiles.Contains(perfil)) return "That profile doesn't exist.";
                Mandar(new TacticalOrderChangeProfile(perfil));
                return null;
            case "retreat":
                if (b.IsRetreatOnCooldown()) return "The fleet can't retreat yet.";
                if (!naves.Any(s => s.CanRetreat())) return "Those ships can't retreat.";
                Mandar(new TacticalOrderRetreat());
                return null;
            case "module":
            case "ram":
            case "autocast":
            {
                string key = tipo == "ram" ? ShipModule.RAMMING : Program.GetString(o, "key") ?? "";
                var con = escuadrones.Where(q => tipo == "ram" ? q.leadShip.CanMove() : q.ships.Any(s => s.specialModules.Any(m => m.Module.key == key))).ToList();
                if (con.Count == 0) return "Those ships don't have that module.";
                foreach (var q in con)
                {
                    var modulo = SerializedData<ShipModule>.Get(key);
                    TacticalSquadronOrder orden;
                    if (tipo == "autocast") orden = new TacticalOrderToggleModule(q, key, isSpecial: true);
                    else if (tipo == "ram")
                    {
                        if ((enemigo ? blanco!.position : Punto()) is not { } choque) return "A target is required.";
                        orden = new TacticalOrderUseModule(q, modulo, choque);
                    }
                    else if (modulo.isPassive) return "That module works by itself.";
                    else if (TacApunta(modulo) == "ship")
                    {
                        if (!enemigo) return "That target can't be attacked.";
                        orden = new TacticalOrderUseModule(q, modulo, blanco!);
                    }
                    else if (TacApunta(modulo) is "space" or "direction")
                    {
                        if (Punto() is not { } lugar) return "A destination is required.";
                        orden = new TacticalOrderUseModule(q, modulo, lugar);
                    }
                    else orden = new TacticalOrderUseModule(q, modulo);
                    TacMandar(new ActionTacticalUserOrder(q.ships.Select(s => s.ID).ToList(), orden, false));
                }
                return null;
            }
            case "weapon":
                int idx = Program.GetInt(o, "index", -1);
                var conArma = escuadrones.Where(q => idx >= 0 && idx < q.leadShip.weapons.Count).ToList();
                if (conArma.Count == 0) return "Those ships don't have that weapon.";
                foreach (var q in conArma)
                    TacMandar(new ActionTacticalUserOrder(q.ships.Select(s => s.ID).ToList(), new TacticalOrderToggleWeapon(q, idx), false));
                return null;
            case "split":
            {
                var q = escuadrones[0];
                var parte = naves.Where(s => s.ownerSquadron == q).Select(s => s.ID).ToList();
                if (q.ships.Count < 2) return "That squadron has a single ship.";
                TacMandar(parte.Count == q.ships.Count ? new ActionTacticalSplitSquadron(q.ID) : new ActionTacticalSplitSquadron(q.ID, parte));
                return null;
            }
            case "join":
            {
                if (escuadrones.Count < 2) return "Choose at least two squadrons.";
                if (escuadrones.Any(q => q.leadShip.blueprint.ID != escuadrones[0].leadShip.blueprint.ID)) return "Only squadrons of the same design can join.";
                foreach (var q in escuadrones.Skip(1)) TacMandar(new ActionTacticalJoinSquadron(q.ID, escuadrones[0].ID));
                return null;
            }
            default:
                return $"Unknown order {tipo}.";
        }
    }

    private static readonly List<string> TacPerfiles = new() { "engage", "sniper", "blitzer", "brawler" };

    /// Al apagar los capitanes, el motor deja andando los movimientos que ya habían ordenado (ClearOpeningMoves solo corre en el instante cero).
    /// Aquí se cancelan igual que allá; las órdenes del jugador y los ataques en curso siguen.
    private static void TacSoltarCapitanes(TacBatalla t)
    {
        foreach (var q in t.Yo.squads)
        {
            if (q is TacticalFighterBay) continue;
            q.admiralOrders.RemoveAll(e => e.isAdmiralOrder && !e.isUserOrder && e.order is (TacticalOrderMove or TacticalOrderHoldPosition));
            if (q.currentOrder is not (TacticalOrderMove or TacticalOrderHoldPosition) || !q.currentOrder.isAdmiralOrder || q.currentOrder.isUserOrder) continue;
            q.currentOrder = null;
            q.squadronState = TacticalSquadron.State.Idle;
            q.SetCurrentOrderState(TacticalSquadron.UserOrderState.None);
            t.Yo.admiral.RemoveFromCoordinatedList(q);
            foreach (var n in q.ships)
            {
                n.targetPos = n.position;
                n.targetRot = n.rotation;
                n.desiredRot = null;
                n.currentSpeed = 1f;
                n.stop = true;
            }
        }
        t.ReenviarEscuadrones = true;
    }

    private static bool TacAlmirante(TacBatalla t) => t.B.turnOffCaptainIniciativeCivID != t.Yo.owner.ID;

    private static string TacApunta(ShipModule m) => m.targetingOption switch
    {
        ShipModule.SpecialTargetingOption.TargetShip => "ship",
        ShipModule.SpecialTargetingOption.TargetSpace => "space",
        ShipModule.SpecialTargetingOption.TargetDirection => "direction",
        ShipModule.SpecialTargetingOption.SelfCast => "self",
        _ => "none"
    };

    private static float TacRadio(Battlefield b) => b.battleSize switch
    {
        Battlefield.BattleSize.Small => Battlefield.TACTICAL_GRID_RADIO_SMALL,
        Battlefield.BattleSize.Medium => Battlefield.TACTICAL_GRID_RADIO_MEDIUM,
        _ => Battlefield.TACTICAL_GRID_RADIO_BIG
    };

    // --- Lectura del campo ---

    private static double R(double v, int d = 2) => Math.Round(v, d);
    private static double[] V(Vec3 v) => new[] { R(v.x), R(v.y), R(v.z) };

    /// Después de cada tick: lo que apareció, lo que salió, los golpes y los mensajes del motor.
    private static void TacRecoger(TacBatalla t)
    {
        foreach (var m in t.B.GetMessages()) TacMensaje(t, m);
        foreach (var o in t.B.tacticalObjects)
        {
            // Una mina enemiga no se ve hasta que se activa; un proyectil nulo es solo daño, sin dibujo
            if (!t.Vistos.Contains(o.ID) && o is not TacticalNullProjectile && !(o is TacticalMine m && m.ownerForce != t.Yo && !m.activated))
            {
                t.Vistos.Add(o.ID);
                t.Creados.Add(TacObjeto(t, o));
                if (o is TacticalObstacle) t.Obstaculos[o.ID] = o.position;
                if (o is TacticalShip) t.ReenviarEscuadrones = true;
            }
            if (o is TacticalBeam { showFX: true } rayo) { t.Pulsos.Add(o.ID); rayo.showFX = false; }
            if (o is TacticalProjectile { ImpactDamageResult: { frontEndProcessed: false } dr } pr) { dr.frontEndProcessed = true; TacGolpe(t, pr, dr); }
        }
    }

    private static void TacGolpe(TacBatalla t, TacticalProjectile pr, DamageResult dr)
    {
        var donde = pr is TacticalBeam rayo ? rayo.end : pr is TacticalNullProjectile ? dr.target?.position ?? pr.position : pr.position;
        int banderas = (dr.missed ? 1 : 0) | (dr.shieldHit ? 2 : 0) | (dr.targetDestroyed ? 4 : 0) | (dr.oneKillShot ? 8 : 0);
        t.Golpes.Add(new[] { pr.ID, pr.owner?.ID ?? -1, dr.target?.ID ?? -1, banderas, R(dr.rawShieldDamageTaken, 1), R(dr.rawHullDamageTaken, 1), R(donde.x), R(donde.y), R(donde.z) });
    }

    private static void TacMensaje(TacBatalla t, Message m)
    {
        TacEventDto Nave(string type, MessageTacticalSpecialModule s) => new(type) { Ship = s.shipID };
        switch (m)
        {
            case MessageTacticalObjectDestroyed { Obj: { } o }:
                if (o is TacticalProjectile { ImpactDamageResult: { frontEndProcessed: false } dr } pr) { dr.frontEndProcessed = true; TacGolpe(t, pr, dr); }
                if (!t.Vistos.Remove(o.ID)) break;
                t.Quitados.Add(new TacRemovedDto(o.ID, o is TacticalProjectile ? "expired" : o is TacticalFighter { docking: true } ? "docked"
                    : o.HasState(TacticalObject.State.Retreated) ? "retreated" : "destroyed"));
                t.Obstaculos.Remove(o.ID);
                if (o is TacticalShip) t.ReenviarEscuadrones = true;
                break;
            case MessageTacticalSquadronAction or MessageTacticalSquadronDestroyed:
                t.ReenviarEscuadrones = true;
                break;
            case MessageTacticalNotification n:
                var tipo = SerializedData<TacticalNotificationType>.Get(n.type);
                string texto = "";
                try { texto = Localization.Format(tipo.description, LocalizeOrRaw(n.param1), LocalizeOrRaw(n.param2)); } catch { }
                t.Eventos.Add(new TacEventDto("notice") { Key = n.type, Text = texto, Squadron = n.contextID });
                break;
            case MessageTacticalOnAfterburner a: t.Eventos.Add(Nave("afterburner", a) with { On = a.state }); break;
            case MessageTacticalOnMatrixShield a: t.Eventos.Add(Nave("matrix_shield", a) with { On = a.state }); break;
            case MessageTacticalOnEnergyAbsorber a: t.Eventos.Add(Nave("energy_absorber", a) with { On = a.state }); break;
            case MessageTacticalOnFTLWarmup a: t.Eventos.Add(Nave("ftl_warmup", a) with { To = V(a.jumpPos) }); break;
            case MessageTacticalOnFTLStart a: t.Eventos.Add(Nave("ftl_start", a) with { To = V(a.jumpPos) }); break;
            case MessageTacticalOnFTLEnd a: t.Eventos.Add(Nave("ftl_end", a) with { To = V(a.jumpPos) }); break;
            case MessageTacticalOnAnticloaked a: t.Eventos.Add(Nave("anticloaked", a)); break;
        }
    }

    private static int TacDiseno(TacBatalla t, TacticalShip s)
    {
        if (t.Disenos.TryGetValue(s.blueprint, out int id)) return id;
        t.Disenos[s.blueprint] = id = t.Disenos.Count + 1;
        var bp = s.blueprint;
        string raza = (string.IsNullOrEmpty(s.owner.race?.filename) ? "human" : s.owner.race.filename).ToLowerInvariant();
        double[]? O(Vec3? v) => v is { } q ? new[] { R(q.x, 3), R(q.y, 3), R(q.z, 3) } : null;
        t.DisenosNuevos.Add(new TacDesignDto(id, (int)s.BattlefieldSide, LocalizeOrRaw(bp.GetName()), raza, bp.model ?? "",
            $"ContentPrefabs/Tactical/Ships/{raza}/{raza}_{bp.model}", bp.hull.key, bp.hull.hullClass, bp.hull.flagType ?? "",
            bp.hull.isStructure, bp.hull.isUnarmed, new[] { R(s.longValue), R(s.wideValue), R(s.tallValue) }, R(bp.hull.tacticalVisualScale, 3), bp.decalIdx,
            R(bp.GetTotalHull(), 1), R(bp.GetShieldStrength(), 1), R(s.maxVelocity), O(s.shieldOffset), O(s.shieldBoundsSize), O(s.hullOffset), O(s.hullBoundsSize),
            s.weaponSidesFirePoints.Select(q => O(q)!).ToArray(),
            s.weapons.Select(w => TacArma(w)).ToList(),
            s.specialModules.Select(m => new TacSpecialDto(m.Module.key, LocalizeOrRaw(m.Module.GetName()), m.Module.icon ?? "", m.Module.category ?? "",
                TacApunta(m.Module), m.Module.isPassive, !m.Module.singularShip, m.WeaponType.weaponRange > 0 ? R(m.Range) : 0,
                R(m.WeaponType.splashArea), R(m.Cooldown), R(m.WeaponType.duration))).ToList(),
            bp.GetIcon(ResolveShipAssetFolder(s.owner.race), "holographic") ?? ""));
        return id;
    }

    private static TacWeaponDto TacArma(TacticalShip.WeaponState w)
    {
        var slot = w.weaponSlot;
        var arcos = slot.facing == TacticalShip.Side.Any ? new[] { new[] { 0d, 360d } }
            : Enumerable.Range(0, 4).Where(i => ((int)slot.facing & (1 << i)) != 0).Select(i => new[] { (double)WeaponSlot.angleStartForSide[i], WeaponSlot.spanForSide[i] }).ToArray();
        return new TacWeaponDto(w.weaponIdx, w.Module.key, LocalizeOrRaw(w.Module.GetName()), w.Module.icon ?? "", w.WeaponType.className ?? "", w.WeaponType.model ?? "",
            slot.count, (int)slot.facing, arcos, R(w.Range), R(w.Cooldown), R(w.DamageMinTotal, 1), R(w.DamageMaxTotal, 1), w.WeaponType.ammo == int.MaxValue ? -1 : w.WeaponType.ammo,
            w.IsPointDefense(), w.Module.CanBombard(), slot.enabledMods.Select(m => m.key).ToList());
    }

    private static TacObjectDto TacObjeto(TacBatalla t, TacticalObject o)
    {
        int lado = (int)o.BattlefieldSide;
        double[]? Destino() => o.targetPos.Length() > 0 ? V(o.targetPos) : null;
        switch (o)
        {
            case TacticalShip s:
                return new TacObjectDto(o.ID, s is TacticalRepairDrone ? "drone" : s is TacticalFighter ? "fighter" : "ship", lado)
                {
                    Design = TacDiseno(t, s), Squadron = s.ownerSquadron?.ID, ShipId = s.baseShip?.ID, Owner = (s as TacticalFighter)?.OwnerShip.ID,
                    Leader = s.baseShip?.GetAssignedLeader() is { } l ? LocalizeOrRaw(l.Name) : null
                };
            case TacticalProjectile p:
                var w = p.weapon;
                return new TacObjectDto(o.ID, p is TacticalBeam ? "beam" : "shot", lado)
                {
                    Owner = p.owner?.ID, Target = p.GetTarget()?.ID, Class = p.GetType().Name, Model = p.WeaponType.model ?? "", Weapon = w.module.key,
                    Mods = w.enabledMods.Count > 0 ? w.enabledMods.Select(m => m.key).Append(p.WeaponType.isMirvFragment ? "fragment" : null).OfType<string>().ToList()
                        : p.WeaponType.isMirvFragment ? new() { "fragment" } : null,
                    To = Destino(), Area = p.WeaponType.splashArea > 0 ? R(p.WeaponType.splashArea) : null, Duration = p.WeaponType.duration > 0 ? R(p.WeaponType.duration) : null
                };
            case TacticalNebulae n:
                return new TacObjectDto(o.ID, "nebula", -1) { Pos = V(o.position), Scale = new[] { R(n.finalSize, 3) } };
            case TacticalMine m:
                return new TacObjectDto(o.ID, "mine", lado) { Pos = V(o.position), Model = m.slot?.WeaponType?.model };
            case TacticalObstacle a:
                return new TacObjectDto(o.ID, "obstacle", -1)
                    { Model = string.Join(",", a.type.models), Class = a.type.key, Pos = V(o.position), Scale = V(a.finalVisualScale) };
            default:
                return new TacObjectDto(o.ID, o.GetType().Name, lado) { Pos = V(o.position) };
        }
    }

    private static TacFrameDto TacCuadro(TacBatalla t)
    {
        var b = t.B;
        var naves = new List<double[]>();
        var tiros = new List<double[]>();
        var rayos = new List<double[]>();
        var rocas = new List<double[]>();
        foreach (var o in b.tacticalObjects)
        {
            if (!t.Vistos.Contains(o.ID)) continue;
            var q = o.position;
            switch (o)
            {
                case TacticalShip s:
                    naves.Add(new[] { o.ID, R(q.x), R(q.y), R(q.z), R(o.rotation.yaw, 3), R(o.rotation.pitch, 3), R(s.hullIntegrity, 3), R(s.shieldIntegrity, 3), (int)o.state, R(s.matrixShieldHP, 1) });
                    break;
                case TacticalBeam r:
                    rayos.Add(new[] { o.ID, R(r.origin.x), R(r.origin.y), R(r.origin.z), R(r.end.x), R(r.end.y), R(r.end.z), (int)r.State, t.Pulsos.Contains(o.ID) ? 1 : 0 });
                    break;
                case TacticalProjectile p:
                    tiros.Add(new[] { o.ID, R(q.x), R(q.y), R(q.z), R(o.rotation.yaw, 3), R(o.rotation.pitch, 3), (int)p.State });
                    break;
                case TacticalObstacle when t.Obstaculos.TryGetValue(o.ID, out var antes) && (antes - q).Length() > 0.01f:
                    t.Obstaculos[o.ID] = q;
                    rocas.Add(new[] { o.ID, R(q.x), R(q.y), R(q.z), R(o.rotation.yaw, 3), R(o.rotation.pitch, 3) });
                    break;
            }
        }
        List<TacSquadronDto>? escuadrones = null;
        if (t.ReenviarEscuadrones || t.Tick % TacTicksEscuadrones == 0)
        {
            escuadrones = b.squadrons.Where(s => s.ships.Count > 0 && s.leadShip != null).Select(s => TacEscuadron(t, s)).ToList();
            t.ReenviarEscuadrones = false;
        }
        var cuadro = new TacFrameDto(t.Tick, R(b.time), b.HasBattleEnded() ? "end" : "fight", b.HasBattleEnded() ? b.attackerWon ? 0 : 1 : null,
            TacAlmirante(t), b.IsRetreatOnCooldown() ? Math.Max(0.1, R(Battlefield.COOLDOWN_RETREAT - b.time, 1)) : 0, naves, tiros, rayos, rocas, t.Golpes,
            t.Creados, t.Quitados, t.DisenosNuevos, t.Eventos, escuadrones);
        t.Golpes = new(); t.Creados = new(); t.Quitados = new(); t.DisenosNuevos = new(); t.Eventos = new(); t.Pulsos = new();
        return cuadro;
    }

    private static TacSquadronDto TacEscuadron(TacBatalla t, TacticalSquadron s)
    {
        var lider = s.leadShip;
        var dto = new TacSquadronDto(s.ID, (int)s.taskforce.side, s is TacticalFighterBay, lider.ID, s.ships.Select(n => n.ID).ToList(),
            s.currentFormation?.key ?? "", s.targetSquadron?.ID, s.Cloaked);
        if (s.taskforce != t.Yo || s is TacticalFighterBay) return dto;
        return dto with
        {
            Order = s.userOrderState.ToString(), Profile = s.CurrentProfileFrontend.ToString(), AutoFormation = s.automaticFormation, CeaseFire = lider.ceaseFire,
            Formation = s.CurrentFormationFrontend?.key ?? "",
            Speed = R(lider.CurrentSpeedFrontend), Range = new[] { R(s.MinRangeFrontend), R(s.MaxRangeFrontend), R(lider.weaponsMaxRange) },
            Path = s.admiralOrders.Select(e => e.order).OfType<TacticalOrderMove>().Select(m => V(m.destiny)).ToArray() is { Length: > 0 } ruta ? ruta : null,
            Weapons = lider.weapons.Select(w => new[] { w.weaponIdx, R(Math.Max(0, w.cooldown)), w.WeaponEnabledFrontend ? 1 : 0, w.ammo > 1000000 ? -1 : w.ammo }).ToArray(),
            Specials = lider.specialModules.Select(m => new TacSpecialStateDto(m.Module.key, R(Math.Max(0, m.cooldown)),
                s.ships.Count(n => n.specialModules.Any(q => q.Module.key == m.Module.key && q.ReadyToFire())), m.SpecialAutoCastFrontend, m.CanUse())).ToList()
        };
    }

    /// Todo lo que el cliente necesita para dibujar el campo desde cero; sirve también para volver a pedirlo a mitad de la batalla.
    private static TacSetupDto TacSetup(TacBatalla t)
    {
        var b = t.B;
        t.Vistos.Clear();
        t.Disenos.Clear();
        t.Obstaculos.Clear();
        t.Creados.Clear();
        t.DisenosNuevos.Clear();
        t.ReenviarEscuadrones = true;
        TacRecoger(t);
        t.Quitados.Clear();
        var nodo = b.battleNode;
        var star = nodo.GetStar();
        var planeta = nodo as Planet;
        string tipo = star.starType.key;
        // StageTacticalView.SetScenario
        string fondo = nodo is Warpgate ? "star_far_blue"
            : planeta != null && tipo.Contains(AntaranCivilization.ANTARAN_PORTAL_STAR_TYPE_KEY) ? AntaranCivilization.STAGE_TACTICAL_VIEW_ANTARAN_PORTAL_FAR
            : tipo.Contains("star_real_black_hole") ? "star_black_hole" : tipo;
        return new TacSetupDto(t.Id, t.Yo.side == TaskForce.BattlefieldSide.Attacker ? "offense" : "defense", (int)t.Yo.side, TacticalRealtime.TICK_TIME,
            R(TacRadio(b)), R(TacRadio(b) + 12.5f), R(Battlefield.COOLDOWN_RETREAT, 1),
            new TacPlaceDto(FlKnownName(nodo, t.Yo.owner), nodo.ID, planeta != null ? "planet" : nodo is Warpgate ? "warpgate" : nodo is Star ? "star" : "other", star.ID, tipo,
                "ContentPrefabs/Tactical/Scenario/TacticalScenario_" + fondo, planeta?.ID, planeta?.Biome?.key, planeta?.HasColony() == true),
            b.factions.Select((f, i) => new TacSideDto(i, f.forces[0].owner.ID, CbCivName(f.forces[0].owner), ResolveShipAssetFolder(f.forces[0].owner.race).ToLowerInvariant(),
                RaceColorHex(f.forces[0].owner.race), f.forces[0] == t.Yo, f.canRetreat)).ToList(),
            TacticalFormationType.availableFormationTypes.Select(f => new TacFormationDto(f.key, LocalizeOrRaw(f.name), LocalizeOrRaw(f.description), f.icon ?? "", f.minimunShips)).ToList(),
            TacPerfiles, TacCuadro(t));
    }
}
