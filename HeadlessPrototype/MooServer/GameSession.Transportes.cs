using Backend.Core;
using Backend.Fleets;
using Backend.Settlements;

namespace MooServer;

/// Colonias que pueden construir este transporte ahora, cuántos salen en total y en cuántos turnos sale el primer y el último grupo.
public sealed record TroopScopeDto(int Colonies, int Transports, int FirstTurn, int LastTurn);

/// Un diseño de transporte de tropas: All = todas las colonias con tropas; Trading = solo las que están en Trade Goods o Export.
public sealed record TroopShipDto(int BlueprintId, string Name, int Troops, float CommandPoints, TroopScopeDto All, TroopScopeDto Trading);

public sealed record TroopPlanDto(List<TroopShipDto> Ships, float CommandUsed, float CommandMax, float CreditsPerPoint);

// Encargar transportes de tropas en muchas colonias a la vez (pantalla Empire).
public sealed partial class GameSession
{
    private static bool TransEsComercio(IBuildable? b) => b is ColonyProject { key: "colonyproject_trade_goods" or "colonyproject_export" };

    private static bool TransComercia(Colony col) => TransEsComercio(col.GetProductionQueueItems().FirstOrDefault()?.Buildable);

    /// Cuántos transportes alcanzan las tropas de la colonia, descontando los que ya esperan en su cola; 0 si no puede construirlos.
    private int TransMaximo(Colony col, ShipBlueprint bp)
    {
        if (col.IsInRevolt || bp.hull?.marinesRequired is not > 0 || !ColaConstruible(col, bp)) return 0;
        int enEspera = ColaExt(col.ID).Sum(e => RequireUniverse().GetObject<ShipBlueprint>(e.BlueprintId ?? 0)?.hull is { marinesRequired: > 0 } h ? h.marinesRequired * Math.Max(1, e.Quantity) : 0);
        int reservados = (int)Math.Ceiling(enEspera / (float)bp.hull.marinesRequired);
        return Math.Clamp(F2RawMaxBulkCount(col, bp) - reservados, 0, bp.hull.allowMassProduction ? Math.Max(1, Colony.MAX_BULK_COUNT) : 1);
    }

    private TroopPlanDto TransPlan()
    {
        var civ = RequireLocalCiv();
        TroopScopeDto suma(List<(Colony Col, int N)> l, ShipBlueprint bp)
        {
            var turnos = l.Select(x => x.Col.GetProductionETA(ColaNave(bp, x.N, null))).Where(t => t > 0).DefaultIfEmpty(0).ToList();
            return new TroopScopeDto(l.Count, l.Sum(x => x.N), turnos.Min(), turnos.Max());
        }
        var naves = civ.knownBlueprints.Where(b => !b.IsObsolete() && b.CanTransportMarines()).OrderBy(b => b.GetSupportCost()).ThenBy(b => b.ID)
            .Select(bp =>
            {
                var todas = civ.colonies.Select(c => (c, TransMaximo(c, bp))).Where(x => x.Item2 > 0).ToList();
                return new TroopShipDto(bp.ID, ColaNombre(bp), bp.hull.marinesRequired, bp.GetSupportCost(), suma(todas, bp), suma(todas.Where(x => TransComercia(x.c)).ToList(), bp));
            }).ToList();
        return new TroopPlanDto(naves, -civ.CalculateTotalFleetSupportCost(), civ.CalculateFleetSupport(addPerkBonus: true), ShipBlueprint.SHIP_COMMAND_POINT_FACTOR);
    }

    private F3EmpireOverview TransConstruir(int blueprintId, bool soloComercio)
    {
        var civ = RequireLocalCiv();
        var bp = civ.knownBlueprints.FirstOrDefault(b => b.ID == blueprintId && !b.IsObsolete() && b.CanTransportMarines())
            ?? throw new ArgumentException($"Unknown troop transport: {blueprintId}");
        foreach (var col in civ.colonies.ToList())
            if ((!soloComercio || TransComercia(col)) && TransMaximo(col, bp) is var n and > 0) TransEncargar(col, ColaNave(bp, n, null));
        DrainNetworkPackets();
        return F3GetEmpireOverview();
    }

    /// Los transportes van primero (después de lo ya comprado) y la obra en curso sigue detrás con su avance.
    private void TransEncargar(Colony col, IBuildable naves)
    {
        var motor = col.GetProductionQueueItems();
        // Al encargar algo, el motor quita Trade Goods de la cola y Export si es lo actual: la colonia vuelve a eso al terminar.
        // Con autobuild también: solo recurre a esos proyectos si la colonia ya comerciaba (Colony.Govern).
        var comercio = motor.Select(q => q.Buildable).FirstOrDefault(TransEsComercio);
        bool comprado = motor.Count > 0 && motor[0].Item.IsBought;
        // Una nave comprada que se repite no deja nunca el primer lugar: se entrega esa y la repetición sigue detrás de los transportes
        var repite = comprado && motor[0].isRepeating() && motor[0].Buildable is (ShipBlueprint or ShipRaceProductionItem) ? motor[0].Buildable : null;
        if (repite != null) ColaEnviar(new RepeatProduction(col, 0, false));
        TransPoner(col, naves, false, comprado ? 1 : 0);
        if (repite != null) TransPoner(col, repite, true, 2);
        if (comercio != null && !ColaYaEsta(col, comercio))
        {
            if (col.CanAddToQueue()) ColaEnviar(ColaAccion(col, comercio));
            else TransEsperar(col, ColaDescriptor(comercio)!, alFinal: true);
        }
        ColaRellenar(col);
    }

    /// Encarga y mueve a ese lugar; con la cola del motor llena, su último elemento baja a la extendida.
    private void TransPoner(Colony col, IBuildable b, bool repetir, int destino)
    {
        var motor = col.GetProductionQueueItems();
        if (motor.Count >= ColaMotor && !TransComercia(col) && ColaDescriptor(motor[^1].Buildable, motor[^1].isRepeating()) is { } ultimo)
        {
            ColaEnviar(new CancelProduction(col, motor.Count - 1));
            TransEsperar(col, ultimo, alFinal: false);
        }
        ColaSubir(col, b, repetir);
        int puesto = col.GetProductionQueueItems().Count - 1;
        if (puesto > destino) ColaEnviar(new ReorderProduction(col, puesto, destino));
    }

    /// A la cola extendida; con las dos llenas (10) sale el último, como en ColaAgregar.
    private void TransEsperar(Colony col, ColaExtItem it, bool alFinal)
    {
        var ext = ColaExt(col.ID);
        if (ext.Count >= ColaMaxima - ColaMotor) ext.RemoveAt(ext.Count - 1);
        ext.Insert(alFinal ? ext.Count : 0, it);
    }
}
