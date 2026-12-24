using System.Reflection;
using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Diplomacy;
using Backend.Espionage;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Notifications;
using Backend.Research;
using Backend.Settlements;

namespace MooServer;

// Lo que se muestra siempre, sin mirar Options ▸ EVENTS: las tecnologías que no salen de la investigación propia y los hitos
// de Orion. El motor abre esas pantallas solo en el cliente (MessageGuardianDefeated, MessagePopup, MessageGNNEvent…). Aquí se
// detectan, quedan en una cola y la app la vacía con discoveries_pending cuando el snapshot dice que hay (News.Discoveries):
// al momento si vinieron de una orden, al cerrar el turno si vinieron del turno. La cola no se guarda: cargar no las repite.

/// Una pantalla por abrir: solo uno de los tres campos trae algo.
public sealed record HallazgoDto(HallazgoAvisoDto? Popup = null, GnnBroadcastDto? Gnn = null, MpResearchCompletedDto? Research = null);

/// Kind: guardian, portal (StageGuardianView) u orion (consejo del asesor en la primera visita).
public sealed record HallazgoAvisoDto(string Kind, string Title, string Text, string? TechName = null);

public sealed partial class GameSession
{
    private const string OrionPremio = "technode_orion_reward", GuardianVisto = "gnn_event_monster_activity_discovery_orion_guardian_";

    private sealed record TecnologiaNueva(TreeNode Nodo, List<string> Apps, string? Capturada)
    {
        public ResearchComponent.NewTechOrigin? Origen { get; set; }
    }

    private Universe? _hallUniverso;
    private HashSet<TreeNode> _tecnologiasVistas = new();
    private HashSet<string> _appsVistas = new();
    /// Entregadas y todavía sin pantalla: su origen se sabe por el mensaje que llega después.
    private readonly List<TecnologiaNueva> _tecnologiasNuevas = new();
    private readonly List<(HallazgoAvisoDto? Popup, GnnBroadcastDto? Gnn, int Aviso)> _hallazgos = new();
    /// Avisos de investigación creados aquí: no son «la investigación terminada» del turno.
    private readonly HashSet<int> _hallAvisos = new();
    private bool _hallConsejoOrion, _hallPeleaGuardian;

    /// load_save y new_game: lo que la partida ya traía no es nuevo.
    private void HallAlInstalar(Universe u)
    {
        var civ = u.GetLocalPlayerCivilization();
        _hallUniverso = u;
        _tecnologiasVistas = civ?.research.RecentlyUnlockedTechs.ToHashSet() ?? new();
        _appsVistas = civ is MajorCivilization mia ? NovApps(mia) : new();
        _tecnologiasNuevas.Clear();
        _hallazgos.Clear();
        _hallAvisos.Clear();
        _hallConsejoOrion = _hallPeleaGuardian = false;
        _hallForzar = (Environment.GetEnvironmentVariable("MOO_FORZAR_HALLAZGO") ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries).ToHashSet();
    }

    private bool HallEsPropio(Notification n) => _hallAvisos.Contains(n.id);

    /// Cada mensaje del motor (lo llama NovRegistrar, antes de que cambie _ataquePropio).
    private void HallRegistrar(Universe u, MajorCivilization civ, Message msg)
    {
        if (!ReferenceEquals(_hallUniverso, u)) return;
        HallRevisar(civ);
        void Origen(ResearchComponent.NewTechOrigin origen, Func<TecnologiaNueva, bool> cual)
        {
            if (_tecnologiasNuevas.LastOrDefault(t => t.Origen == null && cual(t)) is { } t) t.Origen = origen;
        }
        switch (msg)
        {
            case MessageNotificationReceived { notification: NotificationEspionageReport r } when civ.notifications.Contains(r):
                Origen(ResearchComponent.NewTechOrigin.STOLEN, t => t.Apps.Contains(r.techAppKey));
                break;
            case MessageNotificationReceived { notification: NotificationScripted s } when civ.notifications.Contains(s)
                && s.GetNotificationType()?.key == "notification_trade_tech" && s.GetUserKeys() is List<string> claves:
                foreach (string clave in claves) Origen(ResearchComponent.NewTechOrigin.DIPLOMACY, t => t.Apps.Contains(clave));
                break;
            case MessageOnAnomalyVisited v when u.GetObject(v.fleetID) is Fleet f && f.owner.ID == civ.ID
                && u.GetObject(v.anomalyID) is Anomaly { anomalyType: Anomaly.AnomalyTypeEnum.TECH }:
                Origen(ResearchComponent.NewTechOrigin.ANOMALY, _ => true);
                break;
            // MajorCivilization.OnStarExplored: el consejo sale una sola vez, aunque otra raza haya llegado antes a Orion
            case MessageDelayedShowTutorial { tutorial.key: "advice_orion" } d when d.civID == civ.ID:
            case MessageShowTutorial { tutorial.key: "advice_orion" } i when i.civID == civ.ID:
                _hallConsejoOrion = true;
                break;
            case MessageOnCombat { isPreCombat: false } c when (c.attacker.civilizationID == civ.ID && u.GetObject(c.defender.civilizationID) is OrionCivilization)
                || (c.defender.civilizationID == civ.ID && u.GetObject(c.attacker.civilizationID) is OrionCivilization):
                _hallPeleaGuardian = true;
                break;
        }
    }

