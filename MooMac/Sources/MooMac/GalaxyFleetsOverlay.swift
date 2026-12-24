import AppKit
import SwiftUI
import simd

// MARK: - Flotas en el mapa: íconos, insignias y rutas (FleetIconGalaxy, ShipsIcons.swf, PathDrawer)

/// Bitmaps y medidas de las flotas en el mapa.
enum FleetArt {
    /// Ícono de una orden que no se puede dar: en grises oscuros.
    @MainActor static func dimmed(_ img: NSImage, _ key: String) -> NSImage {
        if let hit = dim[key] { return hit }
        let w = Int(img.size.width), h = Int(img.size.height)
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return img }
        let r = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.draw(cg, in: r)
        ctx.setBlendMode(.saturation); ctx.setFillColor(gray: 0.5, alpha: 1); ctx.fill(r)
        ctx.setBlendMode(.multiply); ctx.setFillColor(gray: 0.45, alpha: 1); ctx.fill(r)
        ctx.setBlendMode(.destinationIn); ctx.draw(cg, in: r)   // el relleno tapó lo transparente: se recorta de nuevo
        guard let out = ctx.makeImage() else { return img }
        let result = NSImage(cgImage: out, size: img.size)
        dim[key] = result
        return result
    }
    @MainActor private static var dim: [String: NSImage] = [:]

    /// Bitmap del rango (sprite «icon» de ShipsIcons.swf, cuadros por flagType).
    static func rankBitmap(_ flagType: String) -> NSImage? {
        let id: Int?
        switch flagType.lowercased() {
        case "colony": id = 4
        case "settler": id = 7
        case "marines": id = 9
        case "scout": id = 11
        case "worker": id = 13
        case "frigate": id = 15
        case "destroyer": id = 19
        case "cruiser": id = 21
        case "battleship": id = 23
        case "titan": id = 25
        case "doomstar": id = 27
        default: id = nil
        }
        return id.flatMap { AssetCatalog.shared.swf("ShipsIcons", $0) }
    }

    /// Lado (pt) del área de clic de la marca de una flota en la galaxia.
    static func triangleSide(ui: CGFloat) -> CGFloat { 29 * ui }

    /// Lado (pt) del cuadro del ícono de nave en zoom medio y vista de sistema. La nave ocupa ~50 % del cuadro. En el original
    /// mide ~20 px en zoom medio y ~45 px en la vista de sistema (capturas 20 y 54).
    /// Ronda 31: crece y se achica con todo el zoom (con su raíz: los planetas crecen más rápido) y mide 70 pt en la vista de sistema.
    static func shipSide(zEff: Float, ui: CGFloat) -> CGFloat {
        min(96, max(38, 70 * CGFloat((zEff / GalaxyCamera.systemZoom).squareRoot()))) * ui
    }

    /// Rumbo de reposo de las naves del sistema en pantalla (radianes, y hacia abajo): GetLookAtDefault mira a (1, 0, −1),
    /// abajo a la derecha, que es también hacia donde apuntan los íconos holográficos de las naves.
    static let restAngle = Double(atan2(GalaxyLayout.tilt, 1))
}

struct GalaxyFleetsOverlay: View {
    @ObservedObject var store: GameStore
    @ObservedObject var camera: GalaxyCamera
    @ObservedObject private var anomalies = MapAnomalies.shared
    @ObservedObject private var blockers = MapBlockers.shared
    @ObservedObject private var motion = FleetMotion.shared
    @ObservedObject private var reachState = FleetReachState.shared

