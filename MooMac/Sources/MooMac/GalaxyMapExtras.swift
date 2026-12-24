import AppKit
import SwiftUI
import simd

// MARK: - Extras del mapa: popups al pasar el mouse (0,5 s) e íconos animados de eventos de galaxia

struct GalaxyMapExtrasOverlay: View {
    @ObservedObject var store: GameStore
    @ObservedObject var camera: GalaxyCamera
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var shownTarget: GalaxyHoverTarget?
    @State private var shownAnchor: CGPoint = .zero
    @State private var hoverDelayTask: Task<Void, Never>?
    @State private var popupSize: CGSize = CGSize(width: 226, height: 220)
    @State private var inspectSize: CGSize = CGSize(width: 280, height: 240)
    @State private var confirmingScrap = false
    @State private var scrapping = false

    @State private var pendingEvents: [MpGalaxyEventDto] = []
    @State private var activeEvents: [MpGalaxyEventDto] = []
    @State private var eventsStart: Date?
    @State private var lastEventsToken = 0
    @State private var eventsTask: Task<Void, Never>?

    private let eventDuration: TimeInterval = 6.0

    var body: some View {
        GeometryReader { geo in
            if let snap = store.snapshot, store.screen == .galaxy {
                let ui = GalaxyLayout.uiScale(for: geo.size)
                ZStack(alignment: .topLeading) {
                    // 1. Íconos animados de eventos de galaxia (SWFGalaxyEvents)
                    if let start = eventsStart, !activeEvents.isEmpty {
                        GalaxyEventsLayer(
                            events: activeEvents,
                            startTime: start,
                            duration: eventDuration,
                            snapshot: snap,
                            camera: camera,
                            viewport: geo.size,
                            ui: ui,
                            paused: store.mapaTapado
                        )
                        .allowsHitTesting(false)
                    }

                    // 2. Popup al pasar el mouse (retardo de 0,5 s como SWFOverPlanetInfo)
                    ZStack(alignment: .topLeading) {
                        if camera.inspectedDevelopmentId == nil, let target = shownTarget, let map = snap.map {
                            // Sobre un planeta o una estructura en órbita, el popup sigue al objeto
                            OrbitTicker(visible: Self.followsOrbit(target) && !store.mapaTapado) { _ in
                                hoverPopupLayer(target: target, snap: snap, map: map, viewport: geo.size, ui: ui)
                            }
                        }
                    }
                    .animation(MooAnim.tooltip(reduceMotion), value: shownTarget)
                    .allowsHitTesting(false)

                    // 3. Tarjeta interactiva de estructura de la Space Factory (inspección y desguace, SWFPlanetBuildingInfo)
                    if let devId = camera.inspectedDevelopmentId,
                       let map = snap.map,
                       let dev = map.developments?.first(where: { $0.id == devId }) {
                        Color.black.opacity(0.001)
                            .contentShape(Rectangle())
                            .onTapGesture { closeInspectedDevelopment() }

                        developmentInspectLayer(dev: dev, snap: snap, map: map, viewport: geo.size, ui: ui)
                    }
                }
            }
        }
        .onChange(of: camera.hoverTarget) { _, newTarget in
            scheduleHover(newTarget)
        }
        .onChange(of: camera.inspectedDevelopmentId) { _, newId in
            confirmingScrap = false
            scrapping = false
            if newId != nil {
                hoverDelayTask?.cancel()
                shownTarget = nil
            }
        }
        .onChange(of: store.screen) { _, newScreen in
            if newScreen != .galaxy {
                hoverDelayTask?.cancel()
                shownTarget = nil
                camera.inspectedDevelopmentId = nil
            } else {
                flushPendingEventsIfVisible()
            }
        }
        .onChange(of: store.snapshot?.turn) { _, _ in
            if camera.inspectedDevelopmentId != nil { closeInspectedDevelopment() }
        }
        .onChange(of: store.postTurnQueue.count) { _, _ in
            flushPendingEventsIfVisible()
        }
        .onAppear {
            triggerEventsIfNeeded()
        }
        .onChange(of: store.galaxyEventsToken) { _, _ in
            triggerEventsIfNeeded()
        }
    }

    private static func followsOrbit(_ target: GalaxyHoverTarget) -> Bool {
        switch target {
        case .planet, .development: return true
        case .star, .warpgate, .fleet, .anomaly: return false
        }
    }

