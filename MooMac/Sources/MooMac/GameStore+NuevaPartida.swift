import Foundation

// MARK: - RPCs y acciones de «Partida nueva» (GameSession.Partida.cs)

extension GameStore {

    /// Carga el catálogo de razas, rasgos, opciones de galaxia, valores por defecto y razas personalizadas.
    func loadSetupOptions(force: Bool = false) async {
        let flow = newGameFlow
        if !force, flow.options != nil { return }
        guard !flow.isLoadingOptions else { return }

        flow.isLoadingOptions = true
        flow.loadError = nil
        do {
            let opts: SetupOptionsDto = try await client.call("setup_options")
            flow.applyOptions(opts, resetDraft: force)
        } catch {
            flow.loadError = error.localizedDescription
        }
        flow.isLoadingOptions = false
    }

    /// Al salir de las tres pantallas de NEW GAME (partida creada o vuelta al menú) cierra el flujo:
    /// la semilla automática se renueva para la próxima vez. Pasar de una pantalla a otra del flujo no lo cierra.
    func endNewGameFlowIfLeft() {
        switch menuRoute {
        case .raceSelection?, .customRace?, .matchSetup?: return
        default: newGameFlow.endSession()
        }
    }

    /// Valida el aspecto y los rasgos elegidos contra el servidor (`custom_race_validate`).
    func validateCustomRace(stereotypeKey: String, perks: [String: Int]) async throws -> CustomRaceValidateDto {
        let filtered = perks.filter { $0.value > 0 }
        return try await client.call("custom_race_validate", params: [
            "stereotypeKey": stereotypeKey,
            "perks": filtered
        ])
    }

    /// Guarda o actualiza una raza personalizada (`custom_race_save`) y refresca el catálogo local.
    /// Solo toca el catálogo y la selección; aplicar la respuesta al editor es decisión de quien llama (generación de edición).
    @discardableResult
    func saveCustomRace(
        key: String?,
        name: String,
        emperorName: String,
        stereotypeKey: String,
        perks: [String: Int]
    ) async throws -> CustomRaceDto {
        var params: [String: Any] = [
            "name": name,
            "emperorName": emperorName,
            "stereotypeKey": stereotypeKey,
            "perks": perks.filter { $0.value > 0 }
        ]
        if let key, !key.isEmpty {
            params["key"] = key
        }
        let saved: CustomRaceDto = try await client.call("custom_race_save", params: params)
        let flow = newGameFlow
        if let idx = flow.customRaces.firstIndex(where: { $0.key == saved.key }) {
            flow.customRaces[idx] = saved
        } else {
            flow.customRaces.append(saved)
        }
        flow.reconcileCustomSelection()
        return saved
    }

    /// Borra una raza personalizada guardada (`custom_race_delete`) y actualiza el catálogo y la selección por clave.
    func deleteCustomRace(key: String) async throws {
        let _: CustomRaceDeleteDto = try await client.call("custom_race_delete", params: ["key": key])
        let flow = newGameFlow
        flow.customRaces.removeAll { $0.key == key }
        flow.reconcileCustomSelection()
        if flow.customDraft.savedKey == key {
            flow.customDraft.savedKey = nil
        }
    }

