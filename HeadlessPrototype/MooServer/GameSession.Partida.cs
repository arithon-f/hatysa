using System.Globalization;
using System.Reflection;
using System.Text.Json;
using System.Text.RegularExpressions;
using Backend.Civilizations;
using Backend.Core;
using Backend.Galaxy;
using Backend.Galaxy.GalaxyModels;
using Backend.MatchSetup;
using LZ4s;
using QiHe.Yaml.Grammar;

namespace MooServer;

// Partida nueva, razas personalizadas y saves.
// Las listas y los valores por defecto salen de SWFMatchSetup.InitializeDefaultValues/FillGameSettings/FillAdvancedSettings,
// las razas de SWFRaceSelection.FillCivsData y los rasgos de SWFCustomRacePopup.Fill.

/// Error con un código fijo: Program.cs lo devuelve tal cual (p. ej. "exists"), sin el nombre de la excepción.
public sealed class RpcCodeException(string code) : Exception(code);

public sealed record PartidaOpcionDto(string Key, string Name, string? Description = null);
public sealed record PartidaRacePerkDto(string Icon, string Text, string Tooltip);
public sealed record PartidaRaceDto(string Key, string Name, string ColorHex, string Thumbnail, string Logo, string AssetFolder,
    string EmperorName, string ShortDescription, string Description, bool Available, bool Dlc, string Audio, List<PartidaRacePerkDto> Perks);
public sealed record PartidaStereotypeDto(string Key, string Name, string AssetFolder);
public sealed record PartidaPerkLevelDto(int Level, string Name, string Description, string Icon, int Score);
public sealed record PartidaPerkDto(string Key, string Name, string Icon, int DefaultLevel, List<string> Exclusions, List<PartidaPerkLevelDto> Levels);
public sealed record PartidaPerkCategoryDto(string Key, string Name, List<PartidaPerkDto> Perks);
public sealed record PartidaPerkCatalogDto(int MaxScore, List<PartidaPerkCategoryDto> Categories);
public sealed record PartidaGalaxySizeDto(string Key, string Name, int MaxPlayers, int RecommendedPlayers);
public sealed record PartidaGalaxyModelDto(string Key, string Name, string? Description, List<PartidaGalaxySizeDto> Sizes);
/// GameSpeed no definido por el usuario: fija las tres velocidades (SWFMatchSetup.OnGameSpeedChanged).
public sealed record PartidaGameSpeedPresetDto(string ResearchSpeed, string ProductionSpeed, string PopulationGrowthSpeed);
public sealed record PartidaGalaxyDto(
    List<PartidaGalaxyModelDto> Models, List<PartidaOpcionDto> Ages, List<PartidaOpcionDto> StartPoints,
    List<PartidaOpcionDto> PlanetaryDensities, List<PartidaOpcionDto> Difficulties, List<PartidaOpcionDto> GameSpeeds,
    List<PartidaOpcionDto> ResearchSpeeds, List<PartidaOpcionDto> ProductionSpeeds, List<PartidaOpcionDto> PopulationGrowthSpeeds,
    Dictionary<string, PartidaGameSpeedPresetDto> GameSpeedPresets, string? UserDefinedGameSpeed,
    Dictionary<string, string> Labels, Dictionary<string, string> Tooltips);
public sealed record PartidaVictoryDto(bool Economic, bool Diplomatic, bool Technological, bool Excellence, int MaxTurns);
public sealed record PartidaDefaultsDto(string RaceKey, string GalaxyModel, string GalaxySize, string GalaxyAge, string StartPoint,
    string PlanetaryDensity, string Difficulty, string GameSpeed, string ResearchSpeed, string ProductionSpeed,
    string PopulationGrowthSpeed, int Opponents, bool AllowPirates, bool AllowMonsters, bool AllowRandomEvents,
    bool AllowIndependentPlanets, bool AllowPerks, bool SpawnEarlyGamePlanets, bool Antarans, PartidaVictoryDto Victory);
public sealed record CustomRaceDto(string Key, string Name, string EmperorName, string StereotypeKey, string? ColorHex,
    Dictionary<string, int> Perks, int Score, bool ReadOnly = false);
public sealed record CustomRaceValidationDto(int Score, int MaxScore, bool Valid, List<string> Errors);
public sealed record SetupOptionsDto(List<PartidaRaceDto> Races, List<PartidaStereotypeDto> Stereotypes, PartidaPerkCatalogDto PerkCatalog,
    PartidaGalaxyDto Galaxy, PartidaDefaultsDto Defaults, List<CustomRaceDto> CustomRaces, string? CustomRacesWarning = null);
public sealed record SaveFileInfoDto(string Name, string Path, long SizeBytes, string ModifiedUtc, int? LastTurn, string? LocalRaceKey,
    string? Version, int? ModCount, string? RaceName, string? RaceAssetFolder, string? ColorHex, string? EmpireName,
    string? LastTimePlayed, string? GalaxySizeName, string? DifficultyName, bool Readable = true,
    int? PlayTimeSeconds = null, string? FirstTimePlayed = null,
    int? Colonies = null, int? Score = null, string? LeaderName = null, string? GalaxyModelName = null);
public sealed record HallOfFameEntryDto(
    int Rank,
    string EmperorName,
    string RaceKey,
    string RaceName,
    string RaceAssetFolder,
    string ColorHex,
    string DifficultyKey,
    string DifficultyName,
    int Score,
    bool IsDefault = false,
    string? VictoryType = null,
    string? GalaxySize = null,
    int? Turns = null,
    string? Date = null);
public sealed record HallOfFameDto(List<HallOfFameEntryDto> Entries, string SourcePath, bool HasFile);
public sealed record CreditsLineDto(int Type, string Text);
public sealed record CreditsDataDto(List<CreditsLineDto> Lines, string SourcePath);

public sealed partial class GameSession
{
    // MOO_CUSTOM_RACES_FILE solo para pruebas (no tocar el archivo real)
    private static readonly string PartidaRazasArchivo = Environment.GetEnvironmentVariable("MOO_CUSTOM_RACES_FILE")
        ?? MooPaths.Support + "/custom_races.json";
    private const string PartidaUcpKey = "ucp_custom_race";   // la raza que guarda el original en [UCP] custom_race (solo lectura)

