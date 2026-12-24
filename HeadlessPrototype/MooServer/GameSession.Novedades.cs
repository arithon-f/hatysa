using System.Globalization;
using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Espionage;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Leaders;
using Backend.Notifications;
using Backend.Research;
using Backend.Settlements;

namespace MooServer;

// Franja de novedades del mapa: destino de cada aviso (StageGalaxyView.ProcessNotificationClick), amenazas ordenadas,
// lo que cambió en las colonias durante el turno y las colonias sin proyecto.

/// A dónde lleva el clic en un aviso. Kind = clase del juego sin «Notification»; Actions = las de NotificationScripted.
public sealed record NoticeTargetDto(string Kind, bool RemoveOnClick, int? ColonyId = null, int? PlanetId = null, int? StarId = null,
    int? FleetId = null, int? SelectFleetId = null, int? SpyId = null, string? CivName = null, string? CivColorHex = null,
    string? Subject = null, List<string>? Actions = null);

/// Threats: flotas hostiles armadas visibles. Finished/Grew: comparación con el inicio del turno (el juego avisa solo una parte).
public sealed record NovedadesDto(List<AmenazaDto> Threats, List<CambioColoniaDto> Finished, List<CambioColoniaDto> Grew,
    List<int> IdleColonies, List<AmenazaVictoriaDto> Victory, int Discoveries = 0,   // Discoveries: pantallas que esperan en discoveries_pending (GameSession.Hallazgos.cs)
    List<string>? Sounds = null);   // claves de sonido de los avisos, de mayor a menor prioridad (NovSonidos)

/// Level 1: en un sistema con colonia propia (puntos de salto incluidos); 2: en viaje a uno, con turnos; 3: a una línea de distancia.
public sealed record AmenazaDto(int Level, int CivId, string CivName, string ColorHex, int StarId, string StarName, int Turns,
    int Ships, List<int> FleetIds, string? Colony = null);   // Colony: a cuál va un ataque antarano

public sealed record CambioColoniaDto(int ColonyId, int PlanetId, int StarId, string Name, string Detail);

public sealed partial class GameSession
{
    private sealed record ColoniaAntes(int Population, ProductionQueueItem? Item, string ItemName);

    // Estado de las colonias al pulsar NEXT TURN y el informe ya calculado de ese turno
    private (Universe U, int Turn, Dictionary<int, ColoniaAntes> Colonies)? _antesDelTurno;
    private (Universe U, int Turn, List<CambioColoniaDto> Finished, List<CambioColoniaDto> Grew)? _informeTurno;

    private void NovedadesAlIniciarTurno(Universe u, MajorCivilization civ)
    {
        _antesDelTurno = (u, u.turn, civ.colonies.ToDictionary(c => c.ID, c =>
        {
            var item = c.CurrentProductionItem;
            return new ColoniaAntes(c.Population, item, NovNombre(item));
        }));
        _sucesos.Clear();
        _sucesosCerrados = false;
        AntAlIniciarTurno(u, civ);   // GameSession.Antaranos.cs
        NovMejorasAlIniciarTurno(u, civ);
        AvAlIniciarTurno(u, civ);   // GameSession.AmenazaVictoria.cs
        _guerraConAudiencia.Clear();
        _enPaz = civ.diplomacy.relationships.Values.Where(r => !civ.diplomacy.AtWarWith(r.target)).Select(r => r.target.ID).ToHashSet();
    }

    private static string NovNombre(ProductionQueueItem? item)
    {
        try { return item == null ? "" : LocalizeOrRaw(item.Buildable.GetName() ?? ""); } catch { return ""; }
    }

