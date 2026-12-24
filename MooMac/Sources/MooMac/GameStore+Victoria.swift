import Foundation

// MARK: - Modelos y carga de Path to Victory (F6) — RPC victory_progress (GameSession.Victoria.cs)

struct VictoryRankingRowDto: Codable, Identifiable, Hashable {
    var id: Int { civId }
    let civId: Int
    let rank: Int
    let name: String
    let raceKey: String
    let raceAssetFolder: String
    let colorHex: String
    let logoPath: String
    let thumbnailPath: String
    let isLocal: Bool
    let isAlive: Bool
    let isKnown: Bool
    let metricValue: Double
    let metricText: String
}

struct VictoryScoreRowDto: Codable, Identifiable, Hashable {
    var id: String { "\(label):\(value)" }
    let label: String
    let value: Int
}

struct VictoryCategoryDto: Codable, Identifiable, Hashable {
    var id: String { key }
    let key: String
    let title: String
    let description: String
    let enabled: Bool
    let active: Bool
    let playerRank: Int
    let playerScore: Int
    let metricLabel: String
    let breakdown: [VictoryScoreRowDto]
    let rankings: [VictoryRankingRowDto]
}

struct VictoryTimelinePointDto: Codable, Hashable {
    let turn: Int
    let score: Int
    let gdp: Int
    let population: Int
    let colonies: Int
    let army: Int
    let warfronts: Int
}

struct VictoryTimelineSeriesDto: Codable, Identifiable, Hashable {
    var id: Int { civId }
    let civId: Int
    let raceKey: String
    let name: String
    let raceAssetFolder: String
    let colorHex: String
    let logoPath: String
    let isLocal: Bool
    let isKnown: Bool
    let isAlive: Bool
    let points: [VictoryTimelinePointDto]
}

struct VictoryProgressDto: Codable {
    let turn: Int
    let excellenceTurnLimit: Int
    let remainingTurns: Int
    let councilNextVoteTurns: Int
    /// Votos para ganar la elección; -1 = el consejo no sesiona.
    let councilVotesNeeded: Int
    let isSandboxMode: Bool
    let localCivId: Int
    let localName: String
    let localRaceAssetFolder: String
    let localColorHex: String
    let localLogoPath: String
    let economicShareTargetPct: Double
    let economicHoldTurns: Int
    let antaranRelicsRequired: Int
    let timelineStep: Int
    let categories: [VictoryCategoryDto]
    let timeline: [VictoryTimelineSeriesDto]
}

extension GameStore {
    /// Obtiene el avance de todas las civilizaciones mayores hacia cada condición de victoria y el timeline histórico.
    func fetchVictoryProgress() async throws -> VictoryProgressDto {
        try await client.call("victory_progress", params: ["revealAll": revealAll])
    }
}
