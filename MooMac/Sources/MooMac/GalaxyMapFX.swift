import SwiftUI
import simd

// MARK: - Destellos del mapa: una estrella recién explorada (RevealFXController), una colonia fundada o tomada, un planeta que
// cambia de bioma y una estructura
// o colonia destruida (WarpGateVisual.destructionEffect), y las naves perdidas en un combate. Esperan a que el mapa quede a la vista.

@MainActor
final class MapFX: ObservableObject {
    static let shared = MapFX()
    enum Kind { case explored, founded, destroyed, shipsLost, reshaped }
    struct Flash: Identifiable { let id: Int; let kind: Kind; let nodeId: Int; let starId: Int; let color: Color }

    @Published private(set) var playing: [Flash] = []
    private(set) var start: TimeInterval = 0
    static let duration: TimeInterval = 1.7
    /// MOO_DEMO_MAPA=0…1: destellos y fronteras detenidos en ese punto (capturas); MOO_DEMO_OBRA_FILE, en el del archivo.
    private static let fixed = ProcessInfo.processInfo.environment["MOO_DEMO_MAPA"].flatMap(Double.init)
    static var demo: Double? { fixed ?? ObraFX.demo.map(Double.init) }

    @Published private var waiting: [Flash] = []
    /// Sonidos que esperan lo mismo que los destellos.
    @Published private var sounds: Set<String> = []
    private var session = -1
    private var serial = 0

    private func add(_ kind: Kind, node: Int, star: Int, _ color: Color) {
        if waiting.contains(where: { $0.kind == kind && $0.nodeId == node }) { return }
        serial += 1
        waiting.append(Flash(id: serial, kind: kind, nodeId: node, starId: star, color: color))
    }