    private func scheduleHover(_ target: GalaxyHoverTarget?) {
        hoverDelayTask?.cancel()
        hoverDelayTask = nil
        shownTarget = nil
        guard let target else { return }
        // Buscando destino, la tarjeta taparía el mapa. Con la flota solo elegida, los planetas aún muestran la suya
        if store.pendingMoveFleetId != nil { return }
        // Con una flota propia elegida, la estrella muestra la tarjeta del viaje (FleetRouteCard)
        if case .star = target, store.fleetControl?.isPlayerOwned == true { return }
        // Y una flota ajena, la comparación de fuerzas (updateCombatHover)
        if case .fleet(let id) = target, store.fleetControl?.isPlayerOwned == true,
           store.snapshot?.fleets.first(where: { $0.id == id })?.isPlayerOwned != true { return }
        hoverDelayTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard camera.hoverTarget == target, store.screen == .galaxy else { return }
                shownAnchor = camera.hoverScreenPoint ?? .zero
                shownTarget = target
            }
        }
    }

    private func triggerEventsIfNeeded() {
        guard store.galaxyEventsToken != lastEventsToken else { return }
        lastEventsToken = store.galaxyEventsToken
        // Un conjunto nuevo (aunque venga vacío) reemplaza la animación anterior
        eventsTask?.cancel()
        eventsTask = nil
        activeEvents = []
        pendingEvents = []
        eventsStart = nil
        guard !store.galaxyEvents.isEmpty else { return }
        pendingEvents = store.galaxyEvents
        flushPendingEventsIfVisible()
    }

    /// Espera a que se cierren las pantallas post-turno (combate, investigación) antes de iniciar la animación.
    private func flushPendingEventsIfVisible() {
        guard !pendingEvents.isEmpty, store.screen == .galaxy, store.postTurnQueue.isEmpty else { return }
        activeEvents = pendingEvents
        pendingEvents = []
        eventsStart = Date()
        eventsTask?.cancel()
        eventsTask = Task {
            try? await Task.sleep(for: .seconds(eventDuration + 0.25))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                activeEvents = []
                eventsStart = nil
            }
        }
    }

    // MARK: Posicionamiento inteligente del popup dentro de la ventana

    /// Sobre un planeta, la tarjeta empieza al borde del globo.
    private func popupGap(_ target: GalaxyHoverTarget, map: MapaDto, ui: CGFloat) -> CGFloat {
        guard case .planet(let pid) = target, let pl = map.planets.first(where: { $0.id == pid }) else { return 22 * ui }
        return GalaxyLayout.screenGlobeRadius(pl, zoom: camera.zoom, ui: ui) + 12 * ui
    }

    @ViewBuilder
    private func hoverPopupLayer(target: GalaxyHoverTarget, snap: GalaxySnapshot, map: MapaDto, viewport: CGSize, ui: CGFloat) -> some View {
        let anchor = targetScreenAnchor(target, snap: snap, map: map) ?? shownAnchor
        let cardW = popupSize.width * ui
        let cardH = popupSize.height * ui
        let margin = 14 * ui
        let topLimit = Moo.topBarHeight * ui + 10 * ui
        let gap = popupGap(target, map: map, ui: ui)

        let limit = GalaxyLayout.cardRightLimit(viewport.width, top: anchor.y - 26 * ui, margin: margin, ui: ui)
        let rawX = (anchor.x + gap + cardW <= limit)
            ? (anchor.x + gap)
            : max(margin, min(anchor.x - gap, limit) - cardW)
        // Evitar que el popup quede tapado por el bloque inferior derecho (Turn / MOVE / NEXT TURN)
        let overTurnPanel = (rawX + cardW) > (viewport.width - 360 * ui)
        let bottomMargin = overTurnPanel ? 100 * ui : margin
        let rawY = min(max(topLimit, anchor.y - 26 * ui), max(topLimit, viewport.height - cardH - bottomMargin))

        hoverCard(for: target, snap: snap, map: map)
            .background(
                GeometryReader { g in
                    Color.clear
                        .onAppear {
                            if g.size.width > 10 && g.size.height > 10 { popupSize = g.size }
                        }
                        .onChange(of: g.size) { _, newSize in
                            if newSize.width > 10 && newSize.height > 10 { popupSize = newSize }
                        }
                }
            )
            .scaleEffect(ui, anchor: .topLeading)
            .offset(x: rawX, y: rawY)
            .transition(MooAnim.tooltipTransition(reduceMotion: reduceMotion, anchor: .topLeading))
    }

    private func targetScreenAnchor(_ target: GalaxyHoverTarget, snap: GalaxySnapshot, map: MapaDto) -> CGPoint? {
        switch target {
        case .planet(let pid):
            guard let pl = map.planets.first(where: { $0.id == pid }),
                  let st = snap.stars.first(where: { $0.id == pl.starId }) else { return nil }
            return camera.worldToScreen(GalaxyLayout.planetPosition(pl, star: st))
        case .star(let sid):
            guard let st = snap.stars.first(where: { $0.id == sid }) else { return nil }
            return camera.worldToScreen(SIMD2<Float>(st.x, st.y))
        case .warpgate(let sid, let wgid):
            guard let st = snap.stars.first(where: { $0.id == sid }),
                  let sys = map.systems.first(where: { $0.starId == sid }),
                  let wg = sys.warpgates.first(where: { $0.id == wgid }) else { return nil }
            return camera.worldToScreen(GalaxyLayout.warpgatePosition(wg, star: st))
        case .anomaly(let id): return MapAnomalies.shared.items.first { $0.id == id }.map { camera.worldToScreen(SIMD2($0.x, $0.y)) }
        case .fleet: return nil   // la marca se mueve con el zoom: vale el lugar del mouse
        case .development(let id):
            let ui = GalaxyLayout.uiScale(for: camera.viewportSize)
            return MapObjects.placed(snap: snap, camera: camera, ui: ui).first { $0.dev.id == id }.map { CGPoint(x: $0.rect.midX, y: $0.rect.midY) }
        }
    }

    private func closeInspectedDevelopment() {
        confirmingScrap = false
        scrapping = false
        camera.inspectedDevelopmentId = nil
    }

    @ViewBuilder
    private func developmentInspectLayer(dev: MpDevelopmentDto, snap: GalaxySnapshot, map: MapaDto, viewport: CGSize, ui: CGFloat) -> some View {
        let anchor = targetScreenAnchor(.development(dev.id), snap: snap, map: map)
            ?? CGPoint(x: viewport.width * 0.5, y: viewport.height * 0.5)
        let cardW = inspectSize.width * ui
        let cardH = inspectSize.height * ui
        let margin = 14 * ui
        let topLimit = Moo.topBarHeight * ui + 10 * ui
        let gap = 24 * ui

        let limit = GalaxyLayout.cardRightLimit(viewport.width, top: anchor.y - 36 * ui, margin: margin, ui: ui)
        let rawX = (anchor.x + gap + cardW <= limit)
            ? (anchor.x + gap)
            : max(margin, min(anchor.x - gap, limit) - cardW)
        let overTurnPanel = (rawX + cardW) > (viewport.width - 360 * ui)
        let bottomMargin = overTurnPanel ? 100 * ui : margin
        let rawY = min(max(topLimit, anchor.y - 36 * ui), max(topLimit, viewport.height - cardH - bottomMargin))

        DevelopmentInspectCard(
            dev: dev,
            confirmingScrap: $confirmingScrap,
            scrapping: $scrapping,
            onScrap: {
                guard !scrapping else { return }
                scrapping = true
                Task {
                    await store.scrapDevelopment(dev)
                    await MainActor.run { closeInspectedDevelopment() }
                }
            },
            onOpenPlanetInfo: dev.nodeKind == "planet" ? {
                let pid = dev.nodeId
                closeInspectedDevelopment()
                Task { await store.openPlanetInfo(pid) }
            } : nil,
            onClose: { closeInspectedDevelopment() }
        )
        .background(
            GeometryReader { g in
                Color.clear
                    .onAppear {
                        if g.size.width > 10 && g.size.height > 10 { inspectSize = g.size }
                    }
                    .onChange(of: g.size) { _, newSize in
                        if newSize.width > 10 && newSize.height > 10 { inspectSize = newSize }
                    }
            }
        )
        .scaleEffect(ui, anchor: .topLeading)
        .offset(x: rawX, y: rawY)
        .transition(MooAnim.tooltipTransition(reduceMotion: reduceMotion, anchor: .topLeading))
    }

    @ViewBuilder
    private func hoverCard(for target: GalaxyHoverTarget, snap: GalaxySnapshot, map: MapaDto) -> some View {
        switch target {
        case .planet(let pid):
            if let pl = map.planets.first(where: { $0.id == pid }) {
                if !pl.explored {
                    CompactMapHoverCard(title: map.unexploredLabel)
                } else if let hover = pl.hover {
                    if hover.isAsteroid {
                        CompactMapHoverCard(title: hover.name, strength: pl.strength ?? [])
                    } else if hover.isAntaranRelic {
                        BannerDescriptionHoverCard(title: hover.name, banner: hover.banner, description: hover.description)
                    } else {
                        ExploredPlanetHoverCard(hover: hover, landmarks: pl.colony?.landmarks ?? [], strength: pl.strength ?? [], system: map.systems.first { $0.starId == pl.starId }?.strength ?? [],
                                                blockadedBy: pl.colony.flatMap { $0.blockaded ? $0.blockadedBy ?? "enemy" : nil })
                    }
                }
            }
        case .star(let sid):
            if let sys = map.systems.first(where: { $0.starId == sid }), !sys.typeName.isEmpty {
                let st = snap.stars.first { $0.id == sid }
                let named = st.map { $0.nameVisible ?? $0.explored } ?? false
                BannerDescriptionHoverCard(title: named ? st!.name : sys.typeName, subtitle: named ? sys.typeName.replacingOccurrences(of: "Stars", with: "Star").replacingOccurrences(of: "Holes", with: "Hole") : nil,
                                           banner: sys.banner, description: sys.description, strength: sys.strength ?? [])
            } else if let st = snap.stars.first(where: { $0.id == sid }) {
                CompactMapHoverCard(title: st.starTypeName)
            }
        case .warpgate(let sid, let wid):
            let to = map.systems.first { $0.starId == sid }?.warpgates.first { $0.id == wid }?.toStarIds ?? []
            let names = to.compactMap { id in snap.stars.first { $0.id == id && ($0.nameVisible ?? $0.explored) }?.name }
            let locked = snap.starlanes.contains { l in l.locked == true && to.contains { [l.fromStarId, l.toStarId].contains($0) } && [l.fromStarId, l.toStarId].contains(sid) }
            CompactMapHoverCard(title: map.warpPointLabel + (names.isEmpty ? "" : " to " + names.joined(separator: ", ")),
                                note: locked ? "Your ships need the Multistate Insulator to cross this lane." : nil)
        case .anomaly:
            CompactMapHoverCard(title: "Space anomaly", note: "Send a fleet here to investigate it. It may hold credits, a technology or a ship.")
        case .development(let id):
            if let d = map.developments?.first(where: { $0.id == id }) {
                StructureHoverCard(dev: d)
            }
        case .fleet(let id):
            if let m = GalaxyLayout.fleetMarkers(snap, zoom: camera.zoom, fitZoom: camera.fitZoom, detail: store.selectedStarDetail, viewport: camera.viewportSize)
                .first(where: { $0.members.contains { $0.id == id } }) {
                FleetHoverCard(fleets: m.members, starName: { sid in snap.stars.first { $0.id == sid }?.name })
            }
        }
    }
}

