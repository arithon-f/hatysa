import Foundation

// MARK: - Flotas: panel FleetControl, rutas y órdenes (RPC de GameSession.Flotas.cs)

extension GameStore {
    /// Elige una flota (clic en el mapa, pestaña o «siguiente flota») y carga su panel. nil la deselecciona.
    func selectFleet(_ fleetId: Int?) async {
        fleetRoutePreview = nil
        if fleetId != selectedFleetId { fleetShipSelection = []; fleetExtraIds = []; fleetOrderPopup = nil }
        if combat.targets != nil || combat.compare != nil { combat.targets = nil; combat.compare = nil }
        selectedFleetId = fleetId
        guard fleetId != nil else {
            fleetControl = nil
            return
        }
        await refreshFleetControl()
    }

    func refreshFleetControl() async {
        guard let fid = selectedFleetId else { fleetControl = nil; return }
        fleetControlGeneration += 1
        let gen = fleetControlGeneration
        do {
            let dto: FleetControlDto = try await client.call("fleet_control", params: [
                "fleetId": fid, "shipIds": fleetShipSelection, "revealAll": revealAll
            ])
            guard gen == fleetControlGeneration, selectedFleetId == fid else { return }
            fleetControl = dto
            fleetShipSelection = dto.selectedShipIds
        } catch {
            // Un error de una solicitud vieja no borra una selección posterior
            guard gen == fleetControlGeneration, selectedFleetId == fid else { return }
            fleetControl = nil
            selectedFleetId = nil
            fleetShipSelection = []
        }
    }

    /// Pestañas visibles en el panel de flota: en vista galáctica conserva la agrupación por estrella del servidor;
    /// en vista de sistema filtra a las flotas del marcador seleccionado (mismo nodo y dueño) y recalcula el índice por `fleetId`.
    func visibleFleetTabs(for fc: FleetControlDto, systemView: Bool) -> (tabs: [FleetTabDto], selectedIndex: Int) {
        guard systemView,
              let snap = snapshot,
              let memberIds = FleetMotion.markerMemberIds(for: fc.fleetId, in: snap, systemView: true) else {
            let idx = fc.tabs.firstIndex(where: { $0.fleetId == fc.fleetId }) ?? fc.selectedTab
            return (fc.tabs, idx)
        }
        let filtered = fc.tabs.filter { memberIds.contains($0.fleetId) }
        guard !filtered.isEmpty else {
            let idx = fc.tabs.firstIndex(where: { $0.fleetId == fc.fleetId }) ?? fc.selectedTab
            return (fc.tabs, idx)
        }
        let relabeled = filtered.enumerated().map { idx, tab in
            let label = idx < fc.tabs.count ? fc.tabs[idx].label : tab.label
            return FleetTabDto(fleetId: tab.fleetId, label: label)
        }
        let selectedIndex = relabeled.firstIndex(where: { $0.fleetId == fc.fleetId }) ?? 0
        return (relabeled, selectedIndex)
    }

    func chooseFleetShips(_ ids: Set<Int>) async {
        guard let fc = fleetControl, fc.fleetId == selectedFleetId, fc.canSplit, fc.isPlayerOwned else { return }
        fleetShipSelection = fc.ships.map(\.id).filter(ids.contains)
        fleetRoutePreview = nil
        await refreshFleetControl()
    }

    /// ⇧-clic en una flota propia: la suma a la elegida o la quita. Sin ninguna elegida, la elige.
    func toggleExtraFleet(_ id: Int) async {
        guard fleetControl?.isPlayerOwned == true, let main = selectedFleetId,
              snapshot?.fleets.contains(where: { $0.id == id && $0.isPlayerOwned }) == true else { await selectFleet(id); return }
        if let i = fleetExtraIds.firstIndex(of: id) { fleetExtraIds.remove(at: i) }
        else if id != main { fleetExtraIds.append(id) }
        else if let next = fleetExtraIds.first {
            let rest = Array(fleetExtraIds.dropFirst())
            await selectFleet(next)
            fleetExtraIds = rest
        }
    }

