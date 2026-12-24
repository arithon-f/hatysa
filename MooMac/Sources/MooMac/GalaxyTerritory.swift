import SwiftUI
import simd

// MARK: - Territorio y nombres del mapa lejano
// El territorio solo se ve con el mapa alejado: completo hasta `GalaxyCamera.orderZoom` y apagado un paso de rueda más cerca.

/// Territorio en unidades de galaxia: una mancha continua de bordes redondeados alrededor de las estrellas de cada imperio y de
/// las rutas que las unen. Otro imperio la empuja hasta la mitad del camino; una estrella libre solo le abre un hueco chico.
@MainActor
final class GalaxyTerritory: ObservableObject {
    static let shared = GalaxyTerritory()
    nonisolated static let radius: Float = 3.7
    /// Lo que tarda una frontera en llegar a su nuevo lugar.
    static let morphTime: TimeInterval = 1.8

    struct Region: Sendable { let hex: String; let area: Path }
    /// Cuadros de la frontera en movimiento y cuándo empezó.
    private struct Morph { let frames: [[Region]]; let start: TimeInterval }

    private var regions: [Region] = []
    private var stars: [StarSummary] = []
    private var key = 0
    private var session = -1
    private var serial = 0
    private var morph: Morph?
    @Published private(set) var moving = false

    /// Color del dueño que el jugador conoce (el servidor deja en blanco a quien aún no encuentra).
    nonisolated static func ownerHex(_ s: StarSummary) -> String? {
        s.labelColorHex != "#FFFFFF" ? s.labelColorHex : nil
    }

    /// Lo que se dibuja ahora: el cuadro de la frontera que se mueve o el territorio quieto.
    func shown(at now: TimeInterval) -> [Region] {
        guard let m = morph else { return regions }
        if let d = MapFX.demo { return m.frames[Int(d * Double(m.frames.count - 1))] }
        return m.frames[min(m.frames.count - 1, max(0, Int((now - m.start) / Self.morphTime * Double(m.frames.count))))]
    }

    /// `settled`: el mapa está a la vista y sin pantallas del turno; recién ahí se mueven las fronteras.
    func sync(_ new: [StarSummary], lanes: [StarlaneEdge], session s: Int, settled: Bool) {
        var h = Hasher()
        for s in new { h.combine(s.x); h.combine(s.y); h.combine(Self.ownerHex(s)) }
        h.combine(lanes.count)
        let k = h.finalize(), same = s == session && stars.count == new.count
        guard k != key || !same, settled || !same else { return }
        var old = stars.map(Self.ownerHex)
        key = k; session = s; stars = new; serial += 1
        if MapFX.demo != nil {   // capturas: una de cada tres estrellas con dueño era de otro o de nadie
            let hexes = Set(new.compactMap(Self.ownerHex)).sorted()
            old = new.enumerated().map { i, x in i % 3 == 0 && Self.ownerHex(x) != nil ? (i % 2 == 0 ? nil : hexes.first { $0 != Self.ownerHex(x) }) : Self.ownerHex(x) }
        }
        let map = Self.Board(new, lanes)
        guard same || MapFX.demo != nil, !MooAnim.disabled() else {
            morph = nil
            regions = map.regions(from: map.owner, to: map.owner, 1)
            if moving { DispatchQueue.main.async { self.moving = false } }
            return
        }
        let mine = serial, from = old
        if let m = morph { regions = m.frames.last!; morph = nil }   // otra frontera a medio camino: termina de una vez
        Task {
            let t0 = ProcessInfo.processInfo.systemUptime
            let frames = await Task.detached(priority: .userInitiated) { map.frames(from: from) }.value
            fputs("[mapa] fronteras: \(frames.count) cuadros en \(Int((ProcessInfo.processInfo.systemUptime - t0) * 1000)) ms\n", stderr)
            guard mine == serial else { return }
            morph = Morph(frames: frames, start: ProcessInfo.processInfo.systemUptime)
            regions = frames.last!
            moving = true
            guard MapFX.demo == nil else { return }
            try? await Task.sleep(for: .seconds(Self.morphTime + 0.1))
            guard mine == serial else { return }
            morph = nil
            moving = false
        }
    }

