import Foundation

// MARK: - Modelos y acciones de GNN (Galactic News Network, GameSession.Gnn.cs)

struct GnnBroadcastDto: Codable, Identifiable, Hashable {
    var id: String {
        let keys = news.map(\.id).joined(separator: ",")
        let rk = rankings?.featuredCategoryKey ?? ""
        return "gnn:\(turn):\(keys):\(rk)"
    }
    let turn: Int
    let year: Int
    let news: [GnnNewsItemDto]
    let rankings: GnnRankingsDto?
    let tickerJokes: [String]
    /// Hito de Orion: siempre a pantalla completa (GameStore+Hallazgos.swift).
    var milestone: Bool? = nil
}

struct GnnNewsItemDto: Codable, Identifiable, Hashable {
    let id: String
    let eventKey: String
    let eventType: String
    let headline: String
    let body: String
    let category: String
    let imageLabel: String
    let imageSwfId: Int?
    let primaryCivId: Int?
    let primaryRaceName: String?
    let primaryColorHex: String?
    let primaryLogoPath: String?
    let secondaryCivId: Int?
    let secondaryRaceName: String?
    let secondaryColorHex: String?
    let secondaryLogoPath: String?
    let rankingCategoryKey: String?
    let rankingTitle: String?
    let rankingSubtitle: String?
}

struct GnnRankingsDto: Codable, Hashable {
    let turn: Int
    let year: Int
    let featuredCategoryKey: String?
    let categories: [GnnRankingCategoryDto]
    let tickerJokes: [String]
}

struct GnnRankingCategoryDto: Codable, Identifiable, Hashable {
    var id: String { key }
    let key: String
    let label: String
    let title: String
    let subtitle: String
    let entries: [GnnRankingEntryDto]
}

struct GnnRankingEntryDto: Codable, Identifiable, Hashable {
    var id: Int { civId }
    let rank: Int
    let civId: Int
    let name: String
    let raceKey: String
    let raceAssetFolder: String
    let colorHex: String
    let logoPath: String
    let swfEmblemId: Int?
    let score: Int
    let isLocal: Bool
    let hasContact: Bool
}

extension GameStore {
    /// Consulta al servidor los rankings galácticos actuales (`gnn_rankings`).
    func fetchGnnRankings(category: String? = nil) async -> GnnRankingsDto? {
        let session = sessionGeneration
        var params: [String: Any] = [:]
        if let category, !category.isEmpty {
            params["category"] = category
        }
        do {
            let rk: GnnRankingsDto = try await client.call("gnn_rankings", params: params)
            guard session == sessionGeneration else { return nil }
            return rk
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Abre la pantalla de GNN directamente en la pestaña de rankings galácticos.
    func openGnnRankings(category: String? = nil) async {
        guard let rk = await fetchGnnRankings(category: category) else { return }
        let broadcast = GnnBroadcastDto(
            turn: rk.turn,
            year: rk.year,
            news: [],
            rankings: rk,
            tickerJokes: rk.tickerJokes
        )
        openByHand(.gnn(broadcast))
    }

    /// Cierra la emisión actual de GNN de la cola post-turno.
    func dismissGnn() {
        if case .gnn = postTurnQueue.first {
            postTurnQueue.removeFirst()
        } else {
            postTurnQueue.removeAll {
                if case .gnn = $0 { return true }
                return false
            }
        }
    }
}
