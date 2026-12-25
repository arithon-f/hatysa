import Foundation
import SwiftUI

/// Pantallas completas (van sobre el mapa, bajo la barra superior).
enum MooScreen: Equatable {
    case galaxy
    case colony(Int)          // colonyId — Fase 2 (ColonyScreen)
    case planet(Int)          // planetId — planeta libre o colonia ajena (PlanetInfoScreen)
    case empire               // F1 — Fase 3 (EmpireScreen)
    case research             // F3 — Fase 3 (ResearchScreen, incluye el árbol completo)
    case diplomacy            // F4 — Fase 3 (DiplomacyScreen)
    case pathToVictory        // F6 — PathToVictoryScreen
    case espionage            // EspionageScreen
    case leaders              // LeadersScreen
    case shipDesign           // ShipDesignScreen
}

/// Paneles flotantes a la derecha del mapa (el mapa sigue interactivo).
enum MooPanel: Equatable {
    case none
    case fleets               // F2 — Fase 2 (FleetsPanel)
    case planets              // F5 — Fase 2 (PlanetsPanel)
}

@MainActor
final class GameStore: ObservableObject {
    let client = ServerClient()

    @Published var isBooting = true
    /// Error al arrancar el motor: EngineStartupDialog ofrece reintentar o salir
    @Published var bootError: String?
    /// bootError viene de un motor que se detuvo con la app en uso, no del arranque
    var engineStopped = false
    @Published var isBusy = false {
        didSet {
            if isBusy { NewGamePickerCoordinator.shared.cancel() }
        }
    }
    @Published var serverInfo: PingResult?
    @Published var saves: [SaveFileInfo] = []
    @Published var snapshot: GalaxySnapshot? {
        didSet {
            FleetMotion.shared.snapshotChanged(old: oldValue, new: snapshot, session: sessionGeneration)   // animación de flotas (GalaxyFleetsMotion.swift)
            MapFX.shared.snapshotChanged(old: oldValue, new: snapshot, session: sessionGeneration)   // GalaxyMapFX.swift
            checkDiscoveries()   // GameStore+Hallazgos.swift
            // Aquí y no en applySnapshot: la falla puede llegar en la respuesta de una orden de flota
            if snapshot?.autosaveFailed == true, oldValue?.autosaveFailed != true {
                errorMessage = "Autosave failed. Check available disk space or save manually."
            }
        }
    }
    @Published var selectedStarId: Int?
    @Published var selectedStarDetail: StarDetail?
    @Published var selectedColonyDetail: ColonyDetail?
    @Published var selectedFleetId: Int? {
        didSet { if pendingMoveFleetId != nil, pendingMoveFleetId != selectedFleetId { pendingMoveFleetId = nil } }   // «elegir destino» era para la otra flota
    }
    @Published var pendingMoveFleetId: Int?
    /// Panel FleetControl de la flota elegida (nil = panel oculto).
    @Published var fleetControl: FleetControlDto?
    /// Naves elegidas en el panel (vacío = toda la flota).
    @Published var fleetShipSelection: [Int] = []   // naves elegidas; vacío = ninguna, y las órdenes van a toda la flota, como en el original
    @Published var fleetExtraIds: [Int] = []        // flotas sumadas con ⇧-clic: el clic derecho las manda a todas
    /// Ruta estimada mientras el mouse está sobre un destino.
    @Published var fleetRoutePreview: FleetRouteDto?
    /// La misma ruta para cada flota sumada con ⇧ (GameStore+Flotas.swift).
    @Published var fleetExtraRoutes: [FleetRouteDto] = []
    @Published var fleetOrderPopup: FleetOrderPopup?   // ventana de BUILD / UPGRADE / SCRAP (GameStore+Flotas.swift)
    /// Elección de blanco, aviso de guerra, audiencia de reacción y probabilidad de victoria (GameStore+Combate.swift).
    @Published var combat = CombatUIState()
    /// Nodo bajo el mouse para la ruta estimada (descarta respuestas que llegan tarde).
    var fleetHoverNodeId: Int?
    /// Hay una orden de flota en curso: se ignoran clics repetidos hasta que vuelva.
    var fleetOrderInFlight = false
    /// Cambia en cada carga del panel de flota: una respuesta (o un error) viejo no pisa una selección posterior.
    var fleetControlGeneration = 0
    /// Cambia al cargar o crear una partida: las respuestas asincrónicas de la sesión anterior se descartan.
    var sessionGeneration = 0 {
        didSet {
            NewGamePickerCoordinator.shared.currentSessionGeneration = sessionGeneration
            NewGamePickerCoordinator.shared.cancel()
            lists = [:]
        }
    }
    @Published var techTree: TechTreeDto?

