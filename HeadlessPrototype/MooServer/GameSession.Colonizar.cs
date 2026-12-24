using System.Text.Json;
using Backend;
using Backend.Core;
using Backend.Galaxy;

namespace MooServer;

// Cinemática de colonización (StageColonizationView / SWFColonization) y nombre de la colonia nueva.
// StageGalaxyView.RunColonizationSequence la lanza con cada MessageOnPlanetColonized de una colonia propia, sea por la
// orden de flota, por la pantalla del planeta o durante el turno. Aquí se encolan esos planetas hasta que la app los
// muestra: colonization_pending los devuelve (con lo que pinta SWFColonization.ShowPlanetInfo) y colonization_ack
// saca uno de la cola. El nombre se cambia con colony_rename_system (GameSession.Fase2.cs), como SWFPopupRenameSystem.

public sealed record ColonizacionDto(
    int PlanetId, int ColonyId, int StarId, string StarName, string Name,
    /// Sufijo de PlanetBiomeType.cinematic (terran, ocean, orion…): carpeta de ~/Builds/MOO2016/extracted/colonizacion
    string Cinematic,
    /// Bioma para los sonidos COLONIZATION_AMBIENT / COLONIZATION_SHIP_SFX (GetPlanetBiomeSoundID: terran, gaia…)
    string BiomeSound,
    /// RaceType.filename de la civilización local (nave colonia y voz de la cinemática de Orión)
    string Race,
    bool HasMoon, bool IsOrion,
    /// Renglones de SWFColonization.FillScreen: título y pares etiqueta/valor
    string Title, List<string[]> Rows,
    /// Como SWFPlanetBasis (flag3): solo se puede renombrar un sistema donde no hay otra civilización
    bool CanRenameSystem,
    string SkipLabel,
    /// Lo que dice el narrador al colonizar Orion, con sus tiempos en segundos (null si la raza no tiene voz)
    List<LineaNarracionDto>? Narration);

public sealed record LineaNarracionDto(string Text, float Start, float End);

public sealed partial class GameSession
{
    private readonly List<int> _colonizacionesPendientes = new();
    private Universe? _colonizacionesUniverso;

    /// Desde OnUniverseMessage: encola las colonias nuevas del jugador local.
    private void ColonizarRegistrar(Message msg)
    {
        NovRegistrar(msg);   // premios y misiones enemigas para la franja (GameSession.Novedades.cs)
        if (msg is not MessageOnPlanetColonized pc || pc.PlanetChanged == null || pc.owner == null) return;
        try
        {
            if (pc.owner.ID != RequireLocalCiv().ID) return;
        }
        catch { return; }
        lock (_colonizacionesPendientes)
        {
            ColonizarCambioDeUniverso();
            if (!_colonizacionesPendientes.Contains(pc.PlanetChanged.ID))
                _colonizacionesPendientes.Add(pc.PlanetChanged.ID);
        }
    }

    /// Al cargar otra partida la cola vieja no sirve.
    private void ColonizarCambioDeUniverso()
    {
        if (ReferenceEquals(_colonizacionesUniverso, _universe)) return;
        _colonizacionesUniverso = _universe;
        _colonizacionesPendientes.Clear();
    }