// MARK: - Íconos animados de eventos de galaxia (SWFGalaxyEvents)
// Bitmaps en ~/Builds/MOO2016/extracted/swf/GalaxyEvents/:
//   1 = destrucción de planeta, 5 = rayo (combate de flotas), 10 = rifle (invasión),
//   15 = asta + 18 = bandera (colonización), 25 = bomba nuclear, 30 = riesgo biológico.

private struct GalaxyEventsLayer: View {
    let events: [MpGalaxyEventDto]
    let startTime: Date
    let duration: TimeInterval
    let snapshot: GalaxySnapshot
    @ObservedObject var camera: GalaxyCamera
    let viewport: CGSize
    let ui: CGFloat
    /// Un menú opaco tapa el mapa: no se redibuja (los íconos duran lo mismo; solo se ahorra el dibujo).
    let paused: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: paused)) { tl in
            let elapsed = tl.date.timeIntervalSince(startTime)
            if elapsed >= 0 && elapsed <= duration {
                let zEff = GalaxyLayout.zEff(zoom: camera.zoom, viewport: viewport)
                let midK = GalaxyLayout.midBlend(zEff: zEff)
                let starById = Dictionary(uniqueKeysWithValues: snapshot.stars.map { ($0.id, $0) })
                let planetById = Dictionary(uniqueKeysWithValues: (snapshot.map?.planets ?? []).map { ($0.id, $0) })

                ZStack(alignment: .topLeading) {
                    ForEach(Array(events.enumerated()), id: \.offset) { _, ev in
                        if let worldPos = eventWorldPosition(ev, starById: starById, planetById: planetById, midK: midK) {
                            let pt = camera.worldToScreen(worldPos)
                            GalaxyEventBadge(event: ev, elapsed: elapsed, duration: duration)
                                .scaleEffect(ui)
                                .position(x: pt.x, y: pt.y)
                        }
                    }
                }
            }
        }
    }

    private func eventWorldPosition(
        _ ev: MpGalaxyEventDto,
        starById: [Int: StarSummary],
        planetById: [Int: MpPlanetDto],
        midK: Float
    ) -> SIMD2<Float>? {
        if let pl = planetById[ev.nodeId], let st = starById[pl.starId] {
            let starPos = SIMD2<Float>(st.x, st.y)
            let planetPos = GalaxyLayout.planetPosition(pl, star: st)
            return starPos * (1 - midK) + planetPos * midK
        }
        if let sid = ev.starId, let st = starById[sid] {
            return SIMD2<Float>(st.x, st.y)
        }
        if let st = starById[ev.nodeId] {
            return SIMD2<Float>(st.x, st.y)
        }
        return nil
    }
}