    /// Anota las tecnologías entregadas desde la última vez, con las aplicaciones que de verdad sumaron.
    private void HallRevisar(MajorCivilization civ)
    {
        var nodos = civ.research.RecentlyUnlockedTechs.Where(_tecnologiasVistas.Add).ToList();
        if (nodos.Count == 0 && civ.research.knownApplications.Count == _appsVistas.Count) return;
        foreach (var t in nodos)
        {
            // Las de la investigación propia traen su avance; las gratis de la raza llegan al completar otra y el juego no las anuncia
            if (t.progress > 0 || t.technology.isFutureTech || civ.race.GetAllRacialPerks().Any(p => p.Key.isTechFreePerk
                && civ.GetRacialPerkValue(p.Key.key) as string == t.technology.key)) continue;
            var apps = t.technology.GetUnlocks(civ, t.branch, includeBaseUnlocks: true).Where(a => a != null && civ.research.knownApplications.Contains(a)
                && !_appsVistas.Contains(a.key)).Select(a => a.key).Distinct().ToList();
            if (apps.Count > 0 || t.technology.key == OrionPremio) _tecnologiasNuevas.Add(new TecnologiaNueva(t, apps, _ataquePropio?.Lugar));
        }
        _appsVistas = NovApps(civ);
    }

    /// Pasa a la cola lo nuevo: al cerrar el turno (NovCerrarTurno, después de que OnPreTurn borre los avisos) o al armar el
    /// mapa después de una orden. A mitad de turno espera.
    private void HallCerrar(Universe u, MajorCivilization civ)
    {
        if (!ReferenceEquals(_hallUniverso, u) || (_antesDelTurno is { } a && ReferenceEquals(a.U, u) && !_sucesosCerrados)) return;
        if (_hallForzar.Count > 0) HallForzarOrden(u, civ);
        HallRevisar(civ);
        var noticias = new List<GnnNewsItemDto>();
        void Noticia(string clave, string tipo, GNNEvent.GNNEventContext ctx, Civilization? quien)
        {
            if (BuildGnnNewsItem(u, clave, tipo, ctx, noticias.Count, quien) is not { } n) return;
            // La noticia genérica de monstruo trae un calamar: con el Guardián va la imagen de Orion
            if (clave.StartsWith("gnn_event_monster")) n = n with { ImageLabel = "orion", ImageSwfId = GnnImageSwfIds["orion"] };
            noticias.Add(n);
        }
        GNNEvent.GNNEventContext Guardian()
        {
            var ctx = new GNNEvent.GNNEventContext(civ.race);
            ctx.SetSpaceMosterNameKey("ORION_GUARDIAN");
            return ctx;
        }

        if (_hallConsejoOrion)
        {
            string raza = ResolveVoiceAssetFolder(civ.race).ToUpperInvariant(), clave = $"ADVICE_{raza}_ORION_DESCRIPTION", texto = LocalizeOrRaw(clave);
            // Las razas de mods no traen el consejo
            _hallazgos.Add((new HallazgoAvisoDto("orion", "Orion", texto != clave ? texto
                : "Orion has been located. Something there is worth a visit."), null, 0));
            _hallConsejoOrion = false;
        }
        foreach (var (clave, quien) in GnnHitos(u)) Noticia(clave, "random", new GNNEvent.GNNEventContext(quien.race), quien);
        // El original no cuenta los combates con el Guardián. Se usan las noticias de monstruo, que ya traen su nombre: avistado la
        // primera vez que se pelea con él y sobrevive, destruido si el jugador lo vence (el motor trae ese texto y nunca lo lanza)
        if (_hallPeleaGuardian && u.gnn != null && u.GetOrionCivilization()?.IsGuardianKilled() == false
            && !u.gnn.triggeredEventsOnce.Contains(GuardianVisto + civ.ID))
        {
            u.gnn.triggeredEventsOnce.Add(GuardianVisto + civ.ID);
            _gnnBase?.UnaVez.Add(GuardianVisto + civ.ID);
            Noticia("gnn_event_monster_activity_discovery", "Short 1", Guardian(), civ);
        }
        _hallPeleaGuardian = false;

        var avisos = new List<int>();
        foreach (var t in _tecnologiasNuevas)
        {
            string clave = t.Nodo.technology.key;
            var origen = clave == OrionPremio ? ResearchComponent.NewTechOrigin.ORION
                : clave == AntaranCivilization.PORTAL_TECHNOLOGY && t.Origen == null ? ResearchComponent.NewTechOrigin.NORMAL
                : t.Origen ?? (t.Capturada != null ? ResearchComponent.NewTechOrigin.SALVAGE : ResearchComponent.NewTechOrigin.ANOMALY);
            // Sin contexto: AppendNotification descarta otro aviso de la misma clase con el mismo
            var n = new NotificationResearchCompleted(civ, clave, t.Nodo.branch, t.Apps, origen) { context = new ID<ObjectBase>() };
            // Lo que el juego no describe va en el título del aviso, que se guarda con la partida (lo lee MpResearchCompleted)
            if (origen == ResearchComponent.NewTechOrigin.SALVAGE) n.title = $"Your troops seized this technology when they captured {t.Capturada}.";
            else if (origen == ResearchComponent.NewTechOrigin.ANOMALY && t.Origen == null) n.title = "Your new leader brought this technology to the empire.";
            avisos.Add(civ.AppendNotification(n));
            if (origen == ResearchComponent.NewTechOrigin.ORION)
            {
                _hallazgos.Add((HallAviso("guardian", "ORION_GUARDIAN_DEFEATED", t.Nodo), null, 0));
                Noticia("gnn_event_monster_activity_destroyed", "Short 1", Guardian(), civ);
            }
            else if (origen == ResearchComponent.NewTechOrigin.NORMAL) _hallazgos.Add((HallAviso("portal", "ANTARAN_PORTAL_RESEARCHED", t.Nodo), null, 0));
        }
        if (noticias.Count > 0) _hallazgos.Add((null, new GnnBroadcastDto(u.turn, u.CurrentYear, noticias, null, PickGnnTickerJokes(u, 4), Milestone: true), 0));
        foreach (int id in avisos) _hallazgos.Add((null, null, id));
        _hallAvisos.UnionWith(avisos);
        _tecnologiasNuevas.Clear();
    }

