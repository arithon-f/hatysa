using System.Reflection;
using Backend.Civilizations;
using Backend.Core;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Settlements;

namespace MooServer;

// Noticias de la GNN que el motor solo lanza en la copia del cliente (guardas !universe.IsServer) y que aquí se arman
// comparando con el cierre del turno anterior: rival cerca de la victoria económica, ruinas y portales Antaran, Orion,
// monstruos y ataques Antaran. Se compara con el cierre y no con el inicio del turno porque una orden del jugador
// (explorar, empezar un laboratorio) también las provoca.
public sealed partial class GameSession
{
    private sealed record GnnBase(
        Universe U,
        HashSet<string> UnaVez,                       // u.gnn.triggeredEventsOnce
        HashSet<int> Economica,                       // civilizaciones sobre el umbral de la victoria económica
        Dictionary<int, int> Ruinas,                  // ruinas descubiertas por cada civilización
        HashSet<(int Civ, int Planeta)> Laboratorios, // laboratorios en ruinas, en obra o terminados
        HashSet<int> Orion,                           // civilizaciones que ya exploraron un planeta de Orion
        HashSet<(int, int)> Guerras,                  // también las que la IA declara durante el turno del jugador
        bool[] Hitos,                                 // GnnMetas ya alcanzadas por alguien
        Dictionary<int, int> Colonias);

    private static readonly int[] GnnMetas = { 3, 5, 8, 13 };   // colonias que anuncia gnn_event_growth (GNN.HasAchievementFor)

    private sealed record GnnHistoria(string Clave, string Tipo, GNNEvent.GNNEventContext Contexto, Civilization? Civ);

    private GnnBase? _gnnBase;
    private static readonly List<ActionAntaranAttackEventEnd> _gnnAtaques = new();

    private static readonly FieldInfo RuinasDescubiertas =
        typeof(MajorCivilization).GetField("antaranRelicDiscovered", BindingFlags.Instance | BindingFlags.NonPublic)!;

    /// load_save y new_game: nada de lo ocurrido antes es noticia.
    private void GnnAlInstalar(Universe u)
    {
        lock (_gnnAtaques) _gnnAtaques.Clear();
        _gnnBase = GnnTomarBase(u);
        HallAlInstalar(u);   // GameSession.Hallazgos.cs
    }

    /// Llamado por DrainNetworkPackets: el resultado de un ataque Antaran solo existe en su paquete.
    private static void GnnGuardar(List<Packet> paquetes)
    {
        lock (_gnnAtaques) _gnnAtaques.AddRange(paquetes.OfType<ActionAntaranAttackEventEnd>());
    }

    /// Llamado por OnUniverseMessage: quién peleó en un portal abierto a Antares.
    private void GnnRegistrar(Message msg)
    {
        if (msg is MessageOnCombat m && _universe?.GetObject(m.targetNavNode) is Star s && s.IsAntaranPortal())
            _gnnAsaltante = new[] { m.AttackerCivilization, m.DefenderCivilization }.FirstOrDefault(c => c is MajorCivilization) ?? _gnnAsaltante;
    }
    private Civilization? _gnnAsaltante;
    private bool _gnnHabiaFlux;   // al empezar el fin de turno

    private static GnnBase GnnTomarBase(Universe u)
    {
        var mayores = u.MajorCivilizations.ToList();
        return new GnnBase(u,
            new HashSet<string>(u.gnn?.triggeredEventsOnce ?? new()),
            mayores.Where(c => GnnSobreUmbral(u, c)).Select(c => c.ID).ToHashSet(),
            mayores.ToDictionary(c => c.ID, GnnRuinas),
            mayores.SelectMany(c => GnnLaboratorios(c).Select(d => (c.ID, d.Placement.ID))).ToHashSet(),
            mayores.Where(c => GnnExploroOrion(u, c)).Select(c => c.ID).ToHashSet(),
            SnapshotWarPairs(u),
            GnnMetas.Select(n => u.gnn?.HasAnyoneAchieved(n) ?? false).ToArray(),
            mayores.ToDictionary(c => c.ID, c => c.colonies.Count));
    }

