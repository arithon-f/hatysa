using Backend.Civilizations;
using Backend.Core;
using Backend.Galaxy;
using Backend.Settlements;

namespace MooServer;

// Lo que la pantalla de planeta agrega sobre una colonia ajena: sus cifras con flota en órbita o un espía infiltrado
// (UIStatePlanet.OnPresented + SWFPlanet.FilterAvailableIntelligence) y, en un mundo independiente, su protector y la
// inversión (SWFIndependentPlanet).

/// Solo lo que Planet.swf muestra de una colonia ajena: con IsFullMode oculta la construcción en curso, la cola, los
/// puestos, el foco y la plantilla aunque haya inteligencia.
public sealed record PlIntelDto(
    /// "fleet" | "spy" | "all"
    string Source,
    int Population, int MaxPopulation, int NetCredits, int MarinesCount, int MarinesCapacity, int SecurityLevel, int MoralePercent,
    int Pollution, int PollutionCapacity, int PollutionNetPerTurn, int PollutionCleaned,
    int ResearchPoints, string ResearchName, int ResearchTurns, float ResearchProgress, float ResearchProjectedProgress,
    int FoodNetDelta, int FoodGrowthTurns, float FoodGrowthProgress, float FoodGrowthProjectedProgress,
    int ProductionPoints,
    List<F2StructureDto> Structures, List<F2ColonyEventDto> Events);

public sealed record PlInfluenceDto(string Name, bool Yours, bool Protectors);

public sealed record PlMinorDto(
    string ClassName,
    PlOwnerDto? Protector, bool IsProtector, bool Refuses, bool Blockaded,
    List<PlInfluenceDto> Influence,
    int Level, int MaxLevel,
    /// "credits" | "research" | "production" | "food": por turno a cada colonia del protector en el sistema.
    string BonusKind, float Bonus, float NextBonus,
    int InvestCost, bool CanInvest, bool CanAfford);

public sealed partial class GameSession
{
    private PlIntelDto? PlIntel(MajorCivilization civ, Planet planet)
    {
        if (planet.Colony is not { Owner: MajorCivilization } col) return null;
        string? source = planet.HasAnyFleet(civ) != null ? "fleet" : civ.IsColonyInfiltrated(planet.ID) ? "spy" : civ.IsOmniscient() ? "all" : null;
        if (source == null) return null;
        var c = F2GetColonyView(col.ID);
        return new PlIntelDto(source, c.Population, c.MaxPopulation, c.NetCredits, c.MarinesCount, c.MarinesCapacity, c.SecurityLevel, c.MoralePercent,
            c.Pollution, c.PollutionCapacity, c.PollutionNetPerTurn, c.PollutionCleaned,
            c.ResearchPoints, c.CurrentResearchName, c.CurrentResearchTurns, c.CurrentResearchProgress, c.CurrentResearchProjectedProgress,
            c.FoodNetDelta, c.FoodGrowthTurns, c.FoodGrowthProgress, c.FoodGrowthProjectedProgress,
            c.ProductionPoints, c.Structures, c.Events);
    }

    private PlMinorDto? PlMinor(MajorCivilization civ, IndependentCivilization minor)
    {
        if (!minor.IsAlive || minor.Class == null || minor.CapitalColony == null) return null;
        var star = minor.CapitalColony.Placement.GetStar();
        var protector = minor.GetProtector();
        HashSet<string> influence(MajorCivilization? c)
        {
            if (c == null) return new();
            var has = IndependentCivilization.CollectMinorCivsInterestedStructures(star, c).ToHashSet();
            if (IndependentCivilization.HasValidColony(star, c)) has.Add("");
            return has;
        }
        var mine = influence(civ);
        var theirs = influence(protector);
        // "" es la colonia en el sistema: sin ella lo demás no cuenta (ReevaluateProtectorate)
        var rows = SerializedData<ColonyStructureType>.ToArray().Select(s => s.influencesMinorCivs).Where(f => !string.IsNullOrEmpty(f)).Distinct().Prepend("").Select(f => new PlInfluenceDto(
            f == "" ? "Colony" : LocalizeOrRaw(IndependentCivilization.STRUCTURE_FAMILY_DESC.GetValueOrDefault(f, f)), mine.Contains(f), theirs.Contains(f))).ToList();

        int level = minor.CurrentInvestLevel;
        var bonus = minor.Class.GetBonuses(level).FirstOrDefault();
        bool more = minor.HasMoreInvestLevels();
        float cost = more ? minor.GetInvestRequiredCredits() : 0f;
        return new PlMinorDto(LocalizeOrRaw(minor.Class.Name),
            protector == null ? null : new PlOwnerDto(protector.ID, LocalizeOrRaw(protector.Name), protector.race?.Name ?? "", RaceColorHex(protector.race), protector.race?.logo ?? ""),
            protector?.ID == civ.ID, minor.IsHatedCivilization(civ), minor.CapitalColony.IsBlockaded, rows,
            level + 1, minor.Class.InvestmentsCount,
            (bonus.type ?? "").Replace("system_colonies_", ""), bonus.value, minor.Class.GetBonuses(level + 1).FirstOrDefault().value,
            (int)cost, minor.CanInvest(civ), civ.billionCredits >= cost);
    }

    /// SWFIndependentPlanet.OnInvestClicked. Las mismas condiciones de DoInvestFromCivilization, que en el motor solo deja un aviso.
    private PlPlanetViewDto PlInvest(int planetId)
    {
        var civ = (MajorCivilization)RequireLocalCiv();
        var planet = RequireUniverse().GetObject<Planet>(planetId) ?? throw new ArgumentException($"Planet {planetId} not found.");
        if (PlBuildView(planetId).Minor is not { } m) throw new ArgumentException("There is no minor civilization you know on this planet.");
        if (!m.IsProtector) throw new InvalidOperationException("Only the protector of a minor civilization can invest in it.");
        if (m.Level >= m.MaxLevel) throw new InvalidOperationException("This minor civilization is already at the maximum investment level.");
        if (!m.CanInvest) throw new InvalidOperationException("You cannot invest while this planet is under blockade.");
        if (!m.CanAfford) throw new InvalidOperationException($"You need {m.InvestCost} BC to invest.");
        FlRun(new ActionMinorCivInvestment((IndependentCivilization)planet.Colony.Owner));
        return PlBuildView(planetId);
    }
}