private struct GalaxyEventBadge: View {
    let event: MpGalaxyEventDto
    let elapsed: TimeInterval
    let duration: TimeInterval

    private var colorA: Color { Moo.race(event.colorA.isEmpty ? "#FF8844" : event.colorA) }
    private var colorB: Color { Moo.race(event.colorB.isEmpty ? event.colorA : event.colorB) }

    var body: some View {
        // Entrada con rebote suave (0..0,35 s) y salida gradual al final (últimos 0,8 s)
        let enterK = min(1, elapsed / 0.35)
        let exitK = elapsed > (duration - 0.8) ? max(0, (duration - elapsed) / 0.8) : 1
        let popScale: CGFloat = enterK < 1 ? (0.45 + 0.65 * sin(enterK * .pi * 0.65)) : 1.0
        let pulsePhase = (elapsed * 1.15).truncatingRemainder(dividingBy: 1.0)
        let pulsePhase2 = (elapsed * 1.15 + 0.5).truncatingRemainder(dividingBy: 1.0)
        let beat = 0.5 + 0.5 * sin(elapsed * 7.5)

        ZStack {
            // Ondas expansivas (color atacante y defensor)
            Circle()
                .stroke(colorB.opacity((1 - pulsePhase) * 0.85), lineWidth: 2.2)
                .frame(width: 28 + 44 * pulsePhase, height: 28 + 44 * pulsePhase)

            Circle()
                .stroke(colorA.opacity((1 - pulsePhase2) * 0.75), lineWidth: 1.8)
                .frame(width: 24 + 36 * pulsePhase2, height: 24 + 36 * pulsePhase2)

            // Halo interior luminoso
            Circle()
                .fill(
                    RadialGradient(
                        colors: [colorA.opacity(0.32 + 0.18 * beat), colorB.opacity(0.08), .clear],
                        center: .center,
                        startRadius: 4,
                        endRadius: 28
                    )
                )
                .frame(width: 56, height: 56)

            // Medallón oscuro con doble aro (defensor por fuera, atacante por dentro)
            Circle()
                .fill(Color(hex: "#090D17").opacity(0.88))
                .frame(width: 36, height: 36)
            Circle()
                .stroke(colorB.opacity(0.95), lineWidth: 2.2)
                .frame(width: 36, height: 36)
            Circle()
                .stroke(colorA.opacity(0.75), lineWidth: 1.0)
                .frame(width: 30, height: 30)

            // Glifo del evento (bitmaps reales de GalaxyEvents.swf)
            eventGlyph(beat: beat)
        }
        .scaleEffect(popScale)
        .opacity(exitK)
    }