    private static bool GnnSobreUmbral(Universe u, MajorCivilization c) =>
        u.interstellarStockExchanges.TryGetValue(c.ID, out var bolsa) && bolsa.economicVictoryAccomplishedTurn >= 0;

    private static int GnnRuinas(MajorCivilization c) => (RuinasDescubiertas.GetValue(c) as List<Planet>)?.Count ?? 0;

    private static IEnumerable<NodeDevelopment> GnnLaboratorios(MajorCivilization c) => c.developments.Where(d =>
        d.Placement is Planet p && p.IsAntaranRelic()
        && (d.HasStructure(AntaranCivilization.RELIC_RESEARCH_LAB)
            || d.structureInProgress?.Buildable?.GetIdentifierAsString() == AntaranCivilization.RELIC_RESEARCH_LAB));

    private static bool GnnExploroOrion(Universe u, MajorCivilization c) =>
        u.Stars.Where(s => s.isOrionStar).SelectMany(s => s.GetPlanets()).Any(p => p.WasExploredBy(c));

    /// Solo pruebas (MOO_FORZAR_GNN=economia,portal,flota_portal,orion,flux,independiente): en el primer fin de turno provoca esos hechos con los métodos del motor.
    private void GnnForzar(Universe u, MajorCivilization localCiv)
    {
        if (_gnnForzado || Environment.GetEnvironmentVariable("MOO_FORZAR_GNN") is not { Length: > 0 } lista) return;
        _gnnForzado = true;
        var rival = u.LiveMajorCivs.Where(c => c.ID != localCiv.ID).OrderByDescending(c => c.colonies.Count).First();
        var portal = SerializedData<ColonyStructureType>.Get(AntaranCivilization.ANTARAN_PORTAL_STRUCTURE_KEY);
        foreach (string que in lista.Split(','))
            switch (que)
            {
                case "economia":   // baja el umbral hasta donde ya está el rival que más se acerca
                    float cuota = u.LiveMajorCivs.Where(c => c.ID != localCiv.ID).Max(c => Math.Min(u.GetGEOPercentage(c), u.GetGSMSharesPercentage(c))) * 0.95f;
                    foreach (var f in typeof(InterstellarStockExchange).GetFields().Where(f => f.Name.StartsWith("MARKET_SHARE_TO_WIN_"))) f.SetValue(null, cuota);
                    u.isISEActive = true;
                    break;
                case "portal":
                    var colonia = rival.colonies.Last();
                    colonia.AddStructure(portal);
                    colonia.OnStructureConstructionFinished(portal);
                    break;
                case "flota_portal":
                    var salida = u.Stars.First(s => s.IsAntaranPortal());
                    var msg = new MessageOnCombat { targetNavNode = salida.ID };
                    msg.attacker.civilizationID = rival.ID;
                    msg.defender.civilizationID = u.GetAntaranCivilization().ID;
                    u.DispatchMessage(msg);
                    u.ProcessMessages();
                    u.GetAntaranCivilization().OnTacticalBattleWon(rival, salida);
                    break;
                case "orion":
                    var mundo = u.Stars.First(s => s.isOrionStar).GetPlanets().First(p => p.IsSuitableForColony() && !p.HasColony());
                    mundo.CreateColony(rival, 1);
                    rival.CheckGNNColoniesInPlanetsEvent(mundo.Colony);
                    break;
                case "independiente":
                    u.IndependentCivilizations.FirstOrDefault(c => c.IsAlive && c.HasMinorRelationshipWith(localCiv))?.Destroy(rival, Settlement.LostReason.CivilizationDestroyed);
                    break;
                case "flux":
                    u.allowRandomEvents = true;
                    u.activeRandomEvents.Add(SerializedData<Backend.RandomEvents.RandomEvent>.Get("randomevent_hyperspace_flux").Create(u, 0, 0, rival));
                    break;
            }
    }
    private bool _gnnForzado;

