using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Settlements;

namespace MooServer;

// Pantalla de planeta en modo información (UIStatePlanet con SWFUncolonizedPlanet / colonia ajena):
// solo muestra lo que el jugador conoce (KnownPlanetData / KnownColonyData), nunca el estado real del planeta.

public sealed record PlOwnerDto(int CivId, string CivName, string RaceName, string ColorHex, string Logo);

public sealed record PlTileDto(int Output, bool Available);

public sealed record PlPlanetViewDto(
    int PlanetId, int StarId, string StarName, string Name,
    /// "unexplored" | "free" | "alien" | "own"
    string Kind,
    string BiomeKey, bool IsAsteroid, bool IsGasGiant,
    string SizeName, int SizeRating, string BiomeName, int BiomeRating, string MineralName, int MineralRating,
    string Gravity, bool GravityBad,
    List<F2SpecialDto> Specials,
    string BiomeDescription, string MineralDescription,
    int MaxPopulation,
    bool Colonizable, int? ColonyFleetId, bool Flagged,
    PlOwnerDto? Owner, int? ColonyId, int Population, bool IsCapital, bool InRevolt, bool Blockaded,
    List<PlTileDto> FoodTiles, List<PlTileDto> IndustryTiles,
    PlIntelDto? Intel = null, PlMinorDto? Minor = null);

public sealed partial class GameSession
{
    private partial bool TryDispatchPlaneta(string method, JsonElement? p, out object? result)
    {
        if (method == "planet_view")
        {
            result = PlBuildView(Program.GetRequiredInt(p, "planetId"));
            return true;
        }
        if (method == "minor_invest")
        {
            result = PlInvest(Program.GetRequiredInt(p, "planetId"));
            return true;
        }
        result = null;
        return false;
    }

    /// Descripción localizada; "" si la clave no existe (p. ej. el campo de asteroides no tiene).
    private static string PlDescription(string key)
    {
        string text = LocalizeOrRaw(key);
        return text == key ? string.Empty : text;
    }