    private NovedadesDto MpNovedades(Universe u, MajorCivilization civ)
    {
        HallCerrar(u, civ);   // lo que dejó la orden recién dada (GameSession.Hallazgos.cs)
        _ataquePropio = null;
        if (_antesDelTurno is { } a && ReferenceEquals(a.U, u) && u.turn > a.Turn && RequireServer().GetState() == ServerState.PlayersStage)
        {
            var finished = new List<CambioColoniaDto>();
            var grew = new List<CambioColoniaDto>();
            foreach (var c in civ.colonies)
            {
                if (!a.Colonies.TryGetValue(c.ID, out var b)) continue;
                var planet = c.ColonizedPlanet;
                CambioColoniaDto Cambio(string detail) => new(c.ID, planet.ID, planet.homeStar.ID, LocalizeOrRaw(planet.Name), detail);
                // Trade Goods y Export terminan y vuelven a empezar cada turno: no son una novedad
                if (b.Item is { automatic: false } item && !c.GetProductionQueueItems().Contains(item)
                    && item.Buildable?.GetIdentifierAsString() is not (ColonyProject.TRADE_GOODS or ColonyProject.EXPORT)) finished.Add(Cambio(b.ItemName));
                if (c.Population > b.Population) grew.Add(Cambio($"{b.Population} → {c.Population}"));
            }
            _informeTurno = (u, u.turn, finished, grew);
            _antesDelTurno = null;
        }
        var inf = _informeTurno is { } i && ReferenceEquals(i.U, u) && i.Turn == u.turn ? i : default;
        return new NovedadesDto(NovAmenazas(u, civ), inf.Finished ?? new(), inf.Grew ?? new(),
            // Regla de NotificationColonyIsIdle más el autobuild: con él la colonia elige sola
            civ.colonies.Where(c => c.GetQueueLength() == 0 && !c.IsInRevolt && !c.Autobuild).Select(c => c.ID).ToList(),
            AvAmenazas(u, civ), _hallazgos.Count, NovSonidos(civ));   // GameSession.AmenazaVictoria.cs
    }

    /// SWFEmpireBottomBar.RefreshNotifications: al empezar el turno suena un solo aviso, el de mayor prioridad, y cuentan
    /// también los que no se muestran (producción terminada). La app toca la primera clave que tenga clip.
    private static List<string> NovSonidos(MajorCivilization civ) => civ.notifications
        .Where(n => n != null && n is not NotificationShipsUpgraded && !NovEsMejoras(n) && NovVigente(n))
        .Select(n => NovSonido(n)).Where(s => s.Clave != "").OrderByDescending(s => s.Prioridad).Select(s => s.Clave).Distinct().ToList();

    private static bool NovVigente(Notification n) { try { return n.IsStillValid(); } catch { return false; } }

    private static (string Clave, int Prioridad) NovSonido(Notification n) => n switch
    {
        // Una obra de la fábrica espacial (puesto militar, mina, puerta) no trae clave en el original
        NotificationDevelopmentProductionFinished => ("NOTIFICATION_PRODUCTION_FINISHED", 5),
        { soundKey.Length: > 0 } => (n.soundKey, n.priorityNumber),
        // Sucesos propios de este servidor (NovSuceso): la clave del aviso del juego con ese ícono
        _ when n.GetType() != typeof(Notification) => ("", 0),
        { icon: "star_discovered" } => ("NOTIFICATION_ANOMALY_DETECTED", 2),
        { icon: "pirates_found" } => ("NOTIFICATION_PIRATE_BASE_FOUND", 6),
        { icon: "audience_decline" } => ("NOTIFICATION_ANTARAN_SPAWN_PORTAL_DETECTED", 6),
        { icon: "sabotaje_report" } => ("NOTIFICATION_SPY_NEGATIVE", 7),
        _ => ("", 0),
    };

    // --- Sucesos que el motor solo cuenta en el cliente (!IsServer o IsLocal()): premios, misiones enemigas y guerras por alianza.
    // El aviso se agrega aquí a los del juego, como NotificationCivilizationDefeated en GameSession.FinPartida.cs: se guarda
    // con la partida y se borra solo al turno siguiente. Solo describe lo que ya pasó.

    /// Los del fin de turno en curso: Civilization.OnPreTurn borra los avisos a mitad de camino, así que se agregan al cerrarlo.
    private readonly List<(Notification Aviso, NavigationNode? Lugar)> _sucesos = new();
    private bool _sucesosCerrados;
    /// Último ataque del jugador, para saber de dónde salió el premio que llega después.
    private (string Lugar, Star? Star, bool Pirata, float Creditos, Dictionary<int, int> Poblacion)? _ataquePropio;
    private HashSet<int> _enPaz = new();
    private readonly HashSet<int> _guerraConAudiencia = new();

