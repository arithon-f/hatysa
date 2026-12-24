using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Diplomacy;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Settlements;

namespace MooServer;

// Antaranos: lo que dice su líder y el aviso de sus ataques.
// - Audiencias (MessageAntaranEventFrontend → SWFAudience.StartAntaranAudience): solo habla, sin respuesta. AIAntaran las
//   envía como ActionAntaranAudience al lanzar un ataque (la primera vez INTRODUCTION, después THREAT_1..3) y al terminarlo
//   (VICTORY_1..3 o DEFEAT_1..3). PORTAL_BUILT y las dos de Antares el motor las despacha solo en el cliente: la del portal
//   se detecta aquí comparando las colonias del turno y las de Antares las pide el combate con AntEncolar.
// - El ataque en camino es una fila de Alerts (NovAmenazas) y un aviso guardado con la partida, una sola vez.
//
// Gancho de debug: MOO_FORCE_ANTARAN=<EventKey>[,<EventKey>…] agrega esas audiencias al primer fin de turno de cada partida.
public sealed partial class GameSession
{
    /// Al pulsar NEXT TURN: flotas antaranas ya avisadas y las colonias propias, con su nombre y si ya tenían portal.
    private (Universe U, HashSet<int> Flotas, Dictionary<int, (string Nombre, bool Portal)> Colonias)? _antAntes;
    private Universe? _antForzado;
    /// Se avisó de un ataque o de su final durante el turno en curso; y el turno ya cerrado en que el automático se detiene.
    private bool _antAvisado;
    private (Universe U, int Turno)? _antParada;