    private PlPlanetViewDto PlBuildView(int planetId)
    {
        var u = RequireUniverse();
        var civ = (MajorCivilization)RequireLocalCiv();
        var planet = u.GetObject<Planet>(planetId) ?? throw new ArgumentException($"Planet {planetId} not found.");
        var star = planet.homeStar;
        string starName = LocalizeOrRaw(star.Name);
        bool omniscient = u.showAllPlanets || civ.IsOmniscient();
        var kp = civ.GetKnownPlanetData(planet);

        // Igual que UIStatePlanet: sin conocimiento previo y exploración no hay pantalla
        bool explored = omniscient || (kp != null && planet.WasExploredBy(civ));
        if (!explored)
            return new PlPlanetViewDto(planet.ID, star.ID, starName, LocalizeOrRaw("PLANET_UNEXPLORED"), "unexplored",
                "unknown", false, false, "", 0, "", 0, "", 0, "", false, new(), "", "", 0, false, null, false,
                null, null, 0, false, false, false, new(), new());

        var size = kp?.Size ?? planet.Size;
        var biome = kp?.Biome ?? planet.biome;
        var mineral = kp?.MineralRichness ?? planet.MineralRichness;
        var gravity = kp?.GravityLevel ?? planet.GetGravityLevel();
        string tolerance = civ.GetRacialPerkValue("perk_gravity_tolerance") as string ?? string.Empty;
        bool gravityBad = civ.race.GetNaturalGravityProductionMultiplier(gravity, tolerance) != 1f;

        var specials = F2BuildPlanetSpecials(planet, kp?.PlanetaryResources ?? planet.planetaryResources, tips: true);

        // Colonia: la propia abre ColonyScreen; la ajena solo con lo conocido (o todo si hay omnisciencia)
        var col = planet.Colony;
        var kc = kp?.knownColony;
        bool own = col != null && col.Owner.ID == civ.ID;
        // Por lo conocido: una colonia destruida lejos de los sensores sigue en pantalla hasta que el jugador lo vea
        var other = kc != null && (col != null || kc.Owner.ID != civ.ID) ? kc.Owner : omniscient ? col?.Owner : null;
        bool alien = !own && (other is MajorCivilization or IndependentCivilization);
        string kind = own ? "own" : alien ? "alien" : "free";

        PlOwnerDto? owner = null;
        int pop = 0;
        bool capital = false, revolt = false, blockaded = false;
        if (alien)
        {
            var o = other!;
            owner = new PlOwnerDto(o.ID, LocalizeOrRaw(o.Name), o.race?.Name ?? "", RaceColorHex(o.race), o is MajorCivilization ? o.race?.logo ?? "" : "");   // los independientes no traen emblema
            pop = kc != null ? kc.CurrentPopulation : col!.Population;
            var structures = kc != null ? kc.Structures.ToList() : col!.structures.ToList();
            capital = o is MajorCivilization && ColonyStructureType.Contains(structures, "structure_capitol");   // un independiente es un solo mundo
            revolt = kc?.IsInRevolt ?? col!.IsInRevolt;
            blockaded = (kc != null ? kc.blockader : col!.blockader) != null;
        }

        int maxPop = 0;
        try { maxPop = (int)Math.Round(kp != null ? kp.EstimateMaxPopulation() : planet.EstimateMaxPopulation(civ)); } catch { }

        // Colonizar: como SWFUncolonizedPlanet, solo con una nave colonizadora propia en órbita del planeta
        bool colonizable = kind == "free" && (kp != null ? F2Colonizable(kp, civ) : planet.IsColonizable(civ));
        int? colonyFleet = colonizable
            ? planet.OrbitingFleets.FirstOrDefault(f => f.owner.ID == civ.ID && f.GetColonyShip() != null)?.ID
            : null;

        var food = new List<PlTileDto>();
        var industry = new List<PlTileDto>();
        if (kind == "free" && planet.IsSuitableForColony() && planet.productionGrid != null)
        {
            void fill(ProductionSquare.SquareType type, List<PlTileDto> into)
            {
                if (!planet.productionGrid.SquareListContainer.TryGetValue(type, out var squares)) return;
                int avail = ProductionGrid.GetAvailableTiles(planet, type, civ);
                for (int i = 0; i < squares.Count; i++) into.Add(new PlTileDto((int)squares[i].Output, i < avail));
            }
            fill(ProductionSquare.SquareType.Food, food);
            fill(ProductionSquare.SquareType.Industry, industry);
        }

        return new PlPlanetViewDto(
            planet.ID, star.ID, starName, LocalizeOrRaw(kp?.Name ?? planet.Name), kind,
            biome?.key ?? "unknown", planet.IsAsteroidField(), planet.IsGasGiant(),
            LocalizeOrRaw(size?.name), Math.Clamp(size?.level ?? 3, 1, 5),
            LocalizeOrRaw(biome?.name), F2BiomeRating(biome?.classType ?? ""),
            LocalizeOrRaw(mineral?.name), F2MineralRating(mineral?.key ?? ""),
            F2FormatGravity(gravity), gravityBad, specials,
            planet.IsAntaranRelic() ? LocalizeOrRaw("FE_ANTARAN_RELIC_PLANET_DESCRIPTION").Replace("<br>", "\n") : PlDescription((biome?.key ?? "") + "_description"),
            PlDescription((mineral?.key ?? "") + "_description"),
            maxPop, colonizable, colonyFleet, civ.flaggedPlanets.Any(f => f.ID == planet.ID),
            owner, own || alien ? col?.ID : null, pop, capital, revolt, blockaded, food, industry,
            alien ? PlIntel(civ, planet) : null,
            alien && col?.Owner is IndependentCivilization ic && civ.knownIndependentCivilizations.Contains(ic) ? PlMinor(civ, ic) : null);
    }
}
