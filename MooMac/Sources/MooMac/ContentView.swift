import SwiftUI

struct ContentView: View {
    @ObservedObject var store: GameStore
    @StateObject private var camera = GalaxyCamera()
    @ObservedObject private var picker = NewGamePickerCoordinator.shared   // lista abierta de un MooDropdown
    @ObservedObject private var display = DisplayManager.shared
    @ObservedObject private var cinema = VictoryCinema.shared   // cinemática de victoria en curso

    /// Mientras haya pantallas post-turno (o una audiencia de combate), la barra sigue a esa pantalla y no puede quedar
    /// desfasada por el `onDisappear` de una audiencia anterior de la cola.
    private var effectiveHideTopBar: Bool {
        if store.combat.audience != nil { return true }
        if !store.postTurnQueue.isEmpty { return store.frontCoversTopBar }
        return store.hideTopBar
    }

    /// Sin bordes, el juego empieza un poco más abajo: así el mouse llega a los íconos de la barra superior sin abrir la barra de menús del Mac.
    /// Las pantallas que la esconden y los menús (con el relleno negativo) siguen llegando hasta arriba.
    private var topInset: CGFloat { effectiveHideTopBar ? 0 : display.menuBarInset }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if store.isBooting {
                // El menú principal (capa de menús) tapa esto; el aviso del motor va encima (EngineStartupDialog)
                Color.black.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ZStack(alignment: .topLeading) {
                // Capa 0: mapa galáctico a pantalla completa (Metal + etiquetas)
                GalaxyMetalCanvas(store: store, camera: camera)
                GalaxyTerritoryOverlay(store: store, camera: camera)
                GalaxySystemOverlay(store: store, camera: camera)
                // Globos de los planetas que rotan sobre su eje (PlanetSpin.swift)
                GalaxyPlanetsSpinOverlay(store: store, camera: camera).allowsHitTesting(false)
                // Cúmulos de asteroides y estructuras de la Space Factory (GalaxyMapExtras.swift)
                GalaxyObjectsOverlay(store: store, camera: camera)
                GalaxyFleetsOverlay(store: store, camera: camera)
                GalaxyLabelsOverlay(store: store, camera: camera)
                // Extras del mapa: popup de planeta/estrella/punto de salto e íconos animados de eventos (GalaxyMapExtras.swift)
                GalaxyMapExtrasOverlay(store: store, camera: camera)
                GalaxyMapFXOverlay(store: store, camera: camera)
                FleetRouteCard(store: store, camera: camera)
                // Probabilidad de victoria al pasar sobre una flota o colonia enemiga (VictoryChancePopup.swift)
                VictoryChanceOverlay(store: store, camera: camera)
                }
                .glassCovered(store.screen != .galaxy)
                .opacity(store.tactical == nil ? 1 : 0)

                // Sin bordes, la barra superior sigue hasta el borde de la pantalla: tapa el mapa y sus planetas, no las pantallas
                if !MooStyle.glass { Moo.panel.frame(height: topInset).offset(y: -topInset).allowsHitTesting(false) }

                // Capas 1-4 en el escenario lógico 1440×900
                MooStage {
                    ZStack(alignment: .topLeading) {
                        ZStack(alignment: .topLeading) {
                            if store.screen == .galaxy {
                                galaxyHUD
                                    .mooTransition(MooAnim.fadeTransition())
                            }
                        }
                        .mooRestyles()

                        ZStack(alignment: .topLeading) {
                            // Fondo común: al pasar de una pantalla a otra no se trasluce el mapa entre las dos
                            if store.screen != .galaxy { MooScreenBackdrop(shared: true).mooTransition(MooAnim.fadeTransition(), z: 0) }
                            screenLayer
                        }
                        .mooRestyles()
                        // GNN Rankings se abre sobre Empire: Return y Esc son de la pantalla de encima
                        .mooKeys(off: !store.postTurnQueue.isEmpty)
                        .mooDesignScreen()   // pantallas de diseño 1440×900 centradas; sus fondos cubren todo el escenario
                        // Con otra relación de aspecto quedan franjas fuera de los 1440×900: sin esto sus clics y la rueda llegan al mapa.
                        // Un clic ahí con un popup abierto lo cierra, como el de la barra superior (los popups observan modalPopupOpen)
                        .background {
                            if store.screen != .galaxy {
                                Color.black.opacity(0.001).contentShape(Rectangle())
                                    .onTapGesture { if store.modalPopupOpen { store.modalPopupOpen = false } }
                            }
                        }

                        ZStack(alignment: .topLeading) {
                            panelLayer
                        }
                        .mooRestyles()

                        // Resultado de combate e investigación terminada (PostTurnScreens.swift)
                        PostTurnOverlay(store: store)
                            .mooDesignScreen()
                            // Las pantallas post-turno cubren todo el escenario: el mapa de atrás no recibe clics
                            .background { if !store.postTurnQueue.isEmpty { Color.black.opacity(0.001).contentShape(Rectangle()) } }
                        // Aviso central del año al empezar el turno (NowPlayingTurnBanner.swift)
                        NowPlayingTurnBanner(store: store).mooDesignScreen()
                        // Aviso de guerra al atacar y audiencia de reacción (WarConfirmPopup.swift)
                        CombatOverlay(store: store, camera: camera)
                        MooToast(store: store)
                        AutoTurnDriver(store: store)   // turno automático (GameStore+Barra.swift)
                        ZStack(alignment: .top) {   // aparte: al salir queda bajo la búsqueda y el fin de partida
                            if !effectiveHideTopBar {
                                VStack(spacing: 0) {
                                    MooTopBar(store: store, dimmed: store.modalPopupOpen || store.frontIsPanel).mooRestyles()
                                        .disabled(store.modalPopupOpen || store.frontIsPanel || (store.endGame != nil && store.screen == .galaxy))
                                        .overlay {
                                            // Como el clickOutsideArea del popup original: atenúa la barra y un clic ahí cierra el popup
                                            if store.modalPopupOpen || store.frontIsPanel {
                                                (MooStyle.glass ? .clear : Moo.scrim)   // el vidrio se atenúa solo: entre sus dos piezas se ve el mapa
                                                    .contentShape(Rectangle())
                                                    .onTapGesture { store.modalPopupOpen = false }
                                                    .mooTransition(MooAnim.popupTransition())
                                            }
                                        }
                                    Spacer(minLength: 0)
                                }
                                .mooTransition(MooAnim.topBarTransition())
                            }
                        }
                        // Victoria o derrota (Screens/EndGamePopup.swift): encima de la barra superior; espera a las pantallas del turno
                        EndGamePopupOverlay(store: store)
                        // Búsqueda global en la galaxia (⌘F, Screens/GalaxySearchOverlay.swift)
                        GalaxySearchOverlay(store: store, camera: camera)
                        // Teclas del mapa y su lista mientras se mantiene ? (MapKeys.swift)
                        KeyHelpLayer(store: store, camera: camera)
                    }
                }
                // Con la colonización encima, F1–F6 y el resto de atajos de la barra no llegan al juego de atrás
                // y con una lista de MooDropdown abierta: Esc y los atajos de abajo no se disparan
                // (la colonización espera a que se vacíe la cola post-turno: mientras tanto esas pantallas siguen activas)
                .disabled(store.menuRoute != nil || store.loadingOverlay != nil
                          || (store.colonizacion != nil && store.postTurnQueue.isEmpty) || picker.active != nil
                          || cinema.pending(store) != nil || store.tactical != nil)
                // En «Glass» el planeta de la colonia llega hasta arriba: la franja va también sobre las pantallas
                if MooStyle.glass { Color(hex: "#0B1424").frame(height: topInset).offset(y: -topInset).allowsHitTesting(false) }
            }
            // Cinemática de colonización y nombre de la colonia nueva (Screens/ColonizationView.swift): a ventana completa.
            // Con un menú o la carga encima, su Esc y el foco del campo de nombre no llegan al diálogo tapado.
            ColonizationOverlay(store: store)
                .disabled(store.menuRoute != nil || store.loadingOverlay != nil)
                .padding(.top, -topInset)
            // Batalla dirigida por el jugador (Screens/Tactical/TacticalScreen.swift): a ventana completa, bajo los menús
            if let battle = store.tactical {
                TacticalScreen(store: store, battle: battle, topInset: display.menuBarInset).id(ObjectIdentifier(battle))
                    .disabled(store.menuRoute != nil || store.loadingOverlay != nil)
                    .padding(.top, -topInset)
                    .mooTransition(MooAnim.fadeTransition())
            }
            // Cinemática de victoria, antes de la pantalla del fin (Screens/VictoryCinematicView.swift)
            VictoryCinematicOverlay(store: store)
                .disabled(store.loadingOverlay != nil)
                .padding(.top, -topInset)
            // Lista desplegable de los selectores del juego (MooDropdown, Theme.swift): sobre pantallas, popups y barra.
            // Se desmonta bajo cualquier menú, carga o proceso en curso para que sus atajos de teclado no se disparen tapados.
            if store.menuRoute == nil && store.loadingOverlay == nil && !store.isBooting && !store.isBusy {
                MooPickerHost()
            }
            // Menús (principal, partida nueva, cargar, guardar, pausa) sobre todo lo demás (Screens/Menu/MenuRoot.swift)
            if let route = store.menuRoute {
                MooStage {
                    ZStack {
                        // Capa que recibe los clics en zonas vacías del menú: sin ella llegan al mapa Metal de abajo.
                        // Sin partida detrás es opaca: no se trasluce nada entre un menú y el siguiente
                        (store.snapshot != nil && route.overlaysGame ? Color.black.opacity(0.001) : Moo.space).contentShape(Rectangle())
                        MenuRoot(store: store, route: route)
                            .allowsHitTesting(!store.isBooting && store.bootError == nil)   // sin motor no hay nada que abrir
                            .mooKeys(off: store.bootError != nil)   // Return es de «Try again»
                        MooToast(store: store)
                    }
                }
                .padding(.top, -topInset)
                .mooTransition(MooAnim.fadeTransition(), z: 1)
            }
            // Arranque del motor: aviso pequeño sobre el menú principal (Screens/Menu/EngineStartupDialog.swift)
            if store.isBooting || store.bootError != nil {
                MooStage { EngineStartupDialog(store: store) }
                    .padding(.top, -topInset)
                    .mooTransition(MooAnim.fadeTransition(), z: 2)
            }
            // Pantalla de carga mientras corre load_save o new_game (Screens/Menu/MenuShared.swift)
            if let loading = store.loadingOverlay {
                MooStage {
                    ZStack {
                        Color.black.opacity(0.001).contentShape(Rectangle())
                        LoadingOverlayView(info: loading)
                    }
                }
                    .padding(.top, -topInset)
                    .mooTransition(MooAnim.fadeTransition(), z: 3)
            }
        }
        .padding(.top, topInset)
        .background(Color.black)
        .preferredColorScheme(.dark)
        .task { await ClickHarness.run(store: store) }
        // Menú opaco encima: se pausan el mapa Metal (GalaxyMetalCanvas) y los globos de planetas (PlanetSpin.swift)
        .onChange(of: store.mapaTapado, initial: true) { _, covered in
            PlanetSpin.setCovered(covered)
        }
        // La animación de la órbita espera a que el mapa esté a la vista (menús, pantallas, turno en proceso y post-turno)
        .onChange(of: store.orbitaTapada, initial: true) { _, covered in GalaxyOrbit.setCovered(covered) }
        .onChange(of: store.fitRequestToken) { _, _ in
            if let stars = store.snapshot?.stars {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    camera.fit(stars: stars, in: camera.viewportSize)
                    // Como el juego: al cargar, la cámara arranca sobre el sistema natal con zoom medio
                    if let home = stars.first(where: { $0.id == store.capitalStarId }) {
                        camera.center = SIMD2<Float>(home.x, home.y)
                        camera.zoom = camera.fitZoom * 1.9
                    }
                }
            }
        }
        .onChange(of: store.centerTargetStarId) { _, newId in
            if let id = newId, let star = store.snapshot?.stars.first(where: { $0.id == id }) {
                let zoom = store.centerTargetZoom
                camera.fly(to: SIMD2<Float>(star.x + panelShift(zoom), star.y), zoom: zoom)
                store.centerTargetZoom = GalaxyCamera.systemZoom
                store.centerTargetStarId = nil
            }
        }
        .onChange(of: store.centerTargetFleetId) { _, id in
            // Como el original (MessageCameraFocuser de una flota): el zoom de sistema, centrado en la nave y no en su estrella
            if let id, let snap = store.snapshot {
                let zoom = MooPrefs.keepZoomOnFocus ? camera.settledZoom : GalaxyCamera.systemZoom
                if let ship = FleetMotion.baseMarkers(snap, zoom: zoom, fitZoom: camera.fitZoom, viewport: camera.viewportSize)
                    .first(where: { $0.members.contains { $0.id == id } }) {
                    camera.fly(to: SIMD2<Float>(ship.pos.x + panelShift(zoom), ship.pos.y), zoom: zoom)
                }
                store.centerTargetFleetId = nil
            }
        }
        .onChange(of: store.centerTargetPoint) { _, p in
            // Flota elegida en la lista o en tránsito (A FLEET NEEDS ORDERS): el zoom con que abre la partida, donde se ven las estrellas vecinas
            if let p {
                let zoom = max(camera.settledZoom, camera.fitZoom * 1.9)
                camera.fly(to: SIMD2<Float>(p.x + panelShift(zoom), p.y), zoom: zoom)
                store.centerTargetPoint = nil
            }
        }
    }

    /// Con una lista abierta a la derecha, lo que se busca queda al centro del mapa que sigue a la vista.
    private func panelShift(_ zoom: Float) -> Float {
        let covered: CGFloat = store.rightPanel == .planets ? PlanetsPanel.width + 12 : store.rightPanel == .fleets ? FleetsPanel.width + 12 : 0
        return Float(covered / 2 * GalaxyLayout.uiScale(for: camera.viewportSize)) / (MooPrefs.keepZoomOnFocus ? camera.settledZoom : zoom)
    }

    // MARK: - Capas

    /// Pantallas completas: cada una recibe todo el escenario 1440×900 (la barra superior se dibuja encima).
    @ViewBuilder private var screenLayer: some View {
        let transition = MooAnim.screenTransition()
        switch store.screen {
        case .galaxy:
            EmptyView()
        case .colony(let id):
            ColonyScreen(store: store, colonyId: id).id(id).mooTransition(transition)
        case .planet(let id):
            PlanetInfoScreen(store: store, planetId: id).id(id).mooTransition(transition)
        case .empire:
            EmpireScreen(store: store).mooTransition(transition)
        case .research:
            ResearchScreen(store: store).mooTransition(transition)
        case .diplomacy:
            DiplomacyScreen(store: store).mooTransition(transition)
        case .pathToVictory:
            PathToVictoryScreen(store: store).mooTransition(transition)
        case .espionage:
            EspionageScreen(store: store).mooTransition(transition)
        case .leaders:
            LeadersScreen(store: store).mooTransition(transition)
        case .shipDesign:
            ShipDesignScreen(store: store).mooTransition(transition)
        }
    }

    /// Paneles flotantes: también reciben todo el escenario y se ubican solos.
    @ViewBuilder private var panelLayer: some View {
        let transition = MooAnim.panelTransition()
        switch store.rightPanel {
        case .none:
            EmptyView()
        case .fleets:
            FleetsPanel(store: store).mooTransition(transition)
        case .planets:
            PlanetsPanel(store: store).mooTransition(transition)
        }
    }

    /// HUD propio del mapa: control de la flota seleccionada + avisos y NEXT TURN.
    private var galaxyHUD: some View {
        ZStack(alignment: .topLeading) {
            FleetControlPanel(store: store)
            MooTurnPanel(store: store)
            VictoryThreatBanners(store: store)
        }
    }

}
