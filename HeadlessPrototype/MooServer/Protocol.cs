using System.Text.Json;

namespace MooServer;

public sealed record RpcRequest(
    JsonElement? Id,
    string Method,
    JsonElement? Params
);

public sealed record RpcResponse(
    JsonElement? Id,
    bool Ok,
    object? Result = null,
    string? Error = null
);

public sealed record SaveFileInfo(
    string Name,
    string Path,
    long SizeBytes,
    string ModifiedUtc,
    int? LastTurn,
    string? LocalRaceKey,
    string? Version,
    int? ModCount
);

public sealed record GalaxySnapshot(
    int Turn,
    int Year,
    string GameId,
    int LocalCivId,
    string LocalRaceKey,
    float GalaxySizeX,
    float GalaxySizeY,
    List<string> ActiveMods,
    PlayerSummary Player,
    List<CivSummary> Civilizations,
    List<StarSummary> Stars,
    List<StarlaneEdge> Starlanes,
    List<FleetSummary> Fleets,
    List<NotificationDto> Notifications,
    // Planetas de los sistemas conocidos (popup, widget de colonia) y límite de cada sistema
    MapaDto? Map = null,
    // Decisiones obligatorias del turno (MustResolve, GameSession.Pendientes.cs)
    List<PendienteDto>? Pending = null,
    // Franja de novedades del mapa (GameSession.Novedades.cs)
    NovedadesDto? News = null,
    // El último autoguardado falló (disco lleno, carpeta sin permiso): la app lo avisa una vez
    bool AutosaveFailed = false
);

public sealed record PlayerSummary(
    int CivId,
    string Name,
    string RaceKey,
    string RaceAssetFolder,
    string ColorHex,
    float Credits,
    float Income,
    float Upkeep,
    float NetIncome,
    float ResearchOutput,
    int ColoniesCount,
    int Population,
    int FleetsCount,
    int ShipsCount,
    string? CurrentResearchKey,
    string? CurrentResearchName,
    string? CurrentResearchIcon,
    float CurrentResearchProgress,
    float CurrentResearchCost,
    int CurrentResearchTurnsLeft,
    string TaxLevel,
    // Valores de la barra superior, calculados igual que SWFEmpireTopBar.LoadEmpireData
    int TopBarNetCredits,
    float TopBarFleetSupportUsed,
    float TopBarFleetSupportMax,
    int TopBarFleetPenalty,   // BC por turno que cuesta pasarse de los puntos de mando (negativo)
    int TopBarSecurityLevel,
    float TopBarResearchPoints,
    float TopBarResearchProgress,
    float TopBarResearchProjected,
    int TopBarResearchEta,
    int TopBarTradeableResources,
    string? AdvisorAssetFolder = null,
    string? AdvisorVoiceFolder = null
);

public sealed record CivSummary(
    int Id,
    string Name,
    string RaceKey,
    string RaceAssetFolder,
    bool IsMajor,
    bool IsAlive,
    bool IsLocal,
    string ColorHex,
    bool HasContactWithLocal,
    bool AtWarWithLocal,
    int ColoniesCount,
    int Population,
    int ShipsCount,
    int TechsCount,
    int Score
);

public sealed record StarSummary(
    int Id,
    string Name,
    float X,
    float Y,
    string StarTypeKey,
    string StarTypeName,
    bool IsBlackHole,
    bool IsOrion,
    bool Discovered,
    bool Explored,
    int? DominantCivId,
    string? DominantColorHex,
    int PlanetCount,
    int ColonyCount,
    bool HasPlayerColony,
    bool HasPlayerFleet,
    bool HasHostileFleet,
    List<int> ConnectedStarIds,
    // Etiqueta del mapa como UUIGalaxyStarNames: visible si está explorada o tiene una civ contactada,
    // color de la civ dominante (blanco si no), alfa 0,5 fuera del alcance de sensores y un punto por planeta
    // ("#RRGGBB" del dueño o "" si no hay asentamiento conocido).
    bool NameVisible,
    bool SensorVisible,
    string LabelColorHex,
    List<string> PlanetDots,
    /// Por planeta, como PlanetDots: color del dueño de la estructura espacial conocida (mina, laboratorio, base) o "".
    List<string> PlanetStructures
);

public sealed record StarlaneEdge(
    int FromStarId,
    int ToStarId,
    bool IsWormhole,
    /// Enlace avanzado que el jugador todavía no puede cruzar (Warpgate.IsAvailableTo).
    bool Locked
);

public sealed record FleetSummary(
    int Id,
    int OwnerCivId,
    string OwnerName,
    string OwnerRaceAssetFolder,
    string OwnerColorHex,
    string Name,
    float X,
    float Y,
    int? OrbitingNodeId,
    int? OrbitingStarId,
    bool InTransit,
    int? DestinationNodeId,
    int? DestinationStarId,
    int TurnsToArrive,
    int ShipCount,
    float Firepower,
    bool CanMove,
    bool CanColonize,
    bool HasMilitary,
    bool IsPlayerOwned,
    List<ShipSummary> Ships,
    string StatusKey,
    bool IsIdle,
    string FlagType,
    string? OrbitingKind,
    int? OrbitingPlanetId,
    List<RouteNodeDto> Route,
    bool HasPendingOrders
);