    /// Cada mensaje del motor, en el momento en que lo emite (lo llama ColonizarRegistrar).
    private void NovRegistrar(Message msg)
    {
        try
        {
            if (_universe is not { } u || u.GetLocalPlayerCivilization() is not MajorCivilization civ) return;
            HallRegistrar(u, civ, msg);   // tecnologías e hitos con pantalla propia (GameSession.Hallazgos.cs)
            switch (msg)
            {
                case MessageOnAnomalyVisited v when u.GetObject(v.fleetID) is Fleet f && f.owner.ID == civ.ID && u.GetObject(v.anomalyID) is Anomaly a:
                    var star = civ.ExploredStars.OrderBy(s => (s.position - a.position).Length()).FirstOrDefault();   // como NotificationAnomalyDetected
                    if (NovTesoro(civ, f, a) is { } tesoro) NovSuceso(u, civ, "star_discovered", $"Anomaly{(star == null ? "" : $" near {LocalizeOrRaw(star.Name)}")}: {tesoro}", star);
                    break;
                // Sin razón solo lo llama MajorCivilization.AssassinateLeader; a un líder sin puesto el motor no lo mata
                case MessageOnLeaderKilled { reason: null } k when k.owner.ID == civ.ID && k.leader.IsDeleted():
                    NovSuceso(u, civ, "sabotaje_report", $"Enemy spies assassinated {LocalizeOrRaw(k.leader.Name)}.");
                    break;
                // El informe de éxito que recibe la IA: MessageEnemyMissionVictim no sale nunca del servidor
                case MessageNotificationReceived { notification: NotificationEspionageReport r } when u.GetObject(r.context.id) is Mission m
                    && m.alegiance.ID != civ.ID && m.TargetEmpire?.ID == civ.ID:
                    NovMisionEnemiga(u, civ, m);
                    break;
                case MessageOnCombat { isPreCombat: false } c when c.attacker.civilizationID == civ.ID:
                    var lugar = u.GetObject<NavigationNode>(c.targetNavNode);
                    _ataquePropio = (LocalizeOrRaw(lugar?.Name), lugar?.GetStar(), u.GetObject(c.defender.civilizationID) is PirateCivilization,
                        civ.billionCredits, civ.colonies.ToDictionary(x => x.ID, x => x.Population));
                    break;
                // Nace en la etapa IA y OnPreTurn lo borra antes de que se vea
                case MessageNotificationReceived { notification: NotificationAntaranSpawnPortalDetected d } when civ.notifications.Contains(d):
                    NovSuceso(u, civ, d.icon, LocalizeOrRaw(d.GetDescription()), u.GetObject(d.GetClosestStarID()) as Star);
                    break;
                default:
                    NovBotin(u, civ, msg);
                    break;
            }
        }
        catch (Exception ex) { Console.Error.WriteLine($"[novedades] {msg.GetType().Name}: {ex.Message}"); }
    }

    /// Lo que entregó Civilization.CollectTreasure: sin naves o tecnologías que dar, son los créditos de la anomalía.
    /// null si fue una tecnología: tiene su propio aviso (GameSession.Hallazgos.cs).
    private string? NovTesoro(MajorCivilization civ, Fleet fleet, Anomaly a)
    {
        if (a.anomalyType == Anomaly.AnomalyTypeEnum.SHIP_BLUEPRINT && civ.knownBlueprints.Any(b => a.shipAvailability.Contains(b.hull.key)))
            return $"{LocalizeOrRaw(fleet.Ships.MaxBy(s => s.ID)!.blueprint.GetName())} joined your fleet";
        if (a.anomalyType == Anomaly.AnomalyTypeEnum.TECH && _tecnologiasNuevas.Any(t => t.Origen == ResearchComponent.NewTechOrigin.ANOMALY)) return null;
        return $"{NovNum(a.defaultCredits)} BC";
    }

    /// Premio que llega después de destruir una base pirata (Civilization.Reward).
    private void NovBotin(Universe u, MajorCivilization civ, Message msg)
    {
        if (_ataquePropio is not { Pirata: true } at || msg is not MessageRefreshEmpire) return;
        string? premio = civ.billionCredits > at.Creditos ? $"{NovNum((int)Math.Round(civ.billionCredits - at.Creditos))} BC"
            : civ.colonies.FirstOrDefault(c => at.Poblacion.TryGetValue(c.ID, out int antes) && c.Population > antes) is { } col
                ? $"+1 colonist for {LocalizeOrRaw(col.ColonizedPlanet.Name)}" : null;
        if (premio == null) return;
        _ataquePropio = null;
        NovSuceso(u, civ, "pirates_found", $"Pirate base at {at.Lugar} destroyed: {premio}", at.Star);
    }