    /// Botón de la barra de acciones del panel de la flota `panelFleetId` (debe ser la elegida ahora).
    func performFleetAction(_ action: FleetActionDto, panelFleetId: Int) async {
        guard let fid = selectedFleetId, fid == panelFleetId, fleetControl?.fleetId == fid, action.enabled, action.supported,
              !fleetPopupOpen else { return }
        // ATTACK abre la elección de blanco (como PickToAttack del juego) en vez de atacar al primero que haya
        if action.id == "attack" {
            await openCombatTargets(fleetId: fid)
            return
        }
        if action.id == "antares" {
            await openCombatTargets(fleetId: fid, antares: true)
            return
        }
        // BUILD, UPGRADE y SCRAP abren su ventana (FleetOrderPopups.swift), que manda la orden al confirmar
        if ["build", "upgrade", "scrap"].contains(action.id) {
            guard !isBusy, !turnoEnPausa else { return }
            let session = sessionGeneration, ships = fleetShipSelection
            let popup = await loadFleetOrderPopup(action.id, fleetId: fid)
            // Respuesta tardía (#16): solo si sigue la misma partida, la misma flota y las mismas naves elegidas
            guard session == sessionGeneration, selectedFleetId == fid, fleetControl?.fleetId == fid,
                  fleetShipSelection == ships, !isBusy else { return }
            fleetOrderPopup = popup
            return
        }
        await runFleetOrder("fleet_action", ["fleetId": fid, "action": action.id, "shipIds": fleetShipSelection, "revealAll": revealAll])
    }

    /// Ruta estimada hacia un nodo (hover con una flota elegida). nil la oculta.
    func previewFleetRoute(to nodeId: Int?) async {
        fleetHoverNodeId = nodeId
        guard let nodeId, let fid = selectedFleetId, fleetControl?.isPlayerOwned == true else {
            fleetRoutePreview = nil
            return
        }
        let ships = fleetShipSelection, extras = fleetExtraIds
        if let r = fleetRoutePreview, r.fleetId == fid, r.targetNodeId == nodeId, fleetExtraRoutes.map(\.fleetId) == extras { return }
        do {
            let r = try await routes(fid, ships, extras, to: nodeId)
            guard selectedFleetId == fid, fleetHoverNodeId == nodeId, fleetShipSelection == ships, fleetExtraIds == extras else { return }
            fleetExtraRoutes = Array(r.dropFirst())
            fleetRoutePreview = r[0]
        } catch {
            fleetRoutePreview = nil
        }
    }

    /// La ruta de la flota elegida y después la de cada una de las sumadas.
    private func routes(_ fid: Int, _ ships: [Int], _ extras: [Int], to nodeId: Int) async throws -> [FleetRouteDto] {
        var out: [FleetRouteDto] = []
        for (id, sel) in [(fid, ships)] + extras.map({ ($0, [Int]()) }) {
            out.append(try await client.call("fleet_preview_route", params: ["fleetId": id, "targetNodeId": nodeId, "shipIds": sel]))
        }
        return out
    }

    /// Por qué esa flota no terminaría en el destino; nil si va o si ya está ahí y se queda.
    func whyNotGoing(_ r: FleetRouteDto) -> String? {
        if r.canTravel { return nil }
        let f = snapshot?.fleets.first { $0.id == r.fleetId }
        if !r.here { return f?.orbitingStarId == r.targetNodeId ? "can't get past the jump point" : "can't get there" }
        return f?.inTransit == true ? "is only passing through" : nil
    }

    /// Naves de esa flota que recibirían la orden: de la elegida, las elegidas (sin ninguna, todas); de las sumadas, todas.
    func orderedShips(_ id: Int) -> Int {
        id == selectedFleetId && !fleetShipSelection.isEmpty ? fleetShipSelection.count : snapshot?.fleets.first { $0.id == id }?.shipCount ?? 0
    }

    /// «Neptunus fleet» o, en viaje, «Fleet to Neptunus».
    func fleetPlace(_ id: Int) -> String {
        snapshot?.fleets.first { $0.id == id }?.placeTitle { sid in snapshot?.stars.first { $0.id == sid }?.name } ?? "Fleet"
    }

