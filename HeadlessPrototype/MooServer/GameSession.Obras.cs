using Backend.Civilizations;
using Backend.Settlements;

namespace MooServer;

// Datos de las animaciones del mapa: el modelo que quedará al terminar una obra de la Space Factory, que el mapa arma a
// la vista, y el tráfico entre colonias de un sistema.

public sealed partial class GameSession
{
    /// Modelo final de la estructura en obra, con el prefijo de raza del dueño; vacío en los proyectos que crean un planeta.
    private static string ObraPrefab(ColonyStructureType? building, Civilization owner) =>
        building?.GetStructurePrefab(ResolveStructureRacePrefix(owner.race)) ?? string.Empty;

    /// SystemTraffic.UpdateTraffic: la colonia que exporta su producción la manda a la capital de su sistema.
    private static int? ObraExporta(Colony col) =>
        col.IsExporting() && Colony.GetSystemCapitol(col.ColonizedPlanet.homeStar, col.Owner) is { } capital && capital != col
            ? capital.ColonizedPlanet.ID : null;
}