    /// StageGuardianView: el mismo cuadro para el Guardián vencido y para las ruinas que enseñan el portal.
    private static HallazgoAvisoDto HallAviso(string kind, string clave, TreeNode nodo) =>
        new(kind, LocalizeOrRaw(clave + "_TITLE"), LocalizeOrRaw(clave + "_DESCRIPTION"), LocalizeOrRaw(nodo.technology.Name));

    private partial bool TryDispatchHallazgos(string method, JsonElement? p, out object? result)
    {
        result = null;
        if (method != "discoveries_pending") return false;
        result = _hallazgos.Select(h => new HallazgoDto(h.Popup, h.Gnn, h.Aviso > 0 ? MpResearchCompleted(h.Aviso) : null))
            .Where(h => h.Popup != null || h.Gnn != null || h.Research != null).ToList();
        _hallazgos.Clear();
        return true;
    }

    /// Solo pruebas (MOO_FORZAR_HALLAZGO, lista con comas). Al cargar: «orion» lleva la mayor flota del jugador a Orion o, con «visita», al punto de salto vecino (con «debil»,
    /// el Guardián queda casi destruido), «colonia» coloniza Orion, «conquista» asegura que toda colonia tomada entregue una. En el primer fin de turno:
    /// «robo», «trato», «anomalia», «lider» y «portal» llaman al método del motor que la entrega; «cesion» y «perdida» cambian una colonia de dueño.
    private void HallForzarOrden(Universe u, MajorCivilization civ)
    {
        if (_hallForzar.Remove("conquista"))
        {
            (Settlement.INVADE_TECH_CHANCE_BASE, Settlement.INVADE_TECH_CHANCE_MAXIMUM) = (1f, 1f);
            // Los rivales más atrasados pueden no tener nada que entregar: aprenden todo lo que sabe el más avanzado
            var mejor = u.LiveMajorCivs.Where(c => c.ID != civ.ID).MaxBy(c => c.research.knownApplications.Count)!;
            foreach (var c in u.LiveMajorCivs.Where(c => c.ID != civ.ID)) c.research.completedBranches = mejor.research.completedBranches;
        }
        var orion = u.Stars.First(s => s.isOrionStar).GetPlanets().First();
        if (_hallForzar.Remove("debil"))
            foreach (var nave in u.GetOrionCivilization().fleets.SelectMany(f => f.Ships))
            {
                nave.hullIntegrity = 0.01f;
                nave.blueprint.weapons.Clear();
                nave.blueprint.specials.Clear();
            }
        if (_hallForzar.Remove("colonia")) typeof(Planet).GetMethod("DoColonize", BindingFlags.Instance | BindingFlags.NonPublic)!.Invoke(orion, new object?[] { civ, null, null });
        bool vecina = _hallForzar.Remove("visita");
        if (_hallForzar.Remove("orion") | vecina)
        {
            NavigationNode destino = vecina ? orion.homeStar.GetWarpgates().First().connections.First() : orion;
            var flota = civ.fleets.Where(f => !f.IsDeleted() && f.orbiting != null).MaxBy(f => f.Ships.Count(s => s.blueprint.CanAttack()))!;
            flota.Teleport(destino, flota.orbiting);
            Console.Error.WriteLine($"[hallazgos] flota {flota.ID} ({flota.Ships.Count} naves) en {flota.orbiting.Name}");
        }
    }
    private HashSet<string> _hallForzar = new();

