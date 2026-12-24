import Foundation
import simd

// MARK: - Posición de los íconos de flota y animación de su movimiento
// Sigue a GalaxyFleetsManager / FleetIconGalaxy / StarSystemFleetsManager del juego:
// - Cada imperio tiene un lugar fijo alrededor del objeto que orbita (GetOrbitingPosition): el ángulo es
//   orbitArcStart + (orbitArcEnd − orbitArcStart) / cantidad · índice, con (100°, 440°) en la galaxia y (96°, 456°) en el sistema.
//   En la galaxia el índice sale de todos los imperios con flotas; en el sistema, solo de los que orbitan ese objeto.
// - Al terminar el turno todas las flotas recorren su ruta (FleetIconSettings.animSpeedFTL = 18 unidades de mundo por segundo; el
//   mundo es 8× la galaxia del servidor). La cámara no las sigue. A diferencia del original, que las mueve a velocidad constante,
//   cada una parte con un desfase corto, acelera, frena y deja una estela (Thrust).

/// Lugar de cada imperio en la órbita (RPC fleet_orbit_slots). Si todavía no llegó, se ordena por id con lo que trae el snapshot.
final class FleetSlots {
    static let shared = FleetSlots()
    private var count = 0
    private var slots: [Int: Int] = [:]

    /// Índice fijo del imperio y cantidad de imperios con flotas.
    func slot(of civId: Int, in snap: GalaxySnapshot) -> (index: Int, count: Int) {
        if let i = slots[civId], count > 0 { return (i, count) }
        let ids = Set(snap.civilizations.map(\.id)).union(snap.fleets.map(\.ownerCivId)).sorted()
        return (ids.firstIndex(of: civId) ?? 0, max(1, ids.count))
    }

    func apply(_ dto: FleetOrbitSlotsDto) {
        count = dto.count
        slots = Dictionary(uniqueKeysWithValues: dto.slots.compactMap { k, v in Int(k).map { ($0, v) } })
    }

    func reset() { count = 0; slots = [:] }
}

final class FleetMotion: ObservableObject {
    static let shared = FleetMotion()

    /// Hay un movimiento en pantalla (ya empezó y no ha terminado): el overlay sube a 60 Hz solo entonces.
    /// Se publica al empezar (galaxyShown) y al terminar (markers), no al crear el lote: un lote que espera a que se cierre
    /// una pantalla post-turno no mantiene los 60 Hz.
    @Published private(set) var animating = false
    /// true cuando el zoom muestra íconos de flota en vista de sistema (agrupados por nodo y dueño, no por estrella).
    @Published private(set) var systemFleetView = false
    /// Sesión (GameStore.sessionGeneration) a la que pertenece la última instantánea base; otra sesión no se interpola.
    private var session: Int?
    /// Reloj de flotas: se detiene mientras un menú opaco tapa el mapa y los lotes retoman donde iban.
    private var coveredSince: Double?
    private var pausedTotal: Double = 0

    /// Un movimiento del turno: nodos de la ruta que la flota dejó atrás y cuánto dura.
    struct Move {
        let fleetId: Int
        let passed: [RouteNodeDto]
        let duration: Double
        /// Si la flota ya iba en camino cuando llegó la orden nueva: desde la posición dibujada y lo que le faltaba del tramo
        /// anterior (el último punto es el origen de este movimiento). Vacío = parte de su posición lógica.
        var lead: [SIMD2<Float>] = []
        /// Segundos que espera antes de partir (incluidos en `duration`): las flotas no salen todas al mismo tiempo.
        var delay: Double = 0
        /// Salto por un agujero de gusano: centros de las dos bocas y tras qué punto de la ruta (0 = el origen) ocurre.
        var hop: (after: Int, from: SIMD2<Float>, to: SIMD2<Float>)? = nil

        /// Con una orden encadenada, la velocidad (0…1) y la estela que la nave ya traía.
        var entry: Double = 0
        var wake: [SIMD2<Float>] = []

        /// Avance 0…1 y velocidad 0…1 (de la máxima) a los `el` segundos: acelera desde la que traía, mantiene y frena.
        func progress(at el: Double) -> (done: Double, speed: Double) {
            let t = min(1, max(0, (el - delay) / (duration - delay)))
            let up = 0.32, down = 0.34, gain = 1 - entry, top = 1 / (1 - (up * gain + down) / 2)
            if t < up { return (top * (entry * t + gain * t * t / (2 * up)), entry + gain * t / up) }
            if t <= 1 - down { return (top * (t - up * gain / 2), 1) }
            return (1 - top * (1 - t) * (1 - t) / (2 * down), (1 - t) / down)
        }
    }

    /// Motor de una flota en movimiento: por dónde pasó hace poco (desde la nave hacia atrás, en unidades de galaxia), su
    /// velocidad 0…1, de dónde salió y hace cuánto (nil si ya venía andando).
    struct Thrust {
        let trail: [SIMD2<Float>]
        let speed: Double
        let origin: SIMD2<Float>
        let age: Double?
    }
    private(set) var thrust: [Int: Thrust] = [:]

