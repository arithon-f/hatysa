using System.Reflection;
using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Fleets;
using Backend.Settlements;

namespace MooServer;

// Cola de producción de la pantalla de colonia: agregar (como SWFBuildPopup.OnBuildItem), reordenar
// (como SWFPlanet.MoveItemOnQueue → ReorderProduction) y quitar (CancelProduction).
//
// El motor mantiene su tope original de 5 (Colony.QueueProduction), así los saves siguen siendo del juego original.
// Los elementos 6 a 10 van en una «cola extendida» propia (colonyId → lista) que este servidor pasa al motor
// cuando se libera un lugar: en cada RPC de la cola y al terminar el turno (EndTurn → ColaRellenarTodas).
// Se guarda aparte, en <save>.moomac.json, que el juego original ignora.
public sealed partial class GameSession
{
    private const int ColaMotor = 5;     // tope del motor (Colony.QueueProduction)
    private const int ColaMaxima = 10;   // motor + extendida

    // Race: colonos que lleva la nave (Civil Transport). Repeat: el motor repite solo mientras el elemento está en su cola.
    private sealed record ColaExtItem(string ItemType, string Key, int? BlueprintId, int Quantity = 1, string? Race = null, bool Repeat = false);

    private readonly Dictionary<int, List<ColaExtItem>> _colaExt = new();
    private Universe? _colaUniverse;     // al cambiar de partida la cola extendida se vacía

