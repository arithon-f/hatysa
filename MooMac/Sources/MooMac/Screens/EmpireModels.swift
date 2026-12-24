import Foundation

struct EmpireOptionDto: Codable, Identifiable, Hashable {
    let id: Int
    let label: String
}

struct EmpireOverviewDto: Codable {
    let civId: Int
    let name: String
    let raceKey: String
    let raceAssetFolder: String
    let raceLogoPath: String
    let colorHex: String
    let capitalName: String
    let population: Int
    let strikers: Int
    let workerIconPath: String
    let coloniesCount: Int
    let credits: Int
    let netIncome: Int
    let taxLevelIndex: Int
    let taxOptions: [EmpireOptionDto]
    let researchOutput: Int
    let currentResearchKey: String?
    let currentResearchName: String?
    let currentResearchIcon: String?
    let currentResearchEta: Int
    let currentResearchProgress: Float
    let currentResearchProjected: Float
    let empireFocusId: Int
    let focusOptions: [EmpireOptionDto]
    let autobuildTemplates: [EmpireOptionDto]
    let colonies: [EmpireColonyRowDto]
    // Campos opcionales al final (servidores antiguos no los envían)
    var isStockExchangeActive: Bool? = nil
}

struct EmpireColonyRowDto: Codable, Identifiable, Equatable {
    var id: Int { colonyId }
    let colonyId: Int
    let planetId: Int
    let starId: Int
    let name: String
    let biomeKey: String
    let biomeIcon: String
    let sizeName: String
    let biomeDisplay: String
    let richnessName: String
    let gravityName: String
    let specialsText: String
    let isCapital: Bool
    let population: Int
    let maxPopulation: Int
    let strikers: Int
    let netCredits: Int
    let marinesCount: Int
    let marinesCapacity: Int
    let securityPercent: Int
    let moralePercent: Int
    let pollutionPercent: Int
    let netFood: Int
    let researchOutput: Int
    let productionOutput: Int
    let focusId: Int
    let focusLabel: String
    let buildKey: Int
    let buildTemplateName: String
    let autobuild: Bool
    let isFlagged: Bool
    let isBlockaded: Bool
    let currentBuildName: String
    let currentBuildIcon: String
    let currentBuildEta: String
    let canBuyCurrent: Bool
    let isCurrentBought: Bool
    let buyoutCost: Int
    let isCurrentProject: Bool   // Terraforming y similares: el juego no deja comprarlos
    let queuedItems: [EmpireQueueThumbDto]
    let warnings: [EmpireWarningDto]
    // Salud y amenazas (opcionales; nil con servidores antiguos)
    var autoCleanupActive: Bool? = nil
    var pollutionDowngradeEta: Int? = nil   // turnos hasta degradar el bioma; 0 = no contamina
    var popGrowthEta: Int? = nil            // >0 crece, <0 hambruna, 0 estancada/máxima
    var currentProdEta: Int? = nil
    var isIdle: Bool? = nil
    var isInRevolt: Bool? = nil
    var hostileThreatCount: Int? = nil      // solo flotas hostiles visibles (niebla de guerra)
    var hostileThreatMinEta: Int? = nil     // 0 = ya en órbita
}

struct EmpireQueueThumbDto: Codable, Identifiable, Equatable {
    var id: Int { index }
    let index: Int
    let name: String
    let icon: String
}

struct EmpireWarningDto: Codable, Identifiable, Equatable {
    var id: String { icon + tooltip }
    let icon: String
    let tooltip: String
}

extension EmpireColonyRowDto {
    /// Trade Goods, Export o nada: no hay un edificio ni una nave en marcha.
    var hasNoBuild: Bool {
        if isIdle ?? currentBuildName.isEmpty { return true }
        return (currentProdEta ?? 0) <= 0 && buyoutCost == 0 && !isCurrentBought
    }

    /// Le falta que el jugador elija. Con autobuild encendido, el juego pone solo lo que sigue y no cuenta.
    var needsProject: Bool { hasNoBuild && !autobuild }

    var canBuy: Bool { !hasNoBuild && canBuyCurrent && !isCurrentBought && buyoutCost > 0 }

    var shortDescription: String {
        [sizeName + " " + (biomeDisplay.components(separatedBy: " - ").last ?? biomeDisplay), richnessName, specialsText].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    struct Problem: Hashable {
        let name: String     // grupo al que pertenece
        let icon: Int?       // nil = colono en huelga de la raza (EmpireOverviewDto.workerIconPath)
        let text: String
    }

    var problems: [Problem] {
        var list: [Problem] = []
        let n = hostileThreatCount ?? 0, eta = hostileThreatMinEta ?? 0
        if n > 0 {
            list.append(Problem(name: "Under threat", icon: ColonyIcon.marines, text: eta == 0
                ? "\(Moo.plural(n, "hostile fleet")) in this system." : "\(Moo.plural(n, "hostile fleet")) on the way, the first in \(Moo.plural(eta, "turn"))."))
        }
        if isBlockaded { list.append(Problem(name: "Blockaded", icon: ColonyIcon.marines, text: "Blockaded by an enemy fleet.")) }
        if isInRevolt ?? false || moralePercent < 0 {
            list.append(Problem(name: "Unrest", icon: ColonyIcon.morale, text: isInRevolt ?? false ? "In revolt." : "Morale is \(moralePercent)%."))
        }
        if strikers > 0 { list.append(Problem(name: "On strike", icon: nil, text: "\(Moo.plural(strikers, "colonist")) on strike. Morale is \(moralePercent)%.")) }
        if let g = popGrowthEta, g < 0 { list.append(Problem(name: "Starving", icon: ColonyIcon.food, text: "Starving: loses a colonist \(ColonyText.when(-g)).")) }
        if let p = pollutionDowngradeEta, p > 0, p <= 5 {
            list.append(Problem(name: "Pollution", icon: ColonyIcon.pollution, text: "Pollution degrades the biome \(ColonyText.when(p))."))
        }
        return list
    }
}

extension GameStore {
    /// Órdenes de Empire: todas devuelven el imperio ya actualizado.
    func empireCall(_ method: String, _ params: [String: Any] = [:]) async throws -> EmpireOverviewDto {
        try await client.call(method, params: params)
    }
}