    /// Las misiones que el original avisa a la víctima (Mission.ApplyEffects); el sabotaje de edificios ya tiene su aviso.
    private void NovMisionEnemiga(Universe u, MajorCivilization civ, Mission m)
    {
        var planeta = m.target?.ColonizedPlanet?.PlanetBase;
        string? texto = m.MissionType.Effects.FirstOrDefault() switch
        {
            MissionEffect.SabotateResearch => "Enemy spies sabotaged your research.",
            MissionEffect.ReducePopulation => $"Enemy spies contaminated {LocalizeOrRaw(planeta?.Name)}.",
            MissionEffect.InciteRevolt => $"Enemy spies incited a revolt on {LocalizeOrRaw(planeta?.Name)}.",
            // DiplomacyComponent.ApplyDiplomaticSabotage: la relación con mejor disposición, antes del cambio
            MissionEffect.SabotageDiplomacy => civ.diplomacy.relationships.Values.Where(r => r.target.IsAlive).MaxBy(r => r.GetCurrentDisposition()) is { } rel
                ? $"Enemy spies damaged your relations with {LocalizeOrRaw(rel.target.Name)}." : null,
            _ => null,
        };
        if (texto != null) NovSuceso(u, civ, "sabotaje_report", texto, planeta);
    }

    private static string NovNum(int v) => v.ToString("N0", CultureInfo.InvariantCulture);

    private void NovSuceso(Universe u, MajorCivilization civ, string icon, string texto, NavigationNode? lugar = null)
    {
        var n = new Notification { title = texto, icon = icon, priority = Notification.Priority.High, topic = Notification.Topic.Star };
        if (icon == "sabotaje_report") n.topic = Notification.Topic.Espionage;
        if (_antesDelTurno is { } a && ReferenceEquals(a.U, u) && !_sucesosCerrados) _sucesos.Add((n, lugar)); else NovAgregar(civ, n, lugar);
    }

    /// El lugar se pone después: AppendNotification descarta un aviso de la misma clase con el mismo contexto.
    private static void NovAgregar(MajorCivilization civ, Notification n, NavigationNode? lugar)
    {
        civ.AppendNotification(n);
        if (lugar != null) n.context = new ID<ObjectBase>(lugar);
    }

    /// Al cerrar el turno, antes del autoguardado (lo llama VicRegistrarTurno).
    private void NovCerrarTurno(Universe u, MajorCivilization civ)
    {
        DiploIAProcesarSueltos(u, civ);
        AntCerrarTurno(u, civ);
        foreach (var (n, lugar) in _sucesos) NovAgregar(civ, n, lugar);
        _sucesos.Clear();
        _sucesosCerrados = true;
        HallCerrar(u, civ);   // GameSession.Hallazgos.cs
        // Guerras sin audiencia: las que trae una alianza (DiplomacyComponent.JointToAlliedWar avisa solo en el cliente)
        NovAnotarAudiencias();
        foreach (var rel in civ.diplomacy.relationships.Values)
            if (rel.target is MajorCivilization { IsAlive: true } otra && _enPaz.Contains(otra.ID) && civ.diplomacy.AtWarWith(otra) && !_guerraConAudiencia.Contains(otra.ID))
                NovAgregar(civ, new Notification { title = $"You are now at war with the {LocalizeOrRaw(otra.Name)}.", icon = "audience_decline",
                    priority = Notification.Priority.High, topic = Notification.Topic.Diplomacy }, null);
        _enPaz.Clear();   // el turno puede cerrarse dos veces (Consejo)
        NovMejorasAlCerrarTurno(u, civ);
    }

    // --- Diseños de nave que una tecnología permite mejorar. El original lo ofrecía en la pantalla que seguía a la investigación
    // (SWFResearchShipUpgrades), que con la cola ya no aparece: aquí es un aviso, y sigue cada turno hasta mejorarlos o descartarlo.

    private const string IconoMejoras = "ship_upgraded", TextoMejoras = ": ship designs can be upgraded";
    /// Aplicaciones conocidas y mejora sugerida de cada diseño la última vez que se miró.
    private (Universe U, HashSet<string> Apps, Dictionary<int, string> Mejoras)? _mejorasVistas;
    /// Título del aviso que estaba a la vista al pulsar NEXT TURN: Civilization.OnPreTurn borra todos.
    private string? _mejorasPendientes;
    private (Universe? U, string Clave, string Texto) _mejorasTexto;

    private static bool NovEsMejoras(Notification n) => n.icon == IconoMejoras && n.GetType() == typeof(Notification);