    /// Bocas de agujero de gusano en uso: dónde, segundos desde el salto (negativo antes) y si es la de salida.
    private(set) var mouths: [(pos: SIMD2<Float>, age: Double, exit: Bool)] = []
    /// Flotas propias cuyo salto ya sonó en este movimiento.
    private var heard: Set<Int> = []

    /// Flotas que aparecen (detectadas o recién construidas) y ajenas que salen del alcance de los sensores
    /// (FleetIconBlinkFXController: 0,4 s; aquí un poco más para que se note).
    private struct Blink { let old: GalaxySnapshot; let found: Set<Int>; let lost: Set<Int>; var start: Double? }
    private var blink: Blink?
    static let blinkDuration = 0.8

    /// Unidades de galaxia por segundo (animSpeedFTL 18 / escala de galaxia 8).
    static let speed: Float = 18.0 / 8.0
    /// Ninguna animación dura más que esto: con rutas largas se acelera.
    static let maxDuration: Double = 2.4
    static let minDuration: Double = 0.8

    /// Los movimientos que nacieron de un mismo snapshot: parten de esas posiciones y comparten el reloj.
    private struct Batch {
        let old: GalaxySnapshot
        /// nil hasta que el mapa se ve: las pantallas post-turno (batallas…) tapan la galaxia al llegar el snapshot.
        var start: Double?
        let total: Double
        var moves: [Int: Move]
    }
    private var batches: [Batch] = []
    /// Puntos que le faltan por recorrer a cada flota en movimiento (el dibujo de su ruta parte de ahí).
    private(set) var ahead: [Int: [SIMD2<Float>]] = [:]
    /// Posición con la que se dibujó cada flota en movimiento la última vez (una orden nueva parte de ahí).
    private var drawn: [Int: SIMD2<Float>] = [:]
    /// 0…1 en el último tramo de una flota que llega a orbitar: la nave pasa del rumbo del tramo al de reposo
    /// (FleetIconTraveller.UpdateRotation → FleetIconLookAt.Blend hacia GetLookAtDefault).
    private(set) var arrival: [Int: Float] = [:]
    /// Ángulo dibujado de cada ícono y cuándo se dibujó: el giro hacia el rumbo nuevo es gradual (facing).
    private var facingState: [Int: (angle: Double, time: Double)] = [:]
    /// Mouse sobre el mapa (pt de la vista, arriba a la izquierda), lo escribe GalaxyMetalView. Sin @Published: la capa de
    /// flotas ya se redibuja a 30 Hz y lo lee ahí, así que mover el mouse no redibuja nada más.
    var mouse: CGPoint?
    /// Punto que mira la nave propia seleccionada (FleetIconLookAt sin candado) y de qué flota es.
    private var look: (fleetId: Int, point: SIMD2<Float>)?

    /// Solo para pruebas: MOO_FLEET_ANIM_FREEZE=<0…1> detiene la animación en ese avance (capturas deterministas);
    /// MOO_DEMO_OBRA_FILE la lleva al avance escrito en un archivo.
    private static let fixed: Double? = ProcessInfo.processInfo.environment["MOO_FLEET_ANIM_FREEZE"].flatMap(Double.init)
    private static var freeze: Double? { fixed ?? ObraFX.demo.map(Double.init) }

    /// Hora del reloj de flotas (se detiene mientras el mapa está tapado).
    private func clockNow() -> Double { (coveredSince ?? Date.timeIntervalSinceReferenceDate) - pausedTotal }

    private func elapsed(_ b: Batch) -> Double {
        if let f = Self.freeze { return f * b.total }
        guard let start = b.start else { return 0 }
        return clockNow() - start
    }

    /// Lo llama el overlay cuando el mapa está a la vista (sin pantallas encima): arranca el reloj de los lotes en espera.
    func galaxyShown() {
        guard coveredSince == nil else { return }
        let now = clockNow()
        for i in batches.indices where batches[i].start == nil { batches[i].start = now }
        if blink != nil, blink!.start == nil { blink!.start = now }
        publishAnimating()
    }

    /// Un menú opaco (principal, Cargar, partida nueva) tapa el mapa: el reloj se detiene y se reanuda al destaparlo.
    func setCovered(_ covered: Bool) {
        let now = Date.timeIntervalSinceReferenceDate
        if covered, coveredSince == nil { coveredSince = now }
        else if !covered, let since = coveredSince { pausedTotal += now - since; coveredSince = nil }
        publishAnimating()
    }

    /// Hay un movimiento ya empezado y sin terminar.
    var isActive: Bool { blink?.start != nil || batches.contains { ($0.start != nil || Self.freeze != nil) && elapsed($0) < $0.total } }

