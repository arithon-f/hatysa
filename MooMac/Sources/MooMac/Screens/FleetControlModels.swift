import Foundation

// MARK: - Panel de control de flota (SWFFleetControl) y rutas

/// Datos del panel FleetControl, calculados en el servidor igual que SWFFleetControl.Show.
struct FleetControlDto: Codable, Equatable {
    let fleetId: Int
    let ownerCivId: Int
    let isPlayerOwned: Bool
    /// «MEKLAR FLEET» / «MEKLAR SHIP» (FE_FLEET_RACE_PLURAL/SINGULAR), guardianes y monstruos aparte.
    let ownerTitle: String
    let ownerColorHex: String
    /// «Current Fleet» (FE_SELECTED_FLEET), el título del panel.
    let selectedTitle: String
    /// «Guarding», «Ready», «En route to SAMSON»…
    let status: String
    /// Pestañas «FLEET A», «FLEET B»… (flotas del mismo dueño en el mismo sistema).
    let tabs: [FleetTabDto]
    let selectedTab: Int
    let stats: FleetStatsDto
    /// Naves ordenadas como el juego: clase de casco desc, nombre, líder, casco.
    let ships: [FleetShipCardDto]
    /// Si se puede elegir un subconjunto de naves (orbitando y no en una anomalía).
    let canSplit: Bool
    /// Botones de acción en el orden del juego; ausentes los no disponibles.
    let actions: [FleetActionDto]
    /// Naves elegidas (vacío = toda la flota).
    let selectedShipIds: [Int]
    /// Adónde manda RALLY; nil si no hay destino.
    let rally: FleetRallyDto?
    /// Velocidad de la nave más lenta elegida: el alcance solo cambia si cambia ella.
    let speed: Float
    /// El punto de reunión permanente (alfiler del mapa), si la flota puede llegar.
    let rallyMarked: FleetRallyDto?
}

struct FleetRallyDto: Codable, Equatable {
    let nodeId: Int
    let name: String
    let turns: Int
}

struct FleetTabDto: Codable, Equatable, Identifiable {
    let fleetId: Int
    let label: String
    var id: Int { fleetId }
}

/// Mismos valores que SetFleetData, sobre las naves elegidas (o toda la flota).
struct FleetStatsDto: Codable, Equatable {
    let firepower: Int
    let nonMilitary: Int
    let military: Int
    let bombs: Int
    let troops: Int
    let attack: Int
    let defense: Int
}

struct FleetShipCardDto: Codable, Equatable, Identifiable {
    let id: Int
    let name: String
    /// Ruta relativa a StreamingAssets (assets/ships/<RACE>/holographic/ship_*.png).
    let icon: String
    /// hull.flagType: scout, colony, settler, worker, marines, frigate, destroyer, cruiser, battleship, titan, doomstar…
    let flagType: String
    let hasMovesLeft: Bool
    let selected: Bool
    /// 0…1
    let hullIntegrity: Float
    let hasLeader: Bool
    let blueprintId: Int
    let canAttack: Bool
    let carriesTroops: Bool
    let attack: Int
    let defense: Int
    /// Raza de los colonos que lleva un Civil Transport (el nombre ya la trae entre paréntesis).
    let colonists: String?

    var isWar: Bool { canAttack && !carriesTroops }
    var isDamaged: Bool { hullIntegrity < 1 }
}

struct FleetActionDto: Codable, Equatable, Identifiable {
    /// attack, explore, travel, colonize, build, unload, block, blockade, guard, unguard, disengage, rally, skip, upgrade, sleep, scrap
    let id: String
    /// Ruta relativa a StreamingAssets (assets/fleet_controls/*.png).
    let icon: String
    let enabled: Bool
    /// Ya en mayúsculas, con «: This action is not currently available.» si está deshabilitado.
    let tooltip: String
    /// Separador vertical antes del botón (skip).
    let separator: Bool
    /// false = el port todavía no implementa la acción (el botón se ve igual, pero avisa al pulsarlo).
    let supported: Bool
}

/// Un nodo de una ruta (estrella, planeta, punto de salto…).
struct RouteNodeDto: Codable, Equatable {
    let id: Int
    /// star, planet, warpgate, other
    let kind: String
    let starId: Int?
    let x: Float
    let y: Float
    /// Turnos acumulados hasta llegar a este nodo.
    let eta: Int
}

/// Ruta estimada al pasar el mouse sobre un destino con una flota elegida.
struct FleetRouteDto: Codable, Equatable {
    let fleetId: Int
    let targetNodeId: Int
    let canTravel: Bool
    let turns: Int
    let nodes: [RouteNodeDto]
    let targetName: String
    /// No hay viaje porque la flota ya está ahí, aunque vaya de paso.
    let here: Bool
    /// Flotas que se ven en el sistema de destino, por imperio.
    let present: [RoutePresenceDto]?
}

