import Foundation

// MARK: - Modelos y acciones de Espionaje (RPC espionage_* en GameSession.Espionaje.cs)

struct EspionageTrainingDto: Codable, Hashable {
    let canTrain: Bool
    let isTraining: Bool
    let canAfford: Bool
    let buttonKey: String
    let buttonText: String
    let cost: Int
    let eta: Int
    let progress: Double
    let nextProgress: Double
    let startingLevel: Int
    let traineeName: String
    let traineePortraitPath: String
    let maintenanceCost: Double
}

struct EspionageAgentDto: Codable, Identifiable, Hashable {
    let id: Int
    let name: String
    let portraitPath: String
    let level: Int
    let levelProgress: Double
    let maintenanceCost: Double
    let offensiveRating: Double
    let state: String
    let stateLabel: String
    let stateDescription: String
    let stateIconPath: String
    let isCaptive: Bool
    let inTransit: Bool
    let isSleeping: Bool
    let isInfiltrated: Bool
    let canReceiveOrders: Bool
    let eta: Int
    let progress: Double
    let nextProgress: Double
    let retreatEta: Int
    let locationId: Int
    let locationName: String
    let locationOwnerCivId: Int?
    let isAtHome: Bool
    let localAuthorityLogoPath: String
    let localAuthorityColorHex: String
    let infiltratedEmpireId: Int
    let infiltratedColonyPlanetId: Int
    let targetEmpireId: Int?
    let targetColonyPlanetId: Int?
    let currentMissionKey: String?
    let currentMissionName: String?
    let currentMissionDescription: String?
    let currentMissionIconPath: String?
    let currentMissionRiskLevel: Int
    let currentMissionIsSelf: Bool
    let currentMissionProvidesInfiltration: Bool
    let canHold: Bool
    let canRecall: Bool
    let canCounterEspionage: Bool
    let canDismiss: Bool
    let canNegotiate: Bool
    let missionTurns: Int
    let missionTurnsDone: Int
}

struct EspionageMissionDto: Codable, Identifiable, Hashable {
    var id: String { key }
    let key: String
    let name: String
    let description: String
    let iconPath: String
    let thumbnailPath: String
    let locationType: String
    let length: Int
    let riskLevel: Int
    let riskFactor: Double
    let providesInfiltration: Bool
    let isBasicIntelligence: Bool
    let isInfiltrateColony: Bool
    let experienceReward: Double
    let enabled: Bool
    let isCurrentMission: Bool
    let canStartNow: Bool
    let needsTargetChoice: Bool
}

struct EspionageTargetColonyDto: Codable, Identifiable, Hashable {
    var id: Int { planetId }
    let planetId: Int
    let colonyId: Int
    let name: String
    let starName: String
    let biomeKey: String
    let biomeIconPath: String
    let population: Int
    let securityRating: Double
    let securityLevel: Int
    let inRevolt: Bool
}

struct EspionageTargetEmpireDto: Codable, Identifiable, Hashable {
    var id: Int { civId }
    let civId: Int
    let name: String
    let raceAssetFolder: String
    let colorHex: String
    let logoPath: String
    let securityRating: Double
    let securityLevel: Int
    let hasNoSpiesAgreement: Bool
    let colonies: [EspionageTargetColonyDto]
}

struct EspionageCapturedSpyDto: Codable, Identifiable, Hashable {
    var id: Int { agentId }
    let agentId: Int
    let missionId: Int
    let name: String
    let portraitPath: String
    let ownerCivId: Int
    let ownerName: String
    let ownerRaceAssetFolder: String
    let ownerColorHex: String
    let ownerLogoPath: String
    let locationName: String
    let level: Int
    let levelProgress: Double
    let canNegotiate: Bool
    let canRelease: Bool
    let canKill: Bool
}

struct EspionageReportDto: Codable, Identifiable, Hashable {
    let id: Int
    let title: String
    let description: String
    let icon: String
    let kind: String
}