    /// Clic derecho en un destino: mueve la flota elegida (o las naves elegidas) y las sumadas con ⇧.
    /// Si solo algunas pueden llegar, pregunta antes de separar el grupo.
    func moveSelectedFleet(to nodeId: Int) async {
        guard let fid = selectedFleetId, let fc = fleetControl, fc.fleetId == fid, fc.isPlayerOwned else { return }
        pendingMoveFleetId = nil
        fleetRoutePreview = nil
        let extras = fleetExtraIds, ships = fleetShipSelection
        if !extras.isEmpty {
            guard !fleetOrderInFlight, !isBusy, !turnoEnPausa else { return }
            let session = sessionGeneration
            let r: [FleetRouteDto]
            do { r = try await routes(fid, ships, extras, to: nodeId) } catch { errorMessage = error.localizedDescription; return }
            guard session == sessionGeneration, selectedFleetId == fid, fleetShipSelection == ships, fleetExtraIds == extras, !fleetPopupOpen else { return }
            let go = r.filter(\.canTravel).map(\.fleetId), stay = r.filter { whyNotGoing($0) != nil }
            if !go.isEmpty, !stay.isEmpty {
                fleetOrderPopup = .partialMove(fleetId: fid, nodeId: nodeId, place: r[0].targetName, go: go, stay: stay)
                return
            }
            // Nadie llega: la orden de una bloqueada abre el aviso que explica por qué
            await sendFleets(go.isEmpty ? stay.filter { !$0.here }.prefix(1).map(\.fleetId) : go, to: nodeId)
            return
        }
        await sendFleets([fid], to: nodeId)
    }

    /// Manda esas flotas; la elegida, solo con las naves elegidas.
    func sendFleets(_ ids: [Int], to nodeId: Int) async {
        var sound: String? = "STARMAP_DESTINATION"   // GalaxyViewUserInput: uno por orden, aunque vayan varias flotas
        let main = selectedFleetId   // al dividirla, la elegida pasa a ser la que se mandó
        if let main, ids.contains(main) {
            await runFleetOrder("fleet_move", ["fleetId": main, "targetNodeId": nodeId, "shipIds": fleetShipSelection, "revealAll": revealAll], sound: sound)
            sound = nil
            guard combat.blockedTravel == nil else { return }
        }
        for id in ids where id != main {
            await runFleetOrder("fleet_move", ["fleetId": id, "targetNodeId": nodeId, "shipIds": [Int](), "revealAll": revealAll], follow: false, sound: sound)
            sound = nil
        }
    }

    /// Repite la orden de colonizar tras aceptar el aviso.
    func confirmColonize(fleetId: Int, shipIds: [Int]) async {
        guard selectedFleetId == fleetId else { return }
        await runFleetOrder("fleet_action", ["fleetId": fleetId, "action": "colonize", "shipIds": shipIds, "confirmed": true, "revealAll": revealAll])
    }

    /// Hay una ventana de órdenes de flota abierta (CombatOverlay las dibuja y lo refleja en `modalPopupOpen`).
    var fleetPopupOpen: Bool {
        fleetOrderPopup != nil || combat.targets != nil || combat.confirm != nil || combat.blockedTravel != nil || tacticalChoice != nil
    }

    func closeFleetPopups() {
        fleetOrderPopup = nil
        tacticalChoice = nil
        combat.targets = nil; combat.confirm = nil; combat.blockedTravel = nil
    }

    /// La colonia con el alfiler del mapa: punto de reunión permanente de UCP.
    func isRallyPoint(_ planetId: Int) -> Bool { mapPlanet(planetId)?.colony?.icons.contains { $0.hasSuffix("icon_rally.png") } == true }

