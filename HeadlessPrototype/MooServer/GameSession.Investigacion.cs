using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Research;

namespace MooServer;

// Plan de investigación: lista ordenada de objetivos (clic = investigar ahora, Shift+clic = agregar al plan).
//
// Reglas del motor (ResearchComponent, ActionResearch):
// - Guarda la tecnología en curso (activeResearch) y un solo objetivo (futureResearch, va en el save). Al terminar la actual toma la
//   primera de availableTechnologies que esté en GetRequiredTechnologies(futureResearch). Termina a lo más una por turno.
// - El avance queda en el nodo de cada tecnología (TreeNode.progress): cambiar de investigación no lo pierde. Lo que sobra al
//   terminar una pasa a la siguiente (stockPoints).
// - Una tecnología con ramas la completa entera una raza creativa; otra elige una al terminarla, y una no creativa recibe una al azar.
//   Mientras falte elegir sigue siendo la actual, con el avance completo.
// - Una tecnología futura (isFutureTech) acumula puntos para siempre: nunca termina, y lo que venga detrás no empieza.
//
// El plan solo hace los cambios que el jugador haría con clics: el objetivo del motor es siempre el primero del plan que no sea la
// tecnología en curso, así el save sigue siendo válido para el juego original. La lista completa va en <save>.moomac.json
// (GameSession.Cola.cs). InvNormalizar deja siempre esa forma: se llama al abrir y cerrar el turno, al guardar y en cada consulta.
public sealed record F3PlanStep(string Key, int Turns, int DoneIn);

/// Un objetivo con los pasos que le tocan, en el orden en que se investigarán. Turns/DoneIn = 0: el motor no llega a terminarlo.
public sealed record F3PlanGoal(string Key, List<F3PlanStep> Steps);

public sealed partial class GameSession
{
    private readonly List<string> _invObjetivos = new();
    private Universe? _invUniverse;     // al cambiar de partida la lista se vacía

    /// Textos de las aplicaciones: el motor revisa los diseños de naves para cada uno (casi 1 s en total). Las órdenes sobre el plan no
    /// los cambian, así que reutilizan los de la última consulta (research_get_overview los rehace).
    private readonly Dictionary<string, F3TechApp> _invApps = new();

    private F3TechApp InvApp(TechApplication app, Civilization civ)
    {
        if (!_invApps.TryGetValue(app.key, out var dto)) _invApps[app.key] = dto = F3BuildTechApp(app, civ);
        return dto;
    }