    @Published var revealAll = false
    /// Orden, filtro, búsqueda y posición de cada lista (`store.list(_:default:)`, MooKit.swift).
    @Published var lists: [String: MooListState] = [:]
    /// Menú visible (principal, partida nueva, cargar, guardar, pausa); nil = jugando (Screens/Menu/MenuRoot.swift).
    @Published var menuRoute: MenuRoute? {
        didSet {
            // La búsqueda (⌘F) se quedaría con Esc, Return y las flechas del menú
            if menuRoute != nil { NewGamePickerCoordinator.shared.cancel(); GalaxySearchState.shared.close() }
            MooNav.go(from: oldValue, to: menuRoute)
        }
    }
    /// Borrador de la partida nueva compartido por las pantallas de raza y galaxia (Screens/Menu/NewGameViews.swift).
    let newGameFlow = NewGameFlow()
    /// Estado de la pantalla de gestión de mods (GameStore+Mods.swift, Screens/Menu/ModsView.swift).
    let modsState = ModsManagerState()
    /// Estado de la pantalla de carga mientras corre load_save o new_game (GameStore+Menu.swift).
    @Published var loadingOverlay: MenuLoadingInfo? {
        didSet {
            if loadingOverlay != nil { NewGamePickerCoordinator.shared.cancel() }
        }
    }
    /// Ruta de retorno al salir de SavesView (.main, .inGame o nil si se abrió desde el mapa).
    @Published var loadReturnRoute: MenuRoute? = .main
    /// Ruta de retorno al salir de OptionsView (.main, .inGame o nil si se abrió desde el mapa con ⌘,).
    @Published var optionsReturnRoute: MenuRoute? = .main
    @Published var showTechTree = false
    @Published var showCombatReport = false
    @Published var lastCombats: [CombatReportDto] = []
    /// Pantallas pendientes sobre el mapa (resultado de combate, investigación terminada); se muestra la primera.
    @Published var postTurnQueue: [PostTurnItem] = []
    /// Consulta en curso de discoveries_pending (GameStore+Hallazgos.swift); la cinemática de colonización la espera.
    var discoveriesTask: Task<Void, Never>?
    /// Id de la pantalla de la cola que ocupa toda la ventana en este momento (animación de batalla, votos del Consejo).
    @Published var fullScreenItem: String?
    /// Lo que el turno dejó solo como fila de la franja (Options ▸ EVENTS, GameStore+Eventos.swift).
    @Published var turnNotices: [TurnNotice] = []
    private var autosavePrefsObserver: NSObjectProtocol?
    /// Popup de victoria o derrota sin resolver (GameStore+FinPartida.swift); se muestra cuando la cola de pantallas queda vacía.
    @Published var endGame: EndGameDto?
    /// Colonia nueva con su cinemática y nombre en curso (GameStore+Colonizar.swift, Screens/ColonizationView.swift)
    @Published var colonizacion: ColonizacionDto?
    /// Colonia nueva cuya pantalla se abrió sola y todavía no se vuelve al mapa.
    var coloniaRecienAbierta: Int?
    /// Fines de partida ya resueltos con «seguir jugando»: el servidor no los repite, pero un resultado atrasado no debe reabrirlos.
    var endGameResolved: Set<String> = []
    /// Decisiones que exigen órdenes (rama de investigación, oferta de líder) del turno que cerró con un fin de partida: esperan
    /// fuera de la cola hasta «seguir jugando» y se descartan al salir o en la derrota (GameStore+FinPartida.swift).
    var endGameDeferred: [PostTurnItem] = []
    /// Avisos de batalla del último turno para la columna lateral (más reciente primero).
    @Published var battleNotices: [BattleNotice] = []
    /// Íconos animados del mapa del último turno; `galaxyEventsToken` cambia cada vez que llegan nuevos.
    @Published var galaxyEvents: [MpGalaxyEventDto] = []
    @Published var galaxyEventsToken = 0
    @Published var lastTurnElapsedMs: Int64?
    @Published var statusBanner: String?
    @Published var errorMessage: String?