public sealed record ShipSummary(
    int Id,
    int BlueprintId,
    string Name,
    string HullKey,
    string Icon,
    float HullIntegrity,
    float Firepower,
    bool CanAttack,
    bool CanColonize
);

public sealed record StarDetail(
    StarSummary Star,
    List<PlanetSummary> Planets,
    List<FleetSummary> OrbitingFleets
);

public sealed record PlanetSummary(
    int Id,
    string Name,
    int OrbitIndex,
    float OrbitDistance,
    string BiomeKey,
    string BiomeName,
    string SizeKey,
    string SizeName,
    string RichnessKey,
    string RichnessName,
    string Gravity,
    int MaxPopulation,
    List<string> Specials,
    List<string> SpecialIcons,
    bool HasColony,
    int? ColonyId,
    int? ColonyOwnerCivId,
    string? ColonyOwnerName,
    int ColonyPopulation
);

public sealed record ColonyDetail(
    int Id,
    int PlanetId,
    int StarId,
    string Name,
    string BiomeKey,
    int OwnerCivId,
    bool IsPlayerOwned,
    int Population,
    int MaxPopulation,
    float FoodOutput,
    float NetFood,
    float ProductionOutput,
    float ResearchOutput,
    float CreditOutput,
    float Upkeep,
    float Morale,
    int Strikers,
    float Pollution,
    float PollutionPerTurn,
    List<BuiltStructureDto> Structures,
    List<QueueEntryDto> Queue,
    List<BuildableDto> AvailableStructures,
    List<BuildableDto> AvailableShips,
    List<BuildableDto> AvailableProjects
);

public sealed record BuiltStructureDto(
    string Key,
    string Name,
    string Icon,
    float Upkeep
);

public sealed record QueueEntryDto(
    int Index,
    string ItemType,
    string Key,
    int? BlueprintId,
    string Name,
    string Icon,
    float Progress,
    float Cost,
    int TurnsLeft,
    float BuyoutCost,
    bool CanBuy,
    bool Repeat
);

public sealed record BuildableDto(
    string ItemType,
    string Key,
    int? BlueprintId,
    string Name,
    string Description,
    float Cost,
    float Upkeep,
    int TurnsEstimate,
    string Icon
);

public sealed record TechTreeDto(
    string? CurrentResearchKey,
    float ResearchOutput,
    float StockPoints,
    List<TechNodeDto> Nodes
);

public sealed record TechNodeDto(
    string Key,
    string Name,
    string Description,
    string Icon,
    int X,
    int Y,
    uint Cost,
    string State,
    float Progress,
    int TurnsLeft,
    bool IsBranched,
    int SelectedBranch,
    List<string> Requires,
    List<TechUnlockDto> Unlocks
);

public sealed record TechUnlockDto(
    string Key,
    string Name,
    string Description,
    string Icon,
    int Branch
);

public sealed record CombatReportDto(
    string CombatType,
    int? StarId,
    string LocationName,
    int AttackerCivId,
    string AttackerName,
    int DefenderCivId,
    string DefenderName,
    bool AttackerWon,
    bool IsStatistical,
    int EventCount
);

public sealed record NotificationDto(
    int Id,
    string Title,
    string Description,
    string Topic,
    string Priority,
    int? ContextObjectId
,
    string Icon,
    NoticeTargetDto? Target = null);   // a dónde lleva el clic (GameSession.Novedades.cs)

public sealed record EndTurnResult(
    int Turn,
    int Year,
    long ElapsedMs,
    List<CombatReportDto> Combats,
    List<NotificationDto> Notifications,
    GalaxySnapshot Snapshot,
    List<MpBattleDto>? Battles = null,
    List<MpGalaxyEventDto>? GalaxyEvents = null,
    MpResearchCompletedDto? ResearchCompleted = null,
    CouncilElectionDto? Council = null,
    GnnBroadcastDto? Gnn = null,
    List<AiDiplomacyDto>? AiDiplomacy = null,   // audiencias que inicia la IA (GameSession.DiploIA.cs)
    List<LeaderPopupDto>? LeaderPopups = null,   // popups de líderes (GameSession.Lideres.cs)
    EndGameDto? EndGame = null,   // victoria o derrota sin resolver (GameSession.FinPartida.cs); el popup bloquea las órdenes hasta endgame_continue
    List<CivDestroyedDto>? CivsDestroyed = null,   // civilizaciones mayores destruidas en el turno (GameSession.FinPartida.cs)
    RetreatOfferDto? Retreat = null   // el turno espera pelear o retirarse (GameSession.Retirada.cs)
);