    /// Marca una colonia propia como punto de reunión, o la desmarca si ya lo era.
    func toggleRallyPoint(_ planetId: Int) async {
        guard !fleetOrderInFlight, !isBusy, !turnoEnPausa else { return }
        let session = sessionGeneration
        do {
            let snap: GalaxySnapshot = try await client.call("set_rally_point", params: ["planetId": planetId, "revealAll": revealAll])
            guard session == sessionGeneration else { return }
            snapshot = snap
            AudioManager.shared.play("STARMAP_CLICK")
            if selectedFleetId != nil { await refreshFleetControl() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Botón MOVE: mueve ya las flotas propias con órdenes pendientes (ForceFleetMovement).
    func forceFleetMovement() async {
        await runFleetOrder("fleet_force_move", ["revealAll": revealAll], keepFleet: selectedFleetId)
    }

    /// Consejo, audiencia de la IA o ataque pendientes: el servidor tiene el turno suspendido y no admite órdenes.
    var turnoEnPausa: Bool {
        postTurnQueue.contains { item in
            switch item {
            case .council, .aiDiplomacy, .retreat: return true
            default: return false
            }
        }
    }

    /// Envía una orden, aplica el mapa nuevo y sigue a la flota que devuelve el servidor (`follow: false` deja la elegida).
    func runFleetOrder(_ method: String, _ params: [String: Any], keepFleet: Int? = nil, follow: Bool = true, sound: String? = nil) async {
        guard !fleetOrderInFlight, !isBusy, !turnoEnPausa else { return }
        fleetOrderInFlight = true
        defer { fleetOrderInFlight = false }
        let session = sessionGeneration
        let fleetBefore = selectedFleetId
        do {
            let res: FleetOrderResult = try await client.call(method, params: params)
            guard session == sessionGeneration else { return }
            await applyFleetOrder(res, method: method, params: params, fleetBefore: fleetBefore, keepFleet: keepFleet, follow: follow, sound: sound)
        } catch {
            errorMessage = error.localizedDescription
            await refreshFleetControl()
        }
    }

    /// Lo que sigue a una orden cumplida. También cierra las batallas dirigidas (GameStore+Tactico.swift).
    func applyFleetOrder(_ res: FleetOrderResult, method: String, params: [String: Any], fleetBefore: Int?, keepFleet: Int? = nil, follow: Bool = true, sound: String? = nil) async {
        let session = sessionGeneration
        snapshot = res.snapshot
        if let blocked = res.blockedDialog {
            showBlockedTravelDialog(blocked)
            return
        }
        if let sound { AudioManager.shared.play(sound) }
        if let confirm = res.confirm, let fid = selectedFleetId {
            fleetOrderPopup = .colonize(confirm, fleetId: fid, shipIds: fleetShipSelection)
            return
        }
        if let war = res.war, let civ = res.warCivId, let fid = selectedFleetId {
            combat.confirm = CombatOrder(fleetId: fid, shipIds: fleetShipSelection, targetCivId: civ, kind: params["action"] as? String ?? "blockade", war: war)
            return
        }
        if let msg = res.message { if method == "combat_attack", params["kind"] as? String != "destroy" { errorMessage = msg } else { statusBanner = msg } }
        if let combats = res.combats, !combats.isEmpty { lastCombats = combats }
        if let battles = res.battles, !battles.isEmpty { receiveBattles(battles, turn: snapshot?.turn ?? 0, replace: false) }
        // Antares: el informe se ve siempre, y al cerrarlo sale la pantalla de victoria
        if params["kind"] as? String == "antares", let b = res.battles?.last { openByHand(.battle(b)) }
        if method == "combat_attack" { await showAntaranAudiences() }   // GameStore+Eventos.swift
        guard session == sessionGeneration else { return }
        if let end = res.endGame {   // el servidor ya no atiende el panel de la flota
            receiveEndGame(end, destroyed: nil)
            selectedFleetId = nil
            fleetControl = nil
            return
        }
        // Si mientras tanto el jugador eligió otra flota, se respeta su elección (#16)
        if follow, selectedFleetId == fleetBefore {
            fleetShipSelection = []
            selectedFleetId = res.fleetId ?? res.snapshot.fleets.first { $0.id == keepFleet }?.id   // la flota pudo morir en la batalla
        }
        fleetExtraIds.removeAll { id in id == selectedFleetId || !res.snapshot.fleets.contains { $0.id == id } }
        if selectedFleetId == nil { fleetControl = nil } else { await refreshFleetControl() }
        if let sid = selectedStarId {
            selectedStarDetail = try? await client.call("get_star_detail", params: ["starId": sid, "revealAll": revealAll])
        }
        await MapAnomalies.shared.reload(self)
        await MapBlockers.shared.reload(self)
        await revisarColonizaciones()   // COLONIZE: cinemática y nombre (GameStore+Colonizar.swift)
    }

    // MARK: Órdenes con ventana (GameSession.Ordenes.cs)

    /// Pide los datos de la ventana de BUILD, UPGRADE o SCRAP para la selección actual.
    func loadFleetOrderPopup(_ actionId: String, fleetId: Int) async -> FleetOrderPopup? {
        let ships = fleetShipSelection
        do {
            switch actionId {
            case "build":
                let o: FleetBuildOptionsDto = try await client.call("fleet_build_options", params: ["fleetId": fleetId])
                return .build(o)
            case "upgrade":
                let o: FleetUpgradeOptionsDto = try await client.call("fleet_upgrade_options", params: ["fleetId": fleetId, "shipIds": ships])
                return .upgrade(o, shipIds: ships)
            case "scrap":
                let o: FleetScrapOptionsDto = try await client.call("fleet_scrap_options", params: ["fleetId": fleetId, "shipIds": ships])
                return .scrap(o, shipIds: ships)
            default:
                return nil
            }
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// La nave obrera empieza la obra elegida (ActionWorkerBuild).
    func fleetBuild(fleetId: Int, key: String) async {
        guard selectedFleetId == fleetId, fleetControl?.fleetId == fleetId else { return }   // ventana de otra flota (#16)
        await runFleetOrder("fleet_build", ["fleetId": fleetId, "key": key, "revealAll": revealAll])
    }

    /// Mejora esas naves a su diseño más nuevo.
    func fleetUpgrade(fleetId: Int, shipIds: [Int]) async {
        guard selectedFleetId == fleetId, fleetControl?.fleetId == fleetId, !shipIds.isEmpty else { return }   // ventana de otra flota (#16)
        await runFleetOrder("fleet_upgrade", ["fleetId": fleetId, "shipIds": shipIds, "revealAll": revealAll])
    }

    func fleetScrap(fleetId: Int, shipIds: [Int], quantity: Int) async {
        guard selectedFleetId == fleetId, fleetControl?.fleetId == fleetId else { return }   // ventana de otra flota (#16)
        await runFleetOrder("fleet_scrap", ["fleetId": fleetId, "shipIds": shipIds, "quantity": quantity, "revealAll": revealAll])
    }

    // MARK: Logística (lista de flotas)

    /// Botón REFIT de la lista: elige la flota y abre la ventana de la orden UPGRADE.
    func openFleetRefit(_ fleetId: Int) async {
        await selectFleet(fleetId)
        guard let action = fleetControl?.actions.first(where: { $0.id == "upgrade" && $0.enabled }) else { return }
        await performFleetAction(action, panelFleetId: fleetId)
    }

    /// Manda a explorar solas a todas las flotas ociosas con exploradores (RPC fleet_explore_all_scouts).
    func exploreAllIdleScouts() async {
        await runFleetOrder("fleet_explore_all_scouts", ["revealAll": revealAll], keepFleet: selectedFleetId)
    }
}

/// Turnos que tarda la flota elegida (y las sumadas con ⇧) en llegar a cada estrella (RPC fleet_reach), y la ruta de RALLY
/// mientras el mouse está en su botón. Lo refresca GalaxyFleetsOverlay.
@MainActor
final class FleetReachState: ObservableObject {
    static let shared = FleetReachState()
    /// Estrella → turnos hasta que llega la última de las flotas elegidas.
    @Published private(set) var turns: [Int: Int] = [:]
    @Published private(set) var rallyRoute: FleetRouteDto?
    private var overRally = false

    func refresh(_ store: GameStore) async {
        // Elegir naves de a una cambia la velocidad varias veces seguidas: solo se pide la última
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        guard store.snapshot != nil, let fid = store.selectedFleetId,
              store.fleetControl?.fleetId == fid, store.fleetControl?.isPlayerOwned == true else {
            if !turns.isEmpty { turns = [:] }
            return
        }
        var all: [Int: Int]?
        for (id, ships) in [(fid, store.fleetShipSelection)] + store.fleetExtraIds.map({ ($0, [Int]()) }) {
            let dto: FleetReachDto? = try? await store.client.call("fleet_reach", params: ["fleetId": id, "shipIds": ships])
            guard !Task.isCancelled else { return }   // cambió la flota, la selección, el turno o la partida
            let mine = Dictionary((dto?.stars ?? []).map { ($0.starId, $0.eta) }, uniquingKeysWith: min)
            all = all.map { prev in mine.reduce(into: [:]) { both, s in if let t = prev[s.key] { both[s.key] = max(t, s.value) } } } ?? mine
        }
        if let all, all != turns { turns = all }
    }

    func hoverRally(_ inside: Bool, marked: Bool = false, _ store: GameStore) async {
        overRally = inside
        guard inside, let fc = store.fleetControl, let rally = marked ? fc.rallyMarked : fc.rally else { rallyRoute = nil; return }
        let r: FleetRouteDto? = try? await store.client.call("fleet_preview_route", params: [
            "fleetId": fc.fleetId, "targetNodeId": rally.nodeId, "shipIds": store.fleetShipSelection
        ])
        if overRally, store.selectedFleetId == fc.fleetId { rallyRoute = r }
    }
}

/// Anomalías espaciales conocidas (RPC map_anomalies): las dibuja GalaxyFleetsOverlay y son destino de movimiento.
@MainActor
final class MapAnomalies: ObservableObject {
    static let shared = MapAnomalies()
    @Published private(set) var items: [MapAnomalyDto] = []

    func reload(_ store: GameStore) async {
        guard store.snapshot != nil else { items = []; return }
        let list: [MapAnomalyDto]? = try? await store.client.call("map_anomalies", params: ["revealAll": store.revealAll])
        if let list, list != items { items = list }
    }
}

/// Nodo bloqueado o custodiado (RPC map_blockers = NavigationNode.Blocker conocido): el original lo marca con el BlockMarker rojo.
struct MapBlockerDto: Codable, Equatable {
    let nodeId: Int
    let kind: String   // planet | warpgate
    let starId: Int
    let blockerCivId: Int
    let mine: Bool
}

@MainActor
final class MapBlockers: ObservableObject {
    static let shared = MapBlockers()
    @Published private(set) var items: [MapBlockerDto] = []

    func reload(_ store: GameStore) async {
        guard store.snapshot != nil else { items = []; return }
        var list: [MapBlockerDto]?
        do { list = try await store.client.call("map_blockers", params: [:]) } catch { fputs("[flotas] map_blockers falló: \(error)\n", stderr) }
        if let list, list != items { items = list }
    }
}

/// Lugar fijo de cada imperio alrededor de un objeto (RPC fleet_orbit_slots): GalaxyUtils.GetFixedCivilizationOrbitIndex.
struct FleetOrbitSlotsDto: Codable {
    let count: Int
    let slots: [String: Int]
}

extension FleetSlots {
    @MainActor
    func reload(_ store: GameStore) async {
        guard store.snapshot != nil else { reset(); return }
        let session = store.sessionGeneration
        let dto: FleetOrbitSlotsDto? = try? await store.client.call("fleet_orbit_slots", params: [:])
        // Una respuesta de la partida anterior (cargar o crear mientras volaba la consulta) no pisa los lugares de la nueva
        guard session == store.sessionGeneration, let dto else { return }
        apply(dto)
    }
}

// MARK: Menú File ▸ Return to Main Menu

extension GameStore {
    /// Solo con una partida activa y desde el mapa o el menú de pausa (nada en el menú principal, Single Player, Cargar o Guardar).
    var canReturnToMainMenu: Bool {
        guard snapshot != nil, !isBooting, !isBusy, loadingOverlay == nil, !menuConfirmationOpen else { return false }
        return menuRoute == nil || menuRoute == .inGame
    }

    /// Mismo camino que MAIN MENU en la pausa: abre el menú de pausa y su confirmación «LEAVE GAME».
    func requestReturnToMainMenu() {
        guard canReturnToMainMenu else { return }
        if menuRoute != .inGame { menuRoute = .inGame }
        mainMenuConfirmRequest = true
    }
}