    @ViewBuilder
    private func eventGlyph(beat: Double) -> some View {
        switch event.type {
        case "Fleet":
            // Rayo de combate espacial (5.png) con destello alterno entre atacante y defensor
            if let img = AssetCatalog.shared.swf("GalaxyEvents", 5) {
                Image(nsImage: img)
                    .resizable()
                    .renderingMode(.template)
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(beat > 0.55 ? colorA : .white)
                    .frame(width: 22, height: 22)
                    .scaleEffect(0.95 + 0.14 * beat)
            }

        case "Invasion":
            // Rifle en círculo (10.png) en color del atacante con pulso de asalto
            if let img = AssetCatalog.shared.swf("GalaxyEvents", 10) {
                Image(nsImage: img)
                    .resizable()
                    .renderingMode(.template)
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(colorA)
                    .frame(width: 22, height: 22)
                    .scaleEffect(0.94 + 0.10 * beat)
            }

        case "Colonization":
            // Asta blanca (15.png) + bandera ondeante (18.png) en color del colonizador
            ZStack {
                if let pole = AssetCatalog.shared.swf("GalaxyEvents", 15) {
                    Image(nsImage: pole)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 24, height: 22)
                }
                if let flag = AssetCatalog.shared.swf("GalaxyEvents", 18) {
                    Image(nsImage: flag)
                        .resizable()
                        .renderingMode(.template)
                        .interpolation(.high)
                        .scaledToFit()
                        .foregroundStyle(colorA)
                        .frame(width: 24, height: 22)
                        .rotationEffect(.degrees(-4 + 8 * beat), anchor: .leading)
                }
            }

        case "NuclearBombardment":
            // Bomba nuclear (25.png — silueta negra en el SWF, se tiñe como plantilla en colorA)
            let dropPhase = (elapsed * 1.4).truncatingRemainder(dividingBy: 1.0)
            ZStack {
                if dropPhase > 0.65 {
                    let flash = 1 - (dropPhase - 0.65) / 0.35
                    Circle()
                        .fill(Color(hex: "#FFB84D").opacity(flash * 0.65))
                        .frame(width: 26 * (1.2 - flash * 0.4), height: 26 * (1.2 - flash * 0.4))
                }
                if let img = AssetCatalog.shared.swf("GalaxyEvents", 25) {
                    Image(nsImage: img)
                        .resizable()
                        .renderingMode(.template)
                        .interpolation(.high)
                        .scaledToFit()
                        .foregroundStyle(colorA)
                        .frame(width: 21, height: 21)
                        .offset(y: -3.5 + 6.5 * min(1, dropPhase * 1.35))
                }
            }

        case "BiologicalBombardment":
            // Riesgo biológico (30.png — silueta negra en el SWF, teñida en colorA)
            if let img = AssetCatalog.shared.swf("GalaxyEvents", 30) {
                Image(nsImage: img)
                    .resizable()
                    .renderingMode(.template)
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(colorA)
                    .frame(width: 22, height: 22)
                    .scaleEffect(0.92 + 0.14 * beat)
            }

        default:
            // Destrucción de planeta (1.png)
            if let img = AssetCatalog.shared.swf("GalaxyEvents", 1) {
                Image(nsImage: img)
                    .resizable()
                    .renderingMode(.template)
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(colorA)
                    .frame(width: 24, height: 24)
                    .scaleEffect(0.92 + 0.14 * beat)
            }
        }
    }
}