    /// Orion visitado y colonizado, una vez por galaxia: salen aparte y siempre a pantalla completa (GameSession.Hallazgos.cs),
    /// también en pleno turno. Quedan en la base para que el cierre no los repita.
    private List<(string Clave, Civilization Civ)> GnnHitos(Universe u)
    {
        var res = new List<(string, Civilization)>();
        if (_gnnBase is not { } antes || !ReferenceEquals(antes.U, u) || u.gnn == null) return res;
        void Hito(string clave, Func<Civilization?> quien)
        {
            if (!u.gnn.triggeredEventsOnce.Contains(clave) || !antes.UnaVez.Add(clave)) return;
            if (quien() is { } civ) res.Add((clave, civ));
        }
        Hito("gnn_event_orion_discovery", () => u.MajorCivilizations.FirstOrDefault(c => !antes.Orion.Contains(c.ID) && GnnExploroOrion(u, c)));
        Hito("gnn_event_orion_colonization", () => u.Stars.Where(s => s.isOrionStar).SelectMany(s => s.GetColonies())
            .Select(c => c.Owner).FirstOrDefault(o => o is MajorCivilization));
        return res;
    }

    /// Lo ocurrido desde el último cierre de turno. El motor las cuenta a todas las civilizaciones, salvo la de un monstruo.
    private List<GnnHistoria> GnnHistorias(Universe u, MajorCivilization localCiv)
    {
        var antes = _gnnBase is { } b && ReferenceEquals(b.U, u) ? b : GnnTomarBase(u);
        var ahora = GnnTomarBase(u);
        _gnnBase = ahora;
        var res = new List<GnnHistoria>();
        var mayores = u.MajorCivilizations.ToList();
        var azar = new Random(u.turn * 397);
        string AB(string tipo) => $"{tipo} {(azar.Next(2) == 0 ? "A" : "B")}";

        void Agregar(string clave, string tipo, Civilization? civ)
        {
            if (civ != null) res.Add(new GnnHistoria(clave, tipo, new GNNEvent.GNNEventContext(civ.race), civ));
            else Console.Error.WriteLine($"[MooServer] GNN: no se encontró la civilización de {clave}");
        }

        // InterstellarStockExchange.CheckEconomicVictoryAccomplishment; con esa victoria apagada nadie está por ganar
        if (u.isISEActive && u.IsVictoryConditionActive(Universe.VictoryType.Economic))
            foreach (var c in mayores.Where(c => c.IsAlive && ahora.Economica.Contains(c.ID) && !antes.Economica.Contains(c.ID)))
                Agregar(GNNEvent.GNN_EVENT_PATH_TO_ECONOMIC_VICTORY, "random", c);

        // Civilization.CheckGNNColoniesInPlanetsEvent
        for (int i = 0; i < GnnMetas.Length; i++)
            if (ahora.Hitos[i] && !antes.Hitos[i]
                && mayores.Where(c => ahora.Colonias[c.ID] >= GnnMetas[i]).OrderBy(c => antes.Colonias.GetValueOrDefault(c.ID) < GnnMetas[i] ? 0 : 1).FirstOrDefault() is { } primero)
            {
                var ctx = new GNNEvent.GNNEventContext(primero.race);
                ctx.SetNumberContext(GnnMetas[i].ToString());
                res.Add(new GnnHistoria(GNNEvent.GNN_EVENT_GROWTH, "random", ctx, primero));
            }

        // AntaranCivilization.OnActionAntaranAttackEnd
        List<ActionAntaranAttackEventEnd> ataques;
        lock (_gnnAtaques)
        {
            ataques = new List<ActionAntaranAttackEventEnd>(_gnnAtaques);
            _gnnAtaques.Clear();
        }
        foreach (var a in ataques)
        {
            bool gano = a.GetAntaranAttackResult() == ActionAntaranAttackEventEnd.AttackResult.SUCCESS;
            var civ = u.GetCivilizationByID(a.GetTargetCivilizationID());
            switch (a.GetAntaranAttackPreviousResult())
            {
                case ActionAntaranAttackEventEnd.AttackResult.NONE:
                    Agregar(gano ? "gnn_event_first_antaran_attack_victory" : "gnn_event_first_antaran_attack_defeat", "random", civ);
                    break;
                case ActionAntaranAttackEventEnd.AttackResult.SUCCESS:
                    Agregar("gnn_event_repeated_antaran_attack", AB(gano ? "Victory after Victory" : "Victory them Defeat"), civ);
                    break;
                default:
                    Agregar("gnn_event_repeated_antaran_attack", AB(gano ? "Defeat them Victory" : "Defeat after Defeat"), civ);
                    break;
            }
        }

        const string Ruina = "gnn_event_antaran_ruin_discovery_", Obra = "gnn_event_antaran_ruin_construction_",
            Monstruo = "gnn_event_monster_activity_discovery_";
        foreach (string clave in ahora.UnaVez.Except(antes.UnaVez))
        {
            if (clave.StartsWith(Ruina) && int.TryParse(clave[Ruina.Length..], out int num))
                Agregar("gnn_event_antaran_ruin_discovery", AB($"Ruin Discovery {num}"),
                    mayores.FirstOrDefault(c => antes.Ruinas.GetValueOrDefault(c.ID) < num && ahora.Ruinas[c.ID] >= num));
            else if (clave.StartsWith(Obra))
                Agregar("gnn_event_antaran_ruin_construction", AB($"Ruin Construction {clave[Obra.Length..]}"),
                    u.GetCivilizationByID(ahora.Laboratorios.Except(antes.Laboratorios).Select(l => l.Civ).FirstOrDefault(-1)));
            // El motor sortea también los textos de «otro portal más», pero esta noticia sale una sola vez: siempre es el primero
            else if (clave == "gnn_event_d_portal")
                Agregar(clave, AB("First Portal Built"),
                    mayores.FirstOrDefault(c => c.colonies.Any(col => col.HasStructure(AntaranCivilization.ANTARAN_PORTAL_STRUCTURE_KEY))));
            else if (clave == "gnn_event_d_portal_fleet_destroyed")
                Agregar("gnn_event_d_portal", AB("Fleet Defeated"), _gnnAsaltante);
            // MajorCivilization.DispatchSpaceMonsterActivityDiscoveryGNNEvent: la clave lleva el ID del jugador solo si le toca saberlo
            else if (clave.StartsWith(Monstruo) && clave.EndsWith("_" + localCiv.ID))
            {
                string casco = clave[Monstruo.Length..^(localCiv.ID.ToString().Length + 1)];
                string? nombre = new[] { "ORION_GUARDIAN", "MONSTER_AMOEBA", "MONSTER_SQUID", "MONSTER_EEL", "MONSTER_DRAGON", "MONSTER_LEVIATHAN", "MONSTER_IKAROA" }
                    .FirstOrDefault(m => m.Contains(casco, StringComparison.OrdinalIgnoreCase));
                var monstruos = u.Fleets.Where(f => !f.IsDeleted() && f.owner is MonsterCivilization && f.Ships.Any(s => s.blueprint.hull.key == "hull_" + casco)).ToList();
                var quien = mayores.OrderBy(c => c.ID == localCiv.ID ? 0 : 1)
                    .FirstOrDefault(c => (c.ID == localCiv.ID || c.HasRelationshipWith(localCiv)) && monstruos.Any(f => f.IsVisibleTo(c)));
                if (nombre == null) continue;
                var ctx = new GNNEvent.GNNEventContext(quien?.race);
                ctx.SetSpaceMosterNameKey(nombre);
                res.Add(new GnnHistoria("gnn_event_monster_activity_discovery", quien == null ? "Short 1" : "random", ctx, quien));   // «Short 1» no nombra a quien lo vio
            }
        }
        return res;
    }
}
