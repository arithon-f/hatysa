import Foundation

// MARK: - Interstellar Stock Exchange (victoria económica) — RPC stock_get / stock_buy / stock_sell (GameSession.Bolsa.cs)

struct StockHolderDto: Codable, Identifiable, Hashable {
    var id: Int { civId }
    let civId: Int
    let name: String
    let raceKey: String
    let raceAssetFolder: String
    let colorHex: String
    let logoPath: String
    let isLocal: Bool
    let isKnown: Bool
    let gdp: Int
    let gdpSharePercent: Double
    let shares: Int
    let sharePercent: Double
}

struct StockExchangeDto: Codable, Hashable {
    let isActive: Bool
    let economicVictoryEnabled: Bool
    let turn: Int
    let galacticGdp: Int
    let totalShares: Int
    /// nil: la bolsa no tiene tope de acciones.
    let availableShares: Int?
    let playerShares: Int
    let playerSharePercent: Double
    let playerGdp: Int
    let playerGdpSharePercent: Double
    let winThresholdPercent: Double
    let victoryHoldTurns: Int
    /// Con ambas metas cumplidas, turnos que faltan para ganar.
    let victoryTurnsRemaining: Int?   // turnos por terminar, el actual incluido (1 = se gana al terminar este)
    let buyPrice: Int
    let sellPrice: Int
    let playerCredits: Int
    let playerIncome: Int
    let maxAffordableBuy: Int
    let canBuy: Bool
    let canSell: Bool
    let blockedReason: String?
    let holders: [StockHolderDto]
}

struct StockActionResultDto: Decodable {
    let exchange: StockExchangeDto
    let snapshot: GalaxySnapshot
}

extension GameStore {
    /// Estado de la bolsa para el jugador local (precios, acciones, accionistas).
    func fetchStockExchange() async throws -> StockExchangeDto {
        try await client.call("stock_get", params: ["revealAll": revealAll])
    }

    /// Compra acciones (ActionBuyShares) y actualiza el mapa y la barra superior con el snapshot nuevo.
    func buyShares(quantity: Int) async throws -> StockExchangeDto {
        try await stockTrade("stock_buy", quantity: quantity)
    }

    /// Vende acciones (ActionSellShares) y actualiza el mapa y la barra superior con el snapshot nuevo.
    func sellShares(quantity: Int) async throws -> StockExchangeDto {
        try await stockTrade("stock_sell", quantity: quantity)
    }

    private func stockTrade(_ method: String, quantity: Int) async throws -> StockExchangeDto {
        let session = sessionGeneration
        let res: StockActionResultDto = try await client.call(method, params: ["quantity": quantity, "revealAll": revealAll])
        if session == sessionGeneration { applySnapshot(res.snapshot, fitCamera: false) }
        return res.exchange
    }
}