    @Published var fitRequestToken = 0
    @Published var centerTargetStarId: Int?
    /// Zoom al que vuela la cámara al centrar centerTargetStarId (por defecto, vista de sistema).
    var centerTargetZoom: Float = GalaxyCamera.systemZoom
    /// Punto del mapa al que vuela la cámara (flota en tránsito, fuera de un sistema); ContentView lo consume.
    @Published var centerTargetPoint: SIMD2<Float>?
    /// Flota en órbita que la cámara va a buscar de cerca, donde está dibujada su nave.
    @Published var centerTargetFleetId: Int?

    // Navegación compartida por todas las pantallas
    @Published var screen: MooScreen = .galaxy {
        didSet {
            MooNav.go(from: oldValue, to: screen)   // hacia dónde se mueven las pantallas (Animaciones.swift)
            if screen != oldValue { coloniesScreenChanged(from: oldValue); checkDiscoveries() }   // GameStore+Colonia.swift, GameStore+Hallazgos.swift
            if screen == .galaxy, coloniaRecienAbierta != nil {   // GameStore+Colonizar.swift: la siguiente colonia nueva
                coloniaRecienAbierta = nil
                Task { await revisarColonizaciones() }
            }
        }
    }
    /// resetSessionState cambia `screen` sin pedir el refresco de salida de colonia (la sesión se descarta o se reemplaza).
    var suppressColonyExitRefresh = false
    /// Hay una confirmación (borrar, cargar, sobrescribir, volver al menú) abierta en un menú: la navegación global espera (GameStore+Menu.swift).
    @Published var menuConfirmationOpen = false
    /// File ▸ Return to Main Menu: el menú de pausa (SaveLoadViews.swift) abre su confirmación «LEAVE GAME» al verlo en true.
    @Published var mainMenuConfirmRequest = false
    /// ⌘Q o cerrar la ventana con una partida abierta: el menú de pausa abre su pregunta de salir (GameStore+Menu.swift).
    @Published var quitRequest = false
    var quitConfirmed = false
    /// Vuelve a lo que había cuando se pidió salir desde fuera del menú de pausa.
    var quitCancel: (() -> Void)?
    /// Save hecho con otros mods: MenuRoot pregunta antes de cargarlo.
    @Published var modsAsk: SaveModsAsk?
    @Published var rightPanel: MooPanel = .none
    /// Como en el juego, la barra superior se oculta en el árbol tecnológico y en la audiencia diplomática.
    @Published var hideTopBar = false
    /// Con qué condición abre Path to Victory la próxima vez, y si va directo a la bolsa (aviso de victoria rival).
    var victoryStart: (key: String, exchange: Bool)?
    /// Batalla dirigida por el jugador, y la pregunta que la antecede (GameStore+Tactico.swift).
    @Published var tactical: TacticalBattle?
    @Published var tacticalChoice: TacticalChoice?
    var tacticalStarting = false
    @Published var modalPopupOpen = false   // un popup modal (renombrar sistema) bloquea la barra superior y sus atajos
    /// Tooltips de la barra superior calculados por el juego (GameStore+Barra.swift).
    @Published var barTips: [String: [BarraLineaDto]] = [:]
    /// Interruptor del turno automático (el punto junto al número de turno); se guarda en UserDefaults como las demás preferencias.
    @Published var autoTurnOn = UserDefaults.standard.bool(forKey: GameStore.autoTurnKey) {
        didSet { UserDefaults.standard.set(autoTurnOn, forKey: GameStore.autoTurnKey) }
    }
    /// El turno automático está corriendo (se arma con un NEXT TURN manual y se detiene ante algo que exige atención).
    @Published var autoTurnRunning = false

