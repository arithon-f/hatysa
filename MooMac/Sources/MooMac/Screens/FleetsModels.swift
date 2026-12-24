import Foundation

// MARK: - Fleets Panel DTOs (Fase 2)

struct FleetsShipGroupDto: Codable, Identifiable {
    var id: Int { blueprintId }
    let blueprintId: Int
    let name: String
    let hullName: String
    let icon: String
    let count: Int
    let attack: Int
    let defense: Int
}

struct FleetsRowDto: Codable, Identifiable {
    let id: Int
    let name: String
    let starId: Int?
    let locationNodeId: Int
    let locationName: String
    /// «Warp point to MOBAS», «Near SAMSON»; vacío si el nombre basta.
    let locationDetail: String
    let locationIcon: String
    let locationIsExplored: Bool
    let status: String
    let eta: Int
    let attack: Int
    let defense: Int
    let fleetKind: String
    let shipCount: Int
    let ships: [FleetsShipGroupDto]
    /// Naves con diseño obsoleto que se pueden mejorar donde están ahora; cuántas alcanzan con los créditos de hoy y su costo en BC.
    let upgradableCount: Int
    let affordableCount: Int
    let affordableCost: Int
    /// ready, guarding, sleeping, skipped, working, exploring, travelling, no_moves
    let statusKey: String
    let damagedCount: Int

    /// «46 TITAN · 34 TRANSPORT»: naves por casco, de más a menos.
    var composition: String {
        var hulls: [String: Int] = [:]
        for s in ships { hulls[s.hullName, default: 0] += s.count }
        return hulls.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "\(Moo.num($0.value)) \($0.key)" }.joined(separator: " · ").uppercased()
    }
}

extension FleetSummary {
    /// La nave que la representa: la más fuerte o, sin armas, la que coloniza.
    var lead: ShipSummary? { ships.max { $0.firepower + ($0.canColonize ? 0.5 : 0) < $1.firepower + ($1.canColonize ? 0.5 : 0) } }

    /// Título de una flota propia: «Neptunus fleet» o, en viaje, «Fleet to Neptunus».
    func placeTitle(starName: (Int) -> String?) -> String {
        if let here = orbitingStarId.flatMap(starName) { return "\(here) fleet" }
        if let to = destinationStarId.flatMap(starName) { return "Fleet to \(to)" }
        return "Fleet"
    }
}

/// Nombre del estado de una flota (`statusKey`), igual en la lista, el panel y la búsqueda.
func fleetStatusLabel(_ key: String) -> String {
    switch key {
    case "sleeping": "Sleeping"
    case "skipped": "Skipped"
    case "working": "Building"
    case "guarding": "Guarding"
    case "exploring": "Exploring"
    case "no_moves": "No moves left"
    case "travelling": "Traveling"
    default: "Idle"
    }
}

struct FleetsListDto: Codable {
    let totalAttack: Int
    let totalDefense: Int
    let playerRaceColorHex: String
    let fleets: [FleetsRowDto]
}

extension GameStore {
    func fleetsGetList() async throws -> FleetsListDto {
        try await client.call("fleets_get_list")
    }
}