struct RoutePresenceDto: Codable, Equatable, Identifiable {
    let civId: Int
    let owner: String
    let colorHex: String
    let ships: Int
    let attack: Int
    var id: Int { civId }
}

/// La orden pide confirmación (colonizar rompiendo una promesa o destruyendo la base propia).
struct FleetOrderConfirmDto: Codable, Equatable {
    let title: String
    let message: String
}

/// Diálogo en juego cuando una flota no puede viajar al destino pedido (wormhole inestable, bloqueo, flujo hiperespacial).
struct TravelBlockedDialogDto: Codable, Equatable {
    let title: String
    let message: String
    let headerImage: String
    let buttonLabel: String
}

/// Respuesta de las órdenes de flota: el servidor devuelve el mapa al día y la flota que ahora tiene esas naves.
struct FleetOrderResult: Decodable {
    let snapshot: GalaxySnapshot
    let fleetId: Int?
    let message: String?
    /// Informes del combate automático (orden «attack»).
    let combats: [CombatReportDto]?
    /// Resultado detallado del combate (pantalla de resultado).
    let battles: [MpBattleDto]?
    /// Diálogo modal cuando el viaje está bloqueado (wormhole inestable, bloqueo, ruta inaccesible).
    let blockedDialog: TravelBlockedDialogDto?
    let confirm: FleetOrderConfirmDto?
    /// Bloqueo de una colonia de un imperio en paz: el aviso y a quién se le declara la guerra. La orden aún no se cumplió.
    let war: CombatWarCheckDto?
    let warCivId: Int?
    /// Victoria conseguida con la orden (la batalla de Antares).
    let endGame: EndGameDto?
}

// MARK: - Combate desde el panel de flota (RPC de GameSession.Combate.cs)

/// Aviso antes de atacar (SWFCombat.CheckAttackPopup). blocked: solo se cierra; declaresWar: al aceptar se declara la guerra.
struct CombatWarCheckDto: Codable, Equatable {
    let blocked: Bool
    let title: String
    let message: String
    let yesLabel: String
    let noLabel: String
    let declaresWar: Bool
    /// «You are now at war with the Psilon.» (para la audiencia de reacción).
    let notice: String
}

/// La colonia que se ataca (SWFCombatColony).
struct CombatAssaultDto: Codable, Equatable {
    /// nil: puesto sin colonia.
    let population: Int?
    let marines: Int
    let tanks: Int
    let structures: Int
    let shield: Int
    let shieldTotal: Int
}

/// Un blanco: flotas de un dueño (fleet), defensas orbitales (defenses), bombardeo (bombard), invasión (invade), control mental (mind),
/// convertidor estelar (destroy) o Antares desde el portal (antares). La app junta los de la colonia en uno: «assault».
struct CombatTargetDto: Codable, Equatable, Identifiable {
    let kind: String
    let targetFleetId: Int?
    let planetId: Int?
    let targetCivId: Int
    let label: String
    let ownerName: String
    let ownerColorHex: String
    let ownerRaceFolder: String
    let enabled: Bool
    let reason: String?
    /// 0…1; −1 si no aplica (bombardeo, invasión).
    let victoryChances: Float
    let war: CombatWarCheckDto?
    let assault: CombatAssaultDto?
    /// Diseños de la flota enemiga («2 Stinger, 1 Scout»).
    let detail: String?
    var id: String { "\(kind):\(targetFleetId ?? planetId ?? 0)" }
}

struct CombatTargetsDto: Codable, Equatable {
    let fleetId: Int
    let title: String
    let targets: [CombatTargetDto]
    /// Naves que pelean: todas las propias del lugar, aunque se haya elegido solo una parte.
    let ships: Int
}

/// Respuesta de combat_declare_war: reacción del líder enemigo.
struct CombatWarResult: Codable, Equatable {
    let civId: Int
    let responseText: String
    let notice: String
}

struct CombatFlagDto: Codable, Equatable {
    let flagType: String
    let count: Int
}

struct CombatSideDto: Codable, Equatable {
    let civId: Int
    let name: String
    let colorHex: String
    let raceFolder: String
    let attack: Int
    let defense: Int
    let flags: [CombatFlagDto]
}

/// Popup «VICTORY CHANCES» (SWFFleetCompare) al pasar el mouse sobre una flota o colonia enemiga.
struct VictoryChanceDto: Codable, Equatable {
    let fleetId: Int
    let targetFleetId: Int?
    let planetId: Int?
    let chances: Float
    let you: CombatSideDto
    let enemy: CombatSideDto
}

