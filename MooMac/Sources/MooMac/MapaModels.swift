import Foundation

// MARK: - Ronda de jugabilidad: modelos de GameSession.Mapa.cs
// Planetas de todos los sistemas conocidos (popup y widget de colonia), límite de cada sistema, resultados de
// combate, eventos de galaxia, investigación terminada y «What do you want for this?».

/// GalaxySnapshot.map: planetas conocidos y límite punteado de cada sistema.
struct MapaDto: Codable {
    let systems: [MpSystemDto]
    let planets: [MpPlanetDto]
    /// Texto localizado del popup de un punto de salto («Warp Point»).
    let warpPointLabel: String
    /// Texto localizado del popup de un planeta no explorado («Unexplored»).
    let unexploredLabel: String
    /// Estructuras de la Space Factory en planetas, asteroides y puntos de salto (GameSession.Objetos.cs).
    let developments: [MpDevelopmentDto]?
}

/// NodeDevelopment visible: modelo por raza (`prefab`, vacío = obra en curso), popup y barra de progreso de la obra propia.
struct MpDevelopmentDto: Codable, Identifiable {
    let id: Int
    let nodeId: Int
    let starId: Int
    /// "planet" (planeta o campo de asteroides) | "warpgate"
    let nodeKind: String
    let ownerCivId: Int
    let ownerColorHex: String
    let isOwn: Bool
    let structureKey: String
    let name: String
    let icon: String
    let prefab: String
    let completed: Bool
    /// Hay una Space Factory trabajando en la obra.
    let building: Bool
    let eta: Int
    let progress: Float
    let progressNext: Float
    let isMilitary: Bool
    /// Popup como SWFOverPlanetInfo.ShowHoveringStructureInfo: compacto (isAsteroid) o base militar (isAntaranRelic + banner).
    let hover: MpPlanetHoverDto
    /// Campos de desguace y detalle para estructuras de la Space Factory (SWFPlanetBuildingInfo).
    let canScrap: Bool?
    let scrapValue: Int?
    let upkeep: Float?
    let structureDescription: String?
    /// Modelo que tendrá la estructura en obra al terminar.
    let buildingPrefab: String?
}

/// Sistema estelar. El círculo de límite (OutterOrbit del juego) se ve si `showBoundary`.
/// `boundaryRadius` y los offsets de warpgates/planetas están en unidades de galaxia (las mismas de StarSummary.x/y).
struct MpSystemDto: Codable, Identifiable {
    var id: Int { starId }
    let starId: Int
    let showBoundary: Bool
    let boundaryRadius: Float
    /// Popup de la estrella (SWFOverPlanetInfo.ShowHoveringInfo(Star)): tipo, descripción y banner.
    let typeName: String
    let description: String
    let banner: String
    let warpgates: [MpWarpgateDto]
    let strength: [MpStrengthDto]?
}

/// Defensas orbitales y naves a la vista de un imperio en un planeta o sistema. `known` = false: hay `bases` defensas, pero
/// los sensores no las ven ahora.
struct MpStrengthDto: Codable, Identifiable, Equatable {
    var id: Int { civId }
    let civId: Int
    let name: String
    let colorHex: String
    let mine: Bool
    let ships: Int
    let bases: Int
    let attack: Int
    let defense: Int
    let known: Bool
}

/// Punto de salto en el borde del sistema (dx, dy desde la estrella). `discovered` = ya conocido.
struct MpWarpgateDto: Codable, Identifiable {
    let id: Int
    let dx: Float
    let dy: Float
    let discovered: Bool
    let toStarIds: [Int]
}

/// Planeta de un sistema descubierto. Posición real: (dx, dy) = (cos angle, sin angle) · orbitDistance.
struct MpPlanetDto: Codable, Identifiable {
    let id: Int
    let starId: Int
    let name: String
    let orbitIndex: Int
    let orbitDistance: Float
    let angle: Float
    let dx: Float
    let dy: Float
    /// false = planeta desconocido (gris, popup «Unexplored»); biomeKey/sizeKey vienen como "unknown".
    let explored: Bool
    let biomeKey: String
    let sizeKey: String
    let isAsteroid: Bool
    let isGasGiant: Bool
    let isAntaranRelic: Bool
    /// Popup del planeta explorado; nil si no está explorado.
    let hover: MpPlanetHoverDto?
    /// Widget de colonia sobre el planeta; nil si no hay colonia conocida.
    let colony: MpColonyWidgetDto?
    let strength: [MpStrengthDto]?
}