    func snapshotChanged(old: GalaxySnapshot?, new: GalaxySnapshot?, session s: Int) {
        ObraFX.shared.snapshotChanged(old: old, new: new, session: s)
        guard let new else { return }
        guard let old, s == session else {
            session = s
            waiting = []; playing = []; sounds = []
            if Self.demo != nil { demoFlashes(new) }
            return
        }
        guard old.stars.count == new.stars.count else { return }
        let known = Set(old.stars.lazy.filter(\.explored).map(\.id))
        let found = new.stars.filter { $0.explored && !known.contains($0.id) }
        // Muchas de una vez no es una exploración: se compró un mapa o se reveló la galaxia
        if found.count <= 6 { for x in found { add(.explored, node: x.id, star: x.id, Moo.text) } }
        // StageGalaxyView.OnNodeExplored: uno por tanda, y la estrella manda sobre sus planetas
        let planets = Dictionary((old.map?.planets ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if !found.isEmpty { sounds.insert("STAR_DISCOVERY") }
        else if new.map?.planets.contains(where: { $0.explored && planets[$0.id]?.explored == false }) == true { sounds.insert("PLANET_DISCOVERY") }
        for p in new.map?.planets ?? [] {
            let before = planets[p.id]?.colony
            // UUIStateGalaxy.PlayPlanetChangeOwnerSFX: la colonia sigue y cambió de dueño (invasión, trato, anexión, revuelta).
            // Una ajena que cambia entre ajenos no suena: aquí el mapa puede estar alejado y no se sabría qué pasó
            if let now = p.colony, let before, now.isOwn != before.isOwn { sounds.insert("SFX_PLANET_CHANGE_OWNER") }
            if p.colony?.isOwn == true, before?.isOwn != true { add(.founded, node: p.id, star: p.starId, EmpireInk(p.colony!.ownerColorHex).edge) }
            // Un mundo que cambia de bioma (terraformación) o, al revés, un planeta destruido, que queda en asteroides (fleeticon_planet_destroyed)
            if p.explored, let was = planets[p.id], was.explored, was.biomeKey != p.biomeKey {
                if p.isAsteroid { add(.destroyed, node: p.id, star: p.starId, Moo.warning) }
                // Dentro del turno el bioma solo cambia porque se supo más del planeta (pantano → pantano oscuro)
                else if new.turn != old.turn { add(.reshaped, node: p.id, star: p.starId, Moo.positive) }
            }
        }
    }

    func battles(_ list: [MpBattleDto]) {
        for b in list where b.colony?.colonyDestroyed == true {
            add(.destroyed, node: b.nodeId, star: b.starId ?? b.nodeId, Moo.warning)
            sounds.insert("FLEET_DESTROYED")   // SettlementIcon.SpawnExplotion
        }
        // Naves destruidas (fleetiicon_explosion): una explosión donde fue el combate
        for b in list where b.attacker.shipsLost + b.defender.shipsLost > 0 && b.colony?.colonyDestroyed != true {
            add(.shipsLost, node: b.nodeId, star: b.starId ?? b.nodeId, Moo.warning)
            sounds.insert("FLEET_DESTROYED")   // FleetIconStarSystem2
        }
    }

    /// El mapa quedó a la vista: empiezan los que esperaban.
    func play() {
        guard anyWaiting else { return }
        sounds.sorted().forEach { AudioManager.shared.play($0) }
        let batch = waiting, last = serial
        waiting = []; sounds = []
        guard !batch.isEmpty else { return }
        guard !MooAnim.disabled() else { return }
        start = ProcessInfo.processInfo.systemUptime
        playing = batch
        fputs("[mapa] destellos: \(batch.map { "\($0.kind) \($0.nodeId)" })\n", stderr)
        guard Self.demo == nil else { return }
        Task {
            try? await Task.sleep(for: .seconds(Self.duration))
            if last == serial || waiting.isEmpty, playing.last?.id == batch.last?.id { playing = [] }
        }
    }

    var anyWaiting: Bool { !waiting.isEmpty || !sounds.isEmpty }

    private func demoFlashes(_ s: GalaxySnapshot) {
        let mine = (s.map?.planets ?? []).filter { $0.colony?.isOwn == true }
        for (i, p) in mine.prefix(8).enumerated() {
            add([.explored, .founded, .destroyed, .shipsLost, .reshaped][i % 5], node: i % 5 == 0 ? p.starId : p.id, star: p.starId,
                [Moo.warning, EmpireInk(p.colony!.ownerColorHex).edge, Moo.warning, Moo.warning, Moo.positive][i % 5])
        }
    }
}

struct GalaxyMapFXOverlay: View {
    @ObservedObject var store: GameStore
    @ObservedObject var camera: GalaxyCamera
    @ObservedObject private var fx = MapFX.shared

    private var visible: Bool { store.screen == .galaxy && store.postTurnQueue.isEmpty && !store.mapaOculto && store.colonizacion == nil }

    var body: some View {
        GeometryReader { geo in
            if let snap = store.snapshot, visible, !fx.playing.isEmpty {
                let ui = GalaxyLayout.uiScale(for: geo.size), mid = GalaxyLayout.midBlend(zEff: GalaxyLayout.zEff(zoom: camera.zoom, viewport: geo.size))
                TimelineView(.animation(minimumInterval: 1 / 60)) { tl in
                    let _ = tl.date   // sin leerla, SwiftUI no vuelve a dibujar el lienzo
                    let now = ProcessInfo.processInfo.systemUptime
                    Canvas { ctx, _ in
                        let t = MapFX.demo.map { $0 * MapFX.duration } ?? now - fx.start
                        for f in fx.playing {
                            guard let at = place(f, snap, mid) else { continue }
                            draw(f, at: camera.worldToScreen(at), t: t, ui: ui, near: CGFloat(mid), ctx)
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
        // Un momento quieto antes de empezar: al fundar una colonia se abre su pantalla de inmediato
        .task(id: visible && fx.anyWaiting) {
            guard visible, fx.anyWaiting else { return }
            try? await Task.sleep(for: .milliseconds(450))
            if !Task.isCancelled { fx.play() }
        }
    }

    private func place(_ f: MapFX.Flash, _ snap: GalaxySnapshot, _ mid: Float) -> SIMD2<Float>? {
        guard let star = snap.stars.first(where: { $0.id == f.starId }) else { return nil }
        let center = SIMD2(star.x, star.y)
        if let p = snap.map?.planets.first(where: { $0.id == f.nodeId }) { return center + (GalaxyLayout.planetPosition(p, star: star) - center) * mid }
        if let w = snap.map?.systems.first(where: { $0.starId == f.starId })?.warpgates.first(where: { $0.id == f.nodeId }) {
            return center + (GalaxyLayout.warpgatePosition(w, star: star) - center) * mid
        }
        return center
    }

    /// `near`: 0 con el mapa alejado, 1 con el sistema a la vista.
    private func draw(_ f: MapFX.Flash, at c: CGPoint, t: TimeInterval, ui: CGFloat, near: CGFloat, _ base: GraphicsContext) {
        var ctx = base, light = base
        light.blendMode = .plusLighter
        let k = min(1, max(0, t / MapFX.duration)), grow = CGFloat(1 - pow(1 - k, 3)), size = (26 + 20 * near) * ui
        func ring(_ r: CGFloat, _ color: Color, _ o: Double, _ w: CGFloat) {
            light.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(color.opacity(max(0, o))), lineWidth: w * ui)
        }
        switch f.kind {
        case .explored:
            BattleStage.glow(at: c, radius: size * 1.5 * (0.4 + grow), color: Moo.research, opacity: 0.9 * (1 - k), &light)
            ring(size * (0.3 + 1.5 * grow), f.color, 0.9 * (1 - k), 2)
            // Rayos finos que se abren con el anillo
            for i in 0..<8 {
                let a = Double(i) * .pi / 4 + 0.2, r0 = size * (0.35 + 1.1 * grow), r1 = r0 + size * 0.55 * CGFloat(1 - k)
                var ray = Path()
                ray.move(to: CGPoint(x: c.x + r0 * cos(a), y: c.y + r0 * sin(a))); ray.addLine(to: CGPoint(x: c.x + r1 * cos(a), y: c.y + r1 * sin(a)))
                light.stroke(ray, with: .color(f.color.opacity(0.7 * (1 - k))), style: StrokeStyle(lineWidth: 1.6 * ui, lineCap: .round))
            }
        case .founded:
            BattleStage.glow(at: c, radius: size * 1.3, color: f.color, opacity: 0.85 * sin(.pi * min(1, k * 1.4)), &light)
            for i in 0..<2 {
                let q = min(1, max(0, (t - Double(i) * 0.28) / (MapFX.duration - 0.3)))
                if q > 0 { ring(size * CGFloat(0.35 + 1.25 * (1 - pow(1 - q, 3))), f.color, 0.95 * (1 - q), 2.4) }
            }
        case .reshaped:
            // Una luz recorre el planeta de lado a lado y deja una onda
            BattleStage.glow(at: c, radius: size * 1.6, color: f.color, opacity: 0.9 * sin(.pi * min(1, k * 1.3)), &light)
            let x = size * CGFloat(k * 2.4 - 1.2), h = max(0, size * size - x * x).squareRoot()
            if h > 0 {
                var arc = Path()
                arc.move(to: CGPoint(x: c.x + x, y: c.y - h)); arc.addQuadCurve(to: CGPoint(x: c.x + x, y: c.y + h), control: CGPoint(x: c.x + x * 1.7, y: c.y))
                light.stroke(arc, with: .color(.white.opacity(0.8 * sin(.pi * min(1, k * 1.1)))), style: StrokeStyle(lineWidth: 2.4 * ui, lineCap: .round))
            }
            ring(size * (0.5 + 1.1 * grow), f.color, 0.9 * (1 - k), 2.2)
        case .shipsLost:
            for i in 0..<3 {
                let d = t - Double(i) * 0.2, a = Double(i) * 2.399963 + Double(f.id), far = size * 0.3
                if d > 0 { BattleStage.burst(at: CGPoint(x: c.x + far * cos(a), y: c.y + far * sin(a)), size: size * (i == 1 ? 0.42 : 0.28), seed: f.id * 5 + i, after: d, &ctx, &light) }
            }
            ring(size * (0.2 + 0.9 * grow), Moo.warning, 0.6 * (1 - k * 1.5), 1.6)
        case .destroyed:
            for i in 0..<4 {
                let d = t - Double(i) * 0.12, a = Double(i) * 2.399963 + Double(f.id), far = i == 0 ? 0 : size * 0.38
                if d > 0 { BattleStage.burst(at: CGPoint(x: c.x + far * cos(a), y: c.y + far * sin(a)), size: size * (i == 0 ? 0.7 : 0.42), seed: f.id * 5 + i, after: d, &ctx, &light) }
            }
            ring(size * (0.3 + 1.6 * grow), Moo.warning, 0.7 * (1 - k * 1.3), 2)
        }
    }
}
