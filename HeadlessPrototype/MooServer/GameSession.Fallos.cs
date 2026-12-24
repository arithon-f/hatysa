using System.Reflection;
using Backend.Core;
using Backend.RandomEvents;
using Backend.Research;

namespace MooServer;

// Fallos del motor o de los datos de un mod que no deben cortar la partida.
public sealed partial class GameSession
{
    /// randomevent_hyperspace_flux: el motor trae la clase, el bloqueo de los viajes FTL y las dos noticias, y 5X UCP le da
    /// probabilidad, duración y espera, pero ningún archivo instalado completa la definición. Lo que falta se pone aquí.
    private static void DefinirHyperspaceFlux()
    {
        if (!SerializedData<RandomEvent>.Has("randomevent_hyperspace_flux")) return;
        var ev = SerializedData<RandomEvent>.Get("randomevent_hyperspace_flux");
        if (ev.typeName != null || ev.duration <= 0 || !ev.attributes.ContainsKey("cooldown")) return;
        ev.typeName = typeof(HyperspaceFluxEvent).FullName;
        ev.target = RandomEvent.TargetType.Civilization;   // es de toda la galaxia: no depende de una colonia que puede perderse
        ev.isPositive = false;
        ev.gnnEvent = "gnn_event_hyperspace_flux_start";
        ev.gnnEventEnd = "gnn_event_hyperspace_flux_end";
    }

    /// 5X deja Advanced Resource Extraction sin salida: ninguna tecnología la requiere, así que la cola nunca pasa por ella.
    /// Se enlaza con la siguiente de su misma fila. Si una versión del mod ya la conecta, no se toca nada.
    private static void EnlazarExtraccionAvanzada()
    {
        const string suelta = "technode_advanced_resource_extraction", siguiente = "technode_artificial_intelligence";
        if (!SerializedData<Technology>.Has(suelta) || !SerializedData<Technology>.Has(siguiente)) return;
        var tech = SerializedData<Technology>.Get(suelta);
        if (SerializedData<Technology>.ToArray().Any(t => t.requires.Contains(tech))) return;
        SerializedData<Technology>.Get(siguiente).requires.Add(tech);
    }

    /// Eventos al azar cuya clase no existe:
    /// RandomEvent.Create lanza al sortearlos y el turno no termina nunca. Fuera de la tabla, los demás conservan sus pesos.
    private static void QuitarEventosSinClase()
    {
        var tabla = (Dictionary<string, RandomEvent>)typeof(SerializedData<RandomEvent>)
            .GetField("hashTable", BindingFlags.Static | BindingFlags.NonPublic)!.GetValue(null)!;
        foreach (var (key, ev) in tabla.ToList())
        {
            if (ev.typeName != null && typeof(RandomEvent).Assembly.GetType(ev.typeName) != null) continue;
            tabla.Remove(key);
            Console.Error.WriteLine($"[MooServer] Evento al azar sin clase, no se sortea: {key}");
        }
    }

    /// Como ServerThread.ServerLoop: anota la excepción de RunAI y el ciclo lo vuelve a llamar; las IA que ya terminaron siguen en Done.
    /// Abandona el turno al tercer fallo seguido, o si falló la simulación (ServerFinishTurn va dentro de RunAI y no se puede repetir).
    private static void IAFallo(Server server, Exception ex, int seguidos)
    {
        Console.Error.WriteLine($"[MooServer:ERR] RunAI, fallo {seguidos}: {ex}");
        if (seguidos >= 3 || !EtapaIACortada(server))
            throw new RpcCodeException(TurnoSinTerminar(server));
    }

    private static bool EtapaIACortada(Server server) => server.GetState() is ServerState.AIStage or ServerState.AIStageLocked;

    private static string TurnoSinTerminar(Server server) => EtapaIACortada(server)
        ? "The last turn did not finish. Press Next Turn again or load a save."
        : "The last turn did not finish. Load a save to keep playing.";
}
