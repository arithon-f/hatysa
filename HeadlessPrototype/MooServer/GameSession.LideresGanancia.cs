using Backend.Civilizations;
using Backend.Leaders;
using Backend.Settlements;

namespace MooServer;

/// Lo que un líder agregaría por turno a una colonia si gobernara su sistema.
public sealed record LeaderGainDto(float Production, float Research, float Food, float Credits);

public sealed partial class GameSession
{
    /// Mismas sumas que Colony.GetTotal*IndustryOutput, GetResearchPoints, GetFoodProduction y GetCreditOutput, solo con la parte del bono.
    private static LeaderGainDto LdGain(Colony col, Leader leader)
    {
        float Pct(string key) => leader.HasBonus(key) ? leader.GetBonusValue(key) / 100f : 0f;
        float Mult(Civilization.DifficultyMultiplierType type) => col.Owner.GetDifficultyMultiplier(type);
        if (col.inTimeAnomaly()) return new LeaderGainDto(0, 0, 0, 0);
        return new LeaderGainDto(
            Production: (col.GetWorkerIndustryOutput() + col.GetStructureIndustryOutput()) * Pct(LeaderBonus.TYPE_COLONY_PRODUCTION)
                * Mult(Civilization.DifficultyMultiplierType.COLONY_PRODUCTION),
            Research: (col.GetResearchFromPopulation() + col.GetResearchFromStructures()) * Pct(LeaderBonus.TYPE_COLONY_RESEARCH)
                * Mult(Civilization.DifficultyMultiplierType.RESEARCH),
            Food: (col.GetBaseFoodProduction() + col.GetWorkerFoodProduction()) * Pct(LeaderBonus.TYPE_COLONY_FOOD)
                * col.GetPlagueModifier() * Mult(Civilization.DifficultyMultiplierType.FOOD_PRODUCTION),
            Credits: (col.GetIncomeFromPopulation() + col.GetIncomeFromIndependentAllies() + col.GetIncomeFromResources() + col.GetIncomeFromStructures())
                * Pct(LeaderBonus.TYPE_COLONY_CREDITS));
    }
}