    /// Pantalla con cambios sin guardar (Ship Design): pregunta antes de salir y, si se descartan, sigue con la acción.
    var confirmLeave: ((@escaping () -> Void) -> Void)?
    /// Una audiencia abierta en Races.
    var audienceOpen = false
    /// Cambiar «Interface style» crea de nuevo la pantalla de atrás: no mientras eso pierda un diseño, corte una audiencia o repita un aviso del turno.
    var styleLocked: Bool { confirmLeave != nil || audienceOpen || !postTurnQueue.isEmpty || endGame != nil }

    /// Abre una pantalla completa y cierra los paneles flotantes.
    func open(_ s: MooScreen) {
        if let confirmLeave { return confirmLeave { [weak self] in self?.open(s) } }
        // Con una rama por elegir, Research va a esa elección, como el juego (SWFEmpireTopBar, UIStateResearch)
        if s == .research, screen != .research, pendingDecisions.contains(where: { $0.techKey != nil }) { openPendingBranch(); return }
        rightPanel = .none
        screen = s
    }

    /// Vuelve al mapa galáctico (botón DONE de las pantallas completas).
    func closeScreen() {
        if let confirmLeave { return confirmLeave { [weak self] in self?.closeScreen() } }
        screen = .galaxy
    }

    /// Alterna un panel flotante sobre el mapa.
    func toggle(_ p: MooPanel) {
        if let confirmLeave { return confirmLeave { [weak self] in self?.toggle(p) } }
        screen = .galaxy
        rightPanel = (rightPanel == p) ? .none : p
    }

    /// Id de la colonia capital del jugador (primera colonia propia en la estrella capital).
    var capitalColonyId: Int? {
        guard let snap = snapshot else { return nil }
        return selectedStarDetail?.planets.first { $0.hasColony && $0.colonyOwnerCivId == snap.localCivId }?.colonyId
    }