    private static IEnumerable<ShipBlueprint> NovDisenos(MajorCivilization civ) =>
        civ.knownBlueprints.Where(b => b.hull is { allowedShipDesign: true } && !b.IsObsolete());

    private static HashSet<string> NovApps(MajorCivilization civ) => civ.research.knownApplications.Where(a => a != null).Select(a => a.key).ToHashSet();

    /// Diseño → módulos y armas de su mejora; los que no la tienen no aparecen.
    private Dictionary<int, string> NovMejorasDe(MajorCivilization civ)
    {
        var res = new Dictionary<int, string>();
        foreach (var b in NovDisenos(civ))
            if (DisResolveSuggestedUpgrade(b, civ) is { } m)
                res[b.ID] = string.Join("|", new[] { m.armor, m.shield, m.engine, m.computer }.Concat(m.specials).Select(x => x?.key)
                    .Concat(m.weapons.Select(w => $"{w.module?.key}x{w.count}{string.Join("+", w.enabledMods.Select(e => e.key))}")));
        return res;
    }

    private string NovDisenosPorMejorar(MajorCivilization civ)
    {
        string clave = $"{string.Join(",", civ.research.knownApplications.Select(a => a?.key))}:{string.Join(",", NovDisenos(civ).Select(b => b.ID))}";
        if (_mejorasTexto.Clave != clave || !ReferenceEquals(_mejorasTexto.U, civ.universe))
            _mejorasTexto = (civ.universe, clave, string.Join(", ", NovDisenos(civ).Where(b => DisResolveSuggestedUpgrade(b, civ) != null).Select(b => LocalizeOrRaw(b.GetName()))));
        return _mejorasTexto.Texto;
    }

    private void NovMejorasAlIniciarTurno(Universe u, MajorCivilization civ)
    {
        _mejorasPendientes = civ.notifications.FirstOrDefault(n => n.show && NovEsMejoras(n))?.title;
        _mejorasVistas = (u, NovApps(civ), NovMejorasDe(civ));
    }

    private void NovMejorasAlCerrarTurno(Universe u, MajorCivilization civ)
    {
        if (_mejorasPendientes is { } titulo && !civ.notifications.Any(NovEsMejoras)) NovAvisarMejoras(civ, titulo);
        _mejorasPendientes = null;
        NovMejoras(u, civ);
    }

    /// Compara con la última vez: sirve para la investigación, y también para una rama elegida, un trato o un botín en pleno turno.
    private void NovMejoras(Universe u, MajorCivilization civ)
    {
        try
        {
            if (_mejorasVistas is not { } antes || !ReferenceEquals(antes.U, u)) _mejorasVistas = (u, NovApps(civ), NovMejorasDe(civ));
            else if (civ.research.knownApplications.Count > antes.Apps.Count)
            {
                var apps = NovApps(civ);
                var mejoras = NovMejorasDe(civ);
                _mejorasVistas = (u, apps, mejoras);
                // Solo las que el original hace pasar por la pantalla de mejoras, con el nombre de su tecnología
                var utiles = civ.research.knownApplications.Where(a => a != null && !antes.Apps.Contains(a.key) && a.ShouldForceAutoUpgrade()).ToList();
                var tecs = civ.research.completedResearch.Concat(civ.research.RecentlyUnlockedTechs.Select(t => t.technology)).Reverse().ToList();
                var nuevas = utiles.Select(a => LocalizeOrRaw(tecs.FirstOrDefault(t => Enumerable.Range(-1, t.branches.Count + 1)
                    .Any(rama => t.GetUnlocks(civ, rama, includeBaseUnlocks: true).Contains(a)))?.Name ?? a.GetName())).Distinct().ToList();
                if (nuevas.Count > 0 && mejoras.Any(m => antes.Mejoras.GetValueOrDefault(m.Key) != m.Value))
                {
                    // Uno solo: suma las tecnologías del que siga a la vista
                    if (civ.notifications.FirstOrDefault(n => n.show && NovEsMejoras(n)) is { } previo)
                        nuevas.InsertRange(0, previo.title.Replace(TextoMejoras, "").Split(", ").Except(nuevas).ToList());
                    civ.notifications.RemoveAll(NovEsMejoras);
                    NovAvisarMejoras(civ, string.Join(", ", nuevas) + TextoMejoras);
                }
            }
            if (civ.notifications.Any(NovEsMejoras) && NovDisenosPorMejorar(civ) == "") civ.notifications.RemoveAll(NovEsMejoras);
        }
        catch (Exception ex) { Console.Error.WriteLine($"[novedades] mejoras: {ex.Message}"); }
    }

