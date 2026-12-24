using System.Text.Json;
using Backend.Core;
using Backend.Civilizations;
using Backend.Galaxy;
using Backend.Settlements;

namespace MooServer;

// Objetos del mapa: estructuras de la Space Factory (NodeDevelopment) en planetas, campos de
// asteroides y puntos de salto, como SettlementsManager/SettlementIcon (modelo en la posición del nodo),
// UUIGalaxyDevelopments (barra de progreso de la obra propia), SWFOverPlanetInfo.ShowHoveringStructureInfo (popup)
// y SWFPlanetBuildingInfo (inspección y desguace de estructuras).

/// Estructura de un nodo. NodeKind: "planet" | "warpgate". Prefab: modelo por raza de ColonyStructureType.structurePrefab
/// (vacío mientras se construye, como fleeticon_build_in_prog; BuildingPrefab es el que tendrá al terminar). Progress/ProgressNext/Eta solo en obras propias sin terminar.
public sealed record MpDevelopmentDto(int Id, int NodeId, int StarId, string NodeKind, int OwnerCivId, string OwnerColorHex,
    bool IsOwn, string StructureKey, string Name, string Icon, string Prefab, bool Completed, bool Building,
    int Eta, float Progress, float ProgressNext, bool IsMilitary, MpPlanetHoverDto Hover,
    bool CanScrap = false, int ScrapValue = 0, float Upkeep = 0, string StructureDescription = "",
    string BuildingPrefab = "");

public sealed partial class GameSession
{
    /// Las 14 razas base y las de mods con estructuras propias: las que tienen su outpost en objetos_mapa.
    private static readonly HashSet<string> BaseStructureRaces = LoadStructureRaces();