    func boot() async {
        isBooting = true
        errorMessage = nil
        bootError = nil
        engineStopped = false
        client.onUnexpectedExit = { [weak self] in self?.engineDied() }
        // Sin variables de prueba el menú principal aparece de inmediato y el arranque del motor va en un aviso encima
        let bootEnv = ProcessInfo.processInfo.environment
        if snapshot == nil, bootEnv["MOO_SAVE"] == nil, bootEnv["MOO_SCREEN"] == nil, bootEnv["MOO_MENU"] == nil {
            menuRoute = .main
        }
        do {
            try await client.start()
            let ping: PingResult = try await client.call("ping")
            serverInfo = ping
            AssetCatalog.shared.setModAssetRoots(ping.modFolders ?? [])
            await syncAutosaveConfig()
            await syncTacticalConfig()
            if autosavePrefsObserver == nil {
                autosavePrefsObserver = NotificationCenter.default.addObserver(
                    forName: MooPrefs.autosaveConfigChanged,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in await self?.syncAutosaveConfig() }
                }
            }
            saves = try await client.call("list_saves", params: listSavesParams())
            isBooting = false

            // Sin variables de prueba la app abre en el menú principal, como el juego.
            // MOO_SAVE / MOO_SCREEN (arnés y capturas) cargan esa partida directo; MOO_MENU=<ruta> abre un menú.
            let env = ProcessInfo.processInfo.environment
            let menu = env["MOO_MENU"].flatMap(MenuRoute.init(debugName:))
            if menu == nil || menu?.overlaysGame == true,
               env["MOO_SAVE"] != nil || env["MOO_SCREEN"] != nil || menu == .inGame || menu == .saveGame {
                let wanted = env["MOO_SAVE"] ?? "default.save"
                if let defSave = saves.first(where: { $0.name == wanted || $0.path == wanted }) ?? saves.first {
                    await loadSave(defSave.path)
                    if let s = env["MOO_SCREEN"] { applyDebugScreen(s) }
                    await openTacticalRecording()
                    // MOO_DEMO_BATALLA=<json de MpBattleDto> (solo pruebas): abre esa batalla
                    if let f = env["MOO_DEMO_BATALLA"], let d = try? Data(contentsOf: URL(fileURLWithPath: f)), let b = try? JSONDecoder().decode(MpBattleDto.self, from: d) {
                        enqueuePostTurn(.battle(b))
                    }
                }
            }
            menuRoute = menu ?? (snapshot == nil ? .main : nil)
        } catch {
            isBooting = false
            errorMessage = error.localizedDescription
            bootError = error.localizedDescription
        }
    }

    func shutdown() {
        client.stop()
    }

    /// Envía al servidor la configuración de autoguardado (tras el arranque, al recargar mods o al cambiarla en Opciones).
    func syncAutosaveConfig() async {
        struct AutosaveAck: Decodable { let armed: Bool? }
        var params: [String: Any] = [
            "count": MooPrefs.autosaveCount,
            "turnStartCheckpoint": MooPrefs.turnStartCheckpoint
        ]
        if let dir = savesDirectoryOverride {
            params["directory"] = dir
        } else {
            params["directory"] = ""
        }
        _ = try? await client.call("autosave_config", params: params, as: AutosaveAck.self)
    }

    /// MOO_SCREEN=galaxy|system|fleet|colony|empire|research|diplomacy|fleets|planets|colony:<id>|endturn:N[:war=<civId>] — para capturas automáticas.
    private func applyDebugScreen(_ name: String) {
        // endturn:N[:war=<civId>] — declara la guerra (opcional) y termina N turnos, para probar combates e investigación
        if name.lowercased().hasPrefix("endturn") {
            let parts = name.split(separator: ":")
            let n = parts.count > 1 ? Int(parts[1]) ?? 1 : 1
            let war = parts.first { $0.hasPrefix("war=") }.flatMap { Int($0.dropFirst(4)) }
            Task {
                if let war { let _: DiplomacyAudienceActionResultDto? = try? await self.client.call("diplomacy_declare_war", params: ["targetCivId": war]) }
                // endTurn no avanza con pantallas post-turno abiertas: las de los turnos intermedios se descartan
                // «:continue» — tras una victoria sigue jugando (como el botón del popup) y termina los turnos que faltan
                let keepPlaying = parts.contains("continue")
                for i in 0..<n {
                    if i > 0 { self.postTurnQueue.removeAll() }
                    if keepPlaying, self.endGame?.canContinue == true { await self.endGameContinue() }
                    await self.endTurn(force: true)
                }
            }
            return
        }
        // fleet:<id>[:move=<nodeId>] — elige esa flota en la vista de sistema (y la mueve ya a ese nodo) para probar el combate
        if name.lowercased().hasPrefix("fleet:") {
            let parts = name.split(separator: ":")
            let move = parts.first { $0.hasPrefix("move=") }.flatMap { Int($0.dropFirst(5)) }
            if parts.count > 1, let fid = Int(parts[1]), let sid = snapshot?.fleets.first(where: { $0.id == fid })?.orbitingStarId {
                centerTargetStarId = sid
                Task {
                    await selectStar(sid)
                    await selectFleet(fid)
                    if let move { await moveSelectedFleet(to: move); await forceFleetMovement() }
                }
            }
            return
        }
        if name.lowercased().hasPrefix("colony:"), let id = Int(name.dropFirst(7)) { open(.colony(id)); return }
        if name.lowercased().hasPrefix("planet:"), let id = Int(name.dropFirst(7)) { Task { await openPlanetInfo(id) }; return }
        // star:<id> — vista de sistema de esa estrella (para clics en planetas ajenos)
        if name.lowercased().hasPrefix("star:"), let id = Int(name.dropFirst(5)) { centerTargetStarId = id; Task { await selectStar(id) }; return }
        // research_complete[:delay=<seg>] — solo pruebas de la pantalla de tecnología descubierta
        if name.lowercased().hasPrefix("research_complete") {
            let delay = name.split(separator: ":").first { $0.hasPrefix("delay=") }.flatMap { Double($0.dropFirst(6)) } ?? 0
            Task { await openDebugResearchComplete(delaySeconds: delay) }
            return
        }
        switch name.lowercased() {
        case "colony": if let c = capitalColonyId { open(.colony(c)) }
        case "empire": open(.empire)
        case "research": open(.research)
        case "diplomacy": open(.diplomacy)
        case "search": GalaxySearchState.shared.open()   // búsqueda ⌘F sobre el mapa
        case "victory", "pathtovictory": open(.pathToVictory)
        case "espionage": open(.espionage)
        case "leaders": open(.leaders)
        case "shipdesign", "disenos", "designs": open(.shipDesign)
        case "fleets": toggle(.fleets)
        case "planets": toggle(.planets)
        case "system": centerOnCapital()
        case "fleet":
            if let f = snapshot?.fleets.first(where: { $0.isPlayerOwned && $0.orbitingStarId != nil }), let sid = f.orbitingStarId {
                centerTargetZoom = 45
                centerTargetStarId = sid
                Task { await selectStar(sid); await selectFleet(f.id) }
            }
        default: break
        }
    }

    func refreshSaves() async {
        do {
            saves = try await client.call("list_saves", params: listSavesParams())
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadSave(_ pathOrName: String, checkMods: Bool = false) async {
        NewGamePickerCoordinator.shared.cancel()
        let ownsLoading = loadingOverlay == nil
        if ownsLoading {
            let label = URL(fileURLWithPath: pathOrName).deletingPathExtension().lastPathComponent
            loadingOverlay = MenuLoadingInfo(title: "LOADING SAVED GAME", subtitle: label)
        }
        defer { if ownsLoading { loadingOverlay = nil } }
        await runBusy("Loading saved game…") {
            let snap: GalaxySnapshot = try await self.client.call("load_save", params: [
                "path": pathOrName,
                "revealAll": self.revealAll,
                "checkMods": checkMods
            ])
            self.resetSessionState()
            self.applySnapshot(snap, fitCamera: true)
            self.selectedColonyDetail = nil
            await self.selectFleet(nil)
            if let cap = self.capitalStarId { await self.selectStar(cap) }
        }
    }

    func newGame(raceKey: String = "race_humans", opponents: Int = 5, galaxySize: String = "medium_circle_galaxy") async {
        NewGamePickerCoordinator.shared.cancel()
        let ownsLoading = loadingOverlay == nil
        if ownsLoading {
            loadingOverlay = MenuLoadingInfo(title: "GENERATING GALAXY", subtitle: "Preparing a new galaxy…")
        }
        defer { if ownsLoading { loadingOverlay = nil } }
        await runBusy("Generating galaxy…") {
            let snap = try await self.callNewGameAnySeed([
                "raceKey": raceKey,
                "opponents": opponents,
                "galaxySize": galaxySize,
                "revealAll": self.revealAll
            ])
            self.resetSessionState()
            self.applySnapshot(snap, fitCamera: true)
            self.selectedColonyDetail = nil
            await self.selectFleet(nil)
            if let cap = self.capitalStarId { await self.selectStar(cap) }
        }
    }

    /// Estado transitorio de la partida anterior (pantallas post-turno, avisos, eventos, combates) al cargar o crear otra.
    func resetSessionState() {
        NewGamePickerCoordinator.shared.cancel()
        sessionGeneration += 1
        quitCancel = nil
        autoTurnRunning = false
        MapKeys.reset()
        FleetMotion.shared.resetSession(sessionGeneration)   // movimientos y lugares orbitales de la partida anterior
        postTurnQueue = []
        endGame = nil
        endGameResolved = []
        endGameDeferred = []
        dropTactical()   // el motor suelta la suya al cargar
        AudioManager.shared.setMusicOverride(nil)   // la música de victoria no pasa a la partida nueva
        // Cinemática o nombre de colonia de la partida anterior: se descartan con sus sonidos y la voz en curso
        if let c = colonizacion {
            AudioManager.shared.stop("COLONIZATION_AMBIENT", params: [c.biomeSound])
            AudioManager.shared.stop("COLONIZATION_SHIP_SFX", params: [c.biomeSound])
        }
        colonizacion = nil
        coloniaRecienAbierta = nil
        AudioManager.shared.stopVoice()   // voz del asesor, GNN o audiencia de la partida anterior
        AdvisorVoice.shared.stop()
        battleNotices = []
        turnNotices = []
        NewsState.shared.newTurn()
        galaxyEvents = []
        galaxyEventsToken += 1   // cancela la animación en curso
        lastCombats = []
        showCombatReport = false
        fleetRoutePreview = nil
        combat = CombatUIState()
        fleetOrderPopup = nil   // ventana de BUILD/UPGRADE/SCRAP de la partida anterior (GameStore+Flotas.swift)
        pendingMoveFleetId = nil
        rightPanel = .none
        suppressColonyExitRefresh = true
        screen = .galaxy
        suppressColonyExitRefresh = false
    }

    func saveGame(fileName: String) async {
        let clean = fileName.hasSuffix(".save") ? fileName : fileName + ".save"
        await runBusy("Saving game…") {
            let res: SaveGameResult = try await self.client.call("save_game", params: ["path": clean])
            self.statusBanner = "Saved game to \(URL(fileURLWithPath: res.path).lastPathComponent) (\(res.fileBytes / 1024) KB)."
            await self.refreshSaves()
        }
    }

    func toggleRevealAll() async {
        revealAll.toggle()
        guard snapshot != nil else { return }
        await refreshGalaxy()
    }

    func refreshGalaxy() async {
        let session = sessionGeneration
        guard snapshot != nil else { return }   // sin partida activa no hay nada que refrescar (el servidor puede conservar la descartada)
        do {
            let snap: GalaxySnapshot = try await client.call("get_galaxy_snapshot", params: ["revealAll": revealAll])
            guard session == sessionGeneration, snapshot != nil else { return }
            applySnapshot(snap, fitCamera: false)
            if let sid = selectedStarId {
                selectedStarDetail = try? await client.call("get_star_detail", params: ["starId": sid, "revealAll": revealAll])
            }
            if let cid = selectedColonyDetail?.id {
                selectedColonyDetail = try? await client.call("get_colony_detail", params: ["colonyId": cid])
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Solo selecciona la estrella y carga su detalle; el envío de flotas lo decide el clic en el mapa.
    func selectStar(_ starId: Int) async {
        selectedStarId = starId
        selectedColonyDetail = nil
        do {
            selectedStarDetail = try await client.call("get_star_detail", params: [
                "starId": starId,
                "revealAll": revealAll
            ])
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func openColony(_ colonyId: Int) async {
        do {
            selectedColonyDetail = try await client.call("get_colony_detail", params: ["colonyId": colonyId])
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func openTechTree() async {
        guard canOpenTechTree else { return }   // sin partida o con un menú encima no hay Investigación (GameStore+Menu.swift)
        open(.research)
    }

    func setResearch(_ techKey: String, branch: Int = 0) async {
        do {
            techTree = try await client.call("set_research", params: [
                "technologyKey": techKey,
                "branch": branch
            ])
            await refreshGalaxy()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func beginMoveFleet(_ fleetId: Int) {
        pendingMoveFleetId = fleetId
        selectedFleetId = fleetId
        statusBanner = nil
    }

    func cancelMoveFleet() {
        pendingMoveFleetId = nil
        statusBanner = nil
    }

    func moveFleet(fleetId: Int, targetNodeId: Int) async {
        pendingMoveFleetId = nil
        do {
            let moved: FleetSummary = try await client.call("move_fleet", params: [
                "fleetId": fleetId,
                "targetNodeId": targetNodeId
            ])
            let destName = snapshot?.stars.first(where: { $0.id == (moved.destinationStarId ?? targetNodeId) })?.name ?? "destination"
            statusBanner = moved.inTransit
                ? "Fleet en route to \(destName) (arrives in \(Moo.plural(moved.turnsToArrive, "turn")))."
                : "Move order sent."
            if !moved.inTransit { errorMessage = "The fleet can't reach \(destName.uppercased())." }
            await refreshGalaxy()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func colonizePlanet(fleetId: Int, planetId: Int) async {
        await runBusy("Colonizing planet…") {
            let res: ColonizeResult = try await self.client.call("colonize_planet", params: [
                "fleetId": fleetId,
                "planetId": planetId
            ])
            if res.colonized {
                self.statusBanner = "New colony founded."
            }
            await self.refreshGalaxy()
            if let cid = res.colonyId {
                await self.openColony(cid)
            }
            await self.revisarColonizaciones()   // cinemática y nombre (GameStore+Colonizar.swift)
        }
    }

    func attackFleetAuto(attackerFleetId: Int, defenderFleetId: Int?) async {
        await runBusy("Resolving auto combat…") {
            var params: [String: Any] = ["attackerFleetId": attackerFleetId]
            if let defId = defenderFleetId { params["defenderFleetId"] = defId }
            let reports: [CombatReportDto] = try await self.client.call("attack_fleet", params: params)
            self.lastCombats = reports
            if !reports.isEmpty {
                self.showCombatReport = true
            }
            await self.refreshGalaxy()
        }
    }

    func queueProduction(colonyId: Int, buildable: BuildableDto) async {
        do {
            var params: [String: Any] = [
                "colonyId": colonyId,
                "itemType": buildable.itemType,
                "key": buildable.key
            ]
            if let bpId = buildable.blueprintId {
                params["blueprintId"] = bpId
            }
            selectedColonyDetail = try await client.call("queue_production", params: params)
            statusBanner = "\(buildable.name) added to the production queue."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func cancelProduction(colonyId: Int, queueIndex: Int) async {
        do {
            selectedColonyDetail = try await client.call("cancel_production", params: [
                "colonyId": colonyId,
                "queueIndex": queueIndex
            ])
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func endTurn(force: Bool = false) async {
        // No compite con una orden de flota en curso ni con las pantallas post-turno pendientes
        // ni con ninguna ventana abierta (turnBlocked, GameStore+Pendientes.swift); `force` es del arnés
        guard snapshot != nil, !isBusy, !fleetOrderInFlight, postTurnQueue.isEmpty, endGame == nil, colonizacion == nil,
              force || !turnBlocked else { return }
        pendingMoveFleetId = nil
        AudioManager.shared.turnEnded()   // STARMAP_ENDTURN (AudioManager.swift)
        await selectFleet(nil)   // como el juego al terminar el turno (TurnComplete)
        await runBusy("Processing turn…") {
            let session = self.sessionGeneration
            // Con decisiones obligatorias pendientes el turno no avanza (GameStore+Pendientes.swift)
            guard let res = try await self.requestEndTurn(force: force),
                  session == self.sessionGeneration else { return }
            self.lastTurnElapsedMs = res.elapsedMs
            self.applySnapshot(res.snapshot, fitCamera: false)
            self.lastCombats = res.combats
            self.galaxyEvents = res.galaxyEvents ?? []
            self.galaxyEventsToken += 1
            self.turnNotices = []
            self.queueTurnEvents(res)   // GameStore+Eventos.swift
            self.receiveEndGame(res.endGame, destroyed: res.civsDestroyed)   // GameStore+FinPartida.swift
            if let sid = self.selectedStarId {
                self.selectedStarDetail = try? await self.client.call("get_star_detail", params: ["starId": sid, "revealAll": self.revealAll])
            }
            if let cid = self.selectedColonyDetail?.id {
                self.selectedColonyDetail = try? await self.client.call("get_colony_detail", params: ["colonyId": cid])
            }
            await self.revisarColonizaciones()   // colonias fundadas durante el turno (GameStore+Colonizar.swift)
        }
    }

    func centerOnCapital() {
        if let cap = capitalStarId { centerOnStar(cap) }
    }

    func requestFitGalaxy() {
        fitRequestToken += 1
    }

    func applySnapshot(_ snap: GalaxySnapshot, fitCamera: Bool) {
        GalaxyOrbit.setTurn(snap.turn, animate: !fitCamera)   // la órbita avanza al terminar el turno (GalaxyOverlays.swift)
        if snap.turn != snapshot?.turn {
            NewsState.shared.knownAlerts = snapshot.map(alertKeys) ?? []
            NewsState.shared.newTurn()
        }
        snapshot = snap
        if fitCamera {
            fitRequestToken += 1
        }
    }

    func runBusy(_: String, _ work: () async throws -> Void) async {
        isBusy = true
        errorMessage = nil
        do {
            try await work()
        } catch {
            errorMessage = error.localizedDescription
        }
        isBusy = false
    }
}