    private static void NovAvisarMejoras(MajorCivilization civ, string titulo) =>
        NovAgregar(civ, new Notification { title = titulo, icon = IconoMejoras, priority = Notification.Priority.High, topic = Notification.Topic.Research }, null);

    private void NovAnotarAudiencias() => _guerraConAudiencia.UnionWith(_diploAvisos.Where(d => d.Kind == "war_declaration").Select(d => d.CivId));

    private static List<AmenazaDto> NovAmenazas(Universe u, MajorCivilization civ)
    {
        var propias = civ.colonies.Select(c => c.ColonizedPlanet.homeStar).ToHashSet();
        var vecinas = propias.SelectMany(NovVecinas).ToHashSet();
        var flotas = new List<(int Level, Fleet F, Star Star, int Turns)>();
        // Los antaranos atacan siempre, pero el motor nunca los marca como hostiles
        foreach (var f in u.Civilizations.Where(c => c.ID != civ.ID && (c.IsHostileTo(civ) || c is AntaranCivilization)).SelectMany(c => c.fleets))
        {
            if (f.IsDeleted() || !f.IsVisibleTo(civ) || !f.HasMilitaryShips()) continue;
            var aqui = f.orbiting?.GetStar();
            // En viaje, el destino final: el original dibuja la ruta de toda flota visible (FleetIconTraveller.RebuildPathDrawer)
            var destino = f.InTransit() ? f.FinalDestination?.GetStar() : null;
            if (aqui != null && propias.Contains(aqui)) flotas.Add((1, f, aqui, 0));
            else if (destino != null && propias.Contains(destino)) flotas.Add((2, f, destino,
                f.owner is AntaranCivilization ? f.GetRemainingETA() : NovLlegada(u, f, destino)));   // va a una colonia precisa, no solo al sistema
            // Los monstruos guardan su sistema: el juego tampoco los avisa como amenaza en la frontera
            else if (f.owner is not (MonsterCivilization or OrionCivilization) && aqui != null && vecinas.Contains(aqui)) flotas.Add((3, f, aqui, 0));
        }
        return flotas.GroupBy(x => (x.Level, Civ: x.F.owner, x.Star, x.Turns, Colonia: x.Level == 2 && x.F.owner is AntaranCivilization ? AntObjetivo(x.F) : null))
            .Select(g => new AmenazaDto(g.Key.Level, g.Key.Civ.ID, LocalizeOrRaw(g.Key.Civ.Name), RaceColorHex(g.Key.Civ.race), g.Key.Star.ID,
                LocalizeOrRaw(g.Key.Star.Name), g.Key.Turns, g.Sum(x => x.F.Ships.Count(s => !s.IsDeleted())), g.Select(x => x.F.ID).ToList(),
                g.Key.Colonia == null ? null : LocalizeOrRaw(g.Key.Colonia.ColonizedPlanet.Name)))
            .OrderBy(t => t.Level).ThenBy(t => t.Turns).ThenByDescending(t => t.Ships).ToList();
    }

    /// Turnos hasta entrar al sistema por cualquiera de sus puntos (igual que la pantalla Empire, F3VisibleThreat).
    private static int NovLlegada(Universe u, Fleet f, Star star)
    {
        int eta = f.GetRemainingETA();
        foreach (NavigationNode node in new NavigationNode[] { star }.Concat(star.GetPlanets()).Concat(star.GetWarpgates()))
        {
            var llegan = new List<IncomingFleet>();
            node.GetIncomingFleets(ref llegan);
            foreach (var i in llegan.Where(i => i.fleet.ID == f.ID)) eta = Math.Min(eta, Math.Max(1, i.turn - u.turn));
        }
        return eta;
    }

    /// Estrellas unidas a esta por una línea de salto.
    private static IEnumerable<Star> NovVecinas(Star star) =>
        star.GetWarpgates().SelectMany(w => w.connections).Select(n => n.GetStar()).Where(s => s != null && s != star)!;