/// Contenido de SWFOverPlanetInfo.SetFocusedPlanet.
/// Asteroide: solo `name`. Reliquia antarana: `name` + `description` + `banner`.
struct MpPlanetHoverDto: Codable {
    let name: String
    let isAsteroid: Bool
    let isAntaranRelic: Bool
    let description: String
    let sizeName: String
    let sizeLevel: Int
    let biomeName: String
    let biomeClass: String
    let mineralName: String
    let mineralKey: String
    /// «Normal Gravity», etc. Va en rojo si `gravityBad`.
    let gravityText: String
    let gravityBad: Bool
    let gravityIcon: String
    let resources: [MpHoverResourceDto]
    let banner: String
    /// Raza dueña ("" si no hay colonia), su color y logo.
    let ownerRaceName: String
    let ownerColorHex: String?
    let ownerLogo: String
    let maxPopulation: Int
}

struct MpHoverResourceDto: Codable, Identifiable {
    var id: String { icon + label }
    let icon: String
    let value: Int
    let description: String
    let label: String
    let descriptionRuns: [MpRunDto]
}

/// Tramo de texto enriquecido del juego: texto (con color opcional) o un ícono en línea (`icon`, ruta "assets/…").
struct MpRunDto: Codable, Hashable {
    let text: String
    let color: String?
    let icon: String?
}

/// PlanetColonyInfo: nombre con el color de la raza; población y producción solo en colonias propias; íconos de estado.
struct MpColonyWidgetDto: Codable {
    let colonyId: Int
    let ownerCivId: Int
    let ownerColorHex: String
    let name: String
    let isOwn: Bool
    let isCapital: Bool
    let blockaded: Bool
    let population: Int
    /// Turnos para crecer: < 0 = hambruna (rojo), 0 = «-».
    let popEta: Int
    let popProgress: Float
    let popProgressNext: Float
    let isBuilding: Bool
    /// Turnos de la producción actual (0 = «-»).
    let prodEta: Int
    let prodProgress: Float
    let prodProgressNext: Float
    /// "structure" | "ship" | "project"
    let prodKind: String
    let prodName: String
    /// Contaminación 0…1 (solo propias y si supera el umbral).
    let pollution: Float
    /// Íconos de estado en orden (assets/icons/…): rally, capitol, revolt, blockade, starbase, gravityBad…
    let icons: [String]
    /// Tooltips al pasar el mouse sobre población y producción en el mapa (PlanetColonyInfo: TOOLTIP_COLONY_WIDGET1 / 2).
    let popTooltipTitle: String?
    let popTooltipLines: [String]?
    let prodTooltipTitle: String?
    let prodTooltipLines: [String]?
    /// Defensas y edificios únicos conocidos, para la tarjeta del planeta.
    let landmarks: [MpLandmarkDto]?
    /// Quién la bloquea.
    let blockadedBy: String?
    /// Planeta del mismo sistema al que exporta su producción.
    let exportsTo: Int?
}

struct MpLandmarkDto: Codable, Hashable {
    let name: String
    let defense: Bool
}

// MARK: - Alcance de flota (RPC fleet_reach)

struct FleetReachStarDto: Codable, Equatable {
    let starId: Int
    let eta: Int
}

struct FleetReachDto: Codable, Equatable {
    let fleetId: Int
    let stars: [FleetReachStarDto]
}

// MARK: - Combate

/// Resultado de un combate. `playerInvolved` = pantalla de resultado; si no, solo aviso y ícono en el mapa.
struct MpBattleDto: Codable, Identifiable, Hashable {
    var id: String { "\(combatId):\(nodeId):\(kind):\(attacker.civId):\(defender.civId):\(attacker.shipsLost):\(defender.shipsLost)" }
    let combatId: Int64
    /// "fleet" (SWFCombatFleet) | "colony" (SWFCombatColony)
    let kind: String
    let nodeId: Int
    let starId: Int?
    let locationName: String
    let playerInvolved: Bool
    let playerIsAttacker: Bool
    let playerWon: Bool
    let attackerWon: Bool
    let isStatistical: Bool
    /// Probabilidad de victoria del jugador 0…1 (-1 = sin dato).
    let victoryChances: Float
    /// «Victory» / «Defeat» (solo si el jugador participa).
    let resultTitle: String
    /// Asalto a colonia: «The Psilon bombardment has decimated the Meklar colony!».
    let resultText: String
    let attacker: MpBattleSideDto
    let defender: MpBattleSideDto
    let colony: MpColonyAssaultDto?
    /// Pasos del combate en el orden del motor, para animar el daño (GameSession.Combate.cs, PostTurnBattleView).
    let steps: [MpBattleStepDto]?
    /// El jugador ordenó la retirada y le quedaron naves (GameSession.Retirada.cs).
    let retreated: Bool?
}

