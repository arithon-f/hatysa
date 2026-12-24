import Foundation
import SwiftUI

// MARK: - JSON-RPC Envelope

struct RpcResponse<T: Decodable>: Decodable {
    let id: Int?
    let ok: Bool
    let result: T?
    let error: String?
}

struct PingResult: Decodable {
    let ready: Bool
    let arch: String
    let mods: [String]
    let modFolders: [String]?
    let loaded: Bool
    let turn: Int
}

struct ModEntryDto: Codable, Identifiable, Equatable {
    let id: String
    let title: String
    let description: String
    var active: Bool
    var priority: Int
    let folder: String
}

struct ModsListDto: Codable {
    let mods: [ModEntryDto]
    let configPath: String
}

struct ModsApplyResultDto: Codable {
    let ok: Bool
    let activeCount: Int
    let requiresReload: Bool
}

struct SaveGameResult: Decodable {
    let path: String
    let turn: Int
    let rawBytes: Int
    let fileBytes: Int
}

struct ColonizeResult: Decodable {
    let planetId: Int
    let colonized: Bool
    let colonyId: Int?
}

// MARK: - Game DTOs

struct SaveFileInfo: Codable, Identifiable, Hashable {
    var id: String { path }
    let name: String
    let path: String
    let sizeBytes: Int64
    let modifiedUtc: String
    let lastTurn: Int?
    let localRaceKey: String?
    let version: String?
    let modCount: Int?
    // Campos nuevos de list_saves (GameSession.Partida.cs); opcionales para compatibilidad
    let raceName: String?
    let raceAssetFolder: String?
    let colorHex: String?
    let empireName: String?
    let lastTimePlayed: String?
    let galaxySizeName: String?
    let difficultyName: String?
    /// false si el servidor no pudo leer la cabecera del save (truncado o dañado); null en servidores antiguos.
    let readable: Bool?
    let playTimeSeconds: Int?
    /// Igual en todos los saves de una misma partida: la pantalla de saves agrupa por aquí.
    let firstTimePlayed: String?
    let colonies: Int?
    let score: Int?
    let leaderName: String?
    let galaxyModelName: String?

    /// Se puede cargar con confianza: sin el campo del servidor, la señal es que haya turno (`lastTurn`).
    var isReadable: Bool { readable ?? (lastTurn != nil) }
}

struct GalaxySnapshot: Codable {
    let turn: Int
    let year: Int
    let gameId: String
    let localCivId: Int
    let localRaceKey: String
    let galaxySizeX: Float
    let galaxySizeY: Float
    let activeMods: [String]
    var player: PlayerSummary   // var: player_summary lo reemplaza (GameStore+Colonia.swift)
    let civilizations: [CivSummary]
    let stars: [StarSummary]
    let starlanes: [StarlaneEdge]
    let fleets: [FleetSummary]
    /// var: notification_dismiss devuelve solo la lista nueva.
    var notifications: [NotificationDto]
    /// Planetas conocidos (popup, widget de colonia) y límite de cada sistema (GameSession.Mapa.cs).
    let map: MapaDto?
    /// Decisiones obligatorias del turno (GameSession.Pendientes.cs); var: turn_pending y pending_resolve la reemplazan.
    var pending: [PendingDecisionDto]? = nil
    /// Franja de novedades (GameStore+Avisos.swift).
    var news: NewsDto? = nil
    /// El último autoguardado falló.
    var autosaveFailed: Bool? = nil
}

struct PlayerSummary: Codable {
    let civId: Int
    let name: String
    let raceKey: String
    let raceAssetFolder: String
    let advisorAssetFolder: String?
    let advisorVoiceFolder: String?
    let colorHex: String
    let credits: Float
    let income: Float
    let upkeep: Float
    let netIncome: Float
    let researchOutput: Float
    let coloniesCount: Int
    let population: Int
    let fleetsCount: Int
    let shipsCount: Int
    let currentResearchKey: String?
    let currentResearchName: String?
    let currentResearchIcon: String?
    let currentResearchProgress: Float
    let currentResearchCost: Float
    let currentResearchTurnsLeft: Int
    let taxLevel: String
    // Barra superior (mismo cálculo que el juego)
    let topBarNetCredits: Int
    let topBarFleetSupportUsed: Float
    let topBarFleetSupportMax: Float
    let topBarFleetPenalty: Int?
    let topBarSecurityLevel: Int
    let topBarResearchPoints: Float
    let topBarResearchProgress: Float
    let topBarResearchProjected: Float
    let topBarResearchEta: Int
    let topBarTradeableResources: Int

    var effectiveAdvisorAssetFolder: String {
        if let a = advisorAssetFolder, !a.isEmpty { return a }
        return raceAssetFolder
    }

    var effectiveAdvisorVoiceFolder: String {
        if let v = advisorVoiceFolder, !v.isEmpty { return v }
        return effectiveAdvisorAssetFolder
    }
}