struct EspionageOverviewDto: Codable {
    let turn: Int
    let localCivId: Int
    let localName: String
    let localRaceAssetFolder: String
    let localColorHex: String
    let localLogoPath: String
    let securityLevel: Int
    let empireSecurityRating: Double
    let offensiveRating: Double
    let hasSpyCenter: Bool
    let spyCenterColonyName: String?
    let unavailableMessage: String?
    let agentCount: Int
    let maxAgentCount: Int
    let credits: Double
    let selectedAgentId: Int?
    let selectedEmpireId: Int?
    let selectedPlanetId: Int?
    let training: EspionageTrainingDto
    let agents: [EspionageAgentDto]
    let empireMissions: [EspionageMissionDto]
    let colonyMissions: [EspionageMissionDto]
    let eligibleEmpires: [EspionageTargetEmpireDto]
    let capturedSpies: [EspionageCapturedSpyDto]
    let reports: [EspionageReportDto]
}

/// Agente que debe quedar seleccionado al abrir la pantalla de Espionaje (desde «A SPY NEEDS ORDERS»).
@MainActor private var espionageFocusSpyId: Int?

extension GameStore {
    /// Abre la pantalla de Espionaje enfocando opcionalmente a un agente concreto.
    func openEspionage(focusSpyId: Int? = nil) {
        espionageFocusSpyId = focusSpyId
        open(.espionage)
    }

    /// Lee y limpia el agente enfocado al abrir EspionageScreen.
    func consumeEspionageFocusSpyId() -> Int? {
        let id = espionageFocusSpyId
        espionageFocusSpyId = nil
        return id
    }

    func fetchEspionageOverview(agentId: Int? = nil, targetEmpireId: Int? = nil, targetPlanetId: Int? = nil) async throws -> EspionageOverviewDto {
        var params: [String: Any] = [:]
        if let agentId { params["agentId"] = agentId }
        if let targetEmpireId { params["targetEmpireId"] = targetEmpireId }
        if let targetPlanetId { params["targetPlanetId"] = targetPlanetId }
        return try await client.call("espionage_overview", params: params)
    }

    func espionageTrain() async throws -> EspionageOverviewDto {
        let res: EspionageOverviewDto = try await client.call("espionage_train")
        await refreshGalaxy()
        return res
    }

    func espionageCancelTrain() async throws -> EspionageOverviewDto {
        let res: EspionageOverviewDto = try await client.call("espionage_cancel_train")
        await refreshGalaxy()
        return res
    }

    func espionageAssignMission(agentId: Int, targetId: Int, missionKey: String) async throws -> EspionageOverviewDto {
        let res: EspionageOverviewDto = try await client.call("espionage_assign_mission", params: [
            "agentId": agentId,
            "targetId": targetId,
            "missionKey": missionKey
        ])
        await refreshPending()
        await refreshGalaxy()
        return res
    }

    func espionageHold(agentId: Int) async throws -> EspionageOverviewDto {
        let res: EspionageOverviewDto = try await client.call("espionage_hold", params: ["agentId": agentId])
        await refreshPending()
        return res
    }

    func espionageRecall(agentId: Int) async throws -> EspionageOverviewDto {
        let res: EspionageOverviewDto = try await client.call("espionage_recall", params: ["agentId": agentId])
        await refreshPending()
        return res
    }

    func espionageCounterEspionage(agentId: Int) async throws -> EspionageOverviewDto {
        let res: EspionageOverviewDto = try await client.call("espionage_counter", params: ["agentId": agentId])
        await refreshPending()
        return res
    }

    func espionageDismiss(agentId: Int) async throws -> EspionageOverviewDto {
        let res: EspionageOverviewDto = try await client.call("espionage_dismiss", params: ["agentId": agentId])
        await refreshPending()
        await refreshGalaxy()
        return res
    }

    func espionageReleasePrisoner(missionId: Int) async throws -> EspionageOverviewDto {
        let res: EspionageOverviewDto = try await client.call("espionage_release_prisoner", params: ["missionId": missionId])
        await refreshGalaxy()
        return res
    }

    func espionageKillPrisoner(missionId: Int) async throws -> EspionageOverviewDto {
        let res: EspionageOverviewDto = try await client.call("espionage_kill_prisoner", params: ["missionId": missionId])
        await refreshGalaxy()
        return res
    }
}
