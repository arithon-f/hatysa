using Backend.Civilizations;
using Backend.Core;
using Backend.Fleets;

namespace MooServer;

/// Naves de un diseño antiguo en una flota. Ready: la flota admite la orden ahora (órbita de un lugar válido, sin ruta automática).
public sealed record ShipRefitPlaceDto(int FleetId, string Place, bool Ready, List<int> ShipIds);

/// Diseño antiguo en servicio y el diseño en que quedarán sus naves. CostEach: ShipBlueprint.GetUpgradeCost.
public sealed record ShipRefitDto(int BlueprintId, string Name, int TargetId, string TargetName, float CostEach, List<ShipRefitPlaceDto> Places);

public sealed record ShipRefitResultDto(GalaxySnapshot Snapshot, ShipDesignsOverviewDto Overview);

// Mejora de naves en servicio desde Ship Design. Es la misma orden del panel de flota (ActionUpgradeShips, inmediata: descuenta los créditos
// y cambia el diseño en el acto, siempre al último de la serie), sobre las naves elegidas de cualquier flota.
public sealed partial class GameSession
{
    /// Solo los que se diseñan (exploradores y demás no salen en Ship Design); con `todos`, también los otros, para mejorar todas las naves.
    private List<ShipRefitDto> RefLista(MajorCivilization civ, bool todos)
    {
        var naves = civ.fleets.Where(f => !f.IsDeleted())
            .SelectMany(f => f.Ships.Where(s => !s.IsDeleted() && s.blueprint.IsObsolete() && s.blueprint.FinalUpgrade != null && (todos || s.blueprint.hull.allowedShipDesign)).Select(s => (Fleet: f, Ship: s)));
        return naves.GroupBy(x => x.Ship.blueprint).Select(g => new ShipRefitDto(
            g.Key.ID, LocalizeOrRaw(g.Key.GetName()), g.Key.FinalUpgrade.ID, LocalizeOrRaw(g.Key.FinalUpgrade.GetName()), g.Key.GetUpgradeCost(),
            g.GroupBy(x => x.Fleet).Select(f => new ShipRefitPlaceDto(
                f.Key.ID, f.Key.orbiting != null ? LocalizeOrRaw(f.Key.orbiting.Name) : "In transit",
                f.Key.IsOrbitingValidSettlementForUpgrade() && !f.Key.automaticPathActive, f.Select(x => x.Ship.ID).ToList()))
                .OrderByDescending(f => f.Ready).ThenByDescending(f => f.ShipIds.Count).ToList())).ToList();
    }

    private ShipRefitResultDto RefMejorar(int? blueprintId, List<int> shipIds, bool revealAll)
    {
        var civ = RequireLocalCiv();
        // Sin diseño, naves de cualquiera (mejorar todas)
        var refits = RefLista(civ, todos: true).Where(r => blueprintId == null || r.BlueprintId == blueprintId).ToList();
        if (refits.Count == 0) throw new InvalidOperationException("No ships of that design need a refit.");
        if (shipIds.Count == 0) throw new ArgumentException("shipIds required");
        var ids = shipIds.Distinct().ToList();
        if (ids.Except(refits.SelectMany(r => r.Places).Where(l => l.Ready).SelectMany(l => l.ShipIds)).Any())
            throw new InvalidOperationException("Some of those ships can't be refitted right now.");
        if (refits.Sum(r => r.CostEach * r.Places.SelectMany(l => l.ShipIds).Count(ids.Contains)) > civ.billionCredits) throw new InvalidOperationException("You don't have enough credits for this refit.");
        FlRun(new ActionUpgradeShips(civ, ids, selectAfterUpgrade: false));
        return new ShipRefitResultDto(GetGalaxySnapshot(revealAll), DisGetOverview(true));
    }
}