    private static readonly JsonSerializerOptions PartidaJson = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase, WriteIndented = true };

    /// Varios mods («5X UCP Compatibility mod», GuardianShip) rompen toda partida nueva si 5X no está activo.
    private bool PartidaModsSin5X => !_client.mods.Any(m => m.active && m.title.StartsWith("5X - ")) && _client.mods.Any(m => m.active && m.title != "Unofficial Code Patch");

    private partial bool TryDispatchPartida(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "setup_options":
                try { result = PartidaSetupOptions(); }
                catch (Exception ex) when (PartidaModsSin5X)
                {
                    Console.Error.WriteLine($"[MooServer] setup_options falló: {ex}");
                    throw new InvalidOperationException("The new game options can't be read with the mods that are on now. Check them in Mods.");
                }
                return true;
            case "custom_race_validate":
                result = PartidaValidar(Program.GetString(p, "stereotypeKey"), PartidaPerks(p, "perks"));
                return true;
            case "custom_race_list": result = PartidaRazasListar(); return true;
            case "custom_race_save": result = PartidaRazaGuardar(p); return true;
            case "custom_race_delete":
                result = PartidaRazaBorrar(Program.GetString(p, "key") ?? throw new ArgumentException("key required"));
                return true;
            case "new_game": result = PartidaNueva(p); return true;
            case "list_saves": result = PartidaListarSaves(Program.GetString(p, "directory")); return true;
            case "save_game": result = PartidaGuardar(p); return true;
            case "delete_save":
                result = PartidaBorrarSave(Program.GetString(p, "path") ?? throw new ArgumentException("path required"),
                    Program.GetString(p, "directory"));
                return true;
            case "hall_of_fame":
                result = PartidaHallOfFame(Program.GetString(p, "directory"));
                return true;
            case "credits_data":
                result = PartidaCredits();
                return true;
            default: result = null; return false;
        }
    }

    // MARK: - Biomas por tipo de estrella

    /// Bountiful Galaxy redefine galaxy_young/average/old en BiomeChances.yaml con solo 6 tipos de
    /// estrella, y BiomeChances reemplaza el diccionario entero al leer cada archivo. 5X agrega
    /// star_real_black_hole (StarTypes, GalaxyAges), así que un planeta normal en una de esas estrellas
    /// no tiene bioma: GetRandomInhabitableBiome devuelve null y PopulateStars cae con NRE. El original
    /// falla igual (GenerateGalaxy no captura). Aquí se completan, por edad, los tipos de estrella que
    /// faltan con la definición del archivo anterior que sí los tenía; lo ya definido no se toca, así que
    /// las semillas que hoy funcionan generan lo mismo.
    private void PartidaCompletarBiomas()
    {
        var archivos = new List<string> { "GameplayData/GalaxyGenerationTables/BiomeChances" };
        archivos.AddRange(_client.GetActiveModPaths("yaml"));
        var previas = new Dictionary<string, Dictionary<string, ChanceRoulette>>();
        foreach (string archivo in archivos)
        {
            var maps = YamlSerializer.DeSerializeMappings(archivo);
            if (maps == null) continue;
            foreach (var map in maps.Where(m => m.Property?.Anchor == "Backend.Galaxy.BiomeChances"))
                foreach (var entry in map.Entries.Where(e => ((Scalar)e.Key).Text == "items"))
                    foreach (Mapping item in ((Sequence)entry.Value).Entries)
                    {
                        string? clave = item.Entries.Where(e => ((Scalar)e.Key).Text == "key").Select(e => (e.Value as Scalar)?.Text).FirstOrDefault();
                        if (string.IsNullOrEmpty(clave) || clave.StartsWith("debug_")) continue;
                        var tmp = new BiomeChances();
                        tmp.DeSerializeMapping(item);
                        if (!previas.TryGetValue(clave, out var acum)) previas[clave] = acum = new();
                        foreach (var kv in tmp.inhabitableBiomeChances) acum[kv.Key] = kv.Value;
                    }
        }
        foreach (var (edad, acum) in previas)
        {
            var viva = SerializedData<BiomeChances>.Get(edad);
            if (viva == null) continue;
            foreach (var (estrella, ruleta) in acum)
                if (!viva.inhabitableBiomeChances.ContainsKey(estrella))
                {
                    viva.inhabitableBiomeChances[estrella] = ruleta;
                    Console.Error.WriteLine($"[biomas] {edad}: se agrega {estrella} (definido antes por otro archivo)");
                }
        }
    }

    // MARK: - Textos

    private static string PartidaLoc(string? key) => LocalizeOrRaw(key);

    /// Localization.Format sin el HTML de Flash (<b>, <font>, íconos): la app dibuja texto plano.
    private static string PartidaFmt(string? key, params object[] args)
    {
        if (string.IsNullOrEmpty(key)) return string.Empty;
        string s;
        try { s = Localization.Format(key, args); } catch { s = PartidaLoc(key); }
        // Los porcentajes salen de float: «15.000001%» → «15%»
        return Regex.Replace(MpPlain(MpRich(s)), @"\d+\.\d{4,}", m => Math.Round(double.Parse(m.Value, CultureInfo.InvariantCulture), 2).ToString(CultureInfo.InvariantCulture));
    }

    // MARK: - setup_options

    /// Razas mayores del juego, en el orden de SWFRaceSelection.FillCivsData (sin las personalizadas que registra un save).
    private static List<RaceType> PartidaRazasBase() =>
        SerializedData<RaceType>.ToArray().Where(r => !r.isCustom && r.type == MajorCivilization.TYPE)
            .OrderByDescending(r => r.isAvailable).ToList();

    private static string PartidaEmperador(RaceType r) =>
        r.emperorNames is { Length: > 0 } ? PartidaLoc(r.emperorNames[0]) : string.Empty;

    /// Texto y tooltip de un rasgo como FillCivsData: «Categoría: Nivel» y «NOMBRE\n\nDescripción».
    private static PartidaRacePerkDto PartidaRasgo(RacialPerk perk, int lvl)
    {
        string param = perk.GetLevelDescriptionParameter(lvl);
        string prefix = perk.subperks.Count == 0 ? PartidaLoc(perk.category) + ": " : string.Empty;
        string text = prefix + PartidaFmt(perk.GetLevelName(lvl), param);
        string tooltip = perk.subperks.Count == 0
            ? text.ToUpperInvariant() + "\n\n" + PartidaFmt(perk.GetLevelDescription(lvl), param)
            : PartidaSubrasgos(perk, text);
        return new PartidaRacePerkDto(perk.GetLevelIcon(lvl) ?? string.Empty, text, tooltip);
    }

    /// Rasgo compuesto (Creative, etc.): el original arma el tooltip con TooltipGenerator; aquí, la lista de sus subrasgos.
    private static string PartidaSubrasgos(RacialPerk perk, string titulo)
    {
        var lines = new List<string> { titulo.ToUpperInvariant() };
        foreach (var (sub, l) in perk.subperks)
        {
            if (l <= 0 || l >= sub.levels.Count) continue;
            string sp = sub.GetLevelDescriptionParameter(l);
            lines.Add($"{PartidaLoc(sub.category)}: {PartidaFmt(sub.GetLevelName(l), sp)} — {PartidaFmt(sub.GetLevelDescription(l), sp)}");
        }
        return string.Join("\n\n", lines);
    }

    private static List<RacialPerk> PartidaRasgosElegibles() =>
        SerializedData<RacialPerk>.ToArray().OrderBy(r => r.displayOrder)
            .Where(r => r.levels.Count > 1 && !r.isHiddenPerk).ToList();

    private static PartidaPerkCatalogDto PartidaCatalogo()
    {
        var cats = new List<PartidaPerkCategoryDto>();
        foreach (var perk in PartidaRasgosElegibles())
        {
            var levels = new List<PartidaPerkLevelDto>();
            for (int l = 1; l < perk.levels.Count; l++)
            {
                string param = perk.GetLevelDescriptionParameter(l);
                string desc = perk.subperks.Count == 0 ? PartidaFmt(perk.GetLevelDescription(l), param) : PartidaSubrasgos(perk, PartidaFmt(perk.GetLevelName(l), param));
                levels.Add(new PartidaPerkLevelDto(l, PartidaFmt(perk.GetLevelName(l), param), desc, perk.GetLevelIcon(l) ?? string.Empty, perk.GetLevelScore(l)));
            }
            var dto = new PartidaPerkDto(perk.key, levels.Count == 1 ? levels[0].Name : PartidaLoc(perk.category),
                perk.GetLevelIcon(1) ?? string.Empty, 0, perk.Exclusions.Select(e => e.key).ToList(), levels);
            var cat = cats.FirstOrDefault(c => c.Key == perk.category);
            if (cat == null) cats.Add(cat = new PartidaPerkCategoryDto(perk.category, PartidaLoc(perk.category), new()));
            cat.Perks.Add(dto);
        }
        return new PartidaPerkCatalogDto(Civilization.PERK_MAX_SCORE, cats);
    }

    /// Valores por defecto del original: ConfigGame.InitDefaults + LoadDefaults(SinglePlayer) (lee [UCP] del config.cfg del juego)
    /// y OnGameSpeedChanged(forced) para las velocidades.
    private static ConfigGame PartidaConfigBase()
    {
        var c = new ConfigGame();
        c.InitDefaults();
        c.LoadDefaults(SinglePlayer: true);
        PartidaAplicarRitmo(c);
        return c;
    }

    private static void PartidaAplicarRitmo(ConfigGame c)
    {
        var gs = SerializedData<GameSpeed>.Get(c.gameSpeed);
        if (gs != null && !gs.isUserDefined)
        {
            c.researchSpeed = gs.researchSpeed.key;
            c.productionSpeed = gs.productionSpeed.key;
            c.populationGrowthSpeed = gs.populationGrowthSpeed.key;
        }
    }

    private static List<GalaxyType> PartidaModelos() =>
        SerializedData<GalaxyType>.ToArray().Where(m => m.key != "galaxy_tutorial").ToList();

    private static ModelledGalaxyData? PartidaTamano(string? model, string? size) =>
        model == null || size == null ? null : SerializedData<GalaxyType>.Get(model)?.GalaxySizes.FirstOrDefault(s => s.Key == size);

    /// Las razas de contenido adicional (SWFRaceSelection.CheckDLCRace).
    private static readonly HashSet<string> PartidaRazasDlc = ["race_terran", "race_gnolam", "race_elerians", "race_trilarians"];

    private SetupOptionsDto PartidaSetupOptions()
    {
        var razas = PartidaRazasBase();
        var races = razas.Select(r => new PartidaRaceDto(r.key, PartidaLoc(r.name), RaceColorHex(r), r.thumbnail ?? "", r.logo ?? "",
            ResolveRaceAssetFolder(r), PartidaEmperador(r), PartidaFmt(r.shortDescription), PartidaFmt(r.description),
            r.isAvailable, PartidaRazasDlc.Contains(r.key), r.audio ?? "",
            r.GetBaseRacialPerks().Where(kv => kv.Value > 0).Select(kv => PartidaRasgo(kv.Key, kv.Value)).ToList())).ToList();
        var stereotypes = razas.Where(r => r.isAvailable)
            .Select(r => new PartidaStereotypeDto(r.key, PartidaLoc(r.name), ResolveRaceAssetFolder(r))).ToList();

        static PartidaOpcionDto Op(string key, string name, string? desc = null) => new(key, PartidaLoc(name), desc == null ? null : PartidaFmt(desc));
        var modelos = PartidaModelos().Select(m => new PartidaGalaxyModelDto(m.key, PartidaLoc(m.Name), null,
            m.GalaxySizes.Select(s => new PartidaGalaxySizeDto(s.Key, PartidaLoc(s.Name), s.MaxPlayerCount, s.RecommendedPlayerCount)).ToList())).ToList();
        var speeds = SerializedData<GameSpeed>.ToArray();
        var galaxy = new PartidaGalaxyDto(
            modelos,
            SerializedData<GalaxyAge>.ToArray().OrderBy(a => a.displayOrder).Select(a => Op(a.key, a.name)).ToList(),
            SerializedData<GameStartPoint>.ToArray().Where(s => s.key != "guided_tutorial").Select(s => Op(s.key, s.name, s.description)).ToList(),
            SerializedData<PlanetDensityPackage>.ToArray().OrderBy(d => d.displayOrder).Where(d => d.key != "tutorial_planetary_density").Select(d => Op(d.key, d.Name)).ToList(),
            SerializedData<Difficulty>.ToArray().Select(d => Op(d.key, d.name)).ToList(),
            speeds.Select(g => Op(g.key, g.name)).ToList(),
            SerializedData<ResearchSpeed>.ToArray().Select(s => Op(s.key, s.name)).ToList(),
            SerializedData<ProductionSpeed>.ToArray().Select(s => Op(s.key, s.name)).ToList(),
            SerializedData<PopulationGrowthSpeed>.ToArray().Select(s => Op(s.key, s.name)).ToList(),
            speeds.Where(g => !g.isUserDefined).ToDictionary(g => g.key,
                g => new PartidaGameSpeedPresetDto(g.researchSpeed.key, g.productionSpeed.key, g.populationGrowthSpeed.key)),
            speeds.FirstOrDefault(g => g.isUserDefined)?.key,
            PartidaEtiquetas.ToDictionary(kv => kv.Key, kv => PartidaLoc(kv.Value.Label)),
            PartidaEtiquetas.ToDictionary(kv => kv.Key, kv => PartidaFmt(kv.Value.Tooltip)));

        var c = PartidaConfigBase();
        var tam = PartidaTamano(c.galaxyModel, c.galaxySize);
        var defaults = new PartidaDefaultsDto(razas.FirstOrDefault(r => r.isAvailable)?.key ?? "race_humans", c.galaxyModel, c.galaxySize,
            c.galaxyAge, c.startPoint, c.planetaryDensity, c.difficulty, c.gameSpeed, c.researchSpeed, c.productionSpeed,
            c.populationGrowthSpeed, Math.Max(1, (tam?.RecommendedPlayerCount ?? 2) - 1),
            c.allowPirates, c.allowMonsters, c.allowRandomEvents, c.allowIndependentPlanets, c.allowPerks, c.spawnEarlyGamePlanets, c.useAntaransVictoryCondition,
            new PartidaVictoryDto(c.useEconomicCondition, c.useDiplomaticCondition, c.useScientificCondition, c.useExcellenceCondition, c.maxTurns));

        return new SetupOptionsDto(races, stereotypes, PartidaCatalogo(), galaxy, defaults, PartidaRazasListar(), PartidaRazasLeer().Aviso);
    }

    /// Etiqueta y tooltip de cada campo, las mismas claves que FillGameSettings/FillAdvancedSettings.
    private static readonly Dictionary<string, (string Label, string Tooltip)> PartidaEtiquetas = new()
    {
        ["galaxyModel"] = ("FE_GALAXY_TYPE", "TOOLTIP_GALAXY_TYPE"),
        ["galaxySize"] = ("FE_GALAXY_SIZE", "TOOLTIP_GALAXY_SIZE"),
        ["galaxyAge"] = ("FE_GALAXY_AGE", "TOOLTIP_GALAXY_AGE"),
        ["planetaryDensity"] = ("FE_PLANETARY_DENSITY_LABEL", "TOOLTIP_PLANETARY_DENSITY_DESCRIPTION"),
        ["startPoint"] = ("FE_GAME_STARTING_POINT", "TOOLTIP_STARTING_AGE"),
        ["difficulty"] = ("FE_DIFFICULTY", "TOOLTIP_DIFFICULTY_LEVEL"),
        ["opponents"] = ("FE_AI_OPPONENTS", "TOOLTIP_AI_OPPONENTS"),
        ["gameSpeed"] = ("FE_GAME_SPEED", "TOOLTIP_GAME_PACE"),
        ["allowRandomEvents"] = ("FE_RANDOM_EVENTS_UPPER", "TOOLTIP_RANDOM_EVENT_DESCRIPTION"),
        ["allowPirates"] = ("FE_PIRATES", "TOOLTIP_PIRATES_SELECTION"),
        ["allowMonsters"] = ("FE_MONSTERS", "TOOLTIP_MONSTERS_SELECTION"),
        ["allowIndependentPlanets"] = ("FE_INDEPENDENT_PLANETS_UPPER", "TOOLTIP_INDEPENDENT_SELECTION"),
        ["allowPerks"] = ("FE_PERKS_UPPER", "TOOLTIP_PERKS_SELECTION"),
        ["spawnEarlyGamePlanets"] = ("FE_NEIGHBOURS_UPPER", "TOOLTIP_NEIGHBOURS_DESCRIPTION"),
        ["researchSpeed"] = ("FE_RESEARCH_SPEED", "TOOLTIP_RESEARCH_SPEED_DESCRIPTION"),
        ["productionSpeed"] = ("FE_PRODUCTION_SPEED", "TOOLTIP_PRODUCTION_SPEED_DESCRIPTION"),
        ["populationGrowthSpeed"] = ("FE_POPULATION_GROWTH_SPEED", "TOOLTIP_POPULATION_SPEED_DESCRIPTION"),
        ["victory"] = ("FE_VICTORY_TYPE", "FE_VICTORY_TYPE"),
        ["excellence"] = ("FE_EXCELLENCE_UPPER", "TOOLTIP_EXCELENCE_VICTORY_AVAILABLE"),
        ["diplomatic"] = ("FE_DIPLOMATIC_UPPER", "TOOLTIP_DIPLOMATIC_VICTORY_AVAILABLE"),
        ["technological"] = ("FE_TECHNOLOGICAL_UPPER", "TOOLTIP_TECHNOLOGICAL_VICTORY_AVAILABLE"),
        ["economic"] = ("FE_ECONOMIC_UPPER", "TOOLTIP_ECONOMIC_VICTORY_AVAILABLE"),
        ["antarans"] = ("FE_ANTARANS", "TOOLTIP_ANTARAN_SELECTION"),
    };

    // MARK: - Razas personalizadas

    private static Dictionary<string, int> PartidaPerks(JsonElement? p, string name)
    {
        var perks = new Dictionary<string, int>();
        if (p is not { ValueKind: JsonValueKind.Object } o || !o.TryGetProperty(name, out var v) || v.ValueKind == JsonValueKind.Null) return perks;
        if (v.ValueKind != JsonValueKind.Object) throw new ArgumentException($"{name} must be an object of trait keys and levels.");
        foreach (var kv in v.EnumerateObject())
        {
            if (kv.Value.ValueKind != JsonValueKind.Number || !kv.Value.TryGetInt32(out int lvl))
                throw new ArgumentException($"The level of {kv.Name} must be a whole number.");
            if (lvl != 0) perks[kv.Name] = lvl;
        }
        return perks;
    }

    /// Reglas de CustomRace.IsValidCustomRace (puntaje ≤ PERK_MAX_SCORE e IsValidPerkConfig), con un error por problema.
    private static CustomRaceValidationDto PartidaValidar(string? stereotypeKey, Dictionary<string, int> perks)
    {
        var errors = new List<string>();
        var st = stereotypeKey == null ? null : SerializedData<RaceType>.Get(stereotypeKey);
        if (string.IsNullOrEmpty(stereotypeKey)) errors.Add("Choose a race appearance.");
        else if (st == null || st.isCustom || st.type != MajorCivilization.TYPE || !st.isAvailable) errors.Add($"Unknown race appearance: {stereotypeKey}.");

        int score = 0;
        var validos = new Dictionary<string, int>();
        foreach (var (key, lvl) in perks)
        {
            var perk = SerializedData<RacialPerk>.Has(key) ? SerializedData<RacialPerk>.Get(key) : null;
            if (perk == null) { errors.Add($"Unknown trait: {key}."); continue; }
            if (lvl < 0 || lvl >= perk.levels.Count) { errors.Add($"Invalid level {lvl} for trait {PartidaLoc(perk.category)}."); continue; }
            score += perk.GetLevelScore(lvl);
            validos[key] = lvl;
        }
        if (score > Civilization.PERK_MAX_SCORE)
            errors.Add($"The traits cost {score} points; the maximum is {Civilization.PERK_MAX_SCORE}.");
        var vistos = new HashSet<string>();
        foreach (var (key, lvl) in validos)
        {
            var perk = SerializedData<RacialPerk>.Get(key);
            foreach (var ex in perk.Exclusions)
            {
                if (!validos.TryGetValue(ex.key, out int otro) || otro <= 0) continue;
                string par = string.CompareOrdinal(key, ex.key) < 0 ? key + "|" + ex.key : ex.key + "|" + key;
                if (!vistos.Add(par)) continue;
                errors.Add($"{PartidaFmt(perk.GetLevelName(lvl), perk.GetLevelDescriptionParameter(lvl))} and " +
                           $"{PartidaFmt(ex.GetLevelName(otro), ex.GetLevelDescriptionParameter(otro))} cannot be combined.");
            }
        }
        // Comprobación final con la clase del juego, por si las reglas cambian con un mod
        if (errors.Count == 0 && !new CustomRace { key = stereotypeKey + "_custom", stereotypeKey = stereotypeKey, perks = validos }.IsValidCustomRace())
            errors.Add("Invalid trait combination.");
        return new CustomRaceValidationDto(score, Civilization.PERK_MAX_SCORE, errors.Count == 0, errors);
    }

    private sealed record PartidaRazaArchivo(string Key, string Name, string EmperorName, string StereotypeKey, Dictionary<string, int> Perks);

    /// Razas válidas del archivo; Danado = no se pudo leer entero o traía registros inválidos (Aviso lo explica).
    private sealed record PartidaCatalogoLeido(List<PartidaRazaArchivo> Razas, string? Aviso, bool Danado);

    private static PartidaCatalogoLeido PartidaRazasLeer()
    {
        if (!File.Exists(PartidaRazasArchivo)) return new(new(), null, false);
        List<PartidaRazaArchivo?>? leidas;
        try { leidas = JsonSerializer.Deserialize<List<PartidaRazaArchivo?>>(File.ReadAllText(PartidaRazasArchivo), PartidaJson); }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[MooServer] custom_races.json dañado: {ex.Message}");
            leidas = null;
        }
        if (leidas == null)
            return new(new(), "The saved custom races file is damaged. It will be backed up before the next change.", true);
        var razas = new List<PartidaRazaArchivo>();
        int malas = 0;
        foreach (var r in leidas)
        {
            if (r == null || string.IsNullOrWhiteSpace(r.Key) || string.IsNullOrWhiteSpace(r.StereotypeKey)) { malas++; continue; }
            razas.Add(r with { Name = r.Name ?? string.Empty, EmperorName = r.EmperorName ?? string.Empty, Perks = r.Perks ?? new() });
        }
        return malas == 0 ? new(razas, null, false)
            : new(razas, $"{malas} damaged custom race entr{(malas == 1 ? "y was" : "ies were")} skipped. The file will be backed up before the next change.", true);
    }

    /// Escritura atómica con temporal único; si el archivo estaba dañado, antes se copia a «custom_races.json.damaged-<fecha>».
    private static void PartidaRazasEscribir(List<PartidaRazaArchivo> razas, bool danado)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(PartidaRazasArchivo)!);
        if (danado && File.Exists(PartidaRazasArchivo))
        {
            string copia = $"{PartidaRazasArchivo}.damaged-{DateTime.Now:yyyyMMdd-HHmmss}";
            File.Copy(PartidaRazasArchivo, copia, overwrite: false);
            Console.Error.WriteLine($"[MooServer] custom_races.json dañado: copia de resguardo en {copia}");
        }
        PartidaEscribirAtomico(PartidaRazasArchivo, System.Text.Encoding.UTF8.GetBytes(JsonSerializer.Serialize(razas, PartidaJson)));
    }

    /// Temporal oculto de nombre único y creación exclusiva en la misma carpeta, y reemplazo con rename.
    private static void PartidaEscribirAtomico(string destino, byte[] datos)
    {
        string tmp = PartidaTemporal(destino);
        try
        {
            using (var fs = new FileStream(tmp, FileMode.CreateNew, FileAccess.Write)) fs.Write(datos);
            File.Move(tmp, destino, overwrite: true);
        }
        finally { if (File.Exists(tmp)) File.Delete(tmp); }
    }

    private static string PartidaTemporal(string destino) =>
        Path.Combine(Path.GetDirectoryName(destino)!, $".{Path.GetFileName(destino)}.{Guid.NewGuid():N}.tmp");

    private static CustomRaceDto PartidaRazaDto(PartidaRazaArchivo r, bool readOnly = false)
    {
        var st = SerializedData<RaceType>.Get(r.StereotypeKey);
        int score = r.Perks.Sum(kv => SerializedData<RacialPerk>.Has(kv.Key) ? SerializedData<RacialPerk>.Get(kv.Key).GetLevelScore(kv.Value) : 0);
        return new CustomRaceDto(r.Key, r.Name, r.EmperorName, r.StereotypeKey, st == null ? null : RaceColorHex(st), r.Perks, score, readOnly);
    }

    /// La raza que el original guarda con SWFCustomRacePopup.SavePerks: «emperador|índice|rasgo|nivel|…», con el índice
    /// (desde 0) en la lista de razas mayores de Fill (p. ej. 5 = Meklar con «CB-715»). Solo lectura.
    private static PartidaRazaArchivo? PartidaRazaUcp()
    {
        try
        {
            string text = UserSettings.GetSettings(UserSettings.Type.UCP).GetString("custom_race", string.Empty) ?? string.Empty;
            var parts = text.Split('|');
            if (parts.Length < 2 || !int.TryParse(parts[1], out int idx)) return null;
            var razas = PartidaRazasBase();
            if (idx < 0 || idx >= razas.Count) return null;
            var perks = new Dictionary<string, int>();
            for (int i = 2; i + 1 < parts.Length; i += 2)
            {
                if (!SerializedData<RacialPerk>.Has(parts[i]) || !int.TryParse(parts[i + 1], out int lvl)) continue;
                var perk = SerializedData<RacialPerk>.Get(parts[i]);
                if (lvl > 0 && lvl < perk.levels.Count) perks[parts[i]] = lvl;
            }
            var st = razas[idx];
            return new PartidaRazaArchivo(PartidaUcpKey, PartidaLoc(st.name), parts[0], st.key, perks);
        }
        catch { return null; }
    }

    private static List<CustomRaceDto> PartidaRazasListar()
    {
        var list = PartidaRazasLeer().Razas.Select(r => PartidaRazaDto(r)).ToList();
        if (PartidaRazaUcp() is { } ucp) list.Add(PartidaRazaDto(ucp, readOnly: true));
        return list;
    }

    private static CustomRaceDto PartidaRazaGuardar(JsonElement? p)
    {
        string? key = Program.GetString(p, "key");
        if (key == PartidaUcpKey) throw new InvalidOperationException("This custom race comes from the original game and is read-only.");
        string stereotype = Program.GetString(p, "stereotypeKey") ?? string.Empty;
        var perks = PartidaPerks(p, "perks");
        var val = PartidaValidar(stereotype, perks);
        if (!val.Valid) throw new InvalidOperationException(string.Join(" ", val.Errors));
        var st = SerializedData<RaceType>.Get(stereotype);
        string name = Program.GetString(p, "name")?.Trim() is { Length: > 0 } nm ? nm : PartidaLoc(st.name);
        string emperor = Program.GetString(p, "emperorName")?.Trim() is { Length: > 0 } em ? em : PartidaEmperador(st);

        var cat = PartidaRazasLeer();
        var razas = cat.Razas;
        int i = key == null ? -1 : razas.FindIndex(r => r.Key == key);
        if (key != null && i < 0) throw new InvalidOperationException($"Custom race not found: {key}.");
        var raza = new PartidaRazaArchivo(key ?? "custom_" + Guid.NewGuid().ToString("N")[..8], name, emperor, stereotype,
            perks.Where(kv => kv.Value > 0).ToDictionary(kv => kv.Key, kv => kv.Value));
        if (i >= 0) razas[i] = raza; else razas.Add(raza);
        PartidaRazasEscribir(razas, cat.Danado);
        return PartidaRazaDto(raza);
    }

    private static object PartidaRazaBorrar(string key)
    {
        if (key == PartidaUcpKey) throw new InvalidOperationException("This custom race comes from the original game and is read-only.");
        var cat = PartidaRazasLeer();
        bool ok = cat.Razas.RemoveAll(r => r.Key == key) > 0;
        if (ok) PartidaRazasEscribir(cat.Razas, cat.Danado);
        return new { ok };
    }

    // MARK: - new_game

    // Lectores de new_game: ausente o null = omitido (valor por defecto); de otro tipo = error, antes de tocar la sesión
    private static JsonElement? PartidaCampo(JsonElement? obj, string name) =>
        obj is { ValueKind: JsonValueKind.Object } o && o.TryGetProperty(name, out var v) && v.ValueKind != JsonValueKind.Null ? v : null;

    private static string? PartidaStr(JsonElement? obj, string name) => PartidaCampo(obj, name) is not { } v ? null
        : v.ValueKind == JsonValueKind.String ? v.GetString() : throw new ArgumentException($"{name} must be a string.");

    private static bool PartidaBool(JsonElement? obj, string name, bool fallback) => PartidaCampo(obj, name) is not { } v ? fallback
        : v.ValueKind is JsonValueKind.True or JsonValueKind.False ? v.GetBoolean() : throw new ArgumentException($"{name} must be true or false.");

    private static int? PartidaInt(JsonElement? obj, string name) => PartidaCampo(obj, name) is not { } v ? null
        : v.ValueKind == JsonValueKind.Number && v.TryGetInt32(out int n) ? n
        : throw new ArgumentException($"{name} must be a whole number between {int.MinValue} and {int.MaxValue}.");

    private static JsonElement? PartidaObj(JsonElement? p, string name) => PartidaCampo(p, name) is not { } v ? null
        : v.ValueKind == JsonValueKind.Object ? v : throw new ArgumentException($"{name} must be an object.");

    private static List<string>? PartidaLista(JsonElement? p, string name)
    {
        if (PartidaCampo(p, name) is not { } v) return null;
        if (v.ValueKind != JsonValueKind.Array) throw new ArgumentException($"{name} must be a list of race keys.");
        var lista = new List<string>();
        foreach (var e in v.EnumerateArray())
            lista.Add(e.ValueKind == JsonValueKind.String && !string.IsNullOrEmpty(e.GetString()) ? e.GetString()!
                : throw new ArgumentException($"{name}[{lista.Count}] must be a race key (use \"race_random\" for a random race)."));
        return lista;
    }

    private static string PartidaBase(string raceKey) =>
        raceKey.Contains("_custom") ? raceKey.Substring(0, raceKey.IndexOf("_custom", StringComparison.Ordinal)) : raceKey;

    /// Como Client.CreateSinglePlayer + SWFMatchSetup + Server.StartGame: valida todo antes de tocar la partida actual,
    /// arma el ConfigGame (con la raza personalizada en config.customRaces, que viaja en el save), crea los jugadores
    /// con «race_random» donde corresponde y los resuelve con ReplaceRandomCivs (semilla de la galaxia), como el original.
    private GalaxySnapshot PartidaNueva(JsonElement? p)
    {
        var razasBase = PartidaRazasBase().Where(r => r.isAvailable).ToList();
        bool EsRazaJugable(string k) => razasBase.Any(r => r.key == k);

        // --- Configuración (los mismos valores por defecto que setup_options)
        var c = PartidaConfigBase();
        string? model = PartidaStr(p, "galaxyModel"), size = PartidaStr(p, "galaxySize");
        if (size != null && model == null)
            model = PartidaModelos().FirstOrDefault(m => m.GalaxySizes.Any(s => s.Key == size))?.key   // clientes que solo mandan el tamaño
                ?? throw new ArgumentException($"Unknown galaxy size: {size}.");
        if (model != null)
        {
            var gt = PartidaModelos().FirstOrDefault(m => m.key == model) ?? throw new ArgumentException($"Unknown galaxy type: {model}.");
            c.galaxyModel = model;
            c.galaxySize = size ?? gt.GalaxySizes[0].Key;   // OnGalaxyTypeChanged elige el primer tamaño
        }
        var tam = PartidaTamano(c.galaxyModel, c.galaxySize) ?? throw new ArgumentException($"Galaxy size {c.galaxySize} does not belong to {c.galaxyModel}.");

        string Opcion<T>(string param, string actual) where T : SerializedData<T>, new()
        {
            string? v = PartidaStr(p, param);
            if (v == null) return actual;
            return SerializedData<T>.Has(v) ? v : throw new ArgumentException($"Unknown {param}: {v}.");
        }
        c.galaxyAge = Opcion<GalaxyAge>("galaxyAge", c.galaxyAge);
        c.startPoint = Opcion<GameStartPoint>("startPoint", c.startPoint);
        c.planetaryDensity = Opcion<PlanetDensityPackage>("planetaryDensity", c.planetaryDensity);
        c.difficulty = Opcion<Difficulty>("difficulty", c.difficulty);
        if (PartidaStr(p, "gameSpeed") != null)
        {
            c.gameSpeed = Opcion<GameSpeed>("gameSpeed", c.gameSpeed);
            PartidaAplicarRitmo(c);
        }
        // Cambiar una velocidad suelta pasa el ritmo a «definido por el usuario» (OnResearchSpeedChanged, etc.)
        string rs = Opcion<ResearchSpeed>("researchSpeed", c.researchSpeed), ps = Opcion<ProductionSpeed>("productionSpeed", c.productionSpeed),
               gs = Opcion<PopulationGrowthSpeed>("populationGrowthSpeed", c.populationGrowthSpeed);
        if (rs != c.researchSpeed || ps != c.productionSpeed || gs != c.populationGrowthSpeed)
        {
            c.researchSpeed = rs; c.productionSpeed = ps; c.populationGrowthSpeed = gs;
            c.gameSpeed = SerializedData<GameSpeed>.ToArray().First(g => g.isUserDefined).key;
        }
        c.allowPirates = PartidaBool(p, "allowPirates", c.allowPirates);
        c.allowMonsters = PartidaBool(p, "allowMonsters", c.allowMonsters);
        c.allowRandomEvents = PartidaBool(p, "allowRandomEvents", c.allowRandomEvents);
        c.allowIndependentPlanets = PartidaBool(p, "allowIndependentPlanets", c.allowIndependentPlanets);
        c.allowPerks = PartidaBool(p, "allowPerks", c.allowPerks);
        c.spawnEarlyGamePlanets = PartidaBool(p, "spawnEarlyGamePlanets", c.spawnEarlyGamePlanets);
        c.useAntaransVictoryCondition = PartidaBool(p, "antarans", c.useAntaransVictoryCondition);
        if (PartidaObj(p, "victory") is { } vic)
        {
            c.useEconomicCondition = PartidaBool(vic, "economic", c.useEconomicCondition);
            c.useDiplomaticCondition = PartidaBool(vic, "diplomatic", c.useDiplomaticCondition);
            c.useScientificCondition = PartidaBool(vic, "technological", c.useScientificCondition);
            c.useExcellenceCondition = PartidaBool(vic, "excellence", c.useExcellenceCondition);
            c.maxTurns = PartidaInt(vic, "maxTurns") ?? c.maxTurns;
            if (c.maxTurns < 1) throw new ArgumentException("victory.maxTurns must be positive.");
        }
        c.allowTacticalCombat = false;           // el port resuelve todo el combate automáticamente
        c.firstTacticalCommandedCombat = false;
        // Sin semilla, SWFMatchSetup.RandomizeSeed (0..65535); una semilla que no cabe en Int32 es un error, no «al azar»
        c.galaxySeed = PartidaInt(p, "seed") ?? (int)Math.Round(Random.Shared.NextDouble() * 65535);
        PartidaBool(p, "autoPlay", false); PartidaBool(p, "revealAll", false); PartidaStr(p, "playerName");   // validar antes de cambiar nada
        c.buildRandomized = true;
        c.maxPlayers = Math.Min(tam.MaxPlayerCount, razasBase.Count);   // OnGalaxySizeChanged → SetMaxPlayers

        // --- Raza del jugador
        ConfigGame.ConfigCustomRace? custom = null;
        string raceKey;
        if (PartidaObj(p, "customRace") is { } cr)
        {
            string st = PartidaStr(cr, "stereotypeKey") ?? string.Empty;
            var perks = PartidaPerks(cr, "perks");
            var val = PartidaValidar(st, perks);
            if (!val.Valid) throw new ArgumentException("Invalid custom race: " + string.Join(" ", val.Errors));
            var stRace = SerializedData<RaceType>.Get(st);
            custom = new ConfigGame.ConfigCustomRace
            {
                stereotypeRaceKey = st,
                raceKey = st + "_custom",
                raceName = stRace.name,   // SWFCustomRacePopup.OnDoneClicked guarda el nombre de la raza base
                emperorName = PartidaStr(cr, "emperorName")?.Trim() is { Length: > 0 } em ? em : PartidaEmperador(stRace),
                racialPerksConfig = perks.Where(kv => kv.Value > 0).ToDictionary(kv => kv.Key, kv => kv.Value)
            };
            raceKey = custom.raceKey;
        }
        else
        {
            raceKey = PartidaStr(p, "raceKey") ?? "race_random";
            if (raceKey != "race_random" && !EsRazaJugable(raceKey)) throw new ArgumentException($"Unknown race: {raceKey}.");
        }

        // --- Rivales: por defecto los recomendados del tamaño (OnGalaxySizeChanged → OnPlayersQtyChanged)
        int maxRivales = c.maxPlayers - 1;
        int rivales = Math.Clamp(PartidaInt(p, "opponents") ?? tam.RecommendedPlayerCount - 1, 1, maxRivales);
        var rivalesRazas = PartidaLista(p, "opponentRaces");
        if (rivalesRazas != null && rivalesRazas.Count != rivales)
            throw new ArgumentException($"opponentRaces has {rivalesRazas.Count} entries but opponents is {rivales} (maximum {maxRivales} for this galaxy size).");
        rivalesRazas ??= Enumerable.Repeat("race_random", rivales).ToList();
        var usadas = new HashSet<string>();
        if (raceKey != "race_random") usadas.Add(PartidaBase(raceKey));
        foreach (var r in rivalesRazas.Where(r => r != "race_random"))
        {
            if (!EsRazaJugable(r)) throw new ArgumentException($"Unknown opponent race: {r}.");
            if (!usadas.Add(r)) throw new ArgumentException($"Race {PartidaLoc(SerializedData<RaceType>.Get(r).name)} is already taken by another player.");
        }

        // --- A partir de aquí se reemplaza la partida actual; si la generación falla, se repone la anterior
        var previa = PartidaCapturar();
        try
        {
            return PartidaCrear(p, c, custom, raceKey, rivalesRazas);
        }
        catch (Exception ex)
        {
            PartidaReponer(previa);
            Console.Error.WriteLine($"[MooServer] new_game falló: {ex}");
            Console.Error.WriteLine($"[MooServer] new_game: {c.galaxyModel}, {c.galaxySize}, seed {c.galaxySeed}");
            // Menos sistemas que planetas independientes por ubicar: la app prueba con otra semilla
            if (ex.TargetSite?.Name == "ChooseMinorCivSystems") throw new RpcCodeException("no_room");
            throw new InvalidOperationException(PartidaModsSin5X
                ? "The galaxy could not be created with the active mods. Check Mods or try another seed."
                : $"The galaxy could not be created with seed {c.galaxySeed}. Try another seed or another galaxy.");
        }
    }

    private GalaxySnapshot PartidaCrear(JsonElement? p, ConfigGame c, ConfigGame.ConfigCustomRace? custom, string raceKey, List<string> rivalesRazas)
    {
        RaceType.ClearCustomRaces();   // Client.InitGame: sin las razas personalizadas de la partida anterior
        var server = new Server(Guid.NewGuid().ToString());
        typeof(Client).GetField("universe", BindingFlags.Instance | BindingFlags.NonPublic)!.SetValue(_client, server.universe);
        server.config = c;
        if (custom != null) c.customRaces.Add(custom);
        server.UpdateCustomRaces();   // config.LoadCustomRaces: registra «<raza>_custom» en SerializedData<RaceType>
        _client.config = c;

        var humanPlayer = new Player(PlayerType.Player)
        {
            ready = true,
            status = PlayerStatus.Connected,
            name = "",
            raceKey = raceKey,
            connectionID = NetworkLayer.LocalClientConnectionID,
            isHost = true
        };
        server.players.Add(humanPlayer.playerID, humanPlayer);
        foreach (var r in rivalesRazas)
        {
            int antes = server.players.Count;
            server.CreateAIPlayer(r == "race_random" ? null : r, bBroadcast: false);
            if (server.players.Count == antes) throw new InvalidOperationException($"Could not add the opponent {r}.");
        }
        server.ReplaceRandomCivs(bBroadcast: false);
        if (c.allowPirates) server.CreateAIPlayer(PirateCivilization.RACE_KEY, bBroadcast: false);
        if (c.allowMonsters) server.CreateAIPlayer(MonsterCivilization.RACE_KEY, bBroadcast: false);
        if (c.useAntaransVictoryCondition) server.CreateAIPlayer(AntaranCivilization.RACE_KEY, bBroadcast: false);
        server.CreateAIPlayer(OrionCivilization.RACE_KEY, bBroadcast: false);

        // Nombre del jugador: el pedido o el líder de la raza (ya resuelta si era al azar)
        var raza = SerializedData<RaceType>.Get(humanPlayer.raceKey);
        humanPlayer.name = PartidaStr(p, "playerName")?.Trim() is { Length: > 0 } pn ? pn : PartidaEmperador(raza);

        _localPlayerId = humanPlayer.playerID;
        server.universe.SetLocalPlayerID(humanPlayer.playerID);

        var gm = AdvancedGalaxyGenerator.GetGalaxyModel(c.galaxyModel, c.galaxySize);
        gm.GetType().GetMethod("LoadBakedData", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public)!.Invoke(gm, null);

        PartidaCompletarBiomas();
        server.CreateUniverse();
        var u = server.universe;
        u.allowTacticalCombat = false;   // Universe.Build lo deja siempre en true
        u.AddAIPlayers();
        u.EnableAutoPlay(humanPlayer.playerID, PartidaBool(p, "autoPlay", false));
        u.isStarted = true;
        u.SetMessageListener(new LambdaMessageReceiver(OnUniverseMessage));
        server.SetState(ServerState.PlayersStage);

        _server = server;
        _universe = u;
        _loadedSavegame = null;
        ColaTodas().Clear();   // la cola extendida era de la partida anterior
        _adaPuestos.Clear();
        PartidaRelojNuevo(0);
        DrainNetworkPackets();
        AdaColoniasNuevas(RequireLocalCiv());

        PartidaFallaPrueba("new_game");
        var snap = GetGalaxySnapshot(PartidaBool(p, "revealAll", false)) with { AutosaveFailed = false };   // como en load_save
        _pausa = null;   // la pausa (y su universo) era de la partida anterior
        FinPartidaAlInstalar(u);   // sin fallos posibles después: civilizaciones vivas y registro de mensajes de la partida nueva
        return snap;
    }

    // MARK: - Estado de la sesión (se repone entero si falla una carga o una partida nueva)

    private int _basePlayTime;   // TimelineManager.basePlayTime: segundos de juego que trae el save cargado

    private sealed record PartidaEstado(Universe? ClientUniverse, ConfigGame? Config, object? ServerSelf, Server? Srv, Universe? Uni,
        Savegame? Sg, int LocalId, Dictionary<int, List<ColaExtItem>> Cola, Universe? ColaUni, int BasePlay, System.Diagnostics.Stopwatch? Reloj,
        FinEstado Fin,   // fin de partida y registro de mensajes (GameSession.FinPartida.cs)
        List<string> Objetivos, Universe? ObjetivosUni, List<int> Limpias, Universe? LimpiasDe, Dictionary<int, string> Puestos);   // plan de investigación (GameSession.Investigacion.cs)

    private static readonly FieldInfo PartidaCampoUniverso = typeof(Client).GetField("universe", BindingFlags.Instance | BindingFlags.NonPublic)!;
    private static readonly FieldInfo? PartidaCampoServidor = typeof(Server).GetField("self", BindingFlags.Static | BindingFlags.NonPublic);

    private PartidaEstado PartidaCapturar() => new(
        (Universe?)PartidaCampoUniverso.GetValue(_client), _client.config, PartidaCampoServidor?.GetValue(null), _server, _universe,
        _loadedSavegame, _localPlayerId, _colaExt.ToDictionary(kv => kv.Key, kv => kv.Value.ToList()), _colaUniverse, _basePlayTime, _client.playTime, FinPartidaCapturar(),
        _invObjetivos.ToList(), _invUniverse, _adaLimpias.ToList(), _adaLimpiasDe, new(_adaPuestos));

    private void PartidaReponer(PartidaEstado e)
    {
        RaceType.ClearCustomRaces();
        e.Config?.LoadCustomRaces();
        PartidaCampoUniverso.SetValue(_client, e.ClientUniverse);
        PartidaCampoServidor?.SetValue(null, e.ServerSelf);
        _client.config = e.Config;
        _server = e.Srv;
        _universe = e.Uni;
        _loadedSavegame = e.Sg;
        _localPlayerId = e.LocalId;
        _colaExt.Clear();
        foreach (var (k, v) in e.Cola) _colaExt[k] = v;
        _colaUniverse = e.ColaUni;
        _basePlayTime = e.BasePlay;
        _client.playTime = e.Reloj;
        FinPartidaReponer(e.Fin);
        _invObjetivos.Clear();
        _invObjetivos.AddRange(e.Objetivos);
        _invUniverse = e.ObjetivosUni;
        _adaLimpias.Clear();
        _adaLimpias.UnionWith(e.Limpias);
        _adaLimpiasDe = e.LimpiasDe;
        _adaPuestos.Clear();
        foreach (var (k, v) in e.Puestos) _adaPuestos[k] = v;
        if (_universe != null) AdaColoniasNuevas(RequireLocalCiv());   // el registro de colonias vistas quedó con las de la partida que falló
    }

    /// MOO_FALLA_PRUEBA=new_game|load_save (solo pruebas): falla al final, con la partida nueva ya instalada, para probar la reposición.
    private static void PartidaFallaPrueba(string metodo)
    {
        if (Environment.GetEnvironmentVariable("MOO_FALLA_PRUEBA") == metodo) throw new InvalidOperationException($"Falla de prueba en {metodo}.");
    }

    /// Client.StartGame arranca playTime de cero; TimelineManager.Load fija basePlayTime con lo que trae el save.
    private void PartidaRelojNuevo(int basePlayTime)
    {
        _basePlayTime = basePlayTime;
        _client.playTime = System.Diagnostics.Stopwatch.StartNew();
    }

    /// Savegame.GetTurnStats sin Client.Get().playTime ni TimelineManager.Get() (singleton de Unity que el servidor no tiene).
    private TurnStats PartidaTurnStats(Civilization? c)
    {
        var s = new TurnStats();
        if (c == null || !c.IsAlive) return s;
        s.credits = c.billionCredits;
        s.population = c.GetTotalPopulation();
        s.colonies = c.Colonies.Count;
        s.army = c.GetMilitaryRating();
        s.warfronts = c.GetCivilizationsAtWarWith().Count;
        s.knownRaces = c.GetKnownMajorCivilizationsCount();
        s.score = c is MajorCivilization m ? m.GetScore().GetTotalScore() : 0;
        s.playTime = _basePlayTime + (int)(_client.playTime?.Elapsed.TotalSeconds ?? 0);
        if (c.universe.interstellarStockExchanges.TryGetValue(c.ID, out var ise))
        {
            s.gmf_shares = ise.gmfShares;
            s.gmf_share_percentage = ise.gmfShares == 0 ? 0f : (float)ise.gmfShares / c.universe.GetGSMTotalShares();
            s.gdp = c.universe.GetGEOPercentage(c);
            s.gdp_raw = ise.GetGDP();
        }
        return s;
    }

    // MARK: - Saves

    private static string PartidaRazaCarpeta(string? raceKey, ConfigGame? cfg)
    {
        if (raceKey == null) return "UNKNOWN";
        string st = cfg?.customRaces?.FirstOrDefault(x => x.raceKey == raceKey)?.stereotypeRaceKey ?? PartidaBase(raceKey);
        return ResolveRaceAssetFolder(SerializedData<RaceType>.Get(st));
    }

    /// list_saves: lo de siempre más raza, color, imperio, fecha de juego, tamaño y dificultad (todo sale del Savegame, sin el universo).
    /// Carpeta de trabajo de los saves: la indicada (absoluta) o la de saves del juego; sin barra final.
    private static string PartidaCarpeta(string? directory)
    {
        if (string.IsNullOrWhiteSpace(directory)) return DefaultSavesDir;
        if (!Path.IsPathRooted(directory)) throw new ArgumentException($"directory must be an absolute path: {directory}");
        return Path.GetFullPath(directory).TrimEnd('/');
    }

    // list_saves lee y descomprime cada save: se reutiliza lo leído mientras no cambien ruta, tamaño ni fecha de modificación
    private static readonly Dictionary<string, (long Len, DateTime Mod, SaveFileInfoDto Dto)> _partidaSavesCache = new();

    private static List<SaveFileInfoDto> PartidaListarSaves(string? directory)
    {
        string dir = PartidaCarpeta(directory);
        var result = new List<SaveFileInfoDto>();
        if (!Directory.Exists(dir)) return result;
        foreach (var file in Directory.GetFiles(dir, "*.save").OrderByDescending(File.GetLastWriteTimeUtc))
        {
            var fi = new FileInfo(file);
            if (_partidaSavesCache.TryGetValue(fi.FullName, out var hit) && hit.Len == fi.Length && hit.Mod == fi.LastWriteTimeUtc)
            {
                result.Add(hit.Dto);
                continue;
            }
            Savegame? sg = null;
            try
            {
                byte[] raw = File.ReadAllBytes(file);
                if (raw.Length >= 4)
                {
                    byte[] sgBytes = LZ4Codec.Decode32(raw, 4, raw.Length - 4, BitConverter.ToInt32(raw, 0));
                    ObjectBase.bSerializingGame = true;
                    try { using var ms = new MemoryStream(sgBytes); sg = GameSerializer.FromStream<Savegame>(ms); }
                    finally { ObjectBase.bSerializingGame = false; }
                }
            }
            catch { sg = null; }

            string? raceName = null, colorHex = null, empire = null, played = null, sizeName = null, diffName = null, folder = null, leader = null, modelName = null;
            if (sg != null)
            {
                try
                {
                    string? st = sg.localRaceKey == null ? null
                        : sg.config?.customRaces?.FirstOrDefault(x => x.raceKey == sg.localRaceKey)?.stereotypeRaceKey ?? PartidaBase(sg.localRaceKey);
                    var race = st == null ? null : SerializedData<RaceType>.Get(st);
                    if (race != null)
                    {
                        raceName = PartidaLoc(race.name);
                        colorHex = RaceColorHex(race);
                        empire = string.IsNullOrEmpty(race.empireName) ? null : PartidaLoc(race.empireName);
                        folder = ResolveRaceAssetFolder(race);
                        leader = PartidaEmperador(race);
                    }
                    // Raza personalizada: su nombre y su líder, no los de la raza base
                    if (sg.config?.customRaces?.FirstOrDefault(x => x.raceKey == sg.localRaceKey) is { } propia)
                    {
                        if (!string.IsNullOrWhiteSpace(propia.raceName)) raceName = PartidaLoc(propia.raceName);
                        if (!string.IsNullOrWhiteSpace(propia.emperorName)) leader = PartidaLoc(propia.emperorName);
                    }
                    if (sg.lastTimePlayed > 0) played = DateTime.FromFileTime(sg.lastTimePlayed).ToString("O");
                    var tam = PartidaTamano(sg.config?.galaxyModel, sg.config?.galaxySize);
                    if (tam != null) sizeName = PartidaLoc(tam.Name);
                    if (sg.config?.galaxyModel is { } gm && SerializedData<GalaxyType>.Get(gm) is { } modelo) modelName = PartidaLoc(modelo.Name);
                    if (sg.config?.difficulty is { } d && SerializedData<Difficulty>.Get(d) is { } diff) diffName = PartidaLoc(diff.name);
                }
                catch { }
            }
            var dto = new SaveFileInfoDto(fi.Name, fi.FullName, fi.Length, fi.LastWriteTimeUtc.ToString("O"), sg?.lastTurn, sg?.localRaceKey,
                sg == null ? null : $"{sg.versionMajor}.{sg.versionMinor} (rev {sg.revision})", sg == null ? null : sg.mods?.Count ?? 0,
                raceName, folder, colorHex, empire, played, sizeName, diffName, Readable: sg?.config != null && sg.lastTurnData != null,
                PlayTimeSeconds: sg?.lastTurnStats?.playTime,
                FirstTimePlayed: sg?.firstTimePlayed > 0 ? DateTime.FromFileTime(sg.firstTimePlayed).ToString("O") : null,
                Colonies: sg?.lastTurnStats?.colonies, Score: sg?.lastTurnStats?.score, LeaderName: leader, GalaxyModelName: modelName);
            _partidaSavesCache[fi.FullName] = (fi.Length, fi.LastWriteTimeUtc, dto);
            result.Add(dto);
        }
        return result;
    }

    /// save_game {path?, name?, directory?, overwrite?}: sin path ni name usa el nombre de SWFInGameSave.FillScreen
    /// («<Imperio>-<yyyyMMdd>-<turno>»); si el archivo existe y overwrite no es true, el error es "exists".
    /// Destino único: una ruta absoluta directamente dentro de la carpeta (directory o la de saves), como delete_save.
    /// En la carpeta de saves del juego «default» queda reservado (TimelineManager.Save: el autoguardado del original), y en cualquiera
    /// los que empiezan con «autosave»: error "reserved".
    private object PartidaGuardar(JsonElement? p)
    {
        var u = RequireUniverse();
        string dir = PartidaCarpeta(Program.GetString(p, "directory"));
        string? path = Program.GetString(p, "path");
        string full;
        if (!string.IsNullOrWhiteSpace(path))
            full = Path.GetFullPath(Path.IsPathRooted(path) ? path : Path.Combine(dir, path));
        else
        {
            string name = Program.GetString(p, "name")?.Trim() is { Length: > 0 } nm
                ? nm
                : $"{RequireLocalCiv().Name}-{DateTime.Now:yyyyMMdd}-{u.turn}";
            if (name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 || name.Contains('/') || name.StartsWith('.'))
                throw new ArgumentException("The save name contains characters that are not allowed.");
            // El archivo temporal y el .moomac.json alargan el nombre, y el disco admite 255 bytes
            if (System.Text.Encoding.UTF8.GetByteCount(name) > 190)
                throw new ArgumentException("The save name is too long.");
            full = Path.GetFullPath(Path.Combine(dir, name));
        }
        if (!full.EndsWith(".save", StringComparison.OrdinalIgnoreCase)) full += ".save";
        if (Path.GetDirectoryName(full)?.TrimEnd('/') != dir)
            throw new ArgumentException($"Saves can only be written directly in {dir}: {full}");
        string baseName = Path.GetFileNameWithoutExtension(full).Trim();
        if (dir == DefaultSavesDir && baseName.Equals("default", StringComparison.OrdinalIgnoreCase)
            || baseName.StartsWith("autosave", StringComparison.OrdinalIgnoreCase))   // la rotación los pisa (GameSession.Autosave.cs)
            throw new RpcCodeException("reserved");
        bool overwrite = Program.GetBool(p, "overwrite", false);
        if (File.Exists(full) && !overwrite) throw new RpcCodeException("exists");
        return SaveGame(full, overwrite);
    }

    /// delete_save: solo archivos .save de la carpeta indicada (directory, o la de saves si no viene); borra también el .moomac.json.
    private static object PartidaBorrarSave(string path, string? directory)
    {
        // Con directory solo esa carpeta (no también la de saves): una prueba no puede borrar un save real por error
        string permitida = PartidaCarpeta(directory);
        string full = Path.GetFullPath(Path.IsPathRooted(path) ? path : Path.Combine(permitida, path));
        string? padre = Path.GetDirectoryName(full);
        if (!full.EndsWith(".save", StringComparison.OrdinalIgnoreCase) || padre == null || padre.TrimEnd('/') != permitida)
            throw new InvalidOperationException($"Only .save files in the saves folder can be deleted: {full}");
        if (!File.Exists(full)) throw new InvalidOperationException($"The save {Path.GetFileName(full)} no longer exists.");
        File.Delete(full);
        if (File.Exists(full + ".moomac.json")) File.Delete(full + ".moomac.json");
        return new { ok = true, path = full };
    }

    // MARK: - Hall of Fame y Créditos (TimelineManager.GetHallOfFameData / SWFCredits.FillScreen)

    private static readonly string[] PartidaHofDefaults =
    {
        "Rexfelis|RACE_TYPE_MRRSHAN_RACE_NAME|DIFFICULTY_EXTREME|25551",
        "Vaaish|RACE_TYPE_KLACKON_RACE_NAME|DIFFICULTY_VERY_HARD|19235",
        "Spud Dastardly|RACE_TYPE_HUMAN_RACE_NAME|DIFFICULTY_VERY_HARD|17217",
        "Tick-Tock|RACE_TYPE_SAKKRA_RACE_NAME|DIFFICULTY_VERY_EASY|14271",
        "Mystique|RACE_TYPE_DARLOK_RACE_NAME|DIFFICULTY_EASY|12605",
        "Wall-E|RACE_TYPE_MEKLAR_RACE_NAME|DIFFICULTY_HARD|11058",
        "Vincent|RACE_TYPE_BULRATHI_RACE_NAME|DIFFICULTY_AVERAGE|9223",
        "Marvin the Martian|RACE_TYPE_PSILON_RACE_NAME|DIFFICULTY_AVERAGE|7333",
        "Egg Shen|RACE_TYPE_HUMAN_RACE_NAME|DIFFICULTY_EASY|5657",
        "WhatIsSol|RACE_TYPE_SILICOID_RACE_NAME|DIFFICULTY_AVERAGE|3031"
    };

    /// Client.OnGameEnded + TimelineManager.AddHallOfFameScore: la victoria del jugador entra en su lugar entre los diez mejores;
    /// sin archivo se parte de la lista del juego. Como el autoguardado, solo escribe si la app lo armó (nunca en las pruebas). Nunca lanza.
    private void PartidaHofAgregar(MajorCivilization civ, Universe u)
    {
        if (!AsActivo || (_finForzado && Environment.GetEnvironmentVariable("MOO_SAVES_DIR") == null)) return;
        try
        {
            string dir = AsCarpeta(), path = Path.Combine(dir, "HallOfFame.ucp");
            var lista = (File.Exists(path) ? File.ReadAllText(path).Split('^', StringSplitOptions.RemoveEmptyEntries) : PartidaHofDefaults).ToList();
            int score = civ.GetScore().GetTotalScore();
            string nueva = $"{civ.EmperorName}|{civ.race.name}|{u.difficulty.key}|{score}";
            if (lista.Contains(nueva)) return;   // el mismo final, cargado y ganado otra vez
            int lugar = lista.FindIndex(x => int.TryParse(x.Split('|').Last(), out int s) && s < score);
            lista.Insert(lugar < 0 ? lista.Count : lugar, nueva);
            Directory.CreateDirectory(dir);
            PartidaEscribirAtomico(path, System.Text.Encoding.UTF8.GetBytes(string.Join("^", lista.Take(10))));
        }
        catch (Exception ex) { Console.Error.WriteLine($"[MooServer] HallOfFame.ucp not written: {ex.Message}"); }
    }

    /// Lee HallOfFame.ucp desde la carpeta de saves (mismo formato que TimelineManager.ReadHallOfFameData).
    /// Si aún no existe el archivo, devuelve una lista vacía sin fallar.
    private static HallOfFameDto PartidaHallOfFame(string? directory)
    {
        string dir = PartidaCarpeta(directory);
        string path = Path.Combine(dir, "HallOfFame.ucp");
        if (!File.Exists(path)) return new HallOfFameDto(new(), path, false);

        string raw;
        try { raw = File.ReadAllText(path); }
        catch { return new HallOfFameDto(new(), path, false); }
        if (string.IsNullOrWhiteSpace(raw)) return new HallOfFameDto(new(), path, true);

        var races = SerializedData<RaceType>.ToArray();
        var diffs = SerializedData<Difficulty>.ToArray();
        var parsed = new List<(int Order, HallOfFameEntryDto Entry)>();

        int idx = 0;
        foreach (string rec in raw.Split('^', StringSplitOptions.RemoveEmptyEntries))
        {
            var parts = rec.Trim().Split('|');
            if (parts.Length < 4) continue;
            string emperor = parts[0].Trim();
            string rawRace = parts[1].Trim();
            string rawDiff = parts[2].Trim();
            if (!int.TryParse(parts[3].Trim(), out int score)) score = 0;

            var race = races.FirstOrDefault(r =>
                !r.isCustom && (
                    string.Equals(r.name, rawRace, StringComparison.OrdinalIgnoreCase) ||
                    string.Equals(r.key, rawRace, StringComparison.OrdinalIgnoreCase)));
            string raceKey = race?.key ?? rawRace;
            string raceName = race != null ? PartidaLoc(race.name) : PartidaLoc(rawRace);
            string assetFolder = race != null ? ResolveRaceAssetFolder(race) : "UNKNOWN";
            string colorHex = race != null ? RaceColorHex(race) : "#14D5BC";

            var diff = diffs.FirstOrDefault(d =>
                string.Equals(d.key, rawDiff, StringComparison.OrdinalIgnoreCase) ||
                string.Equals(d.name, rawDiff, StringComparison.OrdinalIgnoreCase));
            string diffKey = diff?.key ?? rawDiff;
            string diffName;
            if (diff != null)
            {
                diffName = PartidaLoc(diff.name);
            }
            else
            {
                string upper = rawDiff.ToUpperInvariant();
                string locUpper = PartidaLoc(upper);
                diffName = !string.Equals(locUpper, upper, StringComparison.Ordinal) ? locUpper : PartidaLoc(rawDiff);
            }

            bool isDefault = PartidaHofDefaults.Contains($"{emperor}|{rawRace}|{rawDiff}|{score}", StringComparer.OrdinalIgnoreCase);
            parsed.Add((idx++, new HallOfFameEntryDto(
                Rank: 0,
                EmperorName: emperor,
                RaceKey: raceKey,
                RaceName: raceName,
                RaceAssetFolder: assetFolder,
                ColorHex: colorHex,
                DifficultyKey: diffKey,
                DifficultyName: diffName,
                Score: score,
                IsDefault: isDefault)));
        }

        var ranked = parsed
            .OrderByDescending(x => x.Entry.Score)
            .ThenBy(x => x.Order)
            .Select((x, i) => x.Entry with { Rank = i + 1 })
            .ToList();

        return new HallOfFameDto(ranked, path, true);
    }

    /// Lee Localization/credits.txt igual que SWFCredits.FillScreen (0=TITLE, 1=SUBTITLE, 2=PERSON, 3=CENTER_PERSON).
    private static CreditsDataDto PartidaCredits()
    {
        string path = Path.Combine(MooHeadless.Bridge.HeadlessUnityBridge.StreamingAssetsPath, "Localization", "credits.txt");
        var lines = new List<CreditsLineDto>();
        if (!File.Exists(path)) return new CreditsDataDto(lines, path);

        foreach (string rawLine in File.ReadLines(path))
        {
            string clean = rawLine.Trim('\uFEFF', '\r', '\n');
            int sep = clean.IndexOf('|');
            if (sep <= 0) continue;
            if (!int.TryParse(clean[..sep].Trim(), out int type)) continue;
            string rawText = clean[(sep + 1)..].Trim();
            string text = (type != 2 && type != 3 && !string.IsNullOrEmpty(rawText)) ? PartidaLoc(rawText) : rawText;
            lines.Add(new CreditsLineDto(type, text));
        }

        return new CreditsDataDto(lines, path);
    }
}