    /// Publica el inicio y el término efectivos del movimiento (fuera de la actualización de la vista en curso).
    private func publishAnimating() {
        let now = isActive && coveredSince == nil
        guard now != animating else { return }
        DispatchQueue.main.async { [self] in
            let v = isActive && coveredSince == nil
            if v != animating { animating = v }
        }
    }

    @MainActor func setSystemFleetView(_ value: Bool) {
        guard value != systemFleetView else { return }
        systemFleetView = value
    }

    func clear() { batches = []; blink = nil; ahead = [:]; drawn = [:]; arrival = [:]; thrust = [:]; mouths = []; publishAnimating() }

    /// Avance 0…1 del destello en curso, con las flotas que aparecen y los íconos de las que se pierden.
    func blinking(zoom: Float, fitZoom: Float, viewport: CGSize) -> (k: Double, found: Set<Int>, lost: [GalaxyLayout.FleetMarker], old: GalaxySnapshot)? {
        guard let b = blink else { return nil }
        let k = Self.freeze ?? b.start.map { (clockNow() - $0) / Self.blinkDuration } ?? 0
        guard k < 1 else { blink = nil; publishAnimating(); return nil }
        let lost = b.lost.isEmpty ? [] : Self.baseMarkers(b.old, zoom: zoom, fitZoom: fitZoom, viewport: viewport).filter { $0.members.allSatisfy { b.lost.contains($0.id) } }
        return (k, b.found, lost, b.old)
    }

    /// Una flota que aparece o desaparece sin que otra de su dueño estuviera en el mismo lugar (eso sería unirse o dividirse).
    private static func unmatched(_ a: [FleetSummary], _ b: [FleetSummary]) -> Set<Int> {
        func place(_ f: FleetSummary) -> String { "\(f.ownerCivId):" + (f.orbitingNodeId.map(String.init) ?? "\(Int(f.x * 50)),\(Int(f.y * 50))") }
        let ids = Set(b.map(\.id)), places = Set(b.map(place))
        return Set(a.lazy.filter { !ids.contains($0.id) && !places.contains(place($0)) }.map(\.id))
    }

    /// Otra partida (cargar o crear): fuera movimientos y lugares orbitales de la anterior; lo que llegue después es la base.
    func resetSession(_ generation: Int) {
        session = generation
        clear()
        facingState = [:]
        FleetSlots.shared.reset()
    }

    // MARK: Detección del movimiento (GameStore.snapshot.didSet)