    private partial bool TryDispatchColonizar(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "colonization_pending":
                result = ColonizacionesPendientes();
                return true;
            case "colonization_ack":
            {
                int id = Program.GetRequiredInt(p, "planetId");
                lock (_colonizacionesPendientes) _colonizacionesPendientes.Remove(id);
                result = new { ok = true };
                return true;
            }
            default:
                result = null;
                return false;
        }
    }

    private List<ColonizacionDto> ColonizacionesPendientes()
    {
        var u = RequireUniverse();
        var civ = RequireLocalCiv();
        List<int> ids;
        lock (_colonizacionesPendientes)
        {
            ColonizarCambioDeUniverso();
            ids = _colonizacionesPendientes.ToList();
        }
        var lista = new List<ColonizacionDto>();
        foreach (int id in ids)
        {
            var planet = u.GetObject<Planet>(id);
            var col = planet?.Colony;
            if (planet == null || col == null || col.Owner.ID != civ.ID)
            {
                // Se perdió antes de mostrarla: fuera de la cola
                lock (_colonizacionesPendientes) _colonizacionesPendientes.Remove(id);
                continue;
            }
            lista.Add(ColonizacionDe(planet, col, civ));
        }
        return lista;
    }

    private ColonizacionDto ColonizacionDe(Planet planet, Backend.Settlements.Colony col, Backend.Civilizations.MajorCivilization civ)
    {
        var star = planet.homeStar;
        bool orion = star.isOrionStar;
        // "ContentPrefabs/Cinematics/ColonizationCinematic_terran.prefab" → "terran"
        string cine = planet.biome?.cinematic ?? string.Empty;
        cine = Path.GetFileNameWithoutExtension(cine);
        int us = cine.LastIndexOf('_');
        cine = (us >= 0 ? cine[(us + 1)..] : cine).ToLowerInvariant();
        if (orion) cine = "orion";
        // StageColonizationView.GetPlanetBiomeSoundID: nombre del bioma sin "PLANET_BIOME_TYPE_", en minúsculas
        string sonido = orion ? "orion" : (planet.biome?.name ?? string.Empty).Replace("PLANET_BIOME_TYPE_", string.Empty).ToLowerInvariant();

        int maxPop = 0;
        try { maxPop = (int)Math.Round(planet.EstimateMaxPopulation(civ)); } catch { }
        string Etiqueta(string key, string fallback) => F2CleanLabel(key, fallback);
        var rows = new List<string[]>
        {
            new[] { Etiqueta("FE_SIZE_DOTS", "Size:"), LocalizeOrRaw(planet.Size?.name) },
            new[] { Etiqueta("FE_BIOME_DOTS", "Biome:"), LocalizeOrRaw(planet.biome?.name) },
            new[] { Etiqueta("FE_MINERALS_DOTS", "Minerals:"), LocalizeOrRaw(planet.MineralRichness?.name) },
            new[] { Etiqueta("FE_GRAVITY_DOTS", "Gravity:"), F2FormatGravity(planet.GetGravityLevel()) },
            new[] { Etiqueta("FE_MAXIMUM_POPULATION_DOTS", "Maximum Population:"), maxPop.ToString() },
        };
        var civs = star.GetCivilizations().ToList();
        return new ColonizacionDto(
            planet.ID, col.ID, star.ID, LocalizeOrRaw(star.Name), LocalizeOrRaw(planet.Name),
            cine, sonido, civ.race != null ? ResolveVoiceAssetFolder(civ.race).ToLowerInvariant() : "human",
            planet.HasMoon(), orion,
            $"{LocalizeOrRaw("FE_PLANET")}: {LocalizeOrRaw(planet.Name)}", rows,
            civs.Count == 1 && civs[0].ID == civ.ID,
            LocalizeOrRaw("FE_SKIP"), orion ? NarracionOrion(civ.race) : null);
    }

    /// Frases del narrador sobre Orion (StageColonizationView: la primera marca también cuándo parte la voz). Null para las razas
    /// de mods y las personalizadas con otro nombre, porque la voz dice el de la original (el juego calla con toda personalizada).
    private static List<LineaNarracionDto>? NarracionOrion(Backend.Civilizations.RaceType? raza)
    {
        string clave = raza?.filename?.ToUpperInvariant() ?? string.Empty;
        if (raza == null || !SerializedData<CinematicSubtitles>.Has(clave)) return null;
        if (raza.isCustom && !PartidaRazasBase().Any(b => b.filename == raza.filename && LocalizeOrRaw(b.Name) == LocalizeOrRaw(raza.Name))) return null;
        return SerializedData<CinematicSubtitles>.Get(clave).GetSubScene("orion")?.GetSubtitleLine("English")?
            .Select(l => new LineaNarracionDto(LocalizeOrRaw(l.GetKey()), l.GetStartTime(), l.GetEndTime())).ToList();
    }
}