/// Un paso del combate (SWFCombat.OnStep / SWFCombatFleet.OnTacticalStep). `onAttacker`: el paso afecta al atacante.
/// `identifier`: plano de la nave o COMBAT_RESULT_*; `health`/`shield` en 0…1 tras el paso (`shield` −1 = sin dato);
/// `frame`: cuadro del historial táctico o índice del evento; `author`: bomba del asalto; `invading`: paso de la invasión.
struct MpBattleStepDto: Codable, Hashable {
    let onAttacker: Bool
    let identifier: String
    let shipId: Int
    let health: Float
    let shield: Float
    let frame: Int
    let author: String?
    let invading: Bool
}

struct MpBattleSideDto: Codable, Hashable {
    let civId: Int
    let name: String
    let colorHex: String
    let logo: String
    /// «3 Ships» («» en un asalto a colonia sin naves).
    let fleetLabel: String
    let shipCount: Int
    let shipsLost: Int
    let militaryPower: Float
    let groups: [MpBattleGroupDto]
    /// Asalto a colonia: bombas, marines, población, estructuras… (imagen en assets/combat/<identifier>.png).
    let items: [MpColonyItemDto]
}

struct MpBattleGroupDto: Codable, Hashable, Identifiable {
    var id: Int { blueprintId }
    let blueprintId: Int
    let name: String
    let flagType: String
    let icon: String
    let ships: [MpBattleShipDto]
    /// «laser_cannon:TacticalLaser»: arma y clase del proyectil del motor.
    let weapons: [String]?
}

/// Salud y escudo en 0…1, absolutos (Ship.hullIntegrity), no relativos a la salud inicial.
struct MpBattleShipDto: Codable, Hashable {
    let id: Int
    let startHealth: Float
    let endHealth: Float
    let destroyed: Bool
    let hasShield: Bool
    /// Escudo al final del combate (historial táctico); 1 si la nave tiene escudo y no hubo combate táctico.
    let endShield: Float
}

struct MpColonyItemDto: Codable, Hashable, Identifiable {
    var id: String { identifier }
    let identifier: String
    let label: String
    let image: String
    let quantity: Int
    let lost: Int
    /// Solo COMBAT_RESULT_SHIELD: fracción final del escudo planetario (sus impactos no cuentan como unidades perdidas).
    let health: Float?
}

struct MpColonyAssaultDto: Codable, Hashable {
    let invasion: Bool
    let colonyDestroyed: Bool
    let colonyInvaded: Bool
    let planetDestroyed: Bool
    let nuclearBombsUsed: Int
    let biologicalBombsUsed: Int
    let troopTransportsUsed: Int
    let populationRemaining: Int
    let destroyedStructures: [String]
    /// Solo en un punto de salto, donde no hay planeta: el dibujo de la estructura (vacío si estaba a medio construir).
    let structureIcon: String?
    /// Modelo de la estructura atacada, en un planeta o en un punto de salto (vacío: a medio construir); nulo si es una colonia.
    let structurePrefab: String?
    let ships: [AssaultShipDto]?
    let transport: String?
    let pirateBase: Bool?
}

/// Ícono animado del mapa (SWFGalaxyEvents): combates ajenos visibles y colonizaciones ajenas.
/// type: "Fleet" | "Invasion" | "NuclearBombardment" | "BiologicalBombardment" | "Colonization".
struct MpGalaxyEventDto: Codable, Hashable {
    let type: String
    let nodeId: Int
    let starId: Int?
    let colorA: String
    let colorB: String
    let success: Bool
}

// MARK: - Investigación terminada