struct CivSummary: Codable, Identifiable {
    let id: Int
    let name: String
    let raceKey: String
    let raceAssetFolder: String
    let isMajor: Bool
    let isAlive: Bool
    let isLocal: Bool
    let colorHex: String
    let hasContactWithLocal: Bool
    let atWarWithLocal: Bool
    let coloniesCount: Int
    let population: Int
    let shipsCount: Int
    let techsCount: Int
    let score: Int
}

struct StarSummary: Codable, Identifiable {
    let id: Int
    let name: String
    let x: Float
    let y: Float
    let starTypeKey: String
    let starTypeName: String
    let isBlackHole: Bool
    let isOrion: Bool
    let discovered: Bool
    let explored: Bool
    let dominantCivId: Int?
    let dominantColorHex: String?
    let planetCount: Int
    let colonyCount: Int
    let hasPlayerColony: Bool
    let hasPlayerFleet: Bool
    let hasHostileFleet: Bool
    let connectedStarIds: [Int]
    // Etiqueta como en el juego (UUIGalaxyStarNames)
    let nameVisible: Bool?
    let sensorVisible: Bool?
    let labelColorHex: String?
    let planetDots: [String]?
    /// Por planeta: color del dueño de la estructura espacial construida ahí, o "".
    let planetStructures: [String]?
}

struct StarlaneEdge: Codable {
    let fromStarId: Int
    let toStarId: Int
    let isWormhole: Bool
    /// Conocida, pero el jugador todavía no puede cruzarla (navegación avanzada).
    let locked: Bool?
}

struct FleetSummary: Codable, Identifiable {
    let id: Int
    let ownerCivId: Int
    let ownerName: String
    let ownerRaceAssetFolder: String
    let ownerColorHex: String
    let name: String
    let x: Float
    let y: Float
    let orbitingNodeId: Int?
    let orbitingStarId: Int?
    let inTransit: Bool
    let destinationNodeId: Int?
    let destinationStarId: Int?
    let turnsToArrive: Int
    let shipCount: Int
    let firepower: Float
    let canMove: Bool
    let canColonize: Bool
    let hasMilitary: Bool
    let isPlayerOwned: Bool
    let ships: [ShipSummary]
    /// ready, guarding, sleeping, skipped, working, exploring, travelling, no_moves
    let statusKey: String
    /// Flota propia sin órdenes (FleetHelper.GetIdleFleets): pone NEXT TURN en «A FLEET NEEDS ORDERS».
    let isIdle: Bool
    /// Rango de la flota (FleetHelper.ExtractShipRank): none, colony, frigate, cruiser… worker.
    let flagType: String
    /// star, planet, warpgate, other
    let orbitingKind: String?
    let orbitingPlanetId: Int?
    /// Ruta restante de una flota propia en viaje, con turnos acumulados.
    let route: [RouteNodeDto]
    /// Flota propia con ruta que aún puede moverse este turno (Fleet.HasPendingOrders): enciende MOVE.
    let hasPendingOrders: Bool
}

struct ShipSummary: Codable, Identifiable {
    let id: Int
    let blueprintId: Int
    let name: String
    let hullKey: String
    let icon: String
    let hullIntegrity: Float
    let firepower: Float
    let canAttack: Bool
    let canColonize: Bool
}

struct StarDetail: Codable {
    let star: StarSummary
    let planets: [PlanetSummary]
    let orbitingFleets: [FleetSummary]
}

struct PlanetSummary: Codable, Identifiable {
    let id: Int
    let name: String
    let orbitIndex: Int
    let orbitDistance: Float
    let biomeKey: String
    let biomeName: String
    let sizeKey: String
    let sizeName: String
    let richnessKey: String
    let richnessName: String
    let gravity: String
    let maxPopulation: Int
    let specials: [String]
    let specialIcons: [String]
    let hasColony: Bool
    let colonyId: Int?
    let colonyOwnerCivId: Int?
    let colonyOwnerName: String?
    let colonyPopulation: Int
}

struct ColonyDetail: Codable, Identifiable {
    let id: Int
    let planetId: Int
    let starId: Int
    let name: String
    let biomeKey: String
    let ownerCivId: Int
    let isPlayerOwned: Bool
    let population: Int
    let maxPopulation: Int
    let foodOutput: Float
    let netFood: Float
    let productionOutput: Float
    let researchOutput: Float
    let creditOutput: Float
    let upkeep: Float
    let morale: Float
    let strikers: Int
    let pollution: Float
    let pollutionPerTurn: Float
    let structures: [BuiltStructureDto]
    let queue: [QueueEntryDto]
    let availableStructures: [BuildableDto]
    let availableShips: [BuildableDto]
    let availableProjects: [BuildableDto]
}

struct BuiltStructureDto: Codable, Identifiable {
    var id: String { key }
    let key: String
    let name: String
    let icon: String
    let upkeep: Float
}