// MARK: - Objetos del mapa: cúmulo de cada campo de asteroides y estructuras de la Space Factory
// Original: el prefab AsteroidRing pone en la posición del nodo un cúmulo de rocas (AsteroidRing_Header) además del
// anillo; SettlementsManager/SettlementIcon instancia el modelo de la estructura por raza en la posición del nodo y
// UUIGalaxyDevelopments muestra la barra de progreso de la obra propia. Los sprites salen de esos mismos prefabs
// (tools/extraer_estructuras.py, misma inclinación de cámara que el mapa).

@MainActor
final class MapObjectSprites {
    static let shared = MapObjectSprites()

    struct Sprite {
        let image: NSImage
        /// Píxel del origen del nodo dentro de la imagen y píxeles por unidad de Unity.
        let anchor: CGPoint
        let size: CGSize
        let ppu: CGFloat
    }

    private let dir = MooPaths.extracted + "/assets/objetos_mapa/"
    private var manifest: [String: [String: Double]] = [:]
    private var cache: [String: Sprite] = [:]

    private init() {
        if let data = FileManager.default.contents(atPath: dir + "manifest.json"),
           let m = try? JSONDecoder().decode([String: [String: Double]].self, from: data) {
            manifest = m
        }
    }

    private func resolvedKey(_ name: String) -> String? {
        if manifest[name] != nil { return name }
        let lower = name.lowercased()
        if manifest[lower] != nil { return lower }
        if let idx = lower.firstIndex(of: "_") {
            let suffix = String(lower[lower.index(after: idx)...])
            if manifest["terran_" + suffix] != nil { return "terran_" + suffix }
            if manifest["human_" + suffix] != nil { return "human_" + suffix }
        }
        if manifest["build_in_prog"] != nil { return "build_in_prog" }
        return nil
    }

    func sprite(_ name: String) -> Sprite? {
        if let s = cache[name] { return s }
        guard let key = resolvedKey(name),
              let m = manifest[key],
              let img = AssetCatalog.shared.image(absolutePath: dir + key + ".png") else { return nil }
        let s = Sprite(image: img, anchor: CGPoint(x: m["anchorX"] ?? 0, y: m["anchorY"] ?? 0),
                       size: CGSize(width: m["w"] ?? 1, height: m["h"] ?? 1), ppu: CGFloat(m["ppu"] ?? 90))
        cache[name] = s
        cache[key] = s
        return s
    }
}

enum MapObjects {
    /// Unidades de galaxia por unidad de Unity de los prefabs. Calibrado con la ref. 54 (vista de sistema de Meklon):
    /// la mina meklar sobre el campo de asteroides mide algo más que el globo de Meklon II.
    static let unityUnit: CGFloat = 0.13

    struct Placed {
        let dev: MpDevelopmentDto
        let sprite: MapObjectSprites.Sprite
        /// Rectángulo en pantalla del sprite y punto del nodo (para la barra de progreso).
        let rect: CGRect
        let node: CGPoint
    }

    /// Modelo de la raza dueña (structurePrefab) o el andamio de obra en curso (fleeticon_build_in_prog).
    static func spriteName(_ d: MpDevelopmentDto) -> String {
        d.prefab.isEmpty ? "build_in_prog" : modelName(d.prefab)
    }

    static func modelName(_ prefab: String) -> String {
        (prefab.split(separator: "/").last ?? "").replacingOccurrences(of: ".prefab", with: "").lowercased()
    }