    private static HashSet<string> LoadStructureRaces()
    {
        var races = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "alkari", "bulrathi", "darlok", "elerian", "gnolam", "human", "klackon",
            "meklar", "mrrshan", "psilon", "sakkra", "silicoid", "terran", "trilarian"
        };
        string dir = MooPaths.Extracted + "/assets/objetos_mapa";
        if (Directory.Exists(dir))
            foreach (string f in Directory.EnumerateFiles(dir, "*_outpost.png"))
                races.Add(Path.GetFileName(f)[..^"_outpost.png".Length]);
        return races;
    }

    private partial bool TryDispatchObjetos(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "development_scrap":
                result = ObjScrapDevelopment(
                    Program.GetNullableInt(p, "developmentId"),
                    Program.GetNullableInt(p, "nodeId"),
                    Program.GetString(p, "structureKey"),
                    Program.GetBool(p, "revealAll", false));
                return true;
            default:
                result = null;
                return false;
        }
    }

    /// Resuelve un prefijo de raza válido en los assets de estructuras para evitar que razas de mods desaparezcan al terminar.
    private static string ResolveStructureRacePrefix(RaceType? race)
    {
        if (race != null)
        {
            if (!string.IsNullOrWhiteSpace(race.filename) && BaseStructureRaces.Contains(race.filename))
                return race.filename.ToLowerInvariant();
            string assetFolder = ResolveRaceAssetFolder(race);
            if (!string.IsNullOrWhiteSpace(assetFolder) && BaseStructureRaces.Contains(assetFolder))
                return assetFolder.ToLowerInvariant();
            string voiceFolder = ResolveVoiceAssetFolder(race);
            if (!string.IsNullOrWhiteSpace(voiceFolder) && BaseStructureRaces.Contains(voiceFolder))
                return voiceFolder.ToLowerInvariant();
        }
        return "terran";
    }

    /// Descripción y efectos legibles de una estructura de la Space Factory (SWFPlanetBuildingInfo).
    private static string FormatStructureDescription(ColonyStructureType? structure)
    {
        if (structure == null) return string.Empty;
        var parts = new List<string>();
        try
        {
            string desc = MpPlain(MpRich(LocalizeOrRaw(structure.GetDescription())));
            if (!string.IsNullOrWhiteSpace(desc)) parts.Add(desc);
        }
        catch { }
        try
        {
            var stats = structure.GetStats();
            if (stats != null)
            {
                foreach (var rawStat in stats)
                {
                    string stat = MpPlain(MpRich(LocalizeOrRaw(rawStat)));
                    if (!string.IsNullOrWhiteSpace(stat) && !parts.Any(p => p.Contains(stat, StringComparison.OrdinalIgnoreCase)))
                        parts.Add("• " + stat);
                }
            }
        }
        catch { }
        return string.Join("\n", parts);
    }

    /// Desguaza una estructura de la Space Factory (terminada o en obra) del jugador local (SWFPlanetBuildingInfo.OnBuildingScrapped).
    private GalaxySnapshot ObjScrapDevelopment(int? developmentId, int? nodeId, string? structureKey, bool revealAll)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        NodeDevelopment? nodeDev = null;
        if (developmentId.HasValue)
            nodeDev = u.GetObject(developmentId.Value) as NodeDevelopment;
        if (nodeDev == null && nodeId.HasValue)
            nodeDev = (u.GetObject(nodeId.Value) as CelestialBody)?.Settlement as NodeDevelopment;
        if (nodeDev == null || nodeDev.IsDeleted())
            throw new InvalidOperationException("Space factory structure not found.");
        if (nodeDev.Owner?.ID != localCiv.ID)
            throw new InvalidOperationException("Cannot scrap a structure owned by another civilization.");

        ColonyStructureType? st = !string.IsNullOrWhiteSpace(structureKey)
            ? SerializedData<ColonyStructureType>.Get(structureKey)
            : null;
        if (st == null || (!nodeDev.HasStructure(st) && !nodeDev.IsBuilding(st)))
            st = nodeDev.GetBuildedStructure() ?? (nodeDev.structureInProgress?.Buildable as ColonyStructureType);
        if (st == null || !st.CanBeScrapped() || st.nonBuildable)
            throw new InvalidOperationException("This structure cannot be scrapped.");

        var server = RequireServer();
        var action = new ScrapStructure(nodeDev, st) { senderPlayerID = _localPlayerId };
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return GetGalaxySnapshot(revealAll);
    }

    /// NodeDevelopment visibles para la civ: los propios con datos reales; los ajenos según lo que la civ conoce del nodo.
    private static List<MpDevelopmentDto> MpDevelopments(Universe u, MajorCivilization civ, bool revealAll)
    {
        var list = new List<MpDevelopmentDto>();
        foreach (var star in u.Stars)
        {
            if (!revealAll && !star.WasDiscovered(civ)) continue;
            var nodes = star.GetPlanets().Cast<CelestialBody>().Concat(star.GetWarpgates());
            foreach (var body in nodes)
            {
                try
                {
                    var dto = MpDevelopment(body, star, civ, revealAll);
                    if (dto != null) list.Add(dto);
                }
                catch { }
            }
        }
        return list;
    }

    private static MpDevelopmentDto? MpDevelopment(CelestialBody body, Star star, MajorCivilization civ, bool revealAll)
    {
        ColonyStructureType? built, building;
        Civilization? owner;
        int id, eta = 0;
        float prog = 0, next = 0;
        bool working;
        ColonyProject? knownProject = null;
        NodeDevelopment? real = body.Settlement as NodeDevelopment;
        bool own = real != null && real.Owner?.ID == civ.ID;
        // Los datos vivos del motor (real) solo se leen en lo propio, lo que los sensores ven ahora o la revelación explícita.
        // Fuera de cobertura todo el DTO sale de KnownDevelopmentData, sin tocar real: ni daños, ni progreso, ni si ya no existe.
        bool visible = own || revealAll || (civ.GetKnownNode(body)?.IsVisible() ?? false);
        NodeDevelopment? live = visible ? real : null;
        if (real != null && (own || revealAll))
        {
            id = real.ID;
            owner = real.Owner;
            built = real.GetBuildedStructure();
            building = real.structureInProgress?.Buildable as ColonyStructureType;
            working = real.HasSomeWorkerShipWorkingOnIt();
            if (real.structureInProgress != null)
            {
                eta = real.GetProductionETA(real.structureInProgress.Buildable);
                prog = real.GetProductionProgress();
                next = real.GetNextProductionProgress();
            }
            // Proyecto de la Space Factory (asteroide o gigante gaseoso → planeta): sin estructura que dibujar todavía
            if (built == null && building == null && real.structureInProgress == null) return null;
        }
        else
        {
            if (civ.GetKnownNode(body)?.KnownSettlement is not KnownDevelopmentData kd || kd.SettlementBase == null) return null;
            if (visible && (real == null || real.ID != kd.ID)) return null;   // a la vista y ya no está: la civ lo ve desaparecer
            id = kd.ID;
            owner = kd.Owner;
            built = kd.finishedStructure;
            building = kd.structureInProgress;
            working = kd.isBuilding;
            knownProject = kd.projectInProgress;
            if (built == null && building == null && kd.projectInProgress == null) return null;
        }
        if (owner == null) return null;

        var shown = built ?? building;
        bool completed = building == null && (live != null ? live.structureInProgress == null : knownProject == null);
        bool upgrading = built != null && building != null && building.IsUpgrade(built);
        // SettlementIcon.GetPrefab: obra nueva = andamio genérico; mejora o terminada = modelo con prefijo de raza válido
        string prefab = string.Empty;
        if (built != null && (completed || upgrading))
        {
            string racePrefix = ResolveStructureRacePrefix(owner.race);
            prefab = built.GetStructurePrefab(racePrefix) ?? string.Empty;
        }
        string name = shown != null ? LocalizeOrRaw(shown.GetName()) : LocalizeOrRaw("FE_WORKING");
        string hoverName = name;
        // SWFOverPlanetInfo.ShowHoveringStructureInfo: progreso del laboratorio en ruinas antaranas propias
        if (built != null && built.key == AntaranCivilization.RELIC_RESEARCH_LAB
            && owner is MajorCivilization ownerMajor && ownerMajor.ID == civ.ID
            && body is Planet relicPlanet && relicPlanet.IsAntaranRelic())
        {
            int pct = (int)(ownerMajor.GetAntaranRelicResearchProgress(relicPlanet) * 100f);
            try { hoverName = Localization.Format("FE_ANTARAN_RUIN_RESEARCH_PROGRESS", pct); }
            catch { hoverName = $"{name} ({pct}%)"; }
        }
        bool military = built?.IsMilitaryOutpost() ?? false;

        // SWFOverPlanetInfo.ShowHoveringStructureInfo: base militar = tarjeta con defensas, banner y dueño; el resto, nombre y detalle
        MpPlanetHoverDto hover;
        if (military)
        {
            // Ataque, defensa y casco solo de la estación a la vista: KnownDevelopmentData no guarda copia de esos datos,
            // así que fuera de cobertura la tarjeta lleva solo nombre, banner y dueño hasta que vuelva el escáner
            string desc = live != null
                ? "• " + LocalizeOrRaw("FE_CARACTERISTICS").ToUpperInvariant() + "\n" + MpPlain(MpRich(live.GetOrbitalDefenseStatus(null)))
                : string.Empty;
            hover = new MpPlanetHoverDto(hoverName, false, true, desc, "", 0, "", "", "", "", "", false, "", new(),
                "assets/empire_management/banner_military_outpost.png", owner.race?.Name ?? "", RaceColorHex(owner.race), owner.race?.logo ?? "", 0);
        }
        else
            hover = new MpPlanetHoverDto(hoverName, true, false, "", "", 0, "", "", "", "", "", false, "", new(), "", "", null, "", 0);

        bool canScrap = own && real != null && shown != null && shown.CanBeScrapped() && !shown.nonBuildable;
        // SWFPlanetBuildingInfo.OnShowStructureData + NodeDevelopment.RunAction: las obras de Space Factory (requiresWorker) no devuelven BC
        int scrapValue = canScrap && shown != null && !shown.requiresWorker && real != null
            ? (int)Math.Round(real.GetScrapValue(shown))
            : 0;
        float upkeep = shown?.GetUpkeepValue() ?? 0f;
        string structureDescription = FormatStructureDescription(shown);

        return new MpDevelopmentDto(id, body.ID, star.ID, body is Warpgate ? "warpgate" : "planet", owner.ID, RaceColorHex(owner.race),
            own, shown?.key ?? string.Empty, name, shown?.icon ?? string.Empty, prefab, completed, working,
            own ? eta : 0, own ? prog : 0, own ? next : 0, military, hover,
            canScrap, scrapValue, upkeep, structureDescription, ObraPrefab(building, owner));
    }
}