struct QueueEntryDto: Codable, Identifiable {
    var id: Int { index }
    let index: Int
    let itemType: String
    let key: String
    let blueprintId: Int?
    let name: String
    let icon: String
    let progress: Float
    let cost: Float
    let turnsLeft: Int
    let buyoutCost: Float
    let canBuy: Bool
    let repeatFlag: Bool

    enum CodingKeys: String, CodingKey {
        case index, itemType, key, blueprintId, name, icon, progress, cost, turnsLeft, buyoutCost, canBuy
        case repeatFlag = "repeat"
    }
}

struct BuildableDto: Codable, Identifiable {
    var id: String { "\(itemType):\(key):\(blueprintId ?? 0)" }
    let itemType: String
    let key: String
    let blueprintId: Int?
    let name: String
    let description: String
    let cost: Float
    let upkeep: Float
    let turnsEstimate: Int
    let icon: String
}

struct TechTreeDto: Codable {
    let currentResearchKey: String?
    let researchOutput: Float
    let stockPoints: Float
    let nodes: [TechNodeDto]
}

struct TechNodeDto: Codable, Identifiable {
    var id: String { key }
    let key: String
    let name: String
    let description: String
    let icon: String
    let x: Int
    let y: Int
    let cost: UInt32
    let state: String
    let progress: Float
    let turnsLeft: Int
    let isBranched: Bool
    let selectedBranch: Int
    let requires: [String]
    let unlocks: [TechUnlockDto]
}

struct TechUnlockDto: Codable, Identifiable {
    var id: String { "\(key):\(branch)" }
    let key: String
    let name: String
    let description: String
    let icon: String
    let branch: Int
}

struct CombatReportDto: Codable, Identifiable {
    var id: String { "\(combatType)-\(attackerCivId)-\(defenderCivId)-\(locationName)-\(eventCount)" }
    let combatType: String
    let starId: Int?
    let locationName: String
    let attackerCivId: Int
    let attackerName: String
    let defenderCivId: Int
    let defenderName: String
    let attackerWon: Bool
    let isStatistical: Bool
    let eventCount: Int
}

struct NotificationDto: Codable, Identifiable {
    let id: Int
    let title: String
    let description: String
    let topic: String
    let priority: String
    let contextObjectId: Int?
    let icon: String
    /// A dónde lleva el clic (GameStore+Avisos.swift).
    let target: NoticeTargetDto?
}

struct EndTurnResult: Codable {
    let turn: Int
    let year: Int
    let elapsedMs: Int64
    let combats: [CombatReportDto]
    let notifications: [NotificationDto]
    let snapshot: GalaxySnapshot
    let battles: [MpBattleDto]?
    let galaxyEvents: [MpGalaxyEventDto]?
    let researchCompleted: MpResearchCompletedDto?
    let council: CouncilElectionDto?
    let gnn: GnnBroadcastDto?
    let aiDiplomacy: [AiDiplomacyDto]?   // GameStore+DiploIA.swift
    let leaderPopups: [LeaderPopupDto]?   // GameStore+LiderPopup.swift
    let endGame: EndGameDto?   // victoria o derrota sin resolver (GameStore+FinPartida.swift)
    let civsDestroyed: [CivDestroyedDto]?
    let retreat: RetreatOfferDto?   // GameStore+Retirada.swift
}

// MARK: - Color Helpers

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

func hexToRGBA(_ hex: String?, alpha: Float = 1.0) -> SIMD4<Float> {
    guard let hex = hex else { return SIMD4<Float>(0.55, 0.65, 0.78, alpha) }
    let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    var int: UInt64 = 0
    Scanner(string: cleaned).scanHexInt64(&int)
    let r = Float((int >> 16) & 0xFF) / 255.0
    let g = Float((int >> 8) & 0xFF) / 255.0
    let b = Float(int & 0xFF) / 255.0
    return SIMD4<Float>(r, g, b, alpha)
}

func starTypeRGBA(_ key: String, isBlackHole: Bool, isOrion: Bool) -> SIMD4<Float> {
    if isBlackHole { return SIMD4<Float>(0.58, 0.25, 0.95, 1.0) }
    let k = key.lowercased()
    if k.contains("black_hole") { return SIMD4<Float>(1.0, 0.52, 0.16, 1.0) }   // el agujero negro del 5X: su disco encendido
    if isOrion { return SIMD4<Float>(1.0, 0.85, 0.28, 1.0) }
    if k.contains("blue") { return SIMD4<Float>(0.45, 0.72, 1.0, 1.0) }
    if k.contains("white") { return SIMD4<Float>(0.92, 0.95, 1.0, 1.0) }
    if k.contains("yellow") { return SIMD4<Float>(1.0, 0.88, 0.48, 1.0) }
    if k.contains("orange") { return SIMD4<Float>(1.0, 0.60, 0.28, 1.0) }
    if k.contains("red") { return SIMD4<Float>(1.0, 0.36, 0.28, 1.0) }
    if k.contains("brown") { return SIMD4<Float>(0.68, 0.42, 0.30, 1.0) }
    return SIMD4<Float>(0.90, 0.92, 0.96, 1.0)
}