    /// Escala del sprite en pantalla: tamaño real en el mundo, con un mínimo legible en zoom medio.
    static func scale(_ s: MapObjectSprites.Sprite, zoom: Float, ui: CGFloat) -> CGFloat {
        max(unityUnit * CGFloat(zoom) / s.ppu, 0.13 * ui)
    }

    static func rect(_ s: MapObjectSprites.Sprite, anchorAt p: CGPoint, scale k: CGFloat) -> CGRect {
        CGRect(x: p.x - s.anchor.x * k, y: p.y - s.anchor.y * k, width: s.size.width * k, height: s.size.height * k)
    }

    /// Estructuras visibles con su posición en pantalla. Como en el original (SettlementsManager.GetNewIcon pone el ícono
    /// en la posición del nodo y SettlementIcon instancia el modelo con localPosition 0), el modelo queda siempre en el
    /// nodo: sobre el cúmulo de rocas (ref. 54), sobre el gigante gaseoso (mina de gas) y sobre el punto de salto.
    /// Antes se corría a la izquierda del globo en los planetas; ahora va encima del planeta.
    @MainActor
    static func placed(snap: GalaxySnapshot, camera: GalaxyCamera, ui: CGFloat, at t: Double = GalaxyOrbit.now()) -> [Placed] {
        guard let map = snap.map, let devs = map.developments, !devs.isEmpty else { return [] }
        let starById = Dictionary(snap.stars.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let planetById = Dictionary(map.planets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let sysById = Dictionary(map.systems.map { ($0.starId, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [Placed] = []
        for d in devs {
            guard let star = starById[d.starId], let s = MapObjectSprites.shared.sprite(spriteName(d)) else { continue }
            let k = scale(s, zoom: camera.zoom, ui: ui)
            let world: SIMD2<Float>
            if d.nodeKind == "warpgate" {
                guard let wg = sysById[d.starId]?.warpgates.first(where: { $0.id == d.nodeId }) else { continue }
                world = GalaxyLayout.warpgatePosition(wg, star: star)
            } else {
                guard let pl = planetById[d.nodeId] else { continue }
                world = GalaxyLayout.planetPosition(pl, star: star, at: t)
            }
            let p = camera.worldToScreen(world)
            out.append(Placed(dev: d, sprite: s, rect: rect(s, anchorAt: p, scale: k), node: p))
        }
        return out
    }

    /// Estructura bajo el punto (la parte central del sprite, para no robarle el clic a lo que está alrededor).
    @MainActor
    static func hit(at pt: CGPoint, snap: GalaxySnapshot, camera: GalaxyCamera, ui: CGFloat) -> MpDevelopmentDto? {
        placed(snap: snap, camera: camera, ui: ui).last { p in
            p.rect.insetBy(dx: p.rect.width * 0.2, dy: p.rect.height * 0.2).contains(pt)
        }?.dev
    }
}

/// Cúmulos de asteroides y estructuras de nodo, entre los globos de los planetas y los íconos de flota.
struct GalaxyObjectsOverlay: View {
    @ObservedObject var store: GameStore
    @ObservedObject var camera: GalaxyCamera

    var body: some View {
        GeometryReader { geo in
            if let snap = store.snapshot, snap.map != nil, store.screen == .galaxy {
                let ui = GalaxyLayout.uiScale(for: geo.size)
                let zEff = GalaxyLayout.zEff(zoom: camera.zoom, viewport: geo.size)
                let fade = Double(GalaxyLayout.midBlend(zEff: zEff))
                if !store.mapaTapado {
                    // Cúmulos y estructuras de planetas siguen la órbita (30 Hz mientras se ven); la vista SceneKit se
                    // mantiene viva en el mapa y deja de dibujar en la vista galáctica lejana
                    OrbitTicker(visible: !store.mapaOculto) { orbitT in
                    ZStack(alignment: .topLeading) {
                        // 1. Anillos de asteroides, cúmulos, ruinas antaranas y estructuras en 3D (GalaxySystemObjects3D.swift)
                        GalaxySystemObjects3D(store: store, camera: camera, orbitT: orbitT, fade: store.mapaOculto ? 0 : fade, ui: ui)
                        // 2. Barra de progreso de la obra propia (UUIGalaxyDevelopments)
                        Canvas { ctx, size in
                            var c = ctx
                            c.opacity = fade
                            let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -80 * ui, dy: -80 * ui)
                            if !MooAnim.disabled() { drawTrade(c, snap: snap, bounds: bounds, orbitT: orbitT, ui: ui) }
                            for p in MapObjects.placed(snap: snap, camera: camera, ui: ui, at: orbitT)
                            where p.rect.intersects(bounds) && p.dev.isOwn && !p.dev.completed {
                                drawProgress(c, dev: p.dev, at: CGPoint(x: p.rect.midX, y: p.rect.maxY + 12 * ui), ui: ui)
                            }
                        }
                    }
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// SystemTraffic: cargueros en una curva desde la colonia que exporta su producción hasta la capital de su sistema.
    private func drawTrade(_ ctx: GraphicsContext, snap: GalaxySnapshot, bounds: CGRect, orbitT: Double, ui: CGFloat) {
        let planets = snap.map?.planets ?? [], now = ProcessInfo.processInfo.systemUptime
        for p in planets {
            guard let to = p.colony?.exportsTo, let q = planets.first(where: { $0.id == to }), let star = snap.stars.first(where: { $0.id == p.starId }) else { continue }
            let a = camera.worldToScreen(GalaxyLayout.planetPosition(p, star: star, at: orbitT)), b = camera.worldToScreen(GalaxyLayout.planetPosition(q, star: star, at: orbitT))
            guard bounds.contains(a) || bounds.contains(b) else { continue }
            let d = CGPoint(x: b.x - a.x, y: b.y - a.y), long = max(1, hypot(d.x, d.y))
            let m = CGPoint(x: (a.x + b.x) / 2 - d.y * 0.22, y: (a.y + b.y) / 2 + d.x * 0.22), color = Moo.race(p.colony!.ownerColorHex)
            var lane = Path()
            lane.move(to: a); lane.addQuadCurve(to: b, control: m)
            ctx.stroke(lane, with: .color(color.opacity(0.22)), lineWidth: 1.2 * ui)
            func at(_ u: CGFloat) -> CGPoint {
                let v = 1 - u
                return CGPoint(x: v * v * a.x + 2 * v * u * m.x + u * u * b.x, y: v * v * a.y + 2 * v * u * m.y + u * u * b.y)
            }
            let ships = max(2, Int(long / (46 * ui))), tail = 9 * ui / long
            for i in 0..<ships {
                let u = CGFloat((now * 20 * Double(ui) / Double(long) + Double(i) / Double(ships)).truncatingRemainder(dividingBy: 1))
                let e = at(u), s = at(max(0, u - tail)), o = min(1, min(u, 1 - u) * 8)
                var ray = Path()
                ray.move(to: s); ray.addLine(to: e)
                ctx.stroke(ray, with: .color(color.opacity(0.8 * o)), style: StrokeStyle(lineWidth: 1.8 * ui, lineCap: .round))
                ctx.fill(Path(ellipseIn: CGRect(x: e.x - 1.4 * ui, y: e.y - 1.4 * ui, width: 2.8 * ui, height: 2.8 * ui)), with: .color(.white.opacity(o)))
            }
        }
    }

    /// UUIGalaxyDevelopments.RefreshProgressBarInfo: avance actual, avance del próximo turno y turnos restantes
    /// (el número solo con una Space Factory trabajando).
    private func drawProgress(_ ctx: GraphicsContext, dev: MpDevelopmentDto, at p: CGPoint, ui: CGFloat) {
        let w = 72 * ui, h = 8 * ui
        let r = CGRect(x: p.x - w / 2, y: p.y, width: w, height: h), bar = Path(roundedRect: r, cornerRadius: MooStyle.on ? h / 2 : 0)
        ctx.stroke(bar, with: .color(Moo.space.opacity(0.85)), lineWidth: 4 * ui)   // la separa del planeta que quede detrás
        ctx.fill(bar, with: .color(Moo.space))
        let next = CGFloat(min(max(dev.progressNext, 0), 1)), cur = CGFloat(min(max(dev.progress, 0), 1))
        ctx.drawLayer { l in
            l.clip(to: bar)
            l.fill(Path(CGRect(x: r.minX, y: r.minY, width: w * next, height: h)), with: .color(Moo.accent.opacity(0.4)))
            l.fill(Path(CGRect(x: r.minX, y: r.minY, width: w * cur, height: h)), with: .color(Moo.accent))
        }
        ctx.stroke(bar, with: .color(Moo.accent.opacity(0.9)), lineWidth: 1 * ui)
        if dev.building, dev.eta > 0 {
            let label = Text(Moo.plural(dev.eta, "turn")).font(Moo.bodyExact(12 * ui, weight: .bold)), at = CGPoint(x: r.midX, y: r.maxY + 11 * ui)
            for (dx, dy) in [(-1.0, -1.0), (1, -1), (-1, 1), (1, 1)] { ctx.draw(label.foregroundColor(Moo.space), at: CGPoint(x: at.x + dx * ui, y: at.y + dy * ui)) }
            ctx.draw(label.foregroundColor(.white), at: at)
        }
    }
}