    private partial bool TryDispatchInvestigacion(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "research_queue_path":
                result = InvQueuePath(Program.GetString(p, "technologyKey") ?? throw new ArgumentException("technologyKey required"));
                return true;
            case "research_plan_move":
                result = InvMover(Program.GetString(p, "technologyKey") ?? throw new ArgumentException("technologyKey required"),
                    Program.GetRequiredInt(p, "to"));
                return true;
            case "research_clear_queue":
                result = InvClearQueue(Program.GetString(p, "technologyKey"));
                return true;
            default:
                result = null;
                return false;
        }
    }

    // MARK: - Lista de objetivos

    private List<Technology> InvObjetivosVivos(ResearchComponent rc)
    {
        var res = new List<Technology>();
        foreach (var k in _invObjetivos)
            if (SerializedData<Technology>.Get(k) is { } t && !rc.completedResearch.Contains(t) && !res.Contains(t))
                res.Add(t);
        return res;
    }

    /// Objetivo que corresponde al motor: el primero del plan que no sea la tecnología en curso.
    private static Technology? InvObjetivoMotor(ResearchComponent rc, List<Technology> plan) => plan.FirstOrDefault(t => t != rc.CurrentResearch);

    /// Forma canónica: sin completadas ni objetivos que ya son paso de uno anterior, y la tecnología en curso siempre es un paso del
    /// primer objetivo (o el primer objetivo). Si alguien cambió el objetivo por fuera (save sin su archivo auxiliar) la lista se
    /// rehace desde el objetivo del motor.
    private void InvNormalizar()
    {
        var u = _universe;
        if (u == null) return;
        if (!ReferenceEquals(_invUniverse, u)) { InvLimpiarObjetivos(); }
        MajorCivilization civ;
        try { civ = RequireLocalCiv(); } catch { return; }
        var rc = civ.research;
        var plan = InvObjetivosVivos(rc);
        var motor = rc.futureResearch;
        var pendiente = motor != null && !rc.completedResearch.Contains(motor) && motor != rc.CurrentResearch ? motor : null;
        bool ok = motor == InvObjetivoMotor(rc, plan) || motor == plan.FirstOrDefault()
            || (motor != null && pendiente == null && _invObjetivos.Contains(motor.key));
        if (!ok) plan = pendiente != null ? new List<Technology> { pendiente } : new List<Technology>();
        InvFijar(rc, plan);
    }

    /// Guarda el plan en su forma canónica y le pasa su objetivo al motor. Sin tecnología en curso elige la primera, como el motor.
    private void InvFijar(ResearchComponent rc, List<Technology> plan)
    {
        var done = new HashSet<Technology>(rc.completedResearch);
        var res = new List<Technology>();
        void Agregar(Technology t)
        {
            if (!done.Contains(t) && !res.Any(o => o == t || InvPendientes(rc, o, done).Contains(t))) res.Add(t);
        }
        if (rc.CurrentResearch == null && plan.Count > 0 && InvPrimera(rc, plan[0]) is { } primera) rc.CurrentResearch = primera;
        if (rc.CurrentResearch is { } cur && (plan.Count == 0 || !InvRequeridas(plan[0], done).Contains(cur))) Agregar(cur);
        plan.ForEach(Agregar);
        _invObjetivos.Clear();
        _invObjetivos.AddRange(res.Select(t => t.key));
        rc.futureResearch = InvObjetivoMotor(rc, res);
    }

    /// La que el motor toma para llegar a un objetivo: la primera disponible entre sus requisitos.
    private static Technology? InvPrimera(ResearchComponent rc, Technology objetivo)
    {
        var req = InvRequeridas(objetivo, new HashSet<Technology>(rc.completedResearch));
        return rc.availableTechnologies.Select(n => n.technology).FirstOrDefault(req.Contains);
    }

    /// save_game: objetivos para el .moomac.json (null si basta el objetivo único del motor).
    private List<string>? InvObjetivosParaGuardar()
    {
        InvNormalizar();
        return _invObjetivos.Count > 1 ? _invObjetivos.ToList() : null;
    }

    private void InvLimpiarObjetivos()
    {
        _invObjetivos.Clear();
        _invApps.Clear();
        _invUniverse = _universe;
    }

    /// load_save: restaura la lista del .moomac.json; InvNormalizar descarta lo que no cuadre con el save cargado.
    private void InvCargarObjetivos(List<string>? objetivos)
    {
        InvLimpiarObjetivos();
        if (objetivos != null) _invObjetivos.AddRange(objetivos);
        InvNormalizar();
    }

    // MARK: - RPC

    private Technology InvTecnologia(ResearchComponent rc, string techKey)
    {
        var tech = SerializedData<Technology>.Get(techKey);
        if (tech == null || tech.isHiddenTech || tech.isTechTreeRoot) throw new ArgumentException($"Unknown technology: {techKey}");
        if (rc.completedResearch.Contains(tech)) throw new InvalidOperationException("That technology is already researched.");
        return tech;
    }

    /// Orden del jugador (ActionResearch, el clic del juego): investiga esa tecnología o, si le faltan requisitos, el primero de ellos.
    private void InvElegir(Technology tech)
    {
        var action = new ActionResearch(tech, -1, RequireLocalCiv().ID, forced: false) { senderPlayerID = _localPlayerId };
        RequireServer().RunAndBroadcast(action);
        DrainNetworkPackets();
    }

    /// Clic: la investiga ahora (antes, los requisitos que le falten) y el resto del plan queda detrás.
    private F3ResearchOverview InvInvestigar(string techKey)
    {
        var rc = RequireLocalCiv().research;
        var tech = InvTecnologia(rc, techKey);
        InvNormalizar();
        var plan = InvObjetivosVivos(rc);
        plan.Remove(tech);
        plan.Insert(0, tech);
        if (!InvEnCurso(rc, tech)) InvElegir(tech);
        InvFijar(rc, plan);
        return F3GetResearchOverview();
    }

    /// La tecnología en curso ya es la que toca para ese objetivo (él mismo, o un paso suyo si todavía no está disponible).
    private static bool InvEnCurso(ResearchComponent rc, Technology objetivo) => rc.CurrentResearch is { } cur
        && (cur == objetivo || (rc.FindTreeNode(objetivo) == null && InvRequeridas(objetivo, new HashSet<Technology>(rc.completedResearch)).Contains(cur)));

    /// Shift+clic: la investigación actual sigue y esta va al final del plan (antes de una tecnología futura, que nunca termina).
    private F3ResearchOverview InvQueuePath(string techKey)
    {
        var rc = RequireLocalCiv().research;
        var tech = InvTecnologia(rc, techKey);
        InvNormalizar();
        var plan = InvObjetivosVivos(rc);
        if (!plan.Contains(tech)) InvReordenar(rc, plan, tech, plan.Count);
        return F3GetResearchOverview();
    }

    /// Cambia el orden del plan. Vale un objetivo o un paso suyo: el paso queda como objetivo propio en ese lugar.
    private F3ResearchOverview InvMover(string techKey, int to)
    {
        var rc = RequireLocalCiv().research;
        var tech = InvTecnologia(rc, techKey);
        InvNormalizar();
        var plan = InvObjetivosVivos(rc);
        var done = new HashSet<Technology>(rc.completedResearch);
        if (!plan.Any(o => InvPendientes(rc, o, done).Contains(tech))) throw new InvalidOperationException("That technology isn't in the plan.");
        plan.Remove(tech);
        InvReordenar(rc, plan, tech, to);
        return F3GetResearchOverview();
    }

    private void InvReordenar(ResearchComponent rc, List<Technology> plan, Technology tech, int to)
    {
        plan.Insert(Math.Clamp(to, 0, plan.Count), tech);
        // Solo la que ya está en curso puede quedar delante de otras: detrás de una futura nada empieza
        var futuras = plan.Where(t => t.isFutureTech && t != rc.CurrentResearch).ToList();
        plan.RemoveAll(futuras.Contains);
        plan.AddRange(futuras);
        InvAplicar(rc, plan);
    }

    /// Fija el plan y, si la tecnología en curso ya no es del primer objetivo, pasa a la que corresponde.
    private void InvAplicar(ResearchComponent rc, List<Technology> plan)
    {
        if (plan.Count > 0 && (rc.CurrentResearch is not { } cur || !InvRequeridas(plan[0], new HashSet<Technology>(rc.completedResearch)).Contains(cur)))
            InvElegir(InvPrimera(rc, plan[0]) ?? plan[0]);
        InvFijar(rc, plan);
    }

    /// Sin clave deja solo la investigación en curso. Con clave quita esa tecnología y los objetivos que la necesitan (el motor no puede
    /// cumplir un objetivo sin sus requisitos). Quitar la actual pasa a la siguiente del plan; si no queda otra, sigue.
    private F3ResearchOverview InvClearQueue(string? techKey)
    {
        var rc = RequireLocalCiv().research;
        InvNormalizar();
        if (string.IsNullOrEmpty(techKey)) InvFijar(rc, new List<Technology>());
        else
        {
            var plan = InvObjetivosVivos(rc);
            var quitar = InvObjetivosQueSeVan(rc, plan, techKey);
            if (quitar.Count > 0) InvAplicar(rc, plan.Where(t => !quitar.Contains(t.key)).ToList());
        }
        return F3GetResearchOverview();
    }

    /// Objetivos que desaparecen al quitar techKey: él mismo si es objetivo y los que lo tienen entre sus prerrequisitos pendientes.
    private static List<string> InvObjetivosQueSeVan(ResearchComponent rc, List<Technology> targets, string techKey)
    {
        var done = new HashSet<Technology>(rc.completedResearch);
        return targets.Where(t => InvPendientes(rc, t, done).Any(r => r.key == techKey)).Select(t => t.key).ToList();
    }

    // MARK: - Vista para el overview

    /// Orden de la cola (la actual primero), cuántas posiciones iniciales están garantizadas, los objetivos con sus pasos y,
    /// por cada tecnología quitable, los objetivos que se irían con ella.
    private (List<string> QueueKeys, int Exact, List<string> TargetKeys, Dictionary<string, List<string>> RemovalImpact, List<F3PlanGoal> Plan)
        InvVistaCola(ResearchComponent rc, float puntos)
    {
        InvNormalizar();
        var targets = InvObjetivosVivos(rc);
        var done = new HashSet<Technology>(rc.completedResearch);
        var pasos = InvSimular(rc, targets, out bool exacta);
        var keys = pasos.Select(p => p.Tech.key).ToList();
        int exact = exacta ? keys.Count : (rc.CurrentResearch != null ? 1 : 0);
        var turnos = InvTurnos(rc, pasos.Select(p => p.Tech), puntos);
        var plan = targets.Select(t => new F3PlanGoal(t.key, new List<F3PlanStep>())).ToList();
        for (int i = 0; i < pasos.Count; i++)
            plan.First(g => g.Key == pasos[i].Goal.key).Steps.Add(new F3PlanStep(keys[i], i < exact ? turnos[i].Turns : 0, i < exact ? turnos[i].DoneIn : 0));
        // Detrás de una tecnología futura el motor no llega: van al final, sin número ni turnos
        // (un objetivo al que sí llega ya no necesita nada más: ver InvPendientes)
        foreach (var (t, g) in targets.Zip(plan).Where(p => !keys.Contains(p.First.key)).ToList())
            foreach (var r in InvRequeridas(t, done).Where(r => !keys.Contains(r.key)).OrderBy(r => r.x).ThenBy(r => r.y))
            {
                keys.Add(r.key);
                g.Steps.Add(new F3PlanStep(r.key, 0, 0));
            }
        var impact = new Dictionary<string, List<string>>();
        foreach (var k in keys)
        {
            var se = InvObjetivosQueSeVan(rc, targets, k);
            if (k == rc.CurrentResearch?.key && se.Count == targets.Count) continue;   // sin otra detrás, la actual sigue
            if (se.Count > 0) impact[k] = se;
        }
        return (keys, exact, targets.Select(t => t.key).ToList(), impact, plan);
    }

    /// Turnos de una secuencia con la cuenta del motor (GetTechResearchETA): el avance y los puntos sobrantes cuentan, y cada
    /// tecnología ocupa al menos un turno. DoneIn = turnos desde ahora.
    private static List<(int Turns, int DoneIn)> InvTurnos(ResearchComponent rc, IEnumerable<Technology> orden, float puntos)
    {
        var res = new List<(int, int)>();
        float sobrante = rc.stockPoints;
        int total = 0;
        foreach (var t in orden)
        {
            if (t.isFutureTech || puntos <= 0f) { res.Add((0, 0)); continue; }
            float falta = t.GetCost(rc.owner.universe) - (rc.FindTreeNode(t)?.progress ?? 0f);
            int turnos = Math.Max(1, (int)Math.Ceiling((falta - sobrante) / puntos));
            sobrante += turnos * puntos - falta;
            total += turnos;
            res.Add((turnos, total));
        }
        return res;
    }

    /// Pasos y turnos para llegar a una tecnología desde ahora, si se investigara ya.
    private static (int Steps, int Turns) InvCamino(ResearchComponent rc, Technology t, HashSet<Technology> done, float puntos)
    {
        var camino = rc.FindTreeNode(t) != null ? new List<Technology> { t } : InvRequeridas(t, done).OrderBy(r => r.x).ThenBy(r => r.y).ToList();
        return (camino.Count, InvTurnos(rc, camino, puntos).Max(x => x.DoneIn));
    }

    /// Qué recibe la raza de una tecnología con ramas (ResearchComponent.Process).
    private static string InvReglaRamas(Civilization civ) =>
        civ.GetRacialPerkValue("perk_tech_discover_all") is true ? "all" : civ.GetRacialPerkValue("perk_tech_discover_random") is true ? "random" : "one";

    // MARK: - Simulación del orden del motor

    /// Réplica de ResearchComponent.IsAvailable sobre copias de las listas.
    private static bool InvDisponible(Technology t, HashSet<Technology> done, List<Technology> avail)
    {
        if (t.isHiddenTech || done.Contains(t) || avail.Contains(t)) return false;
        var pendientes = new Queue<Technology>(t.requires.Where(r => r != null));
        var vistos = new HashSet<Technology>();
        while (pendientes.Count > 0)
        {
            var r = pendientes.Dequeue();
            if (!vistos.Add(r)) continue;
            if (!done.Contains(r)) return false;
            foreach (var rr in r.requires) if (rr != null) pendientes.Enqueue(rr);
        }
        return true;
    }

    /// Réplica de ResearchComponent.AddNewAvailableTechnologies: los hijos habilitados van al final, en el orden de GetChildren.
    private static void InvAgregarHijos(Technology t, HashSet<Technology> done, List<Technology> avail)
    {
        foreach (var child in t.GetChildren())
        {
            if (InvDisponible(child, done, avail)) avail.Add(child);
            else if (done.Contains(child)) InvAgregarHijos(child, done, avail);
        }
    }

    /// Réplica de GetRequiredTechnologies como conjunto: el objetivo y sus ancestros no completados (visita cada ancestro una vez).
    private static HashSet<Technology> InvRequeridas(Technology target, HashSet<Technology> done)
    {
        var res = new HashSet<Technology> { target };
        var vistos = new HashSet<Technology>();
        var pendientes = new Stack<Technology>(target.requires);
        while (pendientes.TryPop(out var r))
        {
            if (r == null || !vistos.Add(r)) continue;
            if (!done.Contains(r)) res.Add(r);
            foreach (var rr in r.requires) pendientes.Push(rr);
        }
        return res;
    }

    /// Lo que un objetivo arrastra consigo. La que ya está en curso no espera nada más, aunque un save antiguo tenga un ancestro sin
    /// investigar (EnlazarExtraccionAvanzada agrega un requisito que antes no existía).
    private static HashSet<Technology> InvPendientes(ResearchComponent rc, Technology objetivo, HashSet<Technology> done) =>
        objetivo == rc.CurrentResearch ? new HashSet<Technology> { objetivo } : InvRequeridas(objetivo, done);

    /// Orden en que el motor investigará: la actual y luego, cada vez que una termina, la primera de availableTechnologies
    /// que esté entre los prerrequisitos del primer objetivo pendiente. Simula sobre copias: retira cada nodo terminado,
    /// aprende las tecnologías gratis de la raza y agrega al final los hijos que quedan habilitados.
    /// Exacto salvo que el jugador reciba tecnologías por otra vía (anomalías, espionaje, tratados).
    /// Una tecnología futura nunca termina: la simulación se detiene en ella.
    private List<(Technology Tech, Technology Goal)> InvSimular(ResearchComponent rc, List<Technology> targets, out bool exact)
    {
        var order = new List<(Technology Tech, Technology Goal)>();
        var done = new HashSet<Technology>(rc.completedResearch);
        var avail = rc.availableTechnologies.Select(n => n.technology).ToList();
        var tg = targets.ToList();
        var gratis = new List<Technology>();
        exact = true;
        try
        {
            var civ = RequireLocalCiv();
            foreach (var perk in civ.race.GetAllRacialPerks().Select(p => p.Key).Where(p => p.isTechFreePerk))
                if (civ.GetRacialPerkValue(perk.key) is string v && !string.IsNullOrEmpty(v) && SerializedData<Technology>.Get(v) is { } ft)
                    gratis.Add(ft);
        }
        catch { exact = false; }

        Technology? Elegir()
        {
            tg.RemoveAll(done.Contains);
            if (tg.Count == 0) return null;
            var req = InvRequeridas(tg[0], done);
            return avail.FirstOrDefault(req.Contains);
        }

        void Completar(Technology t)
        {
            // Process → LearnAvailablePerkTechs(t): las gratis cuyos prerrequisitos son t y lo ya hecho
            foreach (var f in gratis)
            {
                if (done.Contains(f) || !f.requires.All(r => r == null || done.Contains(r) || r == t)) continue;
                avail.Remove(f);
                done.Add(f);
                InvAgregarHijos(f, done, avail);
            }
            avail.Remove(t);
            done.Add(t);
            InvAgregarHijos(t, done, avail);
        }

        var next = rc.CurrentResearch ?? Elegir();
        for (int guard = 0; next != null && tg.Count > 0 && guard < 600; guard++)
        {
            order.Add((next, tg[0]));
            if (next.isFutureTech) break;
            Completar(next);
            next = Elegir();
        }
        return order;
    }
}