/// Estado de la interfaz de combate (un solo @Published en GameStore).
struct CombatUIState: Equatable {
    /// Lista de blancos abierta sobre la barra de acciones.
    var targets: CombatTargetsDto?
    /// Bloqueo esperando confirmación (popup de guerra); los ataques avisan en la ventana de blancos.
    var confirm: CombatOrder?
    /// Diálogo de ruta bloqueada (wormhole inestable, bloqueo, flujo hiperespacial).
    var blockedTravel: TravelBlockedDialogDto?
    /// Audiencia de reacción tras declarar la guerra; el ataque sigue al cerrarla.
    var audience: CombatAudienceRequest?
    /// Comparación bajo el mouse.
    var compare: VictoryChanceDto?
    /// Lo que está bajo el mouse ahora (para descartar respuestas viejas).
    var hoverFleetId: Int?
    var hoverPlanetId: Int?
}

/// La orden pedida: la flota y las naves de ese momento, porque la selección puede cambiar con la pregunta abierta.
struct CombatOrder: Equatable {
    let fleetId: Int
    let shipIds: [Int]
    let targetCivId: Int
    /// El kind del blanco, o «blockade».
    let kind: String
    var targetFleetId: Int?
    var war: CombatWarCheckDto?
}

struct CombatAudienceRequest: Equatable {
    let civId: Int
    let responseText: String
    let notice: String
    let order: CombatOrder
}

// MARK: - Órdenes con ventana propia (RPC de GameSession.Ordenes.cs)

/// Una estructura o proyecto de la nave obrera (SWFBuildPopup.SerializeBuildable).
struct FleetBuildItemDto: Codable, Equatable, Identifiable {
    let key: String
    /// structure, project
    let kind: String
    let name: String
    let icon: String
    let description: [MpRunDto]
    /// Costo, mantenimiento… (GetStats(false)).
    let stats: [[MpRunDto]]
    let eta: Int
    let available: Bool
    /// La obra que ya está en curso en ese lugar.
    let inProgress: Bool
    /// Tecnología que falta o «Incompatible location».
    let lockReason: String?
    /// Aviso antes de construir (compresión de gas, cambiar la obra en curso).
    let warningTitle: String?
    let warningMessage: String?
    let warningConfirm: String?
    var id: String { key }
}

struct FleetBuildOptionsDto: Codable, Equatable {
    let fleetId: Int
    let workerShipId: Int
    /// «BUILD AT SAMSON III»
    let title: String
    let items: [FleetBuildItemDto]
}

/// Módulo viejo (tag «none») o nuevo (new, moduleUpgrade, quantityUpgrade o vacío) de una mejora.
struct FleetUpgradeModuleDto: Codable, Equatable {
    let icon: String
    let tag: String
    let name: String
}

struct FleetUpgradeItemDto: Codable, Equatable, Identifiable {
    let blueprintId: Int
    let count: Int
    let icon: String
    let name: String
    let upgradeName: String
    let cost: Float
    let affordable: Bool
    let shipIds: [Int]
    let oldModules: [FleetUpgradeModuleDto]
    let newModules: [FleetUpgradeModuleDto]
    var id: Int { blueprintId }
}

struct FleetUpgradeOptionsDto: Codable, Equatable {
    let fleetId: Int
    let title: String
    let items: [FleetUpgradeItemDto]
    let totalCost: Float
    let credits: Float
    let canUpgradeAll: Bool
}

/// SWFFleetScrapPopup.Fill: diseño, cantidad, valor y apoyo de flota.
struct FleetScrapOptionsDto: Codable, Equatable {
    let fleetId: Int
    let blueprintId: Int
    let title: String
    let icon: String
    let hullName: String
    let designName: String
    let count: Int
    let scrapValue: Float
    let supportCost: Float
    let totalSupportCost: Float
    let supportCapacity: Float
}

/// Ventana abierta desde la barra de órdenes.
enum FleetOrderPopup: Equatable {
    case build(FleetBuildOptionsDto)
    case upgrade(FleetUpgradeOptionsDto, shipIds: [Int])
    case scrap(FleetScrapOptionsDto, shipIds: [Int])
    case colonize(FleetOrderConfirmDto, fleetId: Int, shipIds: [Int])
    /// De un grupo elegido con ⇧, solo las flotas `go` pueden llegar.
    case partialMove(fleetId: Int, nodeId: Int, place: String, go: [Int], stay: [FleetRouteDto])

    var fleetId: Int {
        switch self {
        case .build(let o): return o.fleetId
        case .upgrade(let o, _): return o.fleetId
        case .scrap(let o, _): return o.fleetId
        case .colonize(_, let id, _): return id
        case .partialMove(let id, _, _, _, _): return id
        }
    }
}

/// Anomalía espacial conocida (destino de movimiento; se recoge al llegar).
struct MapAnomalyDto: Codable, Equatable, Identifiable {
    let id: Int
    let x: Float
    let y: Float
    let name: String
    let icon: String
    let nearStarId: Int?
}
