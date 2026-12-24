import Foundation

// MARK: - Pantalla de planeta en modo información (planeta libre o colonia ajena)
// RPC planet_view (GameSession.Planeta.cs): solo lo que el jugador conoce.

struct PlanetViewOwnerDto: Codable {
    let civId: Int
    let civName: String
    let raceName: String
    let colorHex: String
    /// Ruta "assets/races/<RAZA>/logo.png".
    let logo: String
}

struct PlanetViewTileDto: Codable {
    let output: Int
    let available: Bool
}

struct PlanetViewDto: Codable {
    let planetId: Int
    let starId: Int
    let starName: String
    let name: String
    /// "unexplored" | "free" | "alien" | "own"
    let kind: String
    let biomeKey: String
    let isAsteroid: Bool
    let isGasGiant: Bool
    let sizeName: String
    let sizeRating: Int
    let biomeName: String
    let biomeRating: Int
    let mineralName: String
    let mineralRating: Int
    let gravity: String
    let gravityBad: Bool
    let specials: [ColonySpecialDto]
    let biomeDescription: String
    let mineralDescription: String
    let maxPopulation: Int
    let colonizable: Bool
    /// Flota propia con nave colonizadora en órbita del planeta; nil si no hay.
    let colonyFleetId: Int?
    let flagged: Bool
    let owner: PlanetViewOwnerDto?
    let colonyId: Int?
    let population: Int
    let isCapital: Bool
    let inRevolt: Bool
    let blockaded: Bool
    let foodTiles: [PlanetViewTileDto]
    let industryTiles: [PlanetViewTileDto]
    /// Solo con flota propia en órbita o un espía infiltrado.
    let intel: PlanetIntelDto?
    /// Solo en un mundo independiente ya contactado.
    let minor: PlanetMinorDto?
}

extension GameStore {
    func planetView(_ planetId: Int) async throws -> PlanetViewDto {
        try await client.call("planet_view", params: ["planetId": planetId])
    }

    /// Clic en un planeta que no es mío (UIStatePlanet): la colonia propia abre su pantalla, el planeta explorado abre
    /// la pantalla de información y el inexplorado no abre nada.
    func openPlanetInfo(_ planetId: Int) async {
        let session = sessionGeneration
        guard let v = try? await planetView(planetId), session == sessionGeneration else { return }
        switch v.kind {
        case "own": if let id = v.colonyId { open(.colony(id)) }
        case "unexplored": break
        default: open(.planet(planetId))
        }
    }

    /// Marca o desmarca el planeta (FLAG) y devuelve la vista actualizada.
    func togglePlanetFlag(_ planetId: Int, flagged: Bool) async throws -> PlanetViewDto {
        _ = try await planetsSetFlag(planetId: planetId, flagged: flagged)
        return try await planetView(planetId)
    }

    /// COLONIZE (SWFUncolonizedPlanet.OnColonizeClicked): coloniza con la nave en órbita y vuelve al mapa.
    func colonizeFromPlanetInfo(fleetId: Int, planetId: Int) async {
        do {
            let res: ColonizeResult = try await client.call("colonize_planet", params: ["fleetId": fleetId, "planetId": planetId])
            if res.colonized { statusBanner = "New colony founded." }
            closeScreen()
            await refreshGalaxy()
            await revisarColonizaciones()   // cinemática y nombre (GameStore+Colonizar.swift)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