    func snapshotChanged(old: GalaxySnapshot?, new: GalaxySnapshot?, session generation: Int) {
        // La primera instantánea de una sesión es la base: aunque sea la misma campaña y del mismo turno o el siguiente,
        // las diferencias entre archivos no son movimientos
        if session != generation { resetSession(generation); return }
        guard let old, let new, old.gameId == new.gameId, new.turn - old.turn == 0 || new.turn - old.turn == 1 else { clear(); return }
        guard !MooAnim.disabled() else { clear(); return }
        let oldById = Dictionary(old.fleets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let found = Self.unmatched(new.fleets, old.fleets), lost = Self.unmatched(old.fleets.filter { !$0.isPlayerOwned }, new.fleets)
        if !found.isEmpty || !lost.isEmpty { blink = Blink(old: old, found: found, lost: lost) }
        // Options ▸ GAMEPLAY: DisablePlayerFleetAnimations / DisableOthersFleetAnimations del original (la flota salta a su
        // posición nueva) y TravelAnimationSpeedBoost (1,75 por defecto = la velocidad de siempre; más alto, más rápido)
        let skipOwn = MooPrefs.skipPlayerFleetAnim, skipOthers = MooPrefs.skipEnemyFleetAnim
        let pace = MooPrefs.Default.fleetTravelSpeed / MooPrefs.fleetTravelSpeed
        let holes = Dictionary(new.stars.filter(\.isBlackHole).map { ($0.id, SIMD2<Float>($0.x, $0.y)) }, uniquingKeysWith: { a, _ in a })
        var list: [(fleet: FleetSummary, passed: [RouteNodeDto], length: Float, lead: [SIMD2<Float>], hop: (after: Int, from: SIMD2<Float>, to: SIMD2<Float>)?)] = []
        for f in new.fleets {
            guard let o = oldById[f.id], !(f.isPlayerOwned ? skipOwn : skipOthers) else { continue }
            let dx = f.x - o.x, dy = f.y - o.y
            guard dx * dx + dy * dy > 1e-6 || o.orbitingNodeId != f.orbitingNodeId || o.inTransit != f.inTransit else { continue }
            let passed = Self.passedNodes(old: o, end: SIMD2<Float>(f.x, f.y))
            var pts = [SIMD2<Float>(o.x, o.y)] + passed.map { SIMD2<Float>($0.x, $0.y) }
            pts.append(SIMD2<Float>(f.x, f.y))
            var len = zip(pts, pts.dropFirst()).reduce(Float(0)) { $0 + simd_length($1.1 - $1.0) }
            // Las dos bocas de un agujero de gusano se cruzan de un salto: el trecho entre ellas no cuenta como camino
            let ids = [o.orbitingStarId] + passed.map(\.starId) + [f.orbitingStarId]
            var hop: (after: Int, from: SIMD2<Float>, to: SIMD2<Float>)?
            for (i, (a, b)) in zip(ids, ids.dropFirst()).enumerated() {
                guard let a, let b, a != b, let p = holes[a], let q = holes[b] else { continue }
                hop = (i, p, q)
                len = max(0, len - simd_length(q - p))
            }
            // Una orden nueva a mitad de una animación: sigue desde la posición dibujada por lo que le faltaba del tramo anterior
            var lead: [SIMD2<Float>] = []
            if let p = drawn[f.id], let pending = ahead[f.id], !pending.isEmpty,
               batches.contains(where: { b in b.moves[f.id].map { elapsed(b) < $0.duration } ?? false }) {
                lead = [p] + pending
                len += zip(lead, lead.dropFirst()).reduce(Float(0)) { $0 + simd_length($1.1 - $1.0) }
            }
            list.append((f, passed, len, lead, hop))
        }
        // Sin movimientos nuevos, la animación en curso sigue (una orden cualquiera también recarga el snapshot)
        guard !list.isEmpty else { return }
        heard = []
        let longest = list.map(\.length).max() ?? 0
        let v = max(Self.speed, longest / Float(Self.maxDuration))
        let moves = Dictionary(uniqueKeysWithValues: list.map { item in
            let delay = item.lead.isEmpty ? Double(item.fleet.id * 7 % 5) * 0.06 * pace : 0
            return (item.fleet.id, Move(fleetId: item.fleet.id, passed: item.passed,
                                        duration: max(item.hop == nil ? Self.minDuration : 1.9, Double(item.length / v)) * pace + delay, lead: item.lead, delay: delay,
                                        hop: item.hop,
                                        entry: item.lead.isEmpty ? 0 : thrust[item.fleet.id]?.speed ?? 0,
                                        wake: item.lead.isEmpty ? [] : thrust[item.fleet.id]?.trail ?? []))
        })
        // Una flota que vuelve a moverse parte de donde está ahora: sale del lote anterior
        let now = clockNow()
        batches = batches.compactMap { b in
            var b = b
            b.moves = b.moves.filter { moves[$0.key] == nil }
            return b.moves.isEmpty || (b.start.map { now - $0 >= b.total } ?? false) ? nil : b
        }
        batches.append(Batch(old: old, start: nil, total: moves.values.map(\.duration).max() ?? 0, moves: moves))
        publishAnimating()
    }

    /// Nodos de la ruta que se recorrieron este turno: la posición nueva se proyecta sobre la ruta que tenía la flota
    /// (solo las flotas propias traen ruta; las ajenas van en línea recta).
    private static func passedNodes(old o: FleetSummary, end: SIMD2<Float>) -> [RouteNodeDto] {
        guard !o.route.isEmpty else { return [] }
        let pts = [SIMD2<Float>(o.x, o.y)] + o.route.map { SIMD2<Float>($0.x, $0.y) }
        var bestSeg = 0
        var bestDist = Float.greatestFiniteMagnitude
        for i in 0..<(pts.count - 1) {
            let a = pts[i], b = pts[i + 1]
            let ab = b - a
            let len2 = simd_dot(ab, ab)
            let t = len2 > 1e-9 ? min(1, max(0, simd_dot(end - a, ab) / len2)) : 0
            let d = simd_length(end - (a + ab * t))
            if d <= bestDist + 1e-4 { bestDist = d; bestSeg = i }
        }
        return Array(o.route.prefix(bestSeg))
    }

    // MARK: Íconos

    /// Íconos de flota con la animación aplicada: las flotas en movimiento salen de su grupo y recorren su ruta.
    func markers(_ snap: GalaxySnapshot, zoom: Float, fitZoom: Float, viewport: CGSize? = nil) -> [GalaxyLayout.FleetMarker] {
        let out = FleetMotion.baseMarkers(snap, zoom: zoom, fitZoom: fitZoom, viewport: viewport)
        let live = batches.filter { elapsed($0) < $0.total }
        if live.count != batches.count { batches = live; publishAnimating() }
        guard !live.isEmpty else {
            if !ahead.isEmpty { ahead = [:] }
            if !drawn.isEmpty { drawn = [:] }
            if !arrival.isEmpty { arrival = [:] }
            if !thrust.isEmpty { thrust = [:] }
            if !mouths.isEmpty { mouths = [] }
            return out
        }
        var endPos: [Int: SIMD2<Float>] = [:]
        for m in out { for f in m.members { endPos[f.id] = m.pos } }
        let fleetById = Dictionary(snap.fleets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        var moving: [GalaxyLayout.FleetMarker] = []
        var movingIds = Set<Int>()
        var newAhead: [Int: [SIMD2<Float>]] = [:]
        var newDrawn: [Int: SIMD2<Float>] = [:]
        var newArrival: [Int: Float] = [:]
        var newThrust: [Int: Thrust] = [:]
        mouths = []
        // Largo de la estela a toda velocidad: más corta junto a los triángulos de la galaxia que tras las naves
        let ui = viewport.map { Float(GalaxyLayout.uiScale(for: $0)) } ?? 1
        let reach = GalaxyLayout.isSystemFleetView(zoom: zoom, fitZoom: fitZoom)
            ? 1.9 * Float(FleetArt.shipSide(zEff: zoom / max(ui, 0.01), ui: CGFloat(ui))) / zoom : 64 * ui / zoom
        for batch in live {
            let el = elapsed(batch)
            var startPos: [Int: SIMD2<Float>] = [:]
            for m in FleetMotion.baseMarkers(batch.old, zoom: zoom, fitZoom: fitZoom, viewport: viewport) { for f in m.members { startPos[f.id] = m.pos } }
            for mv in batch.moves.values where el < mv.duration {
                guard let a = startPos[mv.fleetId], let b = endPos[mv.fleetId], let fleet = fleetById[mv.fleetId] else { continue }
                // Con orden encadenada, antes del origen va lo que quedaba del tramo anterior (su último punto es `a`, a la escala actual)
                var pts = Array(mv.lead.dropLast()) + [a]
                pts += mv.passed.map { GalaxyLayout.routeNodePosition($0, snap: snap, zoom: zoom, fitZoom: fitZoom, detail: nil, viewport: viewport) }
                pts.append(b)
                // Con un salto, la ruta pasa por el centro de las dos bocas y el tramo entre ellas mide cero
                let jump = mv.hop.map { max(0, mv.lead.count - 1) + $0.after + 1 }
                if let jump, let h = mv.hop { pts.insert(contentsOf: [h.from, h.to], at: jump) }
                var seg = zip(pts, pts.dropFirst()).map { simd_length($1 - $0) }
                if let jump { seg[jump] = 0 }
                let totalLen = seg.reduce(0, +)
                guard totalLen > 0.002 else { continue }
                let (done, speed) = mv.progress(at: el)
                var remaining = Float(done) * totalLen
                var i = 0
                while i < seg.count - 1, remaining > seg[i] { remaining -= seg[i]; i += 1 }
                let t = seg[i] > 1e-6 ? min(1, remaining / seg[i]) : 1
                let pos = pts[i] + (pts[i + 1] - pts[i]) * t
                // Rumbo de pantalla del tramo actual (el mundo se achata por la inclinación); sin tramo útil, el del siguiente
                var d = pts[i + 1] - pts[i]
                d.y *= GalaxyLayout.tilt
                var heading: SIMD2<Float>? = simd_length(d) > 1e-5 ? d : nil
                if heading == nil, let j = (i + 1..<seg.count).first(where: { seg[$0] > 1e-6 }) {
                    var e = pts[j + 1] - pts[j]; e.y *= GalaxyLayout.tilt; heading = e
                }
                var scale: CGFloat = 1
                if let jump {
                    let to = seg[..<jump].reduce(0, +), at = Float(done) * totalLen, near = max(44 * ui / zoom, 0.16)
                    let leg = at < to ? to : totalLen - to
                    scale = CGFloat(GalaxyLayout.smoothstep(0, max(1e-5, min(near, leg)), abs(at - to)))
                    // Segundo en que cruza: la inversa del avance
                    var lo = 0.0, hi = mv.duration
                    for _ in 0..<24 { let mid = (lo + hi) / 2; if Float(mv.progress(at: mid).done) * totalLen < to { lo = mid } else { hi = mid } }
                    mouths += [(pts[jump], el - lo, false), (pts[jump + 1], el - lo, true)]
                    // FleetIconBHTraveller: suena al empezar a entrar
                    if fleet.isPlayerOwned, Self.freeze == nil, (-0.6..<0).contains(el - lo), heard.insert(mv.fleetId).inserted {
                        Task { @MainActor in AudioManager.shared.play("FLEET_WORMHOLE") }
                    }
                }
                moving.append(GalaxyLayout.FleetMarker(fleet: fleet, members: [fleet], pos: pos, heading: heading, scale: scale))
                movingIds.insert(mv.fleetId)
                newAhead[mv.fleetId] = Array(pts[(i + 1)...])
                newDrawn[mv.fleetId] = pos
                // La estela sigue la ruta hacia atrás, también en las curvas
                var trail = [pos], left = reach * Float(speed)
                let crossed = jump.map { i > $0 } ?? false
                for past in pts[(crossed ? jump! + 1 : 0)...i].reversed() + (crossed ? [] : mv.wake.dropFirst()) where left > 1e-5 {
                    let back = past - trail[trail.count - 1], n = simd_length(back)
                    if n > 1e-6 { trail.append(trail[trail.count - 1] + back * min(1, left / n)) }
                    left -= n
                }
                newThrust[mv.fleetId] = Thrust(trail: trail, speed: speed, origin: pts[0], age: mv.lead.isEmpty ? el - mv.delay : nil)
                // Llega a orbitar: en el último tramo gira de a poco hacia su rumbo de reposo
                if i == seg.count - 1, fleet.orbitingStarId != nil { newArrival[mv.fleetId] = GalaxyLayout.smoothstep(0.3, 1, t) }
            }
        }
        ahead = newAhead
        drawn = newDrawn
        arrival = newArrival
        thrust = newThrust
        guard !movingIds.isEmpty else { return out }

        // Las flotas en movimiento salen de su grupo (las que se quedan siguen donde estaban)
        var result: [GalaxyLayout.FleetMarker] = []
        for m in out {
            let rest = m.members.filter { !movingIds.contains($0.id) }
            if rest.count == m.members.count { result.append(m) }
            else if let lead = rest.first { result.append(GalaxyLayout.FleetMarker(fleet: lead, members: rest, pos: m.pos, heading: m.heading)) }
        }
        return result + moving
    }

    // MARK: Orientación

    /// Gira el ángulo dibujado del ícono `key` hacia `target` (radianes) a `rate` rad/s, como Mathf.MoveTowardsAngle.
    /// Un ícono que no se dibujó hace poco (recién aparecido) o sin animaciones toma el ángulo de una vez.
    func facing(_ key: Int, toward target: Double, rate: Double, now: Double) -> Double {
        var a = target
        if let s = facingState[key], now - s.time < 0.5, now >= s.time, !MooAnim.disabled() {
            let d = remainder(target - s.angle, 2 * .pi)
            let step = rate * (now - s.time)
            a = abs(d) <= step ? target : s.angle + (d > 0 ? step : -step)
        }
        facingState[key] = (a, now)
        return a
    }

    /// FleetIconLookAt.Update sin candado: la nave mira el punto del mouse sobre el plano, salvo dentro de la zona muerta
    /// (0,6 unidades de Unity = 0,075 de galaxia), donde conserva el último. Fuera del mapa también conserva el último.
    func mouseLook(fleetId: Int, from pos: SIMD2<Float>, mouseWorld: SIMD2<Float>?) -> SIMD2<Float>? {
        if look?.fleetId != fleetId { look = nil }
        if let w = mouseWorld, simd_length(w - pos) > 0.075 { look = (fleetId, w) }
        return look.map { $0.point - pos }
    }

    // MARK: Reparto por imperio

    /// Ángulo (grados, desde +Y en sentido horario) del imperio `index` de `count`, como GetOrbitingPosition.
    private static func arc(_ start: Double, _ span: Double, index: Int, count: Int) -> Double {
        (start + span / Double(max(1, count)) * Double(index)) * .pi / 180
    }

    /// Clave de agrupación de un marcador de flota: en galaxia agrupa por dueño y estrella; en vista de sistema,
    /// por dueño y nodo concreto (planeta, punto de salto o estrella).
    static func markerGroupKey(for fleet: FleetSummary, systemView: Bool) -> String {
        // En viaje se juntan las del mismo dueño que van por el mismo lugar hacia el mismo destino
        guard let sid = fleet.orbitingStarId else {
            return "t\(fleet.ownerCivId):\((fleet.x * 50).rounded()):\((fleet.y * 50).rounded()):\(fleet.destinationNodeId ?? 0)"
        }
        return "o\(fleet.ownerCivId):\(sid):\(systemView ? (fleet.orbitingNodeId ?? 0) : 0)"
    }

    /// IDs de las flotas que comparten marcador con `fleetId` en el modo de vista indicado.
    /// Devuelve `nil` si la flota está en tránsito (sin estrella orbitada) o no está en el snapshot.
    static func markerMemberIds(for fleetId: Int, in snap: GalaxySnapshot, systemView: Bool) -> Set<Int>? {
        guard let selected = snap.fleets.first(where: { $0.id == fleetId }),
              selected.orbitingStarId != nil else { return nil }
        let key = markerGroupKey(for: selected, systemView: systemView)
        return Set(snap.fleets.filter { markerGroupKey(for: $0, systemView: systemView) == key }.map(\.id))
    }

    /// Íconos sin animación. En la galaxia cada imperio ocupa su lugar fijo alrededor de la estrella; en zoom medio y
    /// vista de sistema, los imperios que orbitan un mismo planeta, punto de salto o estrella se reparten alrededor de él.
    static func baseMarkers(_ snap: GalaxySnapshot, zoom: Float, fitZoom: Float, viewport: CGSize? = nil) -> [GalaxyLayout.FleetMarker] {
        let systemView = GalaxyLayout.isSystemFleetView(zoom: zoom, fitZoom: fitZoom)
        let starById = Dictionary(uniqueKeysWithValues: snap.stars.map { ($0.id, $0) })
        let planetById = Dictionary(uniqueKeysWithValues: (snap.map?.planets ?? []).map { ($0.id, $0) })
        let sysById = Dictionary(uniqueKeysWithValues: (snap.map?.systems ?? []).map { ($0.starId, $0) })
        var wgById: [Int: (StarSummary, MpWarpgateDto)] = [:]
        for sys in snap.map?.systems ?? [] {
            guard let st = starById[sys.starId] else { continue }
            for wg in sys.warpgates { wgById[wg.id] = (st, wg) }
        }

        // Puntos de salto con una estructura: las naves se ponen al lado, sin taparla
        let builtGates = Set((snap.map?.developments ?? []).lazy.filter { $0.nodeKind == "warpgate" }.map(\.nodeId))

        func objectKey(_ f: FleetSummary) -> String {
            if let pid = f.orbitingPlanetId { return "p\(pid)" }
            if f.orbitingKind == "warpgate", let nid = f.orbitingNodeId { return "w\(nid)" }
            return "s\(f.orbitingStarId ?? 0)"
        }

        var groups: [String: [FleetSummary]] = [:]
        var order: [String] = []
        // Imperios (con su lugar fijo) que orbitan cada objeto
        var ownersAt: [String: Set<Int>] = [:]
        for f in snap.fleets {
            // En viaje = sin nodo que orbitar (Fleet.orbiting es null). Una flota con orden que aún no parte sigue en su lugar de
            // la órbita, como FleetIconOrbiter: el servidor la marca inTransit, pero su posición es el centro del nodo
            let transit = f.orbitingStarId == nil
            let key = markerGroupKey(for: f, systemView: systemView)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(f)
            if !transit { ownersAt[objectKey(f), default: []].insert(f.ownerCivId) }
        }
        let slots = FleetSlots.shared
        let ui = viewport.map { Float(min($0.width / Moo.design.width, $0.height / Moo.design.height)) } ?? 1
        // Galaxia: imperios de cada estrella, el del jugador primero y los demás en su orden fijo
        var ownersAtStar: [Int: [Int]] = [:]
        if !systemView {
            let mine = Set(snap.fleets.filter(\.isPlayerOwned).map(\.ownerCivId))
            for (sid, fleets) in Dictionary(grouping: snap.fleets.filter { $0.orbitingStarId != nil }, by: { $0.orbitingStarId! }) {
                ownersAtStar[sid] = Set(fleets.map(\.ownerCivId)).sorted {
                    (mine.contains($0) ? 0 : 1, slots.slot(of: $0, in: snap).index) < (mine.contains($1) ? 0 : 1, slots.slot(of: $1, in: snap).index)
                }
            }
        }

        var markers = order.map { key in
            let members = groups[key]!.sorted { $0.id < $1.id }
            let f = members[0]
            guard let sid = f.orbitingStarId, let st = starById[sid] else {
                var heading: SIMD2<Float>?
                if let next = f.route.first {
                    // Hacia un planeta apunta al extremo de la ruta dibujada (GalaxyFleetsOverlay), que sigue su órbita; no a su
                    // posición de t = 0. Los demás nodos siguen con la del servidor (routeNodePosition los junta en la estrella)
                    let np = next.kind == "planet"
                        ? GalaxyLayout.routeNodePosition(next, snap: snap, zoom: zoom, fitZoom: fitZoom, detail: nil, viewport: viewport)
                        : SIMD2<Float>(next.x, next.y)
                    let d = SIMD2<Float>(np.x - f.x, (np.y - f.y) * GalaxyLayout.tilt)
                    if simd_length(d) > 0.0001 { heading = d }
                } else if let did = f.destinationStarId, let ds = starById[did] {
                    heading = SIMD2<Float>(ds.x - f.x, (ds.y - f.y) * GalaxyLayout.tilt)
                }
                return GalaxyLayout.FleetMarker(fleet: f, members: members, pos: SIMD2<Float>(f.x, f.y), heading: heading)
            }
            let center = SIMD2<Float>(st.x, st.y)

            // Galaxia: a los lados de la estrella (derecha, izquierda y luego una fila más arriba), sin montarse entre sí
            // ni tapar la estrella: a la izquierda se deja sitio para la cantidad de naves, que va a la derecha de la marca
            let place = ownersAtStar[sid]?.firstIndex(of: f.ownerCivId) ?? 0
            let ships = members.reduce(0) { $0 + $1.shipCount }
            let side: Float = place % 2 == 0 ? 20 : -(24 + (ships > 1 ? 4 + 7 * Float(String(ships).count) : 0))
            let galaxy = center + SIMD2<Float>(side, Float(place / 2) * 20 / GalaxyLayout.tilt) * ui / zoom

            // Sistema: los imperios de este objeto, en orden fijo, repartidos 96° → 456°
            let owners = (ownersAt[objectKey(f)] ?? [f.ownerCivId]).sorted { slots.slot(of: $0, in: snap).index < slots.slot(of: $1, in: snap).index }
            let n = owners.count
            let j = owners.firstIndex(of: f.ownerCivId) ?? 0
            let a = Float(arc(96, 360, index: j, count: n))
            var system = center + SIMD2<Float>(0.24, -0.20)
            if n > 1 {
                let a2 = Float(arc(130, 360, index: j, count: n))
                system = center + 0.30 * SIMD2<Float>(sin(a2), cos(a2))
            }
            if let pid = f.orbitingPlanetId, let planet = planetById[pid] {
                let r = GalaxyLayout.globeRadius(planet) + 0.085
                let pp = GalaxyLayout.planetPosition(planet, star: st)
                system = n > 1 ? pp + r * SIMD2<Float>(sin(a), cos(a)) : pp + SIMD2<Float>(r, -0.05)
            } else if f.orbitingKind == "warpgate" {
                if let nid = f.orbitingNodeId, let (wst, wg) = wgById[nid] {
                    let pos = GalaxyLayout.warpgatePosition(wg, star: wst), aside: Float = builtGates.contains(nid) ? 0.13 : 0
                    if n > 1 {
                        system = pos + (0.09 + aside + 0.03 * Float(n)) * SIMD2<Float>(sin(a), cos(a))
                    } else {
                        let dir = simd_length(SIMD2<Float>(wg.dx, wg.dy)) > 0.001 ? simd_normalize(SIMD2<Float>(wg.dx, wg.dy)) : SIMD2<Float>(1, 0)
                        system = pos + dir * (0.06 + aside)
                    }
                } else {
                    let r = sysById[sid]?.boundaryRadius ?? 0.85
                    let d = SIMD2<Float>(f.x, f.y) - center
                    if simd_length(d) > 0.0001 {
                        let base = center + simd_normalize(d) * (r + 0.06)
                        system = n > 1 ? base + (0.09 + 0.03 * Float(n)) * SIMD2<Float>(sin(a), cos(a)) : base
                    }
                }
            }
            // El original no desliza la nave entre la estrella y su planeta: el triángulo de la galaxia y la nave del sistema son
            // íconos distintos que se funden por opacidad (DistanceBlendingFleetIcon). El overlay muestra uno u otro según k, así
            // que el lugar cambia cuando ninguno se ve y cada nave queda siempre junto a su planeta o punto de salto
            let pos = systemView ? system : galaxy
            // Con una sola flota y una orden pendiente, mira hacia el primer nodo de la ruta (FleetIconOrbiter.UpdateRotation;
            // en la galaxia, FleetIconGalaxy Departing apunta a la estrella siguiente). Sin orden, rumbo por defecto (nil)
            var heading: SIMD2<Float>?
            if members.count == 1, let next = f.route.first {
                var target: SIMD2<Float>?
                if systemView {
                    target = GalaxyLayout.routeNodePosition(next, snap: snap, zoom: zoom, fitZoom: fitZoom, detail: nil, viewport: viewport)
                } else if let n = f.route.first(where: { $0.starId != sid }), let ns = n.starId.flatMap({ starById[$0] }) {
                    target = SIMD2<Float>(ns.x, ns.y)
                }
                if let t = target {
                    let d = SIMD2<Float>(t.x - pos.x, (t.y - pos.y) * GalaxyLayout.tilt)
                    if simd_length(d) > 0.0001 { heading = d }
                }
            }
            return GalaxyLayout.FleetMarker(fleet: f, members: members, pos: pos, heading: heading)
        }
        // Marcas en viaje encima de otra: se corren hacia abajo hasta que se distinguen
        if !systemView {
            for i in markers.indices where markers[i].fleet.orbitingStarId == nil {
                for _ in 0..<4 where markers.indices.contains(where: { j in
                    guard j < i || (j != i && markers[j].fleet.orbitingStarId != nil) else { return false }
                    let d = (markers[i].pos - markers[j].pos) * SIMD2<Float>(1, GalaxyLayout.tilt) * zoom / ui
                    return abs(d.x) < 18 && abs(d.y) < 15
                }) { markers[i].pos.y -= 16 * ui / GalaxyLayout.tilt / zoom }
            }
        }
        return markers
    }
}

extension GalaxyLayout.FleetMarker {
    var firepower: Float { members.reduce(0) { $0 + $1.firepower } }
    var shipCount: Int { members.reduce(0) { $0 + $1.shipCount } }
}

extension GalaxyLayout {
    /// Íconos de flota: junto a la estrella en la galaxia; en zoom medio y vista de sistema, junto al planeta o punto de
    /// salto real que orbitan. Las flotas que se mueven este turno se animan (GalaxyFleetsMotion.swift).
    static func fleetMarkers(_ snap: GalaxySnapshot, zoom: Float, fitZoom: Float, detail: StarDetail?, viewport: CGSize? = nil) -> [FleetMarker] {
        return FleetMotion.shared.markers(snap, zoom: zoom, fitZoom: fitZoom, viewport: viewport)
    }
}