    private void HallForzarTurno(Universe u, MajorCivilization civ)
    {
        if (_hallForzar.Count == 0) return;
        HallForzarOrden(u, civ);
        var rival = u.LiveMajorCivs.Where(c => c.ID != civ.ID && c.HasRelationshipWith(civ)).OrderByDescending(c => c.colonies.Count).First();
        var apps = civ.GetRelationshipWith(rival).GetInverseRelationship().GetOwnerTechnologyApplicationToShare();
        Console.Error.WriteLine($"[hallazgos] MOO_FORZAR_HALLAZGO={string.Join(",", _hallForzar)}: {rival.Name}, {apps.Length} aplicaciones");
        if (_hallForzar.Contains("cesion")) rival.colonies.First(c => c != rival.CapitalColony).ChangeOwner(civ, Settlement.LostReason.Gifted, null);
        if (_hallForzar.Contains("perdida")) civ.colonies.First(c => c != civ.CapitalColony).ChangeOwner(rival, Settlement.LostReason.Gifted, null);
        if (_hallForzar.Contains("robo"))
            civ.OnMissionSucceded(new Mission(rival, new SpyAgent(civ, 0)) { MissionType = SerializedData<MissionType>.Get("steal") });
        if (_hallForzar.Contains("trato"))
        {
            new TechAppTrade(apps[0]) { fromID = rival.ID, toID = civ.ID }.ApplyImmediateEffect(rival, civ);
            var n = new NotificationScripted(SerializedData<NotificationType>.Get("notification_trade_tech"), null, new[] { apps[0].GetName() });
            n.SetUserKeys(new List<string> { apps[0].key });
            civ.AppendNotification(n);
        }
        if (_hallForzar.Contains("anomalia"))
        {
            var anomalia = u.Anomalies.First(a => !a.consumed);
            anomalia.anomalyType = Anomaly.AnomalyTypeEnum.TECH;
            anomalia.ConsumeReward(civ, civ.fleets[0]);
        }
        if (_hallForzar.Contains("lider")) typeof(Civilization).GetMethod("GiftApplicationFromLeader", BindingFlags.Instance | BindingFlags.NonPublic)!.Invoke(civ, null);
        if (_hallForzar.Contains("portal")) civ.Reward(RaceType.RewardTypeEnum.TECH, 1, -1, AntaranCivilization.PORTAL_TECHNOLOGY);
        _hallForzar.Clear();
    }
}