    /// Estrellas, dueños y rutas, para calcular el territorio fuera del hilo principal.
    private struct Board: Sendable {
        let pos: [SIMD2<Float>], owner: [String?], lanes: [(Int, Int)], tilt: Float

        @MainActor init(_ stars: [StarSummary], _ edges: [StarlaneEdge]) {
            tilt = GalaxyLayout.tilt
            let index = Dictionary(uniqueKeysWithValues: stars.indices.map { (stars[$0].id, $0) }), k = tilt
            // Distancias como se ven en pantalla, no en el plano inclinado
            pos = stars.map { SIMD2($0.x, $0.y * k) }
            owner = stars.map(GalaxyTerritory.ownerHex)
            lanes = edges.compactMap { l in
                guard !l.isWormhole, let a = index[l.fromStarId], let b = index[l.toStarId] else { return nil }
                return (a, b)
            }
        }

        /// De unos dueños a otros (w: 0…1): la estrella que cambia se aleja del imperio que la pierde y se acerca al que la gana.
        func regions(from: [String?], to: [String?], _ w: Float, only: Set<String>? = nil) -> [Region] {
            let gone = GalaxyTerritory.radius
            func extra(_ i: Int, _ test: (String?) -> Bool) -> Float? {
                switch (test(from[i]), test(to[i])) {
                case (true, true): 0
                case (true, false): w * gone
                case (false, true): (1 - w) * gone
                default: nil
                }
            }
            func pick(_ test: (String?) -> Bool) -> [(SIMD2<Float>, Float)] {
                pos.indices.compactMap { i in extra(i, test).flatMap { $0 < gone ? (pos[i], $0) : nil } }
            }
            return Set((from + to).compactMap { $0 }).filter { only?.contains($0) ?? true }.sorted().compactMap { hex in
                let own = pick { $0 == hex }
                guard !own.isEmpty else { return nil }
                let links = lanes.compactMap { a, b -> (SIMD2<Float>, SIMD2<Float>, Float)? in
                    guard let x = extra(a, { $0 == hex }), let y = extra(b, { $0 == hex }), max(x, y) < gone else { return nil }
                    return (pos[a], pos[b], max(x, y))
                }
                let area = GalaxyTerritory.outline(own: own, links: links, rivals: pick { $0 != nil && $0 != hex }, free: pick { $0 == nil }, tilt: tilt)
                return area.isEmpty ? nil : Region(hex: hex, area: area)
            }
        }

        func frames(from old: [String?]) -> [[Region]] {
            // Solo se recalculan los imperios cerca de una estrella que cambió
            let moved = owner.indices.filter { owner[$0] != old[$0] }
            let near = Set(owner.indices.flatMap { i in moved.contains { simd_length(pos[$0] - pos[i]) < 2 * GalaxyTerritory.radius + 1 } ? [owner[i], old[i]] : [] }.compactMap { $0 })
            let still = regions(from: owner, to: owner, 1, only: Set(owner.compactMap { $0 }).subtracting(near))
            let n = 54
            var out = [[Region]](repeating: [], count: n)
            out.withUnsafeMutableBufferPointer { buf in
                nonisolated(unsafe) let buf = buf
                DispatchQueue.concurrentPerform(iterations: n) { i in
                    let x = Float(i + 1) / Float(n)
                    buf[i] = (still + regions(from: old, to: owner, x * x * (3 - 2 * x), only: near)).sorted { $0.hex < $1.hex }
                }
            }
            return out
        }
    }