    private partial bool TryDispatchAntaranos(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            // Audiencias que dejó una orden del jugador (destruir la flota atacante, la batalla de Antares): se entregan una vez.
            // Las del fin de turno llegan en EndTurnResult.AiDiplomacy.
            case "antaran_audiences":
            {
                var u = RequireUniverse();
                if (!ReferenceEquals(_diploUniverse, u))
                {
                    _diploUniverse = u;
                    _diploCola.Clear();
                    _diploAvisos.RemoveAll(d => d.Kind != "antaran");
                    lock (_diploSueltos) _diploSueltos.RemoveAll(x => x is not (ActionAntaranAudience or ActionAntaranAttackEventEnd));
                }
                DiploIAProcesarSueltos(u, RequireLocalCiv());
                var lista = _diploAvisos.Where(d => d.Kind == "antaran").ToList();
                _diploAvisos.RemoveAll(d => d.Kind == "antaran");
                result = lista;
                return true;
            }
            default:
                result = null;
                return false;
        }
    }

    /// Deja una audiencia del líder antarano para el jugador: sale en el fin de turno en curso o en antaran_audiences.
    private void AntEncolar(Universe u, AudienceEvent.EventKey evento)
    {
        if (u.GetAntaranCivilization() is not { } ant) return;
        string texto = DiploIATexto(ant, evento, AudienceEvent.TypeKey.NEUTRAL, AudienceEvent.ContextKey.DEFAULT).Dialog;
        if (texto.Length == 0) return;
        _diploAvisos.Add(new AiDiplomacyDto(_diploNextId++, "antaran", ant.ID, LocalizeOrRaw(ant.Name),
            LocalizeOrRaw(ant.race.emperorNames.FirstOrDefault()), "", evento.ToString(), texto, "", false, new(), new(), null));
        Console.Error.WriteLine($"[antaranos] audiencia {evento} (turno {u.turn})");
    }

    /// ActionAntaranAttackEventEnd: cómo terminó el ataque a una colonia del jugador.
    private void AntFinDelAtaque(Universe u, MajorCivilization civ, ActionAntaranAttackEventEnd fin)
    {
        if (fin.GetTargetCivilizationID() != civ.ID) return;
        var colonia = u.GetObject(fin.GetTargetColonyID()) as Colony;
        bool sigue = colonia != null && !colonia.IsDeleted() && colonia.Owner.ID == civ.ID;
        string nombre = sigue ? LocalizeOrRaw(colonia!.ColonizedPlanet.Name)
            : _antAntes is { } a && ReferenceEquals(a.U, u) && a.Colonias.TryGetValue(fin.GetTargetColonyID(), out var c) ? c.Nombre : "your colony";
        AntAvisar(u, civ, fin.GetAntaranAttackResult() == ActionAntaranAttackEventEnd.AttackResult.FAILURE
            ? $"Antaran raid on {nombre} repelled: all enemy ships destroyed."
            : $"Antaran raid on {nombre} is over: the colony {(sigue ? "survived" : "was lost")}.", sigue ? colonia!.ColonizedPlanet.homeStar : null);
    }

    private void AntAvisar(Universe u, MajorCivilization civ, string texto, Star? star)
    {
        NovSuceso(u, civ, "audience_decline", texto, star);
        _antAvisado = true;
    }

    private bool AntDetiene(Universe u) => _antParada is { } a && ReferenceEquals(a.U, u) && a.Turno == u.turn;

    private void AntAlIniciarTurno(Universe u, MajorCivilization civ)
    {
        _antAvisado = false;
        _antAntes = (u, AntAtaques(u, civ).Select(x => x.F.ID).ToHashSet(), civ.colonies.ToDictionary(c => c.ID,
            c => (LocalizeOrRaw(c.ColonizedPlanet.Name), c.HasStructure(AntaranCivilization.ANTARAN_PORTAL_STRUCTURE_KEY))));
    }

    /// Al cerrar el turno: ataques recién vistos y portales recién terminados.
    private void AntCerrarTurno(Universe u, MajorCivilization civ)
    {
        if (_antAntes is not { } a || !ReferenceEquals(a.U, u)) return;
        _antAntes = null;   // el turno puede cerrarse dos veces (Consejo)
        foreach (var g in AntAtaques(u, civ).Where(x => !a.Flotas.Contains(x.F.ID)).GroupBy(x => x.Colonia))
        {
            var star = g.Key.ColonizedPlanet.homeStar;
            int naves = g.Sum(x => x.F.Ships.Count(s => !s.IsDeleted())), turnos = g.Min(x => x.F.GetRemainingETA());
            AntAvisar(u, civ, $"Antaran raid approaching {LocalizeOrRaw(g.Key.ColonizedPlanet.Name)}: "
                + $"{naves} ship{(naves == 1 ? "" : "s")}, {turnos} turn{(turnos == 1 ? "" : "s")} away.", star);
        }
        if (_antAvisado) _antParada = (u, u.turn);
        if (u.IsVictoryConditionActive(Universe.VictoryType.Antarans)
            && civ.colonies.Any(c => a.Colonias.TryGetValue(c.ID, out var b) && !b.Portal && c.HasStructure(AntaranCivilization.ANTARAN_PORTAL_STRUCTURE_KEY)))
            AntEncolar(u, AudienceEvent.EventKey.ANTARAN_PORTAL_BUILT);
        if (!ReferenceEquals(_antForzado, u) && Environment.GetEnvironmentVariable("MOO_FORCE_ANTARAN") is { Length: > 0 } claves)
            foreach (var clave in claves.Split(',')) AntEncolar(u, Enum.Parse<AudienceEvent.EventKey>(clave));
        _antForzado = u;
    }

    /// Flotas antaranas visibles en viaje a una colonia del jugador: el original dibuja la ruta de toda flota visible.
    private static List<(Fleet F, Colony Colonia)> AntAtaques(Universe u, Civilization civ)
    {
        var lista = new List<(Fleet, Colony)>();
        foreach (var f in u.GetAntaranCivilization()?.fleets ?? new())
            if (!f.IsDeleted() && f.IsVisibleTo(civ) && f.InTransit() && AntObjetivo(f) is { } c && c.Owner.ID == civ.ID) lista.Add((f, c));
        return lista;
    }

    private static Colony? AntObjetivo(Fleet f) => (f.FinalDestination as Planet)?.Colony;
}
