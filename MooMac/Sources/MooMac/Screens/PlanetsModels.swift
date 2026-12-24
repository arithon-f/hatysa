import Foundation

// MARK: - Known Planets Panel DTOs (Fase 2)

struct PlanetsSpecialDto: Codable, Identifiable, Hashable {
    var id: String { "\(name):\(icon)" }
    let name: String
    let icon: String
}

struct PlanetsCivDto: Codable, Identifiable {
    var id: String { "\(raceKey):\(name)" }
    let raceKey: String
    let name: String
    let colorHex: String
    let logoIcon: String
    let hasContact: Bool
}

struct PlanetsRowDto: Codable, Identifiable {
    let id: Int
    let starId: Int
    let name: String
    let biomeKey: String
    let biomeName: String
    let biomeIcon: String
    let biomeRating: Int
    let sizeName: String
    let sizeLevel: Int
    let sizeRating: Int
    let scaleFactor: Float
    let mineralKey: String
    let mineralName: String
    let mineralRating: Int
    let gravity: String
    let maxPopulation: Int
    let specials: [PlanetsSpecialDto]
    let distance: Int
    let isFlagged: Bool
    let ownerRaceKey: String?
    let ownerName: String?
    let ownerLogoIcon: String?
    let ownerColorHex: String?
    /// Planificador de colonización: colonizable por el jugador (Planet.IsColonizable y sin colonia conocida),
    /// puntaje del asesor 0–100 (Planet.GetRating, relativo al mejor conocido), población máxima estimada para la raza
    /// del jugador y turnos desde su colonia más cercana a velocidad de nave colonia (-1 = inalcanzable o colonizado).
    let colonizableByPlayer: Bool?
    let advisorRating: Int?
    let estimatedMaxPop: Int?
    let nearestColonyEta: Int?
    /// Quién lo custodia, si el jugador lo sabe («the Guardian», «a space monster», «pirates»): baja el puntaje a un cuarto.
    let guardedBy: String?

    private enum CodingKeys: String, CodingKey {
        case id, starId, name, biomeKey, biomeName, biomeIcon, biomeRating, sizeName, sizeLevel, sizeRating, scaleFactor, mineralKey, mineralName, mineralRating
        case gravity, maxPopulation, specials, distance, isFlagged, ownerRaceKey, ownerName, ownerLogoIcon, ownerColorHex, colonizableByPlayer, advisorRating
        case estimatedMaxPop, nearestColonyEta, guardedBy = "guard"
    }
}

struct PlanetsKnownDto: Codable {
    let civilizations: [PlanetsCivDto]
    let planets: [PlanetsRowDto]
}

extension GameStore {
    func planetsGetKnown() async throws -> PlanetsKnownDto {
        try await client.call("planets_get_known")
    }

    func planetsSetFlag(planetId: Int, flagged: Bool) async throws -> PlanetsKnownDto {
        try await client.call("planets_set_flag", params: ["planetId": planetId, "flagged": flagged])
    }
}