    private static NoticeTargetDto NovDestino(Notification n)
    {
        var u = n.universe ?? Client.GetUniverse();
        T? Obj<T>(int id) where T : class => id > 0 ? u?.GetObject(id) as T : null;

        Colony? colony = n.context.obj as Colony;
        Planet? planet = n.context.obj as Planet;
        Star? star = n.context.obj as Star;
        Fleet? fleet = n.context.obj as Fleet;
        Fleet? select = null;
        Civilization? other = null;
        int? spy = (n as IEspionageNotification)?.AgentID;
        string? subject = null;
        List<string>? actions = null;
        switch (n)
        {
            case NotificationThreateningFleetDetected x: fleet = x.detectedFleet; select = x.scanner as Fleet; other = fleet?.owner; break;
            case NotificationSpaceMonsterDetected x: fleet = Obj<Fleet>(x.fleetID); select = fleet; break;
            case NotificationColonyShipArrived x: fleet = Obj<Ship>(x.shipID)?.GetFleet(); select = fleet; break;
            case NotificationAnomalyDetected x: star = Obj<Star>(x.closestStarID); break;
            case NotificationIndependentPlanetDiscovered x: planet = Obj<Planet>(x.planetID); break;
            case NotificationIndependentStatusChange x: planet = Obj<Planet>(x.planetID); break;
            case NotificationIndependentAllyChanged x: planet = Obj<Planet>(x.planetID); break;
            case NotificationPirateBaseFound x: planet = Obj<Planet>(x.planetID); break;
            case NotificationStructureSabotaged x: planet = x.planet; break;
            case NotificationDevelopmentProductionFinished x:
                fleet = Obj<Fleet>(x.workerID) ?? Obj<Ship>(x.workerID)?.GetFleet();
                star = (Obj<Settlement>(x.settlementID)?.Placement as NavigationNode)?.GetStar();   // donde quedó la obra: la fábrica pudo irse o gastarse
                break;
            case NotificationDealExpired x: other = x.otherCiv; break;
            case NotificationResearchAgreement x: other = x.otherParty; break;
            case NotificationMissionFoiled x: subject = EspDestinoAgente(u, x.agentID); break;
            case NotificationResearchCompleted x:
                // Robada, capturada o comprada: se nombra la aplicación obtenida, no la tecnología completa
                subject = x.techAppKeys is { Count: 1 } una && x.GetNewTechOrigin() != ResearchComponent.NewTechOrigin.NORMAL ? SerializedData<TechApplication>.Get(una[0])?.GetName()
                    : SerializedData<Backend.Research.Technology>.Get(x.tierName)?.Name;
                break;
            case NotificationScripted x:
                actions = x.GetActions().Select(a => a.ToString()).ToList();
                planet = x.GetNavigationNodeTarget() as Planet;
                star = x.GetNavigationNodeTarget()?.GetStar();
                break;
        }
        planet ??= colony?.ColonizedPlanet;
        if (colony == null && planet?.Colony is { } own && own.Owner.ID == u?.GetLocalPlayerCivilization()?.ID) colony = own;
        // Solo la colonia propia tiene pantalla
        if (colony != null && colony.Owner.ID != u?.GetLocalPlayerCivilization()?.ID) colony = null;
        star ??= planet?.homeStar ?? (n.context.obj as NavigationNode)?.GetStar() ?? fleet?.orbiting?.GetStar();
        // Un suceso en un planeta que el jugador no ha visto no dice dónde está
        bool noVisto = n is NotificationScripted && planet != null && u?.GetLocalPlayerCivilization() is { } yo && !yo.IsOmniscient() && yo.GetKnownNode(planet) == null;
        if (GnnEsDeTodaLaGalaxia(n) || noVisto) { planet = null; star = null; colony = null; }   // GameSession.Gnn.cs
        // Una raza que el jugador no conoce no se nombra ni muestra su color (GameSession.Gnn.cs)
        bool oculta = GnnDesconocida(u?.GetLocalPlayerCivilization() as MajorCivilization, other);
        return new NoticeTargetDto(NovEsMejoras(n) ? "ShipsUpgraded" : n.GetType().Name.Replace("Notification", ""), n.removeOnClick, colony?.ID, planet?.ID, star?.ID,
            fleet is { } f && !f.IsDeleted() ? f.ID : null, select is { } s && !s.IsDeleted() ? s.ID : null, spy > 0 ? spy : null,
            other == null ? null : oculta ? ImperioDesconocido : LocalizeOrRaw(other.Name), other == null ? null : oculta ? ColorDesconocido : RaceColorHex(other.race),
            string.IsNullOrEmpty(subject) ? null : LocalizeOrRaw(subject), actions);
    }
}