    var body: some View {
        GeometryReader { geo in
            if let snap = store.snapshot, store.screen == .galaxy {
                let ui = min(geo.size.width / Moo.design.width, geo.size.height / Moo.design.height)
                // 60 Hz solo mientras una nave se mueve de verdad; con un menú opaco encima (Cargar…) el reloj se detiene
                TimelineView(.animation(minimumInterval: motion.animating ? 1 / 60 : 1 / 30, paused: store.mapaOculto)) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    Canvas { ctx, _ in
                        draw(ctx, snap: snap, ui: ui, time: t)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        // El reloj de las flotas se detiene mientras un menú opaco tapa el mapa y sigue donde iba al destaparlo
        .onChange(of: store.mapaOculto, initial: true) { _, covered in FleetMotion.shared.setCovered(covered) }
        // Anomalías conocidas: se recargan con cada turno o partida (y tras cada orden, en runFleetOrder)
        .task(id: "\(store.sessionGeneration)-\(store.snapshot?.turn ?? -1)") { await anomalies.reload(store); await blockers.reload(store) }
        // La custodia cambia con las órdenes de flota y al cargar: se vuelve a pedir si cambia el conjunto de flotas que custodian
        .task(id: "\(store.sessionGeneration)-\((store.snapshot?.fleets ?? []).filter { $0.statusKey == "guarding" }.map(\.id))") { await blockers.reload(store) }
        // Turnos hasta cada estrella: se piden de nuevo al cambiar flota, velocidad de las naves elegidas, lugar, turno o partida
        .task(id: reachKey) { await reachState.refresh(store) }
        // Lugar de cada imperio alrededor de los objetos (puede cambiar cuando aparece un imperio nuevo)
        .task(id: "\(store.sessionGeneration)-\(store.snapshot?.civilizations.count ?? -1)") { await FleetSlots.shared.reload(store) }
    }

    private var reachKey: String {
        let sel = store.selectedFleetId ?? -1
        let place = store.snapshot?.fleets.first(where: { $0.id == sel }).map { "\($0.orbitingNodeId ?? -1)-\($0.inTransit)" } ?? "-"
        return "\(store.sessionGeneration)-\(store.snapshot?.turn ?? -1)-\(sel)-\(store.fleetControl?.fleetId ?? -1)-\(store.fleetControl?.speed ?? 0)-\(store.fleetExtraIds)-\(place)"
    }

    // MARK: Dibujo

    private func draw(_ ctx: GraphicsContext, snap: GalaxySnapshot, ui: CGFloat, time: Double) {
        if store.postTurnQueue.isEmpty, store.menuRoute == nil { FleetMotion.shared.galaxyShown() }
        let viewport = camera.viewportSize
        let system = GalaxyLayout.isSystemFleetView(zoom: camera.zoom, fitZoom: camera.fitZoom)
        let markerAlpha = GalaxyLayout.fleetMarkerOpacity(zoom: camera.zoom, fitZoom: camera.fitZoom)
        let detail = store.selectedStarDetail
        let markers = GalaxyLayout.fleetMarkers(snap, zoom: camera.zoom, fitZoom: camera.fitZoom, detail: detail, viewport: viewport)
        let selectedId = store.selectedFleetId
        let starById = Dictionary(uniqueKeysWithValues: snap.stars.map { ($0.id, $0) })

        // 1. Rutas de las flotas a la vista, del color de su dueño; la elegida, en teal y con sus turnos.
        // Una por flota: las que tienen orden y aún orbitan comparten el ícono de su imperio (FleetIconOrbiter.BuildPathDrawers)
        func points(_ m: GalaxyLayout.FleetMarker, _ nodes: some Sequence<RouteNodeDto>, ahead: [SIMD2<Float>] = []) -> [CGPoint] {
            ([m.pos] + ahead + nodes.map { GalaxyLayout.routeNodePosition($0, snap: snap, zoom: camera.zoom, fitZoom: camera.fitZoom, detail: detail, viewport: viewport) })
                .map { camera.worldToScreen($0) }
        }
        // Con una ruta propuesta a la vista, la que ya tenían queda atenuada y quieta
        let proposed = (reachState.rallyRoute ?? store.fleetRoutePreview).map { $0.canTravel && $0.fleetId == selectedId } ?? false
        for m in markers {
            for f in m.members where f.inTransit && !f.route.isEmpty {
                let isSel = f.id == selectedId || store.fleetExtraIds.contains(f.id)
                // Mientras la flota se mueve, la línea sale de su ícono y sigue por lo que le falta del tramo de este turno
                let pts = points(m, f.route, ahead: FleetMotion.shared.ahead[f.id] ?? [])
                drawRoute(ctx, pts, color: isSel ? Moo.accent.opacity(proposed ? 0.55 : 1) : Moo.race(f.ownerColorHex).opacity(f.isPlayerOwned ? 0.7 : 0.4),
                          width: (isSel ? 2.4 : 1.2) * ui, time: isSel && !proposed ? time : nil, ui: ui)
                if isSel, let last = pts.last, let eta = f.route.last?.eta { drawTurns(ctx, at: last, turns: eta, ui: ui) }
            }
        }

        // 0. Anomalías espaciales (StageGalaxyView: dynamicNodePrefab + marcador de SWFTreasures)
        for a in anomalies.items {
            drawAnomaly(ctx, at: camera.worldToScreen(SIMD2<Float>(a.x, a.y)), ui: ui, time: time, hovered: camera.hoverTarget == .anomaly(a.id))
        }

        // 2. Ruta estimada hacia el destino bajo el mouse o el de RALLY (ShowEstimatedTravelPath); la tarjeta va en FleetRouteCard
        if let r = reachState.rallyRoute ?? store.fleetRoutePreview, r.canTravel, r.fleetId == selectedId,
           let m = markers.first(where: { $0.members.contains { $0.id == selectedId } }) {
            let pts = points(m, r.nodes.dropFirst())
            drawRoute(ctx, pts, color: Moo.accent, width: 3 * ui, time: time, ui: ui, dashed: true)
        }

        // 0b. Marca de custodia/bloqueo sobre planetas y puntos de salto (BlockMarker)
        drawBlockMarkers(ctx, ui: ui, time: time)

        // 3. Íconos: triángulos en la galaxia; insignia + nave en la vista de sistema.
        if markerAlpha > GalaxyLayout.fleetMinVisibleOpacity {
            // Tamaño de la marca: fuerza comparada con la de tu flota más fuerte
            let strongest = markers.filter(\.fleet.isPlayerOwned).map(\.firepower).max() ?? 0
            // El margen deja lugar a la nave, su cuenta y su insignia
            let cerca = CGRect(origin: .zero, size: viewport).insetBy(dx: -200 * ui, dy: -200 * ui)
            let blink = FleetMotion.shared.blinking(zoom: camera.zoom, fitZoom: camera.fitZoom, viewport: viewport)
            for m in blink?.lost ?? [] {
                let p = camera.worldToScreen(m.pos), color = Color(hex: m.fleet.ownerColorHex)
                guard let b = blink, cerca.contains(p) else { continue }
                let a = markerAlpha * CGFloat(1 - GalaxyLayout.smoothstep(0.1, 0.7, Float(b.k)))
                if system { drawSystemIcon(ctx, marker: m, snap: b.old, at: p, color: color, selected: false, ui: ui, alpha: a, time: time) }
                else { drawMark(ctx, m, at: p, strongest: strongest, selected: false, ui: ui, alpha: a, time: time) }
                drawBlink(ctx, at: p, k: b.k, found: false, system: system, color: Moo.race(m.fleet.ownerColorHex), alpha: markerAlpha, ui: ui)
            }
            for b in FleetMotion.shared.mouths { drawMouth(ctx, at: camera.worldToScreen(b.pos), age: b.age, exit: b.exit, alpha: markerAlpha, ui: ui) }
            for m in markers {
                let p = camera.worldToScreen(m.pos)
                guard cerca.contains(p) else { continue }
                var ctx = ctx, markerAlpha = markerAlpha
                if m.scale < 1 {
                    ctx.translateBy(x: p.x, y: p.y); ctx.scaleBy(x: max(0.02, m.scale), y: max(0.02, m.scale)); ctx.translateBy(x: -p.x, y: -p.y)
                    markerAlpha *= min(1, m.scale * 2)
                }
                if let b = blink, m.members.allSatisfy({ b.found.contains($0.id) }) {
                    drawBlink(ctx, at: p, k: b.k, found: true, system: system, color: Moo.race(m.fleet.ownerColorHex), alpha: markerAlpha, ui: ui)
                    markerAlpha *= CGFloat(GalaxyLayout.smoothstep(0.15, 0.6, Float(b.k)))
                }
                let isSel = m.members.contains { $0.id == selectedId || store.fleetExtraIds.contains($0.id) }
                let color = Color(hex: m.fleet.ownerColorHex)
                if !system {
                    drawMark(ctx, m, at: p, strongest: strongest, selected: isSel, ui: ui, alpha: markerAlpha, time: time)
                } else {
                    drawSystemIcon(ctx, marker: m, snap: snap, at: p, color: color, selected: isSel, ui: ui, alpha: markerAlpha, time: time)
                }
            }
        }

        // 3b. Selector del destino, sobre las naves que haya ahí: sale apenas llega el mouse, sin esperar la ruta
        if selectedId != nil, let id = reachState.rallyRoute?.targetNodeId ?? camera.destinationNodeId,
           id != snap.fleets.first(where: { $0.id == selectedId })?.orbitingNodeId,
           let place = GalaxyPicker(store: store, camera: camera).outline(node: id) {
            let r = reachState.rallyRoute ?? store.fleetRoutePreview
            drawSelector(ctx, at: place.at, radius: place.radius + 7 * ui, blocked: r?.targetNodeId == id && r?.canTravel == false, ui: ui, time: time)
        }

        // 4. Turnos hasta cada estrella para la flota elegida, sobre las marcas de las flotas. En la vista de sistema no caben
        if selectedId != nil, GalaxyLayout.closeBlend(zEff: camera.zoom / Float(max(ui, 0.01))) < 0.5 {
            for (id, n) in reachState.turns {
                guard let star = starById[id] else { continue }
                let p = camera.worldToScreen(SIMD2<Float>(star.x, star.y))
                if p.x > -20, p.x < viewport.width + 20, p.y > 0, p.y < viewport.height + 40 { drawTurns(ctx, at: p, turns: n, ui: ui) }
            }
        }
    }

    /// Flota propia que custodia un lugar propio o sin dueño. Ante uno ajeno, el motor también la llama «guarding», pero es un bloqueo.
    private func onGuard(_ f: FleetSummary) -> Bool {
        guard f.isPlayerOwned, f.statusKey == "guarding", let map = store.snapshot?.map else { return false }
        return map.planets.first { $0.id == f.orbitingNodeId }?.colony?.isOwn != false && map.developments?.first { $0.nodeId == f.orbitingNodeId }?.isOwn != false
    }

    /// Lugares propios que custodian tus naves: ahí el motor no pone bloqueador, porque el paso ya es tuyo.
    private var ownGuards: [(node: Int, star: Int, mine: Bool)] {
        let known = Set(blockers.items.map(\.nodeId))
        var seen = Set<Int>()
        return (store.snapshot?.fleets ?? []).compactMap { f in
            guard onGuard(f), let n = f.orbitingNodeId, let s = f.orbitingStarId, !known.contains(n), seen.insert(n).inserted else { return nil }
            return (n, s, true)
        }
    }

    /// Nodo custodiado o bloqueado (BlockMarker del original): en teal si lo custodias tú, en rojo si te cierra el paso otro.
    /// Aparece desde el zoom medio, donde ya se ven los planetas.
    private func drawBlockMarkers(_ ctx: GraphicsContext, ui: CGFloat, time: Double) {
        let zEff = camera.zoom / Float(max(ui, 0.01)), vis = Double(GalaxyLayout.midBlend(zEff: zEff))
        let marks = blockers.items.map { (node: $0.nodeId, star: $0.starId, mine: $0.mine) } + ownGuards
        guard vis > 0.01, !marks.isEmpty else { return }
        let picker = GalaxyPicker(store: store, camera: camera), bounds = CGRect(origin: .zero, size: camera.viewportSize).insetBy(dx: -120, dy: -120)
        let built = store.snapshot.map { MapObjects.placed(snap: $0, camera: camera, ui: ui) } ?? []
        var c = ctx
        c.opacity = vis
        for b in marks {
            guard var place = picker.outline(node: b.node), bounds.contains(place.at) else { continue }
            // La placa de una colonia ocupa el lugar de arriba: ahí el escudo va debajo
            let plated = store.snapshot?.map?.planets.first { $0.id == b.node }?.colony != nil
            // Con una estructura en el nodo, el símbolo la rodea en vez de taparla
            if let o = built.first(where: { $0.dev.nodeId == b.node && $0.dev.starId == b.star }) {
                place = (CGPoint(x: o.rect.midX, y: o.rect.midY), max(place.radius, max(o.rect.width, o.rect.height) / 2))
            }
            let color = b.mine ? Moo.accent : Moo.danger, r = max(place.radius + 5 * ui, 15 * ui), t = MooAnim.disabled() ? 0 : time
            drawGuard(c, at: place.at, radius: r, below: plated, color: color, ui: ui, time: t)
        }
    }

    /// Campo de fuerza de hexágonos con un escudo encima, sin taparse.
    private func drawGuard(_ c: GraphicsContext, at p: CGPoint, radius r: CGFloat, below: Bool, color: Color, ui: CGFloat, time: Double) {
        drawForceField(c, at: p, radius: r, color: color, ui: ui, time: time)
        drawShield(c, at: CGPoint(x: p.x, y: below ? p.y + r + 12 * ui : p.y - r - 12 * ui), height: 19 * ui, color: color, ui: ui)
    }

    private func drawShield(_ c: GraphicsContext, at q: CGPoint, height h: CGFloat, color: Color, ui: CGFloat) {
        let w = h * 0.86
        var s = Path()
        s.move(to: CGPoint(x: q.x, y: q.y - h * 0.5))
        s.addLine(to: CGPoint(x: q.x + w * 0.5, y: q.y - h * 0.34)); s.addLine(to: CGPoint(x: q.x + w * 0.5, y: q.y + h * 0.04))
        s.addQuadCurve(to: CGPoint(x: q.x, y: q.y + h * 0.5), control: CGPoint(x: q.x + w * 0.46, y: q.y + h * 0.34))
        s.addQuadCurve(to: CGPoint(x: q.x - w * 0.5, y: q.y + h * 0.04), control: CGPoint(x: q.x - w * 0.46, y: q.y + h * 0.34))
        s.addLine(to: CGPoint(x: q.x - w * 0.5, y: q.y - h * 0.34)); s.closeSubpath()
        c.stroke(s, with: .color(Moo.space), lineWidth: 4 * ui)
        c.fill(s, with: .color(color))
        // Mitad en sombra, como un escudo repujado
        c.drawLayer { l in
            l.clip(to: s)
            l.fill(Path(CGRect(x: q.x, y: q.y - h, width: w, height: 2 * h)), with: .color(.black.opacity(0.35)))
        }
        c.stroke(s, with: .color(.white.opacity(0.8)), lineWidth: 1 * ui)
    }

    /// Campo de fuerza: burbuja de hexágonos con el borde encendido.
    private func drawForceField(_ c: GraphicsContext, at p: CGPoint, radius r: CGFloat, color: Color, ui: CGFloat, time: Double) {
        let ball = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), pulse = 0.5 + 0.5 * sin(time * 2)
        c.fill(ball, with: .radialGradient(Gradient(stops: [.init(color: color.opacity(0), location: 0.45), .init(color: color.opacity(0.30 + 0.16 * pulse), location: 1)]), center: p, startRadius: 0, endRadius: r))
        c.drawLayer { l in
            l.clip(to: ball)
            let s = 5.5 * ui
            for i in -6...6 { for j in -7...7 {
                let q = CGPoint(x: p.x + CGFloat(i) * s * 1.5, y: p.y + (CGFloat(j) + (i % 2 == 0 ? 0 : 0.5)) * s * 1.732)
                let d = hypot(q.x - p.x, q.y - p.y) / r
                guard d > 0.45, d < 1.2 else { continue }
                l.stroke(PostTurnHexagon().path(in: CGRect(x: q.x - s, y: q.y - s, width: 2 * s, height: 2 * s)), with: .color(color.opacity(Double(d - 0.35) * 0.8)), lineWidth: 0.8 * ui)
            } }
        }
        c.stroke(ball, with: .color(color), lineWidth: 1.8 * ui)
    }

    /// Cuatro arcos que giran alrededor del destino; en rojo y con una cruz si la flota no puede llegar.
    private func drawSelector(_ ctx: GraphicsContext, at p: CGPoint, radius r: CGFloat, blocked: Bool, ui: CGFloat, time: Double) {
        let color = blocked ? Moo.danger : Moo.accent, turn = blocked || MooAnim.disabled() ? 0 : time * 0.8
        var arcs = Path()
        for i in 0..<4 {
            let a = Angle.radians(turn + Double(i) * .pi / 2 + .pi / 4)
            arcs.move(to: CGPoint(x: p.x + r * CGFloat(cos(a.radians - 0.5)), y: p.y + r * CGFloat(sin(a.radians - 0.5))))
            arcs.addArc(center: p, radius: r, startAngle: a - .radians(0.5), endAngle: a + .radians(0.5), clockwise: false)
        }
        ctx.stroke(arcs, with: .color(Moo.space.opacity(0.8)), style: StrokeStyle(lineWidth: 5 * ui, lineCap: .round))
        ctx.stroke(arcs, with: .color(color), style: StrokeStyle(lineWidth: 2.4 * ui, lineCap: .round))
        if blocked {
            let q = CGPoint(x: p.x + r * 0.75, y: p.y - r * 0.75), k = 4 * ui
            var x = Path()
            x.move(to: CGPoint(x: q.x - k, y: q.y - k)); x.addLine(to: CGPoint(x: q.x + k, y: q.y + k))
            x.move(to: CGPoint(x: q.x + k, y: q.y - k)); x.addLine(to: CGPoint(x: q.x - k, y: q.y + k))
            ctx.stroke(x, with: .color(Moo.space), style: StrokeStyle(lineWidth: 5 * ui, lineCap: .round))
            ctx.stroke(x, with: .color(color), style: StrokeStyle(lineWidth: 2.4 * ui, lineCap: .round))
        }
    }

    /// Recuadro con los turnos, sobre la estrella; hasta 2 turnos con borde teal.
    private func drawTurns(_ ctx: GraphicsContext, at p: CGPoint, turns: Int, ui: CGFloat) {
        let label = ctx.resolve(Text(verbatim: "\(turns)").font(Moo.bodyExact(12 * ui, weight: .bold)).foregroundColor(Moo.text))
        let w = max(18 * ui, label.measure(in: CGSize(width: 60 * ui, height: 20 * ui)).width + 8 * ui)
        let box = Path(CGRect(x: p.x - w / 2, y: p.y - 25 * ui, width: w, height: 16 * ui))
        ctx.fill(box, with: .color(Moo.raised))
        ctx.stroke(box, with: .color(turns <= 2 ? Moo.accent : Moo.lineControl), lineWidth: 1 * ui)
        ctx.draw(label, at: CGPoint(x: p.x, y: p.y - 17 * ui), anchor: .center)
    }

    /// Anomalía: un remolino dorado y violeta con destellos en órbita. No se parece a ninguna estrella, flota ni punto de salto.
    private func drawAnomaly(_ ctx: GraphicsContext, at p: CGPoint, ui: CGFloat, time: Double, hovered: Bool) {
        let t = MooAnim.disabled() ? 0 : time, pulse = 0.5 + 0.5 * sin(t * 2.2), r = 15 * ui
        let gold = Color(hex: "#FFC94D"), violet = Color(hex: "#B06CFF")
        let glow = r * CGFloat(1.35 + 0.2 * pulse)
        ctx.fill(Path(ellipseIn: CGRect(x: p.x - glow, y: p.y - glow, width: 2 * glow, height: 2 * glow)),
                 with: .radialGradient(Gradient(colors: [gold.opacity(0.55), violet.opacity(0.32), violet.opacity(0)]), center: p, startRadius: 0, endRadius: glow))
        for arm in 0..<3 {
            var spiral = Path()
            for i in 0...22 {
                let k = Double(i) / 22, a = t * 1.1 + Double(arm) * 2 * .pi / 3 + k * 3.4, d = r * CGFloat(0.18 + 0.82 * k)
                let q = CGPoint(x: p.x + d * CGFloat(cos(a)), y: p.y + d * CGFloat(sin(a)) * CGFloat(GalaxyLayout.tilt))
                if i == 0 { spiral.move(to: q) } else { spiral.addLine(to: q) }
            }
            ctx.stroke(spiral, with: .color(violet), style: StrokeStyle(lineWidth: 2.6 * ui, lineCap: .round))
            ctx.stroke(spiral, with: .color(gold.opacity(0.9)), style: StrokeStyle(lineWidth: 1.1 * ui, lineCap: .round))
        }
        for i in 0..<3 {
            let a = -t * 1.7 + Double(i) * 2.2, d = r * 1.12, s = CGFloat(1.2 + 0.8 * sin(t * 4 + Double(i) * 2)) * ui
            let q = CGPoint(x: p.x + d * CGFloat(cos(a)), y: p.y + d * CGFloat(sin(a)) * CGFloat(GalaxyLayout.tilt))
            ctx.fill(Path(ellipseIn: CGRect(x: q.x - s, y: q.y - s, width: 2 * s, height: 2 * s)), with: .color(.white))
        }
        // Rombo del hallazgo en el centro
        let g = (hovered ? 7 : 6) * ui
        var gem = Path(); gem.addLines([CGPoint(x: p.x, y: p.y - g), CGPoint(x: p.x + g * 0.72, y: p.y), CGPoint(x: p.x, y: p.y + g), CGPoint(x: p.x - g * 0.72, y: p.y)]); gem.closeSubpath()
        ctx.stroke(gem, with: .color(Moo.space), lineWidth: 3 * ui)
        ctx.fill(gem, with: .linearGradient(Gradient(colors: [.white, gold]), startPoint: CGPoint(x: p.x, y: p.y - g), endPoint: CGPoint(x: p.x, y: p.y + g)))
    }

    /// Flota que entra o sale del alcance de los sensores: un aro que se cierra sobre ella al aparecer y se abre al perderse, con un
    /// destello blanco (FleetIconBlinkFXController y ShipIcon_Discover_FX).
    private func drawBlink(_ ctx: GraphicsContext, at p: CGPoint, k: Double, found: Bool, system: Bool, color: Color, alpha: CGFloat, ui: CGFloat) {
        var c = ctx
        c.opacity = alpha
        c.blendMode = .plusLighter
        let size = (system ? 42 : 20) * ui, e = CGFloat(1 - pow(1 - k, 2)), r = size * (found ? 1.7 - 1.1 * e : 0.6 + 0.9 * e)
        c.stroke(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .color(color.opacity(sin(.pi * min(1, k * 1.05)))), lineWidth: 1.6 * ui)
        let f = max(0, 1 - abs(k - 0.35) / 0.3)
        BattleStage.glow(at: p, radius: size * 0.9, color: .white, opacity: f * (found ? 0.8 : 0.45), &c)
    }

    /// Boca de un agujero de gusano al cruzarla: a la entrada el aro se cierra sobre la nave y estalla; a la salida se abre
    /// (Starmap_BlackHole_Enter, 1 s).
    private func drawMouth(_ ctx: GraphicsContext, at p: CGPoint, age: Double, exit: Bool, alpha: CGFloat, ui: CGFloat) {
        var c = ctx
        c.opacity = alpha
        c.blendMode = .plusLighter
        let violet = Color(hex: "#9A5CFF"), size = 46 * ui
        func ring(_ r: CGFloat, _ color: Color, _ o: Double, _ w: CGFloat) {
            guard o > 0.01, r > 0 else { return }
            let h = r * CGFloat(GalaxyLayout.tilt)
            c.stroke(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - h, width: 2 * r, height: 2 * h)), with: .color(color.opacity(o)), lineWidth: w * ui)
        }
        for i in 0..<3 {
            let lag = Double(i) * 0.12
            if exit {
                let k = (age - lag) / 0.75
                if k > 0, k < 1 { ring(size * CGFloat(0.15 + 1.2 * (1 - pow(1 - k, 2))), i == 1 ? .white : violet, 0.9 * (1 - k), 2.4) }
            } else {
                let k = (age + 0.6 - lag) / 0.6
                if k > 0, k < 1 { ring(size * CGFloat(1.3 * (1 - k * k)), i == 1 ? .white : violet, 0.9 * k, 2.4) }
            }
        }
        let flash = age < 0 ? max(0, 1 + age / 0.15) : max(0, 1 - age / 0.5)
        BattleStage.glow(at: p, radius: size * 1.2, color: violet, opacity: flash, &c)
        BattleStage.glow(at: p, radius: size * 0.55, color: .white, opacity: flash, &c)
    }

