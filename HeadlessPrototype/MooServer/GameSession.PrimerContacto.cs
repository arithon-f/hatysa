using Backend.Civilizations;
using Backend.Core;
using Backend.Diplomacy;

namespace MooServer;

// Primer contacto con otra raza, como el original:
// - DiplomacyComponent.ContactCivilization crea las dos relaciones (Relationship.turnMet = turno) y llama IssueGreetings,
//   que en el cliente del jugador despacha MessageAudienceFrontend(IA, jugador, AUDIENCE_INTRODUCTION). Ese mensaje abre
//   la audiencia con la presentación del líder (001_Neutral_Introduction, voz «01 Greet/01 - Intro - Neutral», texto
//   TEXT_<RAZA>_INTRODUCTION) y solo la salida (StageAudienceView.MustShowExitStateUI).
// - El servidor headless no corre IssueGreetings (solo en el cliente), así que aquí se compara el conjunto de contactos
//   del jugador al armar las audiencias del turno: cada contacto nuevo con una IA viva sale como audiencia «introduction»,
//   antes de las demás audiencias (propuestas, guerras) de ese mismo turno.
// - Al ver un universo por primera vez (partida cargada o nueva) se dan por presentados los contactos de turnos anteriores.
//
// Gancho de debug: MOO_FORCE_FIRST_CONTACT=1 presenta, en el primer fin de turno de cada partida, a la primera IA con
// contacto como si fuera nueva (para probar la audiencia con saves que ya tienen todos los contactos).
public sealed partial class GameSession
{
    private Universe? _pcUniverse;
    private readonly HashSet<int> _pcPresentadas = new();

    /// Audiencias de presentación de los contactos nuevos desde la última revisión (vacía si no hay).
    private List<AiDiplomacyDto> PrimerContactoNuevos(Universe u, MajorCivilization localCiv)
    {
        NovAnotarAudiencias();   // por aquí pasan todas las audiencias del turno antes de enviarse (GameSession.Novedades.cs)
        var lista = new List<AiDiplomacyDto>();
        var rels = localCiv.diplomacy?.relationships;
        if (rels == null) return lista;
        if (!ReferenceEquals(_pcUniverse, u))
        {
            _pcUniverse = u;
            _pcPresentadas.Clear();
            foreach (var (id, rel) in rels)
                if (rel.turnMet < u.turn) _pcPresentadas.Add(id);
            if (Environment.GetEnvironmentVariable("MOO_FORCE_FIRST_CONTACT") == "1")
            {
                var forzada = rels.Values.FirstOrDefault(r => r.target is MajorCivilization c && c.IsAlive && c.IsAIControlled());
                if (forzada != null)
                {
                    _pcPresentadas.Remove(forzada.target.ID);
                    Console.Error.WriteLine($"[primer contacto] MOO_FORCE_FIRST_CONTACT=1: se presenta {forzada.target.Name} como contacto nuevo");
                }
            }
        }
        foreach (var (id, rel) in rels.ToList())
        {
            if (!_pcPresentadas.Add(id)) continue;
            if (rel.target is not MajorCivilization ai || !ai.IsAlive || !ai.IsAIControlled()) continue;
            if (string.Equals(ai.race?.filename, "antaran", StringComparison.OrdinalIgnoreCase)) continue;   // su presentación es otra (AIAntaran)
            try
            {
                lista.Add(PrimerContactoAudiencia(ai, localCiv));
                Console.Error.WriteLine($"[primer contacto] {ai.Name} (civ {ai.ID}) en el turno {u.turn} (conocida en el turno {rel.turnMet})");
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine($"[primer contacto] no se pudo armar la presentación de {ai.Name}: {ex.Message}");
            }
        }
        return lista;
    }

    /// MessageAudienceFrontend(IA, jugador, AUDIENCE_INTRODUCTION): el único tipo del evento es NEUTRAL (audienceevent.yaml).
    private AiDiplomacyDto PrimerContactoAudiencia(MajorCivilization ai, MajorCivilization localCiv)
    {
        var ev = AudienceEvent.EventKey.AUDIENCE_INTRODUCTION;
        var (dialog, _) = DiploIATexto(ai, ev, AudienceEvent.TypeKey.NEUTRAL, AudienceEvent.ContextKey.DEFAULT);
        if (string.IsNullOrWhiteSpace(dialog))
            dialog = F3GenerateAudienceDialog(ai, localCiv, ev, "NEUTRAL");
        F3AudienceState? audience = null;
        try { audience = F3GetAudienceState(ai.ID, dialog); } catch { }
        return new AiDiplomacyDto(_diploNextId++, "introduction", ai.ID, LocalizeOrRaw(ai.Name), LocalizeOrRaw(ai.EmperorName),
            "INTRODUCTION", ev.ToString(), dialog, "", false, new(), new(), audience);
    }
}