struct MpResearchCompletedDto: Codable, Identifiable {
    var id: Int { notificationId }
    let notificationId: Int
    let techKey: String
    let techName: String
    /// «Research Complete!» (o el título de descubrimiento por comercio, anomalía…).
    let title: String
    /// «Your scientists have made a breakthrough in» (+ nombre de la tecnología en mayúsculas).
    let subtitle: String
    let branch: Int
    /// Nodo ramificado sin rama elegida: mostrar SWFResearchSelectBranch con `branchChoices`.
    let needsBranchSelection: Bool
    /// «Subspace Fields research completed!» (título de la selección de rama).
    let branchTitle: String
    let apps: [MpResearchAppDto]
    let branchChoices: [MpResearchBranchDto]
    /// Botón «UPDATE YOUR BLUEPRINTS».
    let shipUpgradesAvailable: Bool
    let hasCurrentResearch: Bool
    /// Cómo llegó la tecnología (NewTechOrigin en minúsculas: normal, anomaly, orion, salvage, stolen, diplomacy); elige la frase del asesor.
    var origin: String? = nil
    /// No salió de la investigación propia: siempre a pantalla completa (GameStore+Hallazgos.swift).
    var obtained: Bool? = nil
}

struct MpResearchAppDto: Codable, Identifiable {
    var id: String { key }
    let key: String
    let name: String
    let icon: String
    let detailIcon: String
    let hologram: String
    let description: String
    let positives: [String]
    let negatives: [String]
    let descriptionRuns: [MpRunDto]
    let positiveRuns: [[MpRunDto]]
    let negativeRuns: [[MpRunDto]]
}

struct MpResearchBranchDto: Codable, Identifiable {
    var id: Int { branchIndex }
    let branchIndex: Int
    let app: MpResearchAppDto
}

// MARK: - Diplomacia: «What do you want for this?»

/// Ítem de la mesa de negociación devuelto por la IA. side: "offer" | "demand".
struct MpDealItemDto: Codable, Hashable {
    let side: String
    let typeKey: String
    let param: Int
    let label: String
}

/// Respuesta de la IA a ActionRequestFeedback. `dealUpdated` = la IA rearmó la mesa (`offers`/`demands`):
/// el botón pasa a «WHAT WOULD MAKE THIS WORK?» y el de demandar a PROPOSE.
struct MpFeedbackResult: Decodable {
    let responded: Bool
    let accepted: Bool
    let dealUpdated: Bool
    let offers: [MpDealItemDto]
    let demands: [MpDealItemDto]
    let responseText: String
    let audience: DiplomacyAudienceStateDto
}

// MARK: - Cola de pantallas después del turno

/// Pantallas que se muestran sobre el mapa al terminar un turno (o al abrir un aviso), en orden.
enum PostTurnItem: Identifiable {
    case battle(MpBattleDto)
    case research(MpResearchCompletedDto)
    case council(CouncilElectionDto)
    case gnn(GnnBroadcastDto)
    case aiDiplomacy(AiDiplomacyDto)   // audiencia que inicia la IA (GameStore+DiploIA.swift)
    case leader(LeaderPopupDto)   // líder ofrecido o que subió de nivel (GameStore+LiderPopup.swift)
    case assault(AssaultDto)   // bombardear e invadir una colonia sin defensas (GameStore+Asalto.swift)
    case retreat(RetreatOfferDto)   // ataque a una flota propia que puede retirarse (GameStore+Retirada.swift)
    case victoryThreat(VictoryThreatDto)   // un rival gana en pocos turnos (Screens/VictoryThreat.swift)
    case discovery(DiscoveryDto)   // Guardián vencido, portal antarano o Orion a la vista (GameStore+Hallazgos.swift)

    var id: String {
        switch self {
        case .battle(let b): return "battle:\(b.id)"
        case .research(let r): return "research:\(r.notificationId)"
        case .council(let c): return "council:\(c.id)"
        case .gnn(let g): return "gnn:\(g.id)"
        case .aiDiplomacy(let d): return "aidiplo:\(d.id)"
        case .leader(let p): return "leader:\(p.id)"
        case .assault(let a): return a.id
        case .retreat(let r): return "retreat:\(r.id)"
        case .victoryThreat(let v): return "victory:\(v.id)"
        case .discovery(let d): return "discovery:\(d.kind)"
        }
    }
}

/// Aviso de batalla en la columna lateral (los combates no son notificaciones del juego).
struct BattleNotice: Identifiable, Hashable {
    let id = UUID()
    let turn: Int
    let battle: MpBattleDto
}