    private partial bool TryDispatchCola(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "colony_queue_item":
                result = ColaAgregar(
                    Program.GetRequiredInt(p, "colonyId"),
                    Program.GetString(p, "itemType") ?? throw new ArgumentException("itemType required"),
                    Program.GetString(p, "key"),
                    Program.GetNullableInt(p, "blueprintId"),
                    Program.GetInt(p, "quantity", 1),
                    Program.GetString(p, "race"),
                    Program.GetBool(p, "group", false));
                return true;

            case "colony_reorder_item":
                result = ColaReordenar(
                    Program.GetRequiredInt(p, "colonyId"),
                    Program.GetRequiredInt(p, "fromIndex"),
                    Program.GetRequiredInt(p, "toIndex"),
                    Program.GetString(p, "expectedKey"),
                    Program.GetNullableInt(p, "blueprintId"),
                    Program.GetString(p, "race"));
                return true;

            case "colony_cancel_item":
                result = ColaQuitar(
                    Program.GetRequiredInt(p, "colonyId"),
                    Program.GetRequiredInt(p, "queueIndex"),
                    Program.GetString(p, "expectedKey"),
                    Program.GetNullableInt(p, "blueprintId"),
                    Program.GetString(p, "race"));
                return true;

            case "colony_set_quantity":
                result = ColaCantidad(
                    Program.GetRequiredInt(p, "colonyId"),
                    Program.GetRequiredInt(p, "queueIndex"),
                    Program.GetRequiredInt(p, "quantity"),
                    Program.GetRequiredInt(p, "blueprintId"),
                    Program.GetNullableInt(p, "expectedQuantity"),
                    Program.GetString(p, "race"));
                return true;
        }
        result = null;
        return false;
    }

    // MARK: - Utilidades

    private Dictionary<int, List<ColaExtItem>> ColaTodas()
    {
        if (!ReferenceEquals(_colaUniverse, _universe))
        {
            _colaExt.Clear();
            _colaUniverse = _universe;
        }
        // Como el motor con sus 5 lugares (Colony, FinalUpgrade): un diseño renombrado o mejorado sigue en la versión nueva
        foreach (var lista in _colaExt.Values)
            for (int i = 0; i < lista.Count; i++)
                if (lista[i].BlueprintId is int id && _universe?.GetObject<ShipBlueprint>(id) is { } bp
                    && bp.IsObsolete() && bp.FinalUpgrade is { } fin)
                {
                    lista[i] = ColaDescriptor(ColaNave(fin, lista[i].Quantity, ColaRazaDe(lista[i].Race)), lista[i].Repeat)!;
                }
        return _colaExt;
    }

    private List<ColaExtItem> ColaExt(int colonyId)
    {
        var todas = ColaTodas();
        if (!todas.TryGetValue(colonyId, out var lista))
            todas[colonyId] = lista = new List<ColaExtItem>();
        return lista;
    }

    private void ColaEnviar(GameAction action)
    {
        action.senderPlayerID = _localPlayerId;
        RequireServer().RunAndBroadcast(action);
    }

    private IBuildable? ColaBuildable(ColaExtItem it) => it.ItemType switch
    {
        "structure" => SerializedData<ColonyStructureType>.Get(it.Key),
        "project" => SerializedData<ColonyProject>.Get(it.Key),
        "ship" => it.BlueprintId is int id && RequireUniverse().GetObject<ShipBlueprint>(id) is { } bp
            && (it.Race == null || ColaRazaDe(it.Race) != null) ? ColaNave(bp, it.Quantity, ColaRazaDe(it.Race)) : null,
        _ => null
    };

    private static ColaExtItem? ColaDescriptor(IBuildable b, bool repeat = false) => b switch
    {
        ColonyStructureType s => new ColaExtItem("structure", s.key, null, 1),
        ColonyProject pr => new ColaExtItem("project", pr.key, null, 1),
        _ when ColaDiseno(b) is int id => new ColaExtItem("ship", b.GetIdentifierAsString(), id, ColaCantidadDe(b), ColaRaza(b)?.key, repeat),
        _ => null
    };

    private static GameAction ColaAccion(Colony col, IBuildable b) => b switch
    {
        ColonyStructureType s => new QueueStructure(col, s),
        ColonyProject pr => new QueueProject(col, pr),
        ShipBlueprint sb => new QueueShip(col, sb),
        ShipRaceProductionItem srp => new QueueRaceShip(col, srp.Blueprint, srp.Race),
        ShipMassProductionItem smp when smp.Blueprint != null =>
            new QueueMassProduction(col, smp.Blueprint, Math.Max(1, smp.GetPackSize()), smp.GetPassengerRace()?.key ?? string.Empty),
        _ => throw new ArgumentException($"Unsupported buildable: {b.GetIdentifierAsString()}")
    };

    // Estructuras y proyectos van una sola vez entre el motor y la cola extendida; las naves se repiten.
    private bool ColaYaEsta(Colony col, IBuildable b)
    {
        if (ColaEsNave(b)) return false;
        string id = b.GetIdentifierAsString();
        return col.GetProductionQueueItems().Any(q => q.Buildable?.GetIdentifierAsString() == id)
            || ColaExt(col.ID).Any(e => e.ItemType != "ship" && e.Key == id);
    }

    // ignoreQueue:true es el criterio con que el motor depura su cola cada turno (Colony.VerifyItemsInQueue);
    // con false se suman las reglas del menú de construcción (población para naves civiles, cascos únicos, mejoras en cola).
    private static bool ColaConstruible(Colony col, IBuildable b, bool ignoreQueue = true)
    {
        if (b is ShipMassProductionItem smp)
        {
            var bp = smp.Blueprint;
            if (bp == null || bp.hull == null || !bp.hull.allowMassProduction || bp.EmpireUnique) return false;
            string bpId = ColaNave(bp, 1, smp.GetPassengerRace()).GetIdentifierAsString();
            if (!col.GetAvailableShips(ignoreQueue).Any(x => x.GetIdentifierAsString() == bpId)) return false;
            if (!ignoreQueue && smp.GetPackSize() > F2RawMaxBulkCount(col, bp, smp.GetPassengerRace())) return false;
            return true;
        }
        string id = b.GetIdentifierAsString();
        IEnumerable<IBuildable> disponibles = b switch
        {
            ColonyStructureType => col.GetAvailableStructures(ignoreQueue),
            ColonyProject => col.GetAvailableProjects(ignoreQueue),
            ShipBlueprint or ShipRaceProductionItem => col.GetAvailableShips(ignoreQueue),
            _ => Enumerable.Empty<IBuildable>()
        };
        // El motor no cuenta los colonos que ya reservan las naves con raza de su cola
        if (!ignoreQueue && b is ShipRaceProductionItem srp && F2RawMaxBulkCount(col, srp.Blueprint, srp.Race) < 1) return false;
        return disponibles.Any(x => x.GetIdentifierAsString() == id);
    }

    /// Pasa elementos de la cola extendida al motor mientras haya lugar; descarta los que ya no se pueden construir.
    private void ColaRellenar(Colony col)
    {
        var ext = ColaExt(col.ID);
        // Con la cola oculta el motor conserva y sigue produciendo su cola; la extendida también se conserva
        if (col.IsInRevolt) return;                  // el motor ignora las órdenes: se esperan al fin de la revuelta
        while (ext.Count > 0 && col.GetProductionQueueItems().Count < ColaMotor)
        {
            var it = ext[0];
            var b = ColaBuildable(it);
            // Nave que hoy no cabe (población para civiles, casco único en cola): espera su turno sin perderse
            if (b != null && ColaEsNave(b) && ColaConstruible(col, b) && !ColaConstruible(col, b, ignoreQueue: false))
                break;
            ext.RemoveAt(0);
            if (b == null || !ColaConstruible(col, b) || (!ColaEsNave(b) && col.GetProductionQueueItems().Any(q => q.Buildable?.GetIdentifierAsString() == b.GetIdentifierAsString())))
                continue;
            ColaSubir(col, b, it.Repeat);
        }
    }

    /// Fin de turno: borra las colas de colonias perdidas o destruidas y rellena las demás.
    private void ColaRellenarTodas()
    {
        ColaRepetirNavesConRaza();
        InvNormalizar();   // la investigación que terminó el turno deja el objetivo del motor en su forma canónica
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        foreach (var id in ColaTodas().Keys.ToList())
        {
            var col = u.GetObject<Colony>(id);
            if (col == null || col.IsDeleted() || col.Owner?.ID != localCiv.ID)
                _colaExt.Remove(id);
            else
                ColaRellenar(col);
        }
        DrainNetworkPackets();
    }

    /// Vista de colonia con la cola combinada: los del motor y después los extendidos (IsExtended).
    private F2ColonyViewDto ColaCombinar(Colony col, string shipFolder, F2ColonyViewDto dto)
    {
        if (col.Owner.ID != RequireLocalCiv().ID) return dto;
        var ext = ColaExt(col.ID);   // solo lectura: la vista no debe cambiar la cola (#10)
        ext.RemoveAll(e => ColaBuildable(e) == null);
        if (ext.Count == 0) return dto;

        var queue = dto.Queue.ToList();
        foreach (var it in ext)
        {
            var b = ColaBuildable(it)!;
            int qty = Math.Max(1, it.Quantity);
            queue.Add(new F2QueueItemDto(
                Index: queue.Count,
                ItemType: it.ItemType,
                Key: b.GetIdentifierAsString(),
                BlueprintId: it.BlueprintId,
                Name: ColaNombre(b),
                Icon: b.GetIcon(shipFolder, "holographic") ?? string.Empty,
                TurnsLeft: col.GetProductionETA(b),
                Progress: Math.Clamp(col.GetProductionProgress(b.GetIdentifierAsString()), 0f, 1f),
                ProjectedProgress: 0f,
                BuyoutCost: 0,
                CanBuy: false,
                IsBought: false,
                IsRepeating: it.Repeat && qty == 1,
                IsExtended: true,
                Quantity: qty,
                MaxQuantity: ColaMaximo(col, b, enMotor: false),
                Race: it.Race,
                RaceName: ColaRaza(b) is { } r ? LocalizeOrRaw(r.Name) : null));
        }
        var extKeys = ext.Where(e => e.ItemType != "ship").Select(e => e.Key).ToHashSet();
        return dto with
        {
            Queue = queue,
            AvailableStructures = dto.AvailableStructures.Select(b => extKeys.Contains(b.Key) ? b with { AlreadyQueued = true } : b).ToList(),
            AvailableProjects = dto.AvailableProjects.Select(b => extKeys.Contains(b.Key) ? b with { AlreadyQueued = true } : b).ToList()
        };
    }

    // MARK: - Validación (también la usa el RPC antiguo GameSession.QueueProduction)

    private IBuildable ColaResolver(string itemType, string? key, int? blueprintId, string? race = null)
    {
        var u = RequireUniverse();
        return itemType.ToLowerInvariant() switch
        {
            "structure" => SerializedData<ColonyStructureType>.Get(key ?? throw new ArgumentException("key required"))
                ?? throw new ArgumentException($"Unknown structure: {key}"),
            "project" => SerializedData<ColonyProject>.Get(key ?? throw new ArgumentException("key required"))
                ?? throw new ArgumentException($"Unknown project: {key}"),
            "ship" => ColaNave(u.GetObject<ShipBlueprint>(blueprintId ?? throw new ArgumentException("blueprintId required"))
                ?? throw new ArgumentException($"Unknown ship blueprint: {blueprintId}"), 1,
                race == null ? null : ColaRazaDe(race) ?? throw new ArgumentException($"Unknown race: {race}")),
            _ => throw new ArgumentException($"Invalid itemType: {itemType}. Expected structure, ship, or project.")
        };
    }

    /// El motor ignora en revuelta casi todas las órdenes de la colonia (Colony.RunAction); se rechazan antes de tocar nada.
    private static void ColaExigirSinRevuelta(Colony col)
    {
        if (col.IsInRevolt)
            throw new InvalidOperationException("This order cannot be given while the colony is in revolt.");
    }

    /// Como el menú de construcción (SWFBuildPopup): solo lo que la colonia puede construir ahora.
    /// Si reemplaza a la producción actual (cola oculta), la cola actual no cuenta.
    private void ColaExigirConstruible(Colony col, IBuildable b, bool reemplaza)
    {
        if (!reemplaza && ColaYaEsta(col, b)) return;   // ya en cola: no se duplica, sin error
        if (!ColaConstruible(col, b, ignoreQueue: reemplaza))
            throw new InvalidOperationException($"{ColaNombre(b)} cannot be built at this colony.");
    }

    /// RPC antiguo (GameSession.QueueProduction): mismas reglas que colony_queue_item.
    private void ColaValidarEncargo(Colony col, string itemType, string? key, int? blueprintId)
    {
        ColaExigirSinRevuelta(col);
        ColaExigirConstruible(col, ColaResolver(itemType, key, blueprintId), reemplaza: false);
    }

    // MARK: - Naves

    private static bool ColaEsNave(IBuildable b) => ColaDiseno(b) != null;

    /// La raza de los colonos que lleva un Civil Transport, suelto o en grupo.
    private static RaceType? ColaRaza(IBuildable? b) => b switch
    {
        ShipRaceProductionItem srp => srp.Race,
        ShipMassProductionItem smp => smp.GetPassengerRace(),
        _ => null
    };

    private static RaceType? ColaRazaDe(string? key) => key != null && SerializedData<RaceType>.Has(key) ? SerializedData<RaceType>.Get(key) : null;

    private static int ColaCantidadDe(IBuildable b) => b is ShipMassProductionItem smp ? Math.Max(1, smp.GetPackSize()) : 1;

    /// Los tres elementos de nave del motor: suelta, suelta con colonos de una raza, o en grupo.
    private static IBuildable ColaNave(ShipBlueprint bp, int n, RaceType? race) =>
        n > 1 ? new ShipMassProductionItem(bp, n, race) : race != null ? new ShipRaceProductionItem(bp, race) : bp;

    /// Nombre sin la cantidad: «Frigate», «Civil Transport (Meklar)».
    private static string ColaNombre(IBuildable b)
    {
        if (b is not ShipMassProductionItem { Blueprint: { } bp } smp) return LocalizeOrRaw(b.GetName());
        return LocalizeOrRaw(bp.GetName()) + (smp.GetPassengerRace() is { } r ? $" ({LocalizeOrRaw(r.Name)})" : "");
    }

    /// Cuántas naves más se pueden encargar: lo que dice el motor, menos los colonos que ya esperan en la cola extendida.
    private int ColaDisponibles(Colony col, ShipBlueprint bp, RaceType? race)
    {
        int max = F2RawMaxBulkCount(col, bp, race);
        if (bp.hull?.civilianRequired != true || !bp.hull.allowMassProduction) return max;
        int espera(string? raza) => ColaExt(col.ID).Where(e => ColaBuildable(e) is { } b
            && RequireUniverse().GetObject<ShipBlueprint>(ColaDiseno(b) ?? 0)?.hull?.civilianRequired == true && (raza == null || e.Race == raza)).Sum(e => Math.Max(1, e.Quantity));
        int todos = F2RawMaxBulkCount(col, bp) - espera(null);
        return race == null ? todos : Math.Min(todos, max - espera(race.key));
    }

    /// Pone una nave de la cola extendida al final de la del motor, con su repetición.
    private void ColaSubir(Colony col, IBuildable b, bool repeat)
    {
        ColaEnviar(ColaAccion(col, b));
        if (repeat) ColaEnviar(new RepeatProduction(col, col.GetProductionQueueItems().Count - 1, true));
    }

    // El motor guarda la marca de repetir en una nave con colonos, pero al terminarla la saca igual de la cola.
    private readonly List<(int ColonyId, ProductionQueueItem Item)> _colaRepiten = new();
    private readonly List<(int ColonyId, string Key)> _colaNavesRepiten = new();

    /// Antes del turno: naves en producción que se repiten, con colonos y sueltas.
    private void ColaAlIniciarTurno(MajorCivilization civ)
    {
        _colaRepiten.Clear();
        _colaNavesRepiten.Clear();
        foreach (var col in civ.colonies)
        {
            if (col.GetProductionQueueItems().FirstOrDefault() is not { } q || !q.isRepeating()) continue;
            if (q.Buildable is ShipRaceProductionItem) _colaRepiten.Add((col.ID, q));
            else if (q.Buildable is ShipBlueprint) _colaNavesRepiten.Add((col.ID, q.Buildable.GetIdentifierAsString()));
        }
    }

    /// Lo comprado que todavía no se entregó.
    private static readonly FieldInfo? ColaComprado = typeof(Colony).GetField("productionBought", BindingFlags.Instance | BindingFlags.NonPublic);

    /// Después del turno: la que se terminó vuelve al primer lugar mientras queden colonos de esa raza.
    private void ColaRepetirNavesConRaza()
    {
        foreach (var (id, item) in _colaRepiten)
        {
            var col = RequireUniverse().GetObject<Colony>(id);
            if (col == null || col.IsDeleted() || col.Owner?.ID != RequireLocalCiv().ID || col.IsInRevolt
                || col.GetProductionQueueItems().Contains(item) || !col.CanAddToQueue() || !ColaConstruible(col, item.Buildable, ignoreQueue: false)) continue;
            ColaSubir(col, item.Buildable, repeat: true);
            int ultimo = col.GetProductionQueueItems().Count - 1;
            if (ultimo > 0) ColaEnviar(new ReorderProduction(col, ultimo, 0));
        }
        _colaRepiten.Clear();
        // Una nave suelta que se repite se queda en la cola con lo producido completo (Colony.OnTurn): sin esto, sale una gratis cada turno
        foreach (var col in RequireLocalCiv().colonies)
            if (ColaComprado?.GetValue(col) is not true && col.GetProductionQueueItems().FirstOrDefault() is { Buildable: ShipBlueprint } q && q.isRepeating() && q.Item.IsFinished(col))
            {
                col.workInProgress.Remove(q.Buildable.GetIdentifierAsString());
                q.queueItem = new QueueItem(q.Buildable);
            }
        // Un transporte que gastó los marines sale solo de la cola, pero lo pagado se quedaba guardado para el siguiente
        foreach (var (id, key) in _colaNavesRepiten)
            if (RequireUniverse().GetObject<Colony>(id) is { } col && !col.IsDeleted() && col.GetProductionQueueItems().All(q => q.Buildable.GetIdentifierAsString() != key)
                && col.workInProgress.TryGetValue(key, out var hecha) && hecha.IsFinished(col)) col.workInProgress.Remove(key);
        _colaNavesRepiten.Clear();
    }

    /// Grupos cancelados que conservan lo ya producido (Colony.GetAbandonedBulks) y no esperan en la cola extendida.
    private List<ShipMassProductionItem> ColaAbandonados(Colony col)
    {
        var enEspera = ColaExt(col.ID).Select(e => e.Key).ToHashSet();
        return col.GetAbandonedBulks().OfType<ShipMassProductionItem>()
            .Where(b => ColaConstruible(col, b) && !enEspera.Contains(b.GetIdentifierAsString())).ToList();
    }

    // MARK: - RPC

    /// `group`: exactamente ese grupo, para seguir con lo ya producido de uno cancelado.
    private F2ColonyViewDto ColaAgregar(int colonyId, string itemType, string? key, int? blueprintId, int quantity = 1, string? race = null, bool group = false)
    {
        var col = F2RequireOwnedColony(colonyId);
        ColaExigirSinRevuelta(col);
        IBuildable b = ColaResolver(itemType, key, blueprintId, race);
        if (_adaPuestos.GetValueOrDefault(col.ID) == b.GetIdentifierAsString()) _adaPuestos.Remove(col.ID);   // ahora lo pidió el jugador

        ColaRellenar(col);
        var ext = ColaExt(col.ID);
        int enMotor = col.GetProductionQueueItems().Count;
        bool reemplaza = !col.Owner.visibleQueue && col.GetCurrentProduction() != null;
        ColaExigirConstruible(col, b, reemplaza);
        // Tras validar: cuántas naves caben (con la cola que quedará) y el grupo que resulta
        IBuildable conCantidad()
        {
            if (!ColaEsNave(b)) return b;
            var bp = RequireUniverse().GetObject<ShipBlueprint>(ColaDiseno(b)!.Value)!;
            int max = ColaDisponibles(col, bp, ColaRaza(b));
            if (group && quantity > max) throw new InvalidOperationException($"{ColaNombre(b)} ×{quantity} cannot be built at this colony right now.");
            return ColaNave(bp, Math.Clamp(quantity, 1, Math.Max(1, max)), ColaRaza(b));
        }
        if (reemplaza)
        {
            // Como OnBuildItem sin cola visible: el elemento reemplaza a la producción actual
            ColaEnviar(new ClearQueue(col));
            ext.Clear();
            b = conCantidad();
            ColaEnviar(ColaAccion(col, b));
        }
        else if (ColaYaEsta(col, b))
        {
            // El motor tampoco duplica estructuras ni proyectos
        }
        else
        {
            b = conCantidad();
            if (enMotor < ColaMotor)
            {
                ColaEnviar(ColaAccion(col, b));
            }
            else
            {
                // Con la cola llena (10), el nuevo reemplaza al último, como el original con su tope de 5
                if (enMotor + ext.Count >= ColaMaxima && ext.Count > 0) ext.RemoveAt(ext.Count - 1);
                ext.Add(ColaDescriptor(b)!);
            }
        }
        ColaRellenar(col);
        DrainNetworkPackets();
        return F2GetColonyView(colonyId);
    }

    private F2ColonyViewDto ColaReordenar(int colonyId, int fromIndex, int toIndex, string? expectedKey, int? blueprintId, string? race)
    {
        var col = F2RequireOwnedColony(colonyId);
        ColaExigirSinRevuelta(col);
        ColaRellenar(col);
        var motor = col.GetProductionQueueItems();
        var ext = ColaExt(col.ID);
        int e = motor.Count, n = e + ext.Count;
        if (fromIndex < 0 || fromIndex >= n || toIndex < 0 || toIndex >= n)
            throw new ArgumentOutOfRangeException(nameof(fromIndex), $"Queue indexes must be between 0 and {n - 1}.");
        if (!ColaEsElVisto(col, fromIndex, expectedKey, blueprintId, race)) return F2GetColonyView(colonyId);
        // El juego no mueve la producción actual ya comprada (Colony.ProcessAction)
        bool comprado = e > 0 && motor[0].Item.IsBought;
        if (fromIndex == toIndex || (comprado && (fromIndex == 0 || toIndex == 0)))
            return F2GetColonyView(colonyId);

        if (fromIndex < e && toIndex < e)
        {
            ColaEnviar(new ReorderProduction(col, fromIndex, toIndex));
        }
        else if (fromIndex >= e && toIndex >= e)
        {
            var it = ext[fromIndex - e];
            ext.RemoveAt(fromIndex - e);
            ext.Insert(toIndex - e, it);
        }
        else if (fromIndex < e)
        {
            // Baja del motor a la extendida; el primero de la extendida sube a ocupar su lugar
            var desc = ColaDescriptor(motor[fromIndex].Buildable, motor[fromIndex].isRepeating());
            if (desc == null) return F2GetColonyView(colonyId);
            ColaEnviar(new CancelProduction(col, fromIndex));
            ext.Insert(toIndex - (e - 1), desc);
            ColaRellenar(col);
        }
        else
        {
            // Sube de la extendida al motor; si el motor está lleno, su último baja al principio de la extendida
            var it = ext[fromIndex - e];
            var b = ColaBuildable(it);
            // Nave que hoy no cabe en el motor (población, casco único): se queda donde estaba
            if (b != null && ColaEsNave(b) && ColaConstruible(col, b) && !ColaConstruible(col, b, ignoreQueue: false))
                return F2GetColonyView(colonyId);
            ext.RemoveAt(fromIndex - e);
            if (b == null || !ColaConstruible(col, b))
            {
                ColaRellenar(col);
                DrainNetworkPackets();
                return F2GetColonyView(colonyId);
            }
            if (e >= ColaMotor)
            {
                var ultimo = ColaDescriptor(motor[e - 1].Buildable, motor[e - 1].isRepeating());
                if (ultimo == null)
                {
                    ext.Insert(fromIndex - e, it);
                    return F2GetColonyView(colonyId);
                }
                ColaEnviar(new CancelProduction(col, e - 1));
                ext.Insert(0, ultimo);
            }
            ColaSubir(col, b, it.Repeat);
            int pos = col.GetProductionQueueItems().Count - 1;
            if (pos != toIndex && toIndex < pos)
                ColaEnviar(new ReorderProduction(col, pos, toIndex));
        }
        DrainNetworkPackets();
        return F2GetColonyView(colonyId);
    }

    /// El elemento de ese lugar es el que el jugador ve. Una nave se reconoce por su diseño: la cantidad (parte de la clave) pudo cambiar recién.
    private bool ColaEsElVisto(Colony col, int index, string? expectedKey, int? blueprintId, string? race)
    {
        if (expectedKey == null) return true;
        var motor = col.GetProductionQueueItems();
        var ext = ColaExt(col.ID);
        var b = index >= 0 && index < motor.Count ? motor[index].Buildable
            : index >= motor.Count && index < motor.Count + ext.Count ? ColaBuildable(ext[index - motor.Count]) : null;
        return blueprintId != null ? ColaDiseno(b) == blueprintId && ColaRaza(b)?.key == race : b?.GetIdentifierAsString() == expectedKey;
    }

    private static int? ColaDiseno(IBuildable? b) => b switch
    {
        ShipBlueprint sb => sb.ID,
        ShipMassProductionItem smp => smp.Blueprint?.ID,
        ShipRaceProductionItem srp => srp.Blueprint?.ID,
        _ => null
    };

    private F2ColonyViewDto ColaQuitar(int colonyId, int queueIndex, string? expectedKey, int? blueprintId, string? race)
    {
        var col = F2RequireOwnedColony(colonyId);
        ColaExigirSinRevuelta(col);
        int e = col.GetProductionQueueItems().Count;
        var ext = ColaExt(col.ID);
        // Una cancelación repetida o atrasada (doble clic) no debe quitar el elemento que pasó a ocupar ese lugar (#11)
        if (!ColaEsElVisto(col, queueIndex, expectedKey, blueprintId, race)) return F2GetColonyView(colonyId);
        if (queueIndex >= e && queueIndex < e + ext.Count)
            ext.RemoveAt(queueIndex - e);
        else
            ColaEnviar(new CancelProduction(col, queueIndex));   // valida el rango; no quita el actual si está comprado
        ColaRellenar(col);
        DrainNetworkPackets();
        return F2GetColonyView(colonyId);
    }

    /// Cuántas naves puede llegar a tener este elemento de la cola; 1 si no se arma en grupo.
    /// El motor ya descuenta a los colonos o marines de lo que está en su cola: lo que ocupa este mismo elemento se vuelve a sumar.
    private int ColaMaximo(Colony col, IBuildable b, bool enMotor)
    {
        var bp = ColaDiseno(b) is int id ? RequireUniverse().GetObject<ShipBlueprint>(id) : null;
        int n = ColaCantidadDe(b);
        if (bp?.hull == null || !bp.hull.allowMassProduction || bp.EmpireUnique) return 1;
        int max = ColaDisponibles(col, bp, ColaRaza(b));
        if (bp.hull.civilianRequired || (enMotor && Colony.TRANSPORT_MARINES_REQUIRED && bp.hull.marinesRequired != 0)) max += n;
        return Math.Clamp(max, 1, Math.Max(1, Colony.MAX_BULK_COUNT));
    }

    /// Cambia cuántas naves lleva un elemento de la cola sin perder lo ya producido. Como hace el motor al mejorar un diseño
    /// (Colony, FinalUpgrade): mismo QueueItem con otro Buildable; lo que sobre al achicar el grupo pasa a lo siguiente.
    /// `blueprintId` y `expectedQuantity`: lo que el jugador ve en ese lugar; si ya es otra cosa, no se cambia nada.
    private F2ColonyViewDto ColaCantidad(int colonyId, int queueIndex, int quantity, int blueprintId, int? expectedQuantity, string? race)
    {
        var col = F2RequireOwnedColony(colonyId);
        ColaExigirSinRevuelta(col);
        var motor = col.GetProductionQueueItems();
        var ext = ColaExt(col.ID);
        bool enMotor = queueIndex >= 0 && queueIndex < motor.Count;
        if (!enMotor && (queueIndex < 0 || queueIndex >= motor.Count + ext.Count))
            return F2GetColonyView(colonyId);
        var b = enMotor ? motor[queueIndex].Buildable : ColaBuildable(ext[queueIndex - motor.Count]);
        if (b == null || ColaDescriptor(b) is not { ItemType: "ship" } actual || actual.BlueprintId != blueprintId || actual.Race != race
            || (expectedQuantity != null && expectedQuantity != actual.Quantity) || (enMotor && motor[queueIndex].Item.IsBought))
            return F2GetColonyView(colonyId);

        // Bajar siempre se puede, aunque hoy ya no alcancen los colonos para el grupo que hay
        int n = Math.Clamp(quantity, 1, Math.Max(ColaMaximo(col, b, enMotor), quantity < actual.Quantity ? quantity : 1));
        if (n == actual.Quantity) return F2GetColonyView(colonyId);
        var bp = RequireUniverse().GetObject<ShipBlueprint>(blueprintId)!;
        IBuildable nuevo = ColaNave(bp, n, ColaRaza(b));
        if (enMotor)
        {
            var item = motor[queueIndex].Item;
            string antes = b.GetIdentifierAsString(), ahora = nuevo.GetIdentifierAsString();
            bool enCurso = col.workInProgress.TryGetValue(antes, out var wip) && ReferenceEquals(wip, item);
            if (enCurso) col.workInProgress.Remove(antes);
            item.Buildable = nuevo;
            if (enCurso && !col.workInProgress.ContainsKey(ahora)) col.workInProgress.Add(ahora, item);
        }
        else
        {
            ext[queueIndex - motor.Count] = ColaDescriptor(nuevo, ext[queueIndex - motor.Count].Repeat)!;
        }
        return F2GetColonyView(colonyId);
    }

    // MARK: - Persistencia (<save>.moomac.json, junto al save; el juego original lo ignora)

    // SaveHash: SHA-256 del .save que acompaña; si el juego original lo sobrescribe, deja de coincidir y la cola se ignora
    // Previa: la entrada que había antes de este guardado; sirve si el .save no llegó a reemplazarse (GameSession.SaveGame)
    private sealed record ColaArchivo(string? GameId, int Turn, Dictionary<int, List<ColaExtItem>> Colas, string? SaveHash = null, ColaArchivo? Previa = null, List<string>? Objetivos = null,
        List<int>? Limpias = null,   // colonias que ya recibieron la limpieza automática del mod Adaptive
        Dictionary<int, string>? Puestos = null);   // lo que Adaptive puso en cada colonia

    private static string ColaHashSave(string savePath) =>
        Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(savePath)));

    private static string ColaRuta(string savePath) => savePath + ".moomac.json";

    /// save_game: contenido del .moomac.json para los bytes nuevos del save (null si no hay cola que guardar). Lleva como
    /// Previa la entrada actual del archivo, así el save anterior sigue encontrando su cola si el .save no se reemplaza.
    private byte[]? ColaPreparar(string savePath, byte[] saveBytes)
    {
        var u = RequireUniverse();
        var colas = ColaTodas().Where(kv => kv.Value.Count > 0).ToDictionary(kv => kv.Key, kv => kv.Value);
        var objetivos = InvObjetivosParaGuardar();   // lista de objetivos de investigación (GameSession.Investigacion.cs)
        // También con el mod apagado: al volver a encenderlo se respetan las que el jugador había apagado
        var limpias = _adaLimpias.Count > 0 && ReferenceEquals(_adaLimpiasDe, u) ? _adaLimpias.ToList() : null;
        var puestos = _adaPuestos.Where(p => u.GetObject<Colony>(p.Key)?.GetCurrentProductionBuildable()?.GetIdentifierAsString() == p.Value).ToDictionary(p => p.Key, p => p.Value);
        if (colas.Count == 0 && objetivos == null && limpias == null && puestos.Count == 0) return null;
        ColaArchivo? previa = null;
        try
        {
            if (File.Exists(ColaRuta(savePath)))
                previa = JsonSerializer.Deserialize<ColaArchivo>(File.ReadAllText(ColaRuta(savePath))) is { } a ? a with { Previa = null } : null;
        }
        catch { previa = null; }
        string hash = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(saveBytes));
        return JsonSerializer.SerializeToUtf8Bytes(new ColaArchivo(u.gameID, u.turn, colas, hash, previa, objetivos, limpias, puestos.Count > 0 ? puestos : null));
    }

    /// load_save: lee la cola extendida si el archivo es de esta partida y este turno (si el juego original
    /// sobrescribió el save, el archivo queda viejo y se ignora); solo colonias que existen y son del jugador.
    private void ColaCargar(string savePath)
    {
        var todas = ColaTodas();
        todas.Clear();
        _adaLimpias.Clear();
        _adaPuestos.Clear();
        InvLimpiarObjetivos();   // el objetivo único del motor ya vino en el save; la lista de varios solo está en el archivo auxiliar
        string ruta = ColaRuta(savePath);
        if (!File.Exists(ruta)) return;
        try
        {
            var archivo = JsonSerializer.Deserialize<ColaArchivo>(File.ReadAllText(ruta));
            var u = RequireUniverse();
            var localCiv = RequireLocalCiv();
            string hash = ColaHashSave(savePath);
            if (archivo?.SaveHash != null && archivo.SaveHash != hash)   // los archivos anteriores no traen hash
                archivo = archivo.Previa is { } pv && (pv.SaveHash == null || pv.SaveHash == hash) ? pv : null;
            if (archivo == null || archivo.GameId != u.gameID || archivo.Turn != u.turn) return;
            InvCargarObjetivos(archivo.Objetivos);
            _adaLimpiasDe = u;
            _adaLimpias.UnionWith(archivo.Limpias ?? new());
            foreach (var (id, item) in archivo.Puestos ?? new()) _adaPuestos[id] = item;
            foreach (var (id, lista) in archivo.Colas)
            {
                var col = u.GetObject<Colony>(id);
                if (col == null || col.IsDeleted() || col.Owner?.ID != localCiv.ID) continue;
                todas[id] = lista.Take(ColaMaxima - ColaMotor).ToList();
            }
            ColaRellenarTodas();   // si el motor tiene lugar, los primeros suben ya (y se descartan los inválidos)
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[MooServer] Cola extendida ignorada ({ruta}): {ex.Message}");
            todas.Clear();
            InvLimpiarObjetivos();
        }
    }
}