    /// Crea e inicia la partida nueva con toda la configuración del borrador (`new_game`).
    /// Al terminar, limpia el estado de la sesión anterior, deja `menuRoute = nil` y aterriza en la galaxia.
    func startNewGame() async {
        let flow = newGameFlow
        guard !flow.isStartingGame else { return }
        if let seedError = flow.seedError {
            flow.startError = seedError
            return
        }
        flow.isStartingGame = true
        flow.startError = nil
        isBusy = true
        errorMessage = nil
        loadingOverlay = MenuLoadingInfo(title: flow.effectiveRaceName, subtitle: "Creating the galaxy…",
                                         raceFolder: flow.raceKey == "race_random" ? nil : flow.effectiveAssetFolder)
        defer { loadingOverlay = nil }

        flow.freeTakenRaces()
        flow.saveNow()

        var params: [String: Any] = [
            "opponents": flow.opponents,
            "opponentRaces": flow.opponentRaces,
            "allowPirates": flow.allowPirates,
            "allowMonsters": flow.allowMonsters,
            "allowRandomEvents": flow.allowRandomEvents,
            "allowIndependentPlanets": flow.allowIndependentPlanets,
            "allowPerks": flow.allowPerks,
            "spawnEarlyGamePlanets": flow.spawnEarlyGamePlanets,
            "antarans": flow.antarans,
            "victory": [
                "economic": flow.victory.economic,
                "diplomatic": flow.victory.diplomatic,
                "technological": flow.victory.technological,
                "excellence": flow.victory.excellence,
                "maxTurns": max(1, flow.victory.maxTurns)
            ],
            "revealAll": revealAll
        ]

        if let custom = flow.selectedCustomRace {
            params["customRace"] = [
                "name": custom.name,
                "emperorName": flow.effectiveEmperorName,
                "stereotypeKey": custom.stereotypeKey,
                "perks": custom.perks.filter { $0.value > 0 }
            ] as [String: Any]
            params["playerName"] = flow.effectiveEmperorName
        } else {
            params["raceKey"] = flow.raceKey
            let trimmedLeader = flow.playerName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedLeader.isEmpty {
                params["playerName"] = trimmedLeader
            }
        }

        if let galaxy = flow.resolvedGalaxy() {
            params["galaxyModel"] = galaxy.model
            params["galaxySize"] = galaxy.size
        }
        if !flow.startPoint.isEmpty { params["startPoint"] = flow.startPoint }
        if !flow.planetaryDensity.isEmpty { params["planetaryDensity"] = flow.planetaryDensity }
        if !flow.difficulty.isEmpty { params["difficulty"] = flow.difficulty }
        if !flow.researchSpeed.isEmpty { params["researchSpeed"] = flow.researchSpeed }
        if !flow.productionSpeed.isEmpty { params["productionSpeed"] = flow.productionSpeed }
        if !flow.populationGrowthSpeed.isEmpty { params["populationGrowthSpeed"] = flow.populationGrowthSpeed }
        if let seed = flow.parsedSeed { params["seed"] = seed }

        do {
            let snap = try await callNewGame(&params)
            if !snap.gameId.isEmpty {
                let chosen = flow.galaxyNebula == GalaxyNebulaCatalog.randomKey ? nil : flow.galaxyNebula
                GalaxyNebulaStore.shared.setNebula(chosen, forGameId: snap.gameId)
            }
            resetSessionState()
            applySnapshot(snap, fitCamera: true)
            selectedColonyDetail = nil
            await selectFleet(nil)
            if let cap = snap.stars.first(where: { $0.hasPlayerColony }) {
                await selectStar(cap.id)
            }
            menuRoute = nil
        } catch {
            flow.startError = !Self.noCabe(error) ? error.localizedDescription
                : flow.seedIsManual ? "Too many empires for this galaxy and seed. Try another seed, fewer opponents or a larger galaxy."
                : Self.noRoomText
        }

        isBusy = false
        flow.isStartingGame = false
    }

    /// `new_game`; si con la semilla automática no caben todos los imperios en la galaxia, prueba con otra (hasta 10).
    private func callNewGame(_ params: inout [String: Any]) async throws -> GalaxySnapshot {
        for _ in 1..<10 where !newGameFlow.seedIsManual {
            do { return try await client.call("new_game", params: params) } catch {
                guard Self.noCabe(error) else { throw error }
                newGameFlow.randomizeSeed()
                params["seed"] = newGameFlow.parsedSeed
            }
        }
        return try await client.call("new_game", params: params)
    }

    /// `new_game` sin semilla: el servidor elige otra en cada intento.
    func callNewGameAnySeed(_ params: [String: Any]?) async throws -> GalaxySnapshot {
        for _ in 1...10 {
            do { return try await client.call("new_game", params: params) } catch { guard Self.noCabe(error) else { throw error } }
        }
        throw NSError(domain: "MooMac", code: 1, userInfo: [NSLocalizedDescriptionKey: Self.noRoomText])
    }

    private static let noRoomText = "Too many empires for this galaxy. Try fewer opponents or a larger galaxy."

    /// El motor encontró menos sistemas que planetas independientes por ubicar (GalacticSector.ChooseMinorCivSystems).
    private static func noCabe(_ error: Error) -> Bool {
        error.localizedDescription == "no_room"
    }
}