    /// Marca de una flota en la galaxia: triángulo de tres tamaños según su fuerza, hueco si no lleva armas, borde blanco si está
    /// elegida, punto ámbar si espera órdenes y la cantidad de naves a la derecha. En viaje apunta hacia donde va.
    private func drawMark(_ ctx: GraphicsContext, _ m: GalaxyLayout.FleetMarker, at p: CGPoint, strongest: Float, selected: Bool, ui: CGFloat, alpha: CGFloat, time: Double) {
        let ink = EmpireInk(m.fleet.ownerColorHex), color = Moo.race(m.fleet.ownerColorHex), armed = m.members.contains(where: \.hasMilitary)
        let power = strongest > 0 ? m.firepower / strongest : (m.firepower > 0 ? 1 : 0)
        let sz: CGFloat = (!armed || power < 0.025 ? 7 : power < 0.17 ? 10 : 13) * ui
        var c = ctx
        c.opacity = alpha
        if let th = FleetMotion.shared.thrust[m.fleet.id] { drawThrust(c, th, width: 0.62 * sz, color: brighten(color, 0.2), ui: ui, time: time) }
        c.translateBy(x: p.x, y: p.y)
        // FleetIconGalaxy: gira a 500°/s hacia su rumbo
        let target = m.heading.map { Double(atan2($0.x, $0.y)) } ?? 0
        let angle = FleetMotion.shared.facing(m.fleet.id * 2, toward: target, rate: 500 * .pi / 180, now: time)
        var shape = Path()
        shape.move(to: CGPoint(x: 0, y: -sz)); shape.addLine(to: CGPoint(x: 0.72 * sz, y: 0.7 * sz)); shape.addLine(to: CGPoint(x: -0.72 * sz, y: 0.7 * sz)); shape.closeSubpath()
        shape = shape.applying(CGAffineTransform(rotationAngle: angle))
        c.stroke(shape, with: .color(Moo.space), lineWidth: (selected ? 5 : 3.5) * ui)
        c.fill(shape, with: .color(!armed ? Moo.well : ink.outlined ? ink.fill : color))
        if selected { c.stroke(shape, with: .color(.white), lineWidth: 2 * ui) }
        else if !armed || ink.outlined { c.stroke(shape, with: .color(color), lineWidth: 1.4 * ui) }
        if m.members.contains(where: onGuard) { drawShield(c, at: CGPoint(x: 0, y: -sz - 9 * ui), height: 12 * ui, color: Moo.accent, ui: 0.7 * ui) }
        if m.members.contains(where: \.isIdle) {
            let at = CGPoint(x: 0.8 * sz, y: -0.8 * sz)
            // Baliza de una flota que espera órdenes: una onda que se abre
            if !MooAnim.disabled() {
                let k = CGFloat((time / 1.8 + Double(m.fleet.id % 7) / 7).truncatingRemainder(dividingBy: 1)), r = (3.5 + 9 * k) * ui
                c.stroke(Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r)), with: .color(Moo.warning.opacity(Double(0.8 * (1 - k)))), lineWidth: 1.5 * ui)
            }
            let dot = Path(ellipseIn: CGRect(x: at.x - 3.5 * ui, y: at.y - 3.5 * ui, width: 7 * ui, height: 7 * ui))
            c.stroke(dot, with: .color(Moo.space), lineWidth: 2 * ui)
            c.fill(dot, with: .color(Moo.warning))
        }
        // El emblema va a la derecha: a la izquierda está la estrella
        if m.shipCount > 1 { drawCount(c, m.shipCount, at: CGPoint(x: 0.72 * sz + 23 * ui, y: 2 * ui), color: color, ui: ui) }
        MapEmblem.draw(c, folder: m.fleet.ownerRaceAssetFolder, name: m.fleet.ownerName, hex: m.fleet.ownerColorHex,
                       at: CGPoint(x: 0.72 * sz + 12 * ui, y: 2 * ui), side: (camera.zoom > 26 * Float(ui) ? 16 : 13) * ui)
    }

    /// Cantidad de naves con contorno oscuro, para que se lea sobre cualquier fondo.
    private func drawCount(_ ctx: GraphicsContext, _ n: Int, at p: CGPoint, color: Color, ui: CGFloat) {
        let label = Text(verbatim: "\(n)").font(Moo.bodyExact(12 * ui, weight: .bold))
        let dark = ctx.resolve(label.foregroundStyle(Moo.space))
        for (dx, dy) in [(-1.0, -1.0), (1, -1), (-1, 1), (1, 1)] { ctx.draw(dark, at: CGPoint(x: p.x + dx * ui, y: p.y + dy * ui), anchor: .leading) }
        ctx.draw(label.foregroundStyle(color), at: p, anchor: .leading)
    }

    /// Vista de sistema: la nave principal (sustituto del modelo 3D) con la insignia de ShipsIcons encima.
    private func drawSystemIcon(_ ctx: GraphicsContext, marker m: GalaxyLayout.FleetMarker, snap: GalaxySnapshot, at p: CGPoint, color: Color, selected: Bool, ui: CGFloat, alpha: CGFloat, time: Double) {
        guard alpha > GalaxyLayout.fleetMinVisibleOpacity else { return }
        var c = ctx
        c.opacity = alpha
        let lead = m.members.flatMap(\.ships).max { $0.firepower + ($0.canColonize ? 0.5 : 0) < $1.firepower + ($1.canColonize ? 0.5 : 0) }
        let shipSide = FleetArt.shipSide(zEff: camera.zoom / Float(max(ui, 0.01)), ui: ui)
        if selected {
            let rr = shipSide * 0.40
            let ring = Path(ellipseIn: CGRect(x: p.x - rr, y: p.y - rr, width: rr * 2, height: rr * 2))
            c.stroke(ring, with: .color(brighten(color, 0.25).opacity(0.9)), style: StrokeStyle(lineWidth: 1.6 * ui, dash: [shipSide * 0.55, shipSide * 0.2]))
        }
        if let icon = lead.flatMap({ AssetCatalog.shared.image(relativePath: $0.icon) }) {
            // FleetIconLookAt: la nave mira hacia donde va (tramo de la ruta o primer nodo de su orden) y en reposo abajo a la
            // derecha; al llegar se acomoda de a poco (arrival). El ícono es una vista 3/4 que mira a restAngle: se gira la
            // diferencia y, si el rumbo apunta a la izquierda, se refleja para no dibujar la nave de cabeza
            let rest = FleetArt.restAngle
            // Prioridad de FleetIconOrbiter.UpdateRotation: ruta estimada bajo el mouse, ruta propia (heading), y si la flota
            // propia está seleccionada y orbita algo que no es una anomalía, el cursor (UnlockLookingTarget). Si no, reposo
            var heading = m.heading
            if let r = store.fleetRoutePreview, m.members.contains(where: { $0.id == r.fleetId }), r.nodes.count > 1 {
                let w = GalaxyLayout.routeNodePosition(r.nodes[1], snap: snap, zoom: camera.zoom, fitZoom: camera.fitZoom, detail: nil, viewport: camera.viewportSize)
                let d = SIMD2<Float>(w.x - m.pos.x, (w.y - m.pos.y) * GalaxyLayout.tilt)
                if simd_length(d) > 0.0001 { heading = d }
            } else if heading == nil, selected, m.fleet.isPlayerOwned, m.fleet.orbitingStarId != nil, m.fleet.orbitingKind != "anomaly",
                      let d = FleetMotion.shared.mouseLook(fleetId: m.fleet.id, from: m.pos,
                                                           mouseWorld: FleetMotion.shared.mouse.map { camera.screenToWorld($0) }),
                      simd_length(d) > 0.0001 {
                heading = SIMD2<Float>(d.x, d.y * GalaxyLayout.tilt)
            }
            // Space Factory en obra: mira la estructura y le dispara el rayo con que suelda (GalaxyMapObra.swift)
            let weld = m.members.first { $0.statusKey == "working" }?.orbitingNodeId.flatMap { ObraFX.shared.soldando[$0] }
            if heading == nil, let w = weld { heading = SIMD2<Float>(Float(w.centro.x - p.x), Float(p.y - w.centro.y)) }
            var target = heading.map { Double(atan2(-$0.y, $0.x)) } ?? rest
            if let w = FleetMotion.shared.arrival[m.fleet.id], heading != nil {
                target += remainder(rest - target, 2 * .pi) * Double(w)
            }
            let angle = FleetMotion.shared.facing(m.fleet.id * 2 + 1, toward: target, rate: 260 * .pi / 180, now: time)
            var ic = c
            let alive = !MooAnim.disabled(), beat = time + Double(m.fleet.id % 13) * 0.7   // cada flota a su ritmo
            let th = FleetMotion.shared.thrust[m.fleet.id], speed = CGFloat(th?.speed ?? 0), still = alive && th == nil
            // En marcha se mece hacia los lados de su rumbo; quieta, flota de arriba a abajo
            let sway = CGFloat(sin(beat * 5.2)) * 0.022 * shipSide * speed
            if let w = weld, w.fuerza > 0.02, th == nil { drawWeldBeam(c, from: p, to: w.punto, power: w.fuerza, ui: ui, time: time) }
            if let th { drawThrust(c, th, width: shipSide * 0.085, color: brighten(color, 0.25), ui: ui, time: time) }
            ic.translateBy(x: p.x - CGFloat(sin(angle)) * sway, y: p.y + CGFloat(cos(angle)) * sway + (still ? CGFloat(sin(beat * 1.1)) * 1.6 * ui : 0))
            if cos(angle) < 0 {
                ic.scaleBy(x: -1, y: 1)
                ic.rotate(by: .radians(.pi - rest - angle))
            } else {
                ic.rotate(by: .radians(angle - rest))
            }
            if th != nil {
                // Se estira hacia adelante al acelerar y se inclina en la curva, mientras gira hacia su rumbo
                let bank = min(1, abs(remainder(target - angle, 2 * .pi)) / 0.8)
                ic.rotate(by: .radians(rest))
                ic.scaleBy(x: 1 + 0.10 * speed, y: (1 - 0.06 * speed) * (1 - 0.3 * CGFloat(bank)) * (1 + 0.035 * CGFloat(sin(beat * 6.7)) * speed))
                ic.rotate(by: .radians(-rest))
            }
            let box = CGRect(x: -shipSide / 2, y: -shipSide / 2, width: shipSide, height: shipSide)
            if alive { drawEngine(ic, side: shipSide, beat: beat, speed: th?.speed, color: brighten(color, 0.3)) }
            ic.draw(Image(nsImage: icon), in: box)
            if still { drawIdleLights(ic, icon: icon, box: box, beat: beat, color: brighten(color, 0.35), ui: ui) }
        }
        let kind = m.fleet.inTransit ? "transit" : (m.fleet.statusKey == "guarding" ? "guard" : "fleet")
        // Junto a una colonia con su nombre a la vista, la insignia va bajo la nave: arriba la tapan el nombre y los anillos
        let below = ColonyWidgetFit.namesColony(at: m.fleet, snap: snap)
        let badgeY = p.y + (below ? 1 : -1) * (shipSide * 0.22 + 32 * ui)
        drawInsignia(c, anchor: CGPoint(x: p.x, y: badgeY + 32 * ui), kind: kind, rank: m.fleet.flagType, color: color, scale: 0.86 * ui, convoy: m.members.count > 1)
        MapEmblem.draw(c, folder: m.fleet.ownerRaceAssetFolder, name: m.fleet.ownerName, hex: m.fleet.ownerColorHex, at: CGPoint(x: p.x - 21 * ui, y: badgeY + 1 * ui), side: 19 * ui)
        if m.shipCount > 1 { drawCount(c, m.shipCount, at: CGPoint(x: p.x + 14 * ui, y: badgeY), color: Moo.race(m.fleet.ownerColorHex), ui: ui) }
    }

    /// Rayo de soldadura: un haz celeste con el centro blanco que tiembla y se corta cuando el soplete cambia de lugar.
    private func drawWeldBeam(_ ctx: GraphicsContext, from a: CGPoint, to b: CGPoint, power: Double, ui: CGFloat, time: Double) {
        var c = ctx
        c.blendMode = .plusLighter
        var ray = Path()
        ray.move(to: a); ray.addLine(to: b)
        let o = power * (0.8 + 0.2 * sin(time * 53))
        for (w, color, k) in [(5.0, Color(hex: "#1C50D0"), 0.35), (2.2, Color(hex: "#58A1FF"), 0.7), (0.8, .white, 0.9)] {
            c.stroke(ray, with: .color(color.opacity(o * k)), style: StrokeStyle(lineWidth: w * ui, lineCap: .round))
        }
    }

    /// Estela de una flota en movimiento, del color de su dueño, que se afina hacia atrás por donde pasó y parpadea como un motor;
    /// al partir, una onda se abre desde el lugar que deja.
    private func drawThrust(_ ctx: GraphicsContext, _ th: FleetMotion.Thrust, width: CGFloat, color: Color, ui: CGFloat, time: Double) {
        let k = CGFloat((th.age ?? 0) / 0.55)
        if k > 0, k < 1 {
            let o = camera.worldToScreen(th.origin), r = width * (1.2 + 2.8 * k)
            ctx.stroke(Path(ellipseIn: CGRect(x: o.x - r, y: o.y - r * 0.6, width: 2 * r, height: 1.2 * r)),
                       with: .color(color.opacity(0.7 * Double(1 - k))), lineWidth: 1.4 * ui * (1 - k) + 0.4)
        }
        let pts = th.trail.map { camera.worldToScreen($0) }
        guard th.speed > 0.03, pts.count > 1 else { return }
        let flicker = CGFloat(1 + 0.16 * sin(time * 37) + 0.10 * sin(time * 61))
        var run: [CGFloat] = [0]
        for (a, b) in zip(pts, pts.dropFirst()) { run.append(run[run.count - 1] + hypot(b.x - a.x, b.y - a.y)) }
        guard let whole = run.last, whole > 1 else { return }
        for (w, tint, length) in [(width * flicker, color, CGFloat(1)), (width * 0.42 * flicker, Color.white, 0.55)] {
            var left: [CGPoint] = [], right: [CGPoint] = []
            for i in pts.indices {
                let a = pts[max(0, i - 1)], b = pts[min(pts.count - 1, i + 1)], n = max(0.001, hypot(b.x - a.x, b.y - a.y))
                let half = w * max(0, 1 - run[i] / whole), q = CGPoint(x: pts[0].x + (pts[i].x - pts[0].x) * length, y: pts[0].y + (pts[i].y - pts[0].y) * length)
                left.append(CGPoint(x: q.x - (b.y - a.y) / n * half, y: q.y + (b.x - a.x) / n * half))
                right.append(CGPoint(x: q.x + (b.y - a.y) / n * half, y: q.y - (b.x - a.x) / n * half))
            }
            var shape = Path()
            shape.addLines(left + right.reversed()); shape.closeSubpath()
            ctx.fill(shape, with: .radialGradient(Gradient(colors: [tint.opacity(0.9), tint.opacity(0.55), tint.opacity(0)]), center: pts[0], startRadius: 0, endRadius: whole * length))
        }
    }

    /// Motores: un resplandor detrás de la popa. Al ralentí respira; en marcha crece con la velocidad y parpadea.
    /// La proa apunta a `restAngle`.
    private func drawEngine(_ ctx: GraphicsContext, side: CGFloat, beat: Double, speed: Double?, color: Color) {
        let a = FleetArt.restAngle, d = side * 0.34
        let r = side * CGFloat(speed.map { 0.13 + (0.07 + 0.02 * sin(beat * 41)) * $0 } ?? 0.13 + 0.03 * sin(beat * 2.3))
        let q = CGPoint(x: -d * CGFloat(cos(a)), y: -d * CGFloat(sin(a)))
        ctx.fill(Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)),
                 with: .radialGradient(Gradient(colors: [.white.opacity(0.75), color.opacity(0.5), color.opacity(0)]), center: q, startRadius: 0, endRadius: r))
    }

    /// Luces de posición que destellan en proa y costados, y un brillo que recorre el casco cada seis segundos.
    private func drawIdleLights(_ ctx: GraphicsContext, icon: NSImage, box: CGRect, beat: Double, color: Color, ui: CGFloat) {
        let a = FleetArt.restAngle, f = CGPoint(x: cos(a), y: sin(a)), side = box.width
        let k = beat.truncatingRemainder(dividingBy: 6) / 1.1
        if k < 1 {
            ctx.drawLayer { l in
                l.clipToLayer { $0.draw(Image(nsImage: icon), in: box) }
                let c = CGFloat(k * 1.2 - 0.6) * side, w = side * 0.13
                l.fill(Path(box), with: .linearGradient(Gradient(colors: [.white.opacity(0), .white.opacity(0.75), .white.opacity(0)]),
                                                         startPoint: CGPoint(x: f.x * (c - w), y: f.y * (c - w)), endPoint: CGPoint(x: f.x * (c + w), y: f.y * (c + w))))
            }
        }
        for (along, out, phase, tint) in [(0.24, 0.0, 0.0, Color.white), (-0.06, 0.09, 0.55, Color(hex: "#FF5A4A")), (-0.06, -0.09, 0.55, Color(hex: "#5CFF9A"))] {
            let on = pow(max(0, sin((beat / 1.7 + phase) * 2 * .pi)), 6)
            guard on > 0.02 else { continue }
            let q = CGPoint(x: (f.x * along - f.y * out) * side, y: (f.y * along + f.x * out) * side)
            for (r, o) in [(4.5 * ui, 0.35), (1.6 * ui, 1.0)] {
                ctx.fill(Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)), with: .color(tint.opacity(on * o)))
            }
        }
    }

    /// Insignia de ShipsIcons.swf (sprite 45): «transit» y «fleet» son un escudo de punta, «guard» un escudo curvo.
    /// Coordenadas del SWF: el origen es el punto ancla, el escudo queda encima (y de −50 a −19,6).
    private func drawInsignia(_ ctx: GraphicsContext, anchor a: CGPoint, kind: String, rank: String, color: Color, scale s: CGFloat, convoy: Bool) {
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: a.x + x * s, y: a.y + y * s) }
        let fill = Color(red: 0x1e / 255, green: 0x1e / 255, blue: 0x1e / 255)
        let stroke = brighten(color, 0.15)
        var shield = Path()
        if kind == "guard" {
            shield.move(to: pt(8.8, -28.8))
            shield.addQuadCurve(to: pt(0.05, -19.6), control: pt(4.6, -19.75))
            shield.addQuadCurve(to: pt(-8.7, -28.8), control: pt(-4.5, -19.75))
            shield.addQuadCurve(to: pt(-11.1, -37.5), control: pt(-10.6, -32.8))
            shield.addLine(to: pt(-11.3, -46.25))
            shield.addLine(to: pt(0.05, -50.25))
            shield.addLine(to: pt(11.4, -46.25))
            shield.addLine(to: pt(11.2, -37.5))
            shield.addQuadCurve(to: pt(8.8, -28.8), control: pt(10.7, -32.8))
            shield.closeSubpath()
        } else {
            if kind == "fleet" || convoy {
                // Segundo escudo detrás, corrido (+2, −2), como el cuadro «fleet»
                var back = Path()
                back.move(to: pt(2.0, -21.6)); back.addLine(to: pt(-7.35, -31.0)); back.addLine(to: pt(-7.35, -49.75))
                back.addLine(to: pt(11.4, -49.75)); back.addLine(to: pt(11.4, -31.0)); back.closeSubpath()
                ctx.fill(back, with: .color(fill.opacity(0.92)))
                ctx.stroke(back, with: .color(stroke.opacity(0.5)), lineWidth: max(0.8, s))
            }
            shield.move(to: pt(0.05, -19.6)); shield.addLine(to: pt(-9.3, -29.0)); shield.addLine(to: pt(-9.3, -47.75))
            shield.addLine(to: pt(9.45, -47.75)); shield.addLine(to: pt(9.45, -29.0)); shield.closeSubpath()
        }
        ctx.fill(shield, with: .color(fill.opacity(0.92)))
        ctx.stroke(shield, with: .color(stroke.opacity(0.75)), lineWidth: max(0.8, s))
        if let bmp = FleetArt.rankBitmap(rank) {
            var c = ctx
            c.addFilter(.colorMultiply(stroke))
            let sz = bmp.size
            let k: CGFloat = sz.width > 20 ? 0.5 : 1   // el martillo viene al doble de tamaño
            let w = sz.width * k * s, h = sz.height * k * s
            let center = pt(0.08, -37.5)
            c.draw(Image(nsImage: bmp), in: CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h))
        }
        if rank.lowercased() == "frigate" {
            // Estrella vectorial (forma 17) sobre el chevrón de las fragatas
            ctx.fill(starPath(center: pt(0.08, -44.2), r: 2.6 * s), with: .color(stroke))
        }
    }

    private func starPath(center c: CGPoint, r: CGFloat) -> Path {
        var p = Path()
        for i in 0..<10 {
            let rr = i % 2 == 0 ? r : r * 0.45
            let ang = Double(i) * .pi / 5 - .pi / 2
            let q = CGPoint(x: c.x + CGFloat(cos(ang)) * rr, y: c.y + CGFloat(sin(ang)) * rr)
            if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        p.closeSubpath()
        return p
    }

    /// Línea de ruta; con `time`, un punto recorre cada tramo en ~1,6 s (dotPrefab del PathDrawer).
    private func drawRoute(_ ctx: GraphicsContext, _ pts: [CGPoint], color: Color, width: CGFloat, time: Double?, ui: CGFloat, dashed: Bool = false) {
        guard pts.count >= 2 else { return }
        var path = Path()
        path.addLines(pts)
        ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: dashed ? .butt : .round, lineJoin: .round, dash: dashed ? [8 * ui, 5 * ui] : []))
        guard let time else { return }
        let phase = CGFloat(time.truncatingRemainder(dividingBy: 1.6) / 1.6)
        for (a, b) in zip(pts, pts.dropFirst()) {
            let q = CGPoint(x: a.x + (b.x - a.x) * phase, y: a.y + (b.y - a.y) * phase), r = 2 * ui
            ctx.fill(Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r, width: r * 2, height: r * 2)), with: .color(.white))
        }
    }

    private func brighten(_ c: Color, _ k: CGFloat) -> Color {
        let ns = NSColor(c).usingColorSpace(.sRGB) ?? .white
        return Color(red: min(1, ns.redComponent + k), green: min(1, ns.greenComponent + k), blue: min(1, ns.blueComponent + k))
    }
}