    /// Curva de nivel (cuadrados marchantes) del campo «lejos del borde», suavizada con curvas.
    nonisolated private static func outline(own: [(SIMD2<Float>, Float)], links: [(SIMD2<Float>, SIMD2<Float>, Float)], rivals: [(SIMD2<Float>, Float)], free: [(SIMD2<Float>, Float)], tilt: Float) -> Path {
        let step: Float = 0.3, pad = radius + 1.2
        let lo = own.reduce(own[0].0) { simd_min($0, $1.0) } - pad, hi = own.reduce(own[0].0) { simd_max($0, $1.0) } + pad
        let w = Int((hi.x - lo.x) / step) + 2, n = Int((hi.y - lo.y) / step) + 2
        // Mínimo suave: dos estrellas vecinas se funden en vez de cortarse en ángulo
        func soft(_ sum: Float, _ k: Float) -> Float { sum > 0 ? -log(sum) / k : 1e3 }
        var field = [Float](repeating: 0, count: w * n)
        for j in 0..<n {
            for i in 0..<w {
                let p = lo + SIMD2(Float(i), Float(j)) * step
                var mine: Float = 0, other: Float = 0
                for (s, far) in own { mine += exp(-2 * (simd_length(s - p) + far)) }
                for (a, b, far) in links {
                    let d = b - a, t = min(1, max(0, simd_dot(p - a, d) / max(simd_dot(d, d), 1e-6)))
                    mine += exp(-2 * (simd_length(a + d * t - p) + 2.2 + far))
                }
                for (s, far) in rivals { other += exp(-2 * (simd_length(s - p) + far)) }
                for (s, far) in free { other += exp(-2 * (simd_length(s - p) + 1.9 + far)) }
                let m = soft(mine, 2), a = radius - m, b = (soft(other, 2) - m) / 2 - 0.08
                field[j * w + i] = -log(exp(-3 * max(a, -20)) + exp(-3 * min(20, max(b, -20)))) / 3
            }
        }
        // Cada celda une los cortes de sus lados; un lado se identifica por su punto inicial y si es vertical
        var next: [Int: Int] = [:], at: [Int: SIMD2<Float>] = [:]
        func cut(_ i: Int, _ j: Int, _ vertical: Bool) -> Int {
            let id = (j * w + i) * 2 + (vertical ? 1 : 0)
            if at[id] == nil {
                let a = field[j * w + i], b = field[(vertical ? j + 1 : j) * w + (vertical ? i : i + 1)], t = a / (a - b)
                at[id] = lo + (SIMD2(Float(i), Float(j)) + (vertical ? SIMD2(0, t) : SIMD2(t, 0))) * step
            }
            return id
        }
        for j in 0..<(n - 1) {
            for i in 0..<(w - 1) {
                let c = [field[j * w + i], field[j * w + i + 1], field[(j + 1) * w + i + 1], field[(j + 1) * w + i]].map { $0 > 0 }
                let side = { (e: Int) in e == 0 ? cut(i, j, false) : e == 1 ? cut(i + 1, j, true) : e == 2 ? cut(i, j + 1, false) : cut(i, j, true) }
                // Recorriendo el cuadrado, cada salida de la zona se une con la entrada anterior: el interior queda siempre al mismo lado
                let enter = (0..<4).filter { !c[$0] && c[($0 + 1) % 4] }, leave = (0..<4).filter { c[$0] && !c[($0 + 1) % 4] }
                for e in enter {
                    let l = (1...3).lazy.map { (e + $0) % 4 }.first { leave.contains($0) }!
                    next[side(l)] = side(e)
                }
            }
        }
        var path = Path()
        while let start = next.keys.min() {
            var loop: [SIMD2<Float>] = [], id = start
            while let to = next.removeValue(forKey: id) { loop.append(at[id]!); id = to }
            guard loop.count > 5 else { continue }
            for _ in 0..<3 { loop = loop.indices.map { (loop[($0 + loop.count - 1) % loop.count] + loop[$0] * 2 + loop[($0 + 1) % loop.count]) / 4 } }
            let pts = loop.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y / tilt)) }
            func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
            path.move(to: mid(pts.last!, pts[0]))
            for i in pts.indices { path.addQuadCurve(to: mid(pts[i], pts[(i + 1) % pts.count]), control: pts[i]) }
            path.closeSubpath()
        }
        return path
    }
}

struct GalaxyTerritoryOverlay: View {
    @ObservedObject var store: GameStore
    @ObservedObject var camera: GalaxyCamera
    @ObservedObject private var land = GalaxyTerritory.shared

    var body: some View {
        GeometryReader { geo in
            let zEff = GalaxyLayout.zEff(zoom: camera.zoom, viewport: geo.size)
            let fade = 1 - Double(GalaxyLayout.smoothstep(GalaxyCamera.orderZoom + 2, 66, zEff))
            if let snap = store.snapshot, store.screen == .galaxy, !store.mapaTapado, fade > 0.01 {
                let _ = land.sync(snap.stars, lanes: snap.starlanes, session: store.sessionGeneration, settled: store.postTurnQueue.isEmpty)
                let o = camera.worldToScreen(.zero), z = CGFloat(camera.zoom), ui = GalaxyLayout.uiScale(for: geo.size)
                let t = CGAffineTransform(a: z, b: 0, c: 0, d: -z * CGFloat(GalaxyLayout.tilt), tx: o.x, ty: o.y)
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !land.moving)) { tl in
                    let regions = tl.date > .distantPast ? land.shown(at: ProcessInfo.processInfo.systemUptime) : []   // leer la fecha hace que se dibuje cada cuadro
                    Canvas { ctx, _ in
                    for r in regions {
                        let area = r.area.applying(t), ink = EmpireInk(r.hex)
                        ctx.fill(area, with: .color(ink.fill.opacity(ink.outlined ? 0.42 : 0.13)), style: FillStyle(eoFill: true))
                        // Recortado a su lado: en una frontera se ven los dos colores, uno junto al otro
                        ctx.drawLayer { g in
                            g.clip(to: area, style: FillStyle(eoFill: true))
                            for w in stride(from: 28.0, through: 7, by: -3) { g.stroke(area, with: .color(ink.edge.opacity(0.035)), lineWidth: w * ui) }
                            g.stroke(area, with: .color(ink.edge.opacity(0.85)), lineWidth: 3.6 * ui)
                        }
                    }
                } }
                .opacity(fade)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Nombres bajo cada estrella: los que no caben se esconden y vuelven al acercarse o al pasar el mouse.
struct GalaxyStarNames: View {
    let stars: [StarSummary]
    @ObservedObject var camera: GalaxyCamera
    @ObservedObject private var news = NewsState.shared
    let capitalId: Int?
    let selectedId: Int?
    let zEff: Float
    let ui: CGFloat

    private struct Name { let star: StarSummary; let x: CGFloat; let y: CGFloat; let w: CGFloat; let rank: Int }
    @MainActor private static var widths: [String: CGFloat] = [:]   // ancho por punto de tamaño

    var body: some View {
        let near = CGFloat(GalaxyLayout.smoothstep(26, 38, zEff))
        let size = (12 + 2 * near) * ui
        Canvas { ctx, view in
            let at = Dictionary(uniqueKeysWithValues: stars.map { ($0.id, camera.worldToScreen(SIMD2($0.x, $0.y))) })
            let names = stars.filter { $0.nameVisible ?? $0.explored }.map { s -> Name in
                let p = at[s.id]!
                let forced = s.id == camera.hoveredStarId || s.id == news.ringStarId || s.id == selectedId
                let rank = forced ? -1 : s.id == capitalId ? 0 : s.hasPlayerColony ? 1 : GalaxyTerritory.ownerHex(s) != nil ? 2 : 3
                return Name(star: s, x: p.x, y: p.y + (18 + 2 * near) * ui, w: width(s.name, ctx) * size, rank: rank)
            }.sorted { ($0.rank, $0.star.id) < ($1.rank, $1.star.id) }

            // Se decide con todas las estrellas, no solo las visibles: al arrastrar el mapa nada aparece ni desaparece
            var put: [Name] = []
            for n in names {
                let hit = put.contains { abs($0.x - n.x) < ($0.w + n.w) / 2 + 4 * ui && abs($0.y - n.y) < size + 4 * ui }
                    || n.rank >= 0 && at.contains { id, p in
                        id != n.star.id && abs(p.x - n.x) < n.w / 2 + 3 * ui && abs(p.y - n.y) < 9 * ui
                    }
                if !hit { put.append(n) }
            }

            var g = ctx
            g.addFilter(.shadow(color: .black, radius: 1.5 * ui))
            g.addFilter(.shadow(color: .black, radius: 1.5 * ui))
            g.drawLayer { l in
                let area = CGRect(origin: .zero, size: view).insetBy(dx: -90, dy: -30)
                for n in put where area.contains(CGPoint(x: n.x, y: n.y)) {
                    // Fuera de los sensores, atenuado
                    let tint = Moo.race(n.star.labelColorHex ?? "#FFFFFF")
                    let label = Text(n.star.name.uppercased()).font(Moo.titleExact(size)).tracking(tint == EmpireInk.gildedText ? 1.1 * ui : 0)
                    // Contorno, para que se lea también sobre la nebulosa
                    let dark = l.resolve(label.foregroundStyle(Moo.space))
                    l.opacity = 0.85
                    for (dx, dy) in [(-1.0, -1.0), (1, -1), (-1, 1), (1, 1)] { l.draw(dark, at: CGPoint(x: n.x + dx * ui, y: n.y + dy * ui)) }
                    l.opacity = n.star.sensorVisible == false && n.rank >= 0 ? 0.8 : 1
                    l.draw(label.foregroundStyle(tint), at: CGPoint(x: n.x, y: n.y))
                }
                guard near > 0.01 else { return }
                l.opacity = near
                for s in stars {
                    guard let dots = s.planetDots, let p = at[s.id], area.contains(p) else { continue }
                    for (i, hex) in dots.enumerated() {
                        let x = p.x + (CGFloat(i) - CGFloat(dots.count - 1) / 2) * 10 * ui, r = 3 * ui
                        let y = p.y + 32 * ui, built = s.planetStructures.flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? ""
                        if hex.isEmpty, !built.isEmpty {
                            // Sin colonia, pero con una estructura espacial: rombo del color de su dueño
                            let d = 4.2 * ui, ink = EmpireInk(built)
                            var gem = Path(); gem.addLines([CGPoint(x: x, y: y - d), CGPoint(x: x + d, y: y), CGPoint(x: x, y: y + d), CGPoint(x: x - d, y: y)]); gem.closeSubpath()
                            l.fill(gem, with: .color(ink.fill))
                            l.stroke(gem, with: .color(ink.outlined ? ink.edge : .white.opacity(0.75)), lineWidth: 1.1 * ui)
                            continue
                        }
                        let dot = Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), ink = EmpireInk(hex)
                        l.fill(dot, with: .color(hex.isEmpty ? Moo.textOff : ink.fill))
                        if !hex.isEmpty, ink.outlined { l.stroke(dot, with: .color(ink.edge), lineWidth: 1.3 * ui) }
                    }
                }
            }
            if let id = news.ringStarId, let p = at[id] {
                let r = 15 * ui
                ctx.stroke(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .color(Moo.accent), lineWidth: 2 * ui)
            }
        }
        .allowsHitTesting(false)
    }

    private func width(_ name: String, _ ctx: GraphicsContext) -> CGFloat {
        if let w = Self.widths[name] { return w }
        let w = ctx.resolve(Text(name.uppercased()).font(Moo.titleExact(20))).measure(in: CGSize(width: 900, height: 90)).width / 20
        Self.widths[name] = w
        return w
    }
}
