import MetalKit
import SwiftUI
import simd

// MARK: - Escenario del ataque a un planeta o a una estructura de nodo
//
// Lo comparten la pantalla de ataque (AssaultScreen, que va agregando bombas) y la batalla ya resuelta (BattleAnimationView, que las
// sabe todas de antemano). Todo lo que se ve sale del instante `t`: no guarda partículas ni estado. El original
// (CombatVisualization) pone una explosión en la superficie que gira y nada más; de ahí vienen las texturas, los tiempos y el ritmo.

/// Lo que hay en escena y no cambia durante el ataque.
struct AssaultSetup: Equatable {
    /// Clave del planeta (PlanetSpin.skin), si hay uno.
    var skin: String?
    /// Modelo de la estructura de nodo atacada («psilon_outpost»); nulo si es una colonia.
    var model: String?
    var ships: [AssaultShipDto] = []
    var transport: String?
    var fromLeft = true
    var attackerHex = "#FFFFFF", defenderHex = "#FFFFFF"
    /// Cuándo aparece la escena, en el mismo reloj que las bombas.
    var start: TimeInterval = 0

    /// El planeta donde está la estructura; nulo en un campo de asteroides o en un punto de salto.
    @MainActor static func world(_ store: GameStore, _ id: Int) -> String? {
        store.snapshot?.map?.planets.first { $0.id == id && !$0.isAsteroid }.map { PlanetSpin.skin($0.biomeKey, $0.id) }
    }
}

extension MpBattleDto {
    /// Modelo de la estructura atacada, si no es una colonia. A medio construir, el andamio.
    var assaultModel: String? {
        colony?.structurePrefab.map { p in p.split(separator: "/").last.map { $0.replacingOccurrences(of: ".prefab", with: "").lowercased() } ?? "build_in_prog" }
    }
}

/// Lo que va pasando, con su hora.
struct AssaultScript {
    struct Landing {
        /// Cuándo tocan tierra los transportes (cuántos) y las bajas de cada lado.
        let at: TimeInterval
        let transports: Int
        var losses: [(at: TimeInterval, attacker: Bool)] = []
        /// Cuándo termina el combate y si se quedaron con la colonia.
        var end: (at: TimeInterval, won: Bool)?
        /// Lo que tardan en bajar.
        static let descent: TimeInterval = 1.1
    }
    var bombs: [BattleBomb] = []
    var landings: [Landing] = []
    /// Fracción del escudo planetario que queda desde cada instante.
    var shield: [(at: TimeInterval, left: Double)] = []
    /// Desde cuándo no quedan tropas que respondan el fuego (nil: quedan).
    var silencedAt: TimeInterval?
    /// El blanco quedó destruido.
    var fellAt: TimeInterval?

    /// Lo que suena en ese tramo, además del resultado de cada bomba: el lanzamiento, el desembarco y el derrumbe.
    func sounds(from a: TimeInterval, to b: TimeInterval, model: String?) -> [String] {
        func now(_ t: TimeInterval) -> Bool { t > a && t <= b }
        var out: [String] = []
        if bombs.contains(where: { now($0.hitAt - $0.flight) }) { out.append("TSND_NUCLEAR_BOMB_FIRE") }
        if landings.contains(where: { now($0.at - Landing.descent) }) { out.append("SFX_IA_INVADE") }
        if let model, let fellAt, now(fellAt) {
            out.append(model.hasSuffix("battlestation") ? "TSND_BATTLESTATION_EXPLOSION" : model.hasSuffix("starbase") || model.hasSuffix("starfortress") ? "TSND_STARBASE_EXPLOSION" : "TSND_MILITARY_OUTPOST_EXPLOSION")
        }
        return out
    }
}

/// Arma los cuadros de un instante.
@MainActor
private struct AssaultFrame {
    let set: AssaultSetup, script: AssaultScript
    let t: TimeInterval
    /// Centro y radio del planeta (o media anchura de la estructura) en píxeles, y píxeles por punto.
    let c: SIMD2<Float>, r: Float, k: Float
    let tilt: Float, gas: Bool
    let art: [String: MTLTexture]
    var quads: [FXQuad] = []
    var batches: [(start: Int, art: MTLTexture?)] = [(0, nil)]
    var hits: [SIMD4<Float>] = []
    /// El humo de todas las explosiones va detrás de todos los fuegos: encima los dejaría grises.
    private var haze: [FXQuad] = []

    static let fire = SIMD3<Float>(1, 0.50, 0.15), germ = SIMD3<Float>(0.45, 0.95, 0.30), shieldTone = SIMD3<Float>(0.25, 0.72, 0.98)
    private var structure: Bool { self.set.model != nil }
    private var side: Float { self.set.fromLeft ? -1 : 1 }

    // MARK: Azar y curvas

    static func noise(_ a: Int, _ b: Int) -> Float { Float(BattleArt.noise(a, b)) }
    static func ease(_ x: Double) -> Float { let q = min(1, max(0, x)); return Float(1 - (1 - q) * (1 - q)) }
    static func ramp(_ x: Double, _ a: Double, _ b: Double) -> Float { let q = min(1, max(0, (x - a) / (b - a))); return Float(q * q * (3 - 2 * q)) }

    // MARK: Trazos

    private mutating func add(_ q: FXQuad) { if q.color.w > 0.004 { quads.append(q) } }

    private mutating func sprite(_ m: FXMask, at p: SIMD2<Float>, size: Float, wide: Float = 1, rot: Float = 0, color: SIMD3<Float>, a: Float, add light: Float = 1) {
        add(FXQuad(center: p, half: SIMD2(size * wide, size), rot: rot, tex: m.rawValue, kind: FXQuad.Kind.sprite.rawValue, add: light, color: SIMD4(color, a)))
    }

    private mutating func glow(at p: SIMD2<Float>, size: Float, color: SIMD3<Float>, a: Float) {
        add(FXQuad(center: p, half: SIMD2(size, size), kind: FXQuad.Kind.glow.rawValue, color: SIMD4(color, a)))
    }

    private mutating func streak(from a: SIMD2<Float>, to b: SIMD2<Float>, width: Float, color: SIMD3<Float>, a alpha: Float) {
        let d = b - a
        add(FXQuad(center: (a + b) / 2, half: SIMD2(max(1, simd_length(d) / 2), width), rot: atan2(d.y, d.x), kind: FXQuad.Kind.streak.rawValue, color: SIMD4(color, alpha)))
    }

    /// Mancha, onda o luz tendida sobre la esfera, con su radio en radianes.
    private mutating func decal(_ tex: UInt32, _ n: SIMD3<Float>, angle: Float, rot: Float = 0, color: SIMD3<Float>, a: Float, add light: Float = 1, lift: Float = 1) {
        guard n.z > -sin(angle) else { return }
        let R = r * lift, w = min(1.5, angle)
        let h = R * min(1, w) + 2
        add(FXQuad(center: c + R * SIMD2(n.x, n.y), half: angle > 0.9 ? SIMD2(R * 2, R * 2) : SIMD2(h, h), rot: rot, tex: tex, kind: FXQuad.Kind.decal.rawValue, add: light,
                   color: SIMD4(color, a), dir: SIMD4(n, w), ball: SIMD4(c.x, c.y, R, 0)))
    }

    private mutating func image(_ tex: MTLTexture, at p: SIMD2<Float>, half: SIMD2<Float>, rot: Float = 0, tone: SIMD3<Float> = SIMD3(1, 1, 1), a: Float = 1, flash: Float = 0, mirror: Bool = false) {
        if batches[batches.count - 1].art !== tex { batches.append((quads.count, tex)) }
        add(FXQuad(center: p, half: half, rot: rot, kind: FXQuad.Kind.art.rawValue, color: SIMD4(tone, a), dir: SIMD4(flash, mirror ? 1 : 0, 0, 0)))
    }

    // MARK: Superficie

    /// Hacia dónde mira ahora un punto que en `at` miraba hacia `n`: el planeta sigue girando.
    private func turned(_ n: SIMD3<Float>, since at: TimeInterval) -> SIMD3<Float> {
        guard !structure, !PlanetSpin.frozen else { return n }
        let ct = cos(tilt), st = sin(tilt), w = -Float((t - at) * PlanetSpin.degreesPerSecond * .pi / 180)
        let q = SIMD3(n.x * ct + n.y * st, n.y * ct - n.x * st, n.z), cw = cos(w), sw = sin(w)
        let u = SIMD3(q.x * cw + q.z * sw, q.y, q.z * cw - q.x * sw)
        return SIMD3(u.x * ct - u.y * st, u.y * ct + u.x * st, u.z)
    }

    /// Punto del disco (−1…1) a normal de la esfera, vista desde la cámara.
    private static func normal(_ x: Float, _ y: Float) -> SIMD3<Float> {
        let l = min(0.95, sqrt(x * x + y * y)), s = l / max(0.0001, sqrt(x * x + y * y))
        return SIMD3(x * s, y * s, sqrt(1 - l * l))
    }

    private func target(_ b: BattleBomb) -> SIMD3<Float> { Self.normal(Float(b.point.x) / 235, Float(b.point.y) / 235) }

    // MARK: Naves

    /// Lugar de la nave `i`: en arco sobre el planeta, del lado de quien ataca, en dos filas.
    private func post(_ i: Int, of n: Int) -> (at: SIMD2<Float>, half: Float) {
        let front = min(5, (n + 1) / 2 + (n < 4 ? n / 2 : 0)), row = i < front ? 0 : 1, count = row == 0 ? front : n - front, j = row == 0 ? i : i - front
        let x = count > 1 ? Float(j) / Float(count - 1) : 0.5
        let a = row == 0 ? 0.52 + 0.86 * x : 0.60 + 0.60 * x, far: Float = (row == 0 ? 1.30 : 1.62) * (structure ? 1.22 : 1)   // más abajo los tapan los paneles
        let size: Float = (row == 0 ? 44 : 38) * Self.scale(set.ships.indices.contains(i) ? set.ships[i].flagType : "")
        let sway = SIMD2(cos(Float(t) * 0.7 + Float(i) * 1.7), sin(Float(t) * 0.95 + Float(i) * 1.7)) * 2.2 * k * (MooAnim.disabled() ? 0 : 1)
        return (c + SIMD2(side * cos(a), -sin(a)) * r * far + sway, size * k)
    }

    private static func scale(_ flag: String) -> Float { 0.35 + 0.65 * Float(BattleAnimationView.scale(flag)) }

    /// Llegan en orden, frenando.
    private func arrival(_ i: Int) -> Float {
        MooAnim.disabled() ? 1 : { 1 - pow(1 - $0, 4) }(Float(min(1, max(0, (t - set.start - 0.05 - Double(i) * 0.04) / 0.75))))
    }

    private func ship(_ i: Int) -> SIMD2<Float> {
        guard !set.ships.isEmpty else {   // sin naves a la vista, el fuego viene de fuera de cuadro
            return c + SIMD2(side * (1.5 + 0.35 * Self.noise(i, 3)), -(1.0 + 0.5 * Self.noise(i, 4))) * r
        }
        return post(i % set.ships.count, of: set.ships.count).at
    }

    private mutating func fleet() {
        for i in set.ships.indices.reversed() {
            guard let tex = art[set.ships[i].icon] else { continue }
            let p = post(i, of: set.ships.count), a = arrival(i)
            guard a > 0.01 else { continue }
            let at = p.at + SIMD2(side * 330, -150) * k * (1 - a)
            // La que acaba de soltar una bomba se ilumina un instante
            let last = script.bombs.last { shooter($0) == i && t >= $0.hitAt - $0.flight && t < $0.hitAt - $0.flight + 0.14 }
            let flash = last.map { Float(1 - (t - $0.hitAt + $0.flight) / 0.14) } ?? 0
            if a < 0.97 { streak(from: at + SIMD2(side * 330, -150) * k * min(0.5, (1 - a) * 1.4), to: at, width: p.half * 0.16, color: SIMD3(0.35, 0.8, 1), a: 0.6 * (1 - a)) }
            image(tex, at: at, half: SIMD2(p.half, p.half * Float(tex.height) / Float(tex.width)), rot: side * -0.05 * sin(Float(t) * 0.8 + Float(i)), a: min(1, a * 1.6), flash: flash * 0.14, mirror: !set.fromLeft)
        }
    }

    private func shooter(_ b: BattleBomb) -> Int { set.ships.isEmpty ? b.id : (b.id * 5 + b.id / 7) % set.ships.count }

    // MARK: Bombas

    private func muzzle(_ b: BattleBomb) -> SIMD2<Float> { ship(shooter(b)) + SIMD2(-side * 10, 12) * k }

    /// Dónde revienta: en el suelo, en el escudo o en la estructura (las que fallan le pasan por el lado).
    private func impact(_ b: BattleBomb) -> SIMD2<Float> {
        if structure {
            let p = SIMD2(Float(b.point.x), Float(b.point.y)) / 170
            return b.effect == .miss ? c + SIMD2(-side * (0.75 + 0.3 * abs(p.x)), 0.45 + 0.5 * p.y) * r : c + p * r * 0.38
        }
        let n = target(b), lift: Float = b.effect == .shield ? Self.shell : 1
        return c + SIMD2(n.x, n.y) * r * lift
    }

    private static let shell: Float = 1.07

    private mutating func bomb(_ b: BattleBomb) {
        let d = t - b.hitAt
        let tone = b.biological ? Self.germ : SIMD3<Float>(1, 0.72, 0.35)
        if d < 0 {
            let p = Float(1 + d / b.flight), a = muzzle(b), z = impact(b)
            let bend = SIMD2(-side * 0.10, -0.22) * r * (0.4 + Self.noise(b.id, 6))
            func at(_ x: Float) -> SIMD2<Float> { let q = x * (0.45 + 0.55 * x), m = (a + z) / 2 + bend; return (1 - q) * (1 - q) * a + 2 * (1 - q) * q * m + q * q * z }
            if p < 0.3 { glow(at: a, size: 13 * k, color: tone, a: 0.8 * (1 - p / 0.3)) }
            let near = 1.35 - 0.6 * p   // se aleja de la cámara
            streak(from: at(max(0, p - 0.24)), to: at(p), width: 3.4 * k * near, color: tone, a: 0.85)
            glow(at: at(p), size: 7.5 * k * near, color: tone, a: 0.95)
            return
        }
        let q = impact(b)
        switch b.effect {
        case .shield:
            glow(at: q, size: 30 * k, color: Self.shieldTone, a: max(0, 1 - Float(d) / 0.28))
            if d < 0.7 {
                let n = target(b), x = d / 0.7
                decal(FXMask.ripple.rawValue, n, angle: 0.05 + 0.30 * Self.ease(x), rot: Float(b.id), color: Self.shieldTone, a: 0.85 * Float(1 - x), lift: Self.shell)
            }
        case .miss where structure:
            burst(at: q, normal: nil, since: b.hitAt, seed: b.id, power: 0.55, germs: b.biological)
        case .ground, .miss:
            if structure { burst(at: q, normal: nil, since: b.hitAt, seed: b.id, power: 0.9 * b.power, germs: b.biological); return }
            let n = turned(target(b), since: b.hitAt)
            guard n.z > 0.02 else { return }
            burst(at: c + SIMD2(n.x, n.y) * r, normal: n, since: b.hitAt, seed: b.id, power: b.effect == .miss ? 0.6 : b.power, germs: b.biological)
        }
    }

    /// Lo que queda en el suelo: la quemadura, su rescoldo o la nube tóxica que se estanca.
    private mutating func mark(_ b: BattleBomb) {
        let d = t - b.hitAt
        guard d >= 0, b.effect == .ground || b.effect == .miss else { return }
        let n = turned(target(b), since: b.hitAt)
        let s = (b.effect == .miss ? 0.6 : b.power) * (0.85 + 0.3 * Self.noise(b.id, 1)), rot = Float(b.id) * 1.3
        if b.biological {
            guard b.effect == .ground else { return }
            let grow = Self.ease(d / 2.6)
            decal(FXMask.smoke.rawValue, n, angle: (0.07 + 0.15 * grow) * s, rot: rot + Float(d) * 0.05, color: Self.germ * 0.62, a: 0.75 * Self.ramp(d, 0, 0.3) * (1 - 0.6 * Self.ramp(d, 2, 9)), add: 0.25)
            decal(FXMask.wisp.rawValue, n, angle: (0.05 + 0.13 * grow) * s, rot: -rot, color: Self.germ, a: 0.6 * Self.ramp(d, 0, 0.3) * (1 - 0.8 * Self.ramp(d, 1.5, 7)))
            return
        }
        if !gas {
            let a = Self.ramp(d, 0, 0.25)
            decal(FXMask.puff.rawValue, n, angle: 0.115 * s, rot: rot, color: SIMD3(0.03, 0.02, 0.02), a: 0.66 * a, add: 0)
            decal(FXMask.disc, n, angle: 0.062 * s, color: SIMD3(0.02, 0.015, 0.015), a: 0.72 * a, add: 0)
        }
        // La luz del golpe sobre el terreno y el rescoldo
        decal(FXMask.disc, n, angle: 0.30 * s, color: Self.fire, a: 0.62 * Float(exp(-d * 2.6)))
        decal(FXMask.puff.rawValue, n, angle: 0.058 * s, rot: -rot, color: SIMD3(1, 0.33, 0.07), a: (gas ? 0.4 : 0.95) * Float(exp(-d / 2.4)))
        if d < 0.95 {
            decal(FXMask.wave.rawValue, n, angle: (0.03 + 0.20 * Self.ease(d / 0.95)) * s, rot: rot, color: SIMD3(1, 0.76, 0.46), a: 0.8 * Float(pow(1 - d / 0.95, 1.4)))
        }
    }

    /// Explosión: destello, bola de fuego, humo que sube y chispas. `normal`: la del suelo; nil, en el espacio.
    private mutating func burst(at p: SIMD2<Float>, normal n: SIMD3<Float>?, since at: TimeInterval, seed: Int, power: Float, germs: Bool = false) {
        let d = t - at
        guard d >= 0, d < 2.4 else { return }
        let s = 27 * k * power * (0.85 + 0.3 * Self.noise(seed, 1)), up = n.map { SIMD2($0.x, $0.y) } ?? SIMD2(0, 0), rot = Float(seed) * 2.1
        let hot = germs ? SIMD3<Float>(0.75, 1, 0.45) : SIMD3(1, 0.84, 0.52), cool = germs ? Self.germ * 0.7 : SIMD3<Float>(0.95, 0.30, 0.06)
        // Humo, detrás del fuego
        if d > 0.08, !germs {
            for i in 0..<2 {
                let x = (d - 0.08 - Double(i) * 0.12) / 1.9
                guard x > 0, x < 1 else { continue }
                let lift = up * r * (0.015 + 0.07 * Self.ease(x)) + SIMD2(Self.noise(seed, 20 + i) - 0.5, Self.noise(seed, 22 + i) - 0.5) * s * 0.7
                let z = s * (0.75 + 0.95 * Self.ease(x))
                haze.append(FXQuad(center: p + lift, half: SIMD2(z, z), rot: rot + Float(i) * 2 + Float(x) * 0.6, tex: FXMask.smoke.rawValue, add: 0, color: SIMD4(0.13, 0.11, 0.10, 0.62 * Self.ramp(x, 0, 0.12) * Float(1 - x))))
            }
        }
        // Bola de fuego: blanca, naranja y roja
        let x = d / (germs ? 0.55 : 0.8)
        if x < 1 {
            let mix = Self.ramp(x, 0.05, 0.7), tone = hot * (1 - mix) + cool * mix, z = s * (0.42 + 0.72 * Self.ease(x * 1.3)), a = 1 - Self.ramp(x, 0.3, 1)
            let q = p + up * r * 0.02 * Float(x)
            sprite(.fire, at: q, size: z, rot: rot + Float(x) * 0.5, color: tone, a: a)
            sprite(.puff, at: q, size: z * 0.92, rot: -rot - Float(x) * 0.7, color: tone * SIMD3(1, 0.85, 0.7), a: a * 0.8)
            if germs { sprite(.wisp, at: q, size: z * 1.3, rot: rot, color: Self.germ, a: a * 0.7) }
        }
        // Destello
        if d < 0.2 {
            let a = Float(1 - d / 0.2)
            glow(at: p, size: s * 2.1, color: germs ? Self.germ : SIMD3(1, 0.74, 0.42), a: a)
            sprite(.flare, at: p, size: s * 2.9, color: hot, a: a * 0.8)
        }
        // Chispas
        for i in 0..<(germs ? 4 : 8) {
            let life = 0.32 + 0.3 * Double(Self.noise(seed, 30 + i)), x = d / life
            guard x < 1 else { continue }
            let h = Self.noise(seed, 40 + i) * 2 * .pi, dir = simd_normalize(SIMD2(cos(h), sin(h)) + up * 0.9 + SIMD2(0.001, 0)), far = s * (1.1 + 1.6 * Self.noise(seed, 50 + i)) * Self.ease(x)
            let q = p + dir * (s * 0.2 + far)
            streak(from: q - dir * s * 0.42 * Float(1 - x * 0.5), to: q, width: 1.5 * k, color: germs ? Self.germ : Self.fire, a: 0.95 * Float(1 - x))
        }
    }

    // MARK: Defensas

    /// Mientras quedan tropas en tierra, las baterías disparan contra las naves que bombardean.
    private mutating func flak() {
        guard !structure, !set.ships.isEmpty else { return }
        let gap = 0.13, life = 0.5, now = Int(floor((t - set.start) / gap))
        for i in max(0, now - Int(life / gap) - 1)...max(0, now) {
            let at = set.start + Double(i) * gap, d = (t - at) / life
            guard d > 0, d < 1.35, Self.noise(i, 61) < 0.62, script.silencedAt.map({ at < $0 }) ?? true, script.bombs.contains(where: { $0.hitAt > at - 0.9 && $0.hitAt - $0.flight < at }) else { continue }
            let n = turned(Self.normal(side * (0.12 + 0.62 * Self.noise(i, 62)), -0.62 + 0.8 * Self.noise(i, 63)), since: at)
            let a = c + SIMD2(n.x, n.y) * r, z = post(Int(Self.noise(i, 64) * 0.999 * Float(set.ships.count)), of: set.ships.count).at + SIMD2(Self.noise(i, 65) - 0.5, Self.noise(i, 66) - 0.5) * 95 * k
            let x = Float(min(1, d)), q = a + (z - a) * x, tone = SIMD3<Float>(1, 0.55, 0.32)
            if d < 1 { streak(from: a + (z - a) * max(0, x - 0.09), to: q, width: 1.7 * k, color: tone, a: 0.85) }
            if d < 0.2 { glow(at: a, size: 8 * k, color: tone, a: Float(1 - d / 0.2)) }
            if d >= 1 { glow(at: z, size: 9 * k, color: tone, a: Float(1.35 - d) * 2) }
        }
    }

    // MARK: Escudo

    private mutating func shield() {
        guard !structure, let first = script.shield.first else { return }
        let now = script.shield.last { $0.at <= t } ?? first
        let fell = now.left <= 0 ? t - now.at : -1
        guard fell < 0.9 else { return }
        for b in script.bombs.reversed() where b.effect == .shield && t >= b.hitAt && t < b.hitAt + 1.4 {
            hits.append(SIMD4(target(b), Float(t - b.hitAt)))
            if hits.count == 12 { break }
        }
        let R = r * Self.shell
        add(FXQuad(center: c, half: SIMD2(R * 1.1, R * 1.1), tex: FXMask.hex.rawValue, kind: FXQuad.Kind.shield.rawValue, color: SIMD4(Self.shieldTone, 1),
                   dir: SIMD4(now.left > 0 ? 0.55 + 0.45 * Float(now.left) : 0.6, Float(fell < 0 ? -1 : fell / 0.9), Float(hits.count), 0), ball: SIMD4(c.x, c.y, R, 0)))
    }

    // MARK: Desembarco

    private mutating func invasion(_ l: AssaultScript.Landing) {
        let mine = Self.rgb(set.attackerHex), theirs = Self.rgb(set.defenderHex)
        // Los que atacan bajan de su lado; la ciudad queda enfrente
        let zone = Self.normal(side * 0.40, -0.16), city = Self.normal(-side * 0.18, 0.14)
        func spot(_ base: SIMD3<Float>, _ i: Int, _ spread: Float) -> SIMD3<Float> {
            let a = Float(i) * 2.399963, q = spread * sqrt((Float(i) + 0.4) / 9)
            return turned(Self.normal(base.x + cos(a) * q, base.y + sin(a) * q), since: l.at)
        }
        func px(_ n: SIMD3<Float>) -> SIMD2<Float> { c + SIMD2(n.x, n.y) * r }
        let d = t - l.at, stop = l.end?.at ?? .infinity, after = t - stop, won = l.end?.won == true
        let lost = (l.losses.filter { !$0.attacker && $0.at <= t }.count, l.losses.filter { !$0.attacker }.count)
        let push = won ? max(Self.ramp(after, 0, 0.8), lost.1 > 0 ? Float(lost.0) / Float(lost.1) * 0.7 : 0) : lost.1 > 0 ? 0.35 * Float(lost.0) / Float(lost.1) : 0
        // Los que pierden van quedando arrinconados
        let gone = l.losses.filter { $0.attacker && $0.at <= t }.count, corner: Float = won || l.end == nil ? 1 : 1 - 0.45 * Float(gone) / Float(max(1, l.losses.filter { $0.attacker }.count))
        let front = simd_normalize(zone + (city - zone) * push)

        // Territorio de cada bando
        if d > 0 {
            let on = Self.ramp(d, 0, 0.4), hold = after > 0 ? 1 - (won ? Self.ramp(after, 0.7, 2) : Self.ramp(after, 0, 0.7)) : 1, n = turned(front, since: l.at), m = turned(city, since: l.at)
            let pulse = 0.85 + 0.15 * sin(Float(t) * 6)
            let theirHold = won ? 1 - Self.ramp(after, 0, 0.5) : 1 - Self.ramp(after, 0.7, 2)
            decal(FXMask.disc, m, angle: 0.36 * (1 - 0.8 * push), color: theirs, a: 0.5 * on * theirHold)
            decal(FXMask.wave.rawValue, m, angle: 0.30 * (1 - 0.7 * push), rot: -Float(t) * 0.1, color: theirs, a: 0.7 * on * theirHold)
            decal(FXMask.disc, n, angle: (0.29 + 0.32 * push) * corner, color: mine, a: 0.50 * on * hold * pulse)
            decal(FXMask.wave.rawValue, n, angle: (0.27 + 0.30 * push) * corner, rot: Float(t) * 0.1, color: mine, a: 0.75 * on * hold)
        }
        // Combate: trazadoras en los dos sentidos hasta que se decide
        if d > 0.1, after < 0 {
            let gap = 0.045, now = Int(floor(d / gap))
            for i in max(2, now - 5)...max(2, now) {
                let x = Float((d - Double(i) * gap) / 0.2)
                guard x > 0, x < 1 else { continue }
                let ours = Self.noise(i, 71) < 0.5, a = px(spot(front, Int(Self.noise(i, 72) * 8), 0.14)), b = px(spot(city, Int(Self.noise(i, 73) * 8), 0.15))
                let (p, q) = ours ? (a, b) : (b, a), jitter = SIMD2(Self.noise(i, 74) - 0.5, Self.noise(i, 75) - 0.5) * 14 * k
                streak(from: p + (q + jitter - p) * max(0, x - 0.3), to: p + (q + jitter - p) * x, width: 1.8 * k, color: (ours ? mine : theirs) * 0.6 + 0.4, a: 1)
                if x < 0.35 { glow(at: p, size: 6 * k, color: SIMD3(1, 0.8, 0.5), a: 0.9) }
            }
        }
        for (i, x) in l.losses.enumerated() where t >= x.at && t < x.at + 2.4 {
            let n = spot(x.attacker ? front : city, i, 0.16)
            decal(FXMask.disc, n, angle: 0.12, color: Self.fire, a: 0.55 * Float(exp(-(t - x.at) * 3)))
            burst(at: px(n), normal: n, since: x.at, seed: i * 3 + 11, power: 0.6)
        }
        // Transportes: salen de detrás de las naves, se encienden al entrar en la atmósfera y se posan
        for i in 0..<min(9, l.transports) {
            let start = l.at - AssaultScript.Landing.descent + Double(i) * 0.05, x = Float((t - start) / (AssaultScript.Landing.descent - 0.05))
            guard x > 0 else { continue }
            let n = spot(zone, i, 0.17), z = px(n), a = c + SIMD2(side * (1.62 - 0.05 * Float(i)), -(0.62 + 0.115 * Float(i))) * r
            if x < 1 {
                let m = (a + z) / 2 + SIMD2(-side * 0.02, -0.26) * r
                func at(_ v: Float) -> SIMD2<Float> { let q = v * (1.7 - 0.7 * v); return (1 - q) * (1 - q) * a + 2 * (1 - q) * q * m + q * q * z }
                let p = at(x), size = (42 - 30 * x) * k, heat = Self.ramp(Double(x), 0.42, 0.62) * (1 - Self.ramp(Double(x), 0.86, 1))
                streak(from: at(max(0, x - 0.10)), to: p, width: size * 0.22, color: SIMD3(0.4, 0.8, 1), a: 0.45 * (1 - heat))
                if heat > 0 { streak(from: at(max(0, x - 0.22)), to: p + simd_normalize(z - a) * size * 0.55, width: size * 0.62, color: SIMD3(1, 0.45, 0.14), a: 0.95 * heat) }
                if let tex = set.transport.flatMap({ art[$0] }) { image(tex, at: p, half: SIMD2(size, size), a: min(1, x * 8), flash: heat * 0.25, mirror: !set.fromLeft) }
                if heat > 0 { glow(at: p + simd_normalize(z - a) * size * 0.4, size: size * 0.9, color: SIMD3(1, 0.6, 0.25), a: 0.7 * heat) }
            } else {
                let e = t - start - AssaultScript.Landing.descent + 0.05, hold = after > 0 && !won ? 1 - Self.ramp(after, 0, 0.5) : 1
                if e < 0.7 { decal(FXMask.wave.rawValue, n, angle: 0.02 + 0.08 * Self.ease(e / 0.7), color: SIMD3(1, 0.9, 0.75), a: 0.7 * Float(1 - e / 0.7)) }
                glow(at: z, size: 6.5 * k, color: mine, a: 0.95 * hold)
            }
        }
        // Desenlace: la marca de quien se queda con el planeta lo recorre entero
        guard after > 0 else { return }
        let n = turned(won ? front : city, since: l.at), tone = won ? mine : theirs
        for i in 0..<2 {
            let x = (after - Double(i) * 0.22) / 1.3
            if x > 0, x < 1 { decal(FXMask.ripple.rawValue, n, angle: 0.1 + (won ? 1.4 : 0.55) * Self.ease(x), rot: Float(i), color: tone, a: 0.95 * Float(1 - x)) }
        }
        if won {
            decal(FXMask.disc, SIMD3(0, 0, 1), angle: 1.5, color: mine, a: 0.30 * Self.ramp(after, 0.1, 0.9))
        } else {
            for i in 0..<5 { burst(at: px(spot(front, i, 0.13)), normal: spot(front, i, 0.13), since: stop + Double(i) * 0.09, seed: i * 13 + 5, power: 0.7) }
        }
    }

    static func rgb(_ hex: String) -> SIMD3<Float> {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0xFFFFFF
        return SIMD3(Float(v >> 16 & 255), Float(v >> 8 & 255), Float(v & 255)) / 255
    }

    // MARK: Cuadro

    /// `hull`: la estructura ya dibujada, con su media anchura en píxeles.
    mutating func build(hull: (tex: MTLTexture, half: Float)?) {
        var ground = 0   // hasta aquí, lo que el humo tapa
        if let hull {
            let hit = script.bombs.last { $0.effect == .ground && t >= $0.hitAt && t < $0.hitAt + 0.35 }.map { Float(1 - (t - $0.hitAt) / 0.35) } ?? 0
            image(hull.tex, at: c + SIMD2(sin(Float(t) * 70), cos(Float(t) * 83)) * 2.2 * k * hit, half: SIMD2(hull.half, hull.half), flash: hit * 0.05)
            ground = quads.count
        } else {
            let marks = script.bombs.suffix(140)
            for b in marks where t >= b.hitAt { mark(b) }
            ground = quads.count
            if let fell = script.fellAt, t > fell { collapse(t - fell) }
        }
        flak()
        for b in script.bombs where t >= b.hitAt && t < b.hitAt + 2.4 { bomb(b) }
        if let fell = script.fellAt, t > fell, structure { blast(since: fell) }
        shield()
        for l in script.landings { invasion(l) }
        fleet()
        for b in script.bombs where t < b.hitAt && t > b.hitAt - b.flight { bomb(b) }
        quads.insert(contentsOf: haze, at: ground)
        for i in batches.indices where batches[i].start >= ground && i > 0 { batches[i].start += haze.count }
    }

    /// La colonia desaparece: incendios por todas partes y un velo de polvo que se queda.
    private mutating func collapse(_ d: Double) {
        let R = r
        add(FXQuad(center: c, half: SIMD2(R, R), kind: FXQuad.Kind.veil.rawValue, add: 0, color: SIMD4(0.36, 0.30, 0.26, 0.72 * Self.ramp(d, 0.1, 1.6)),
                   ball: SIMD4(c.x, c.y, R, PlanetSpin.frozen ? 0 : Float((t - set.start) * 1.6 * PlanetSpin.degreesPerSecond * .pi / 180))))
        for i in 0..<7 {
            let at = t - d + Double(i) * 0.07, a = Float(i) * 2.399963, q: Float = i == 0 ? 0 : 0.5, n = turned(Self.normal(cos(a) * q, sin(a) * q), since: at)
            guard t > at, n.z > 0 else { continue }
            let e = t - at
            decal(FXMask.disc, n, angle: 0.5, color: Self.fire, a: 0.6 * Float(exp(-e * 2)))
            if e < 1.1 { decal(FXMask.wave.rawValue, n, angle: 0.05 + 0.55 * Self.ease(e / 1.1), rot: a, color: SIMD3(1, 0.7, 0.4), a: 0.75 * Float(1 - e / 1.1)) }
            burst(at: c + SIMD2(n.x, n.y) * r, normal: n, since: at, seed: i * 7 + 3, power: 1.5)
        }
    }

    /// La estructura revienta: explosiones por el casco, el estallido y su onda.
    private mutating func blast(since at: TimeInterval) {
        for i in 0..<7 {
            let a = Float(i) * 2.399963, q: Float = i == 0 ? 0 : 0.34
            burst(at: c + SIMD2(cos(a), sin(a)) * r * q, normal: nil, since: at + Double(i) * 0.08, seed: i * 7 + 3, power: i == 0 ? 3.6 : 1.7)
        }
        let d = t - at
        if d < 0.35 { glow(at: c, size: r * 1.7, color: SIMD3(1, 0.8, 0.55), a: Float(1 - d / 0.35)) }
        if d < 1.2 {
            let x = d / 1.2, z = r * (0.2 + 1.5 * Self.ease(x))
            add(FXQuad(center: c, half: SIMD2(z, z * 0.42), rot: -0.2, tex: FXMask.wave.rawValue, color: SIMD4(1, 0.72, 0.42, 0.85 * Float(1 - x))))
        }
        for i in 0..<26 {
            let life = 0.7 + 1.1 * Double(Self.noise(i, 81)), x = d / life
            guard x < 1 else { continue }
            let h = Self.noise(i, 82) * 2 * .pi, dir = SIMD2(cos(h), sin(h) * 0.8), q = c + dir * r * (0.15 + (0.5 + Self.noise(i, 83)) * Self.ease(x))
            streak(from: q - dir * r * 0.10 * Float(1 - x), to: q, width: 2.4 * k, color: Self.fire, a: Float(1 - x))
        }
    }
}

// MARK: - Vista

struct AssaultStage: NSViewRepresentable {
    let setup: AssaultSetup
    let script: AssaultScript
    /// Hora actual, en el mismo reloj que las bombas. Con `paused` no corre.
    let clock: () -> TimeInterval
    var paused = false

    /// Puntos que ocupa: caben los anillos y las naves que llegan.
    static let size = CGSize(width: 1440, height: 860)
    /// Radio del planeta y media anchura de una estructura, en puntos.
    static let planet: CGFloat = 234, structure: CGFloat = 190

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PassiveSpinMTKView {
        AssaultRenderer.prepare()
        let v = PassiveSpinMTKView(frame: .zero, device: PlanetSpinRenderer.shared?.device)
        v.colorPixelFormat = .bgra8Unorm
        v.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        v.preferredFramesPerSecond = MooPrefs.frameRateCap
        v.observeFrameRateCap()
        v.autoResizeDrawable = false   // lo fija draw(in:)
        v.delegate = context.coordinator
        return v
    }

    func updateNSView(_ v: PassiveSpinMTKView, context: Context) {
        let c = context.coordinator
        c.stage = self
        c.view = v
        c.load()
        v.isPaused = paused
        v.enableSetNeedsDisplay = paused
        if paused { v.needsDisplay = true }
    }

    static func dismantleNSView(_ v: PassiveSpinMTKView, coordinator: Coordinator) { v.isPaused = true }

    final class Coordinator: NSObject, MTKViewDelegate, OffscreenRenderable {
        fileprivate var stage: AssaultStage?
        private var art: [String: MTLTexture] = [:]
        private var model: AssaultModel?
        private var asked: String?
        fileprivate weak var view: MTKView?
        /// MOO_ASSAULT_AT=S,S… (capturas): cada captura muestra S segundos después del primer impacto; la última se repite.
        private var strip = (ProcessInfo.processInfo.environment["MOO_ASSAULT_AT"] ?? "").split(separator: ",").compactMap { Double($0) }

        @MainActor fileprivate func load() {
            guard let set = stage?.setup, let gpu = AssaultRenderer.shared else { return }
            for icon in Set(set.ships.map(\.icon) + [set.transport].compactMap { $0 }) where art[icon] == nil {
                art[icon] = AssetCatalog.shared.image(relativePath: icon, styled: false)?.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap(gpu.art)
            }
            if let name = set.model, asked != name {
                asked = name
                Task {
                    model = await Task.detached(priority: .userInitiated) { UncheckedBox(value: gpu.model(name)) }.value.value
                    if let view, view.isPaused { view.needsDisplay = true }
                }
            }
        }
        private struct UncheckedBox: @unchecked Sendable { let value: AssaultModel? }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            MainActor.assumeIsolated {
                // Hasta 2880 px de ancho: en una pantalla más grande no se nota y la GPU no alcanzaría los 60 cuadros
                let px = view.convertToBacking(view.bounds.size), k = min(1, 2880 / max(1, px.width)), size = CGSize(width: (px.width * k).rounded(), height: (px.height * k).rounded())
                if view.drawableSize != size { view.drawableSize = size }
                guard let stage, let queue = PlanetSpinRenderer.shared?.queue, let drawable = view.currentDrawable, let cb = queue.makeCommandBuffer() else { return }
                encode(to: drawable.texture, t: stage.clock(), in: cb)
                cb.present(drawable)
                cb.commit()
            }
        }

        @MainActor private func encode(to target: MTLTexture, t: TimeInterval, in cb: MTLCommandBuffer) {
            guard let stage, let spin = PlanetSpinRenderer.shared else { return }
            let set = stage.setup, script = stage.script, size = SIMD2(Float(target.width), Float(target.height)), c = size / 2
            if art.isEmpty { load() }
            let unit = size.x / Float(AssaultStage.size.width)   // píxeles por punto del diseño
            var hull: (tex: MTLTexture, half: Float)?
            if let model, let gpu = AssaultRenderer.shared {
                let fell = script.fellAt.map { t - $0 } ?? -1, hits = script.bombs.filter { $0.effect == .ground && $0.hitAt <= t }, last = hits.last.map { t - $0.hitAt } ?? 9
                var pose = AssaultRenderer.Pose(yaw: 0.6 + (PlanetSpin.frozen ? 0 : Float((t - set.start) * 0.11)), damage: hits.isEmpty ? 0 : fell > 0 ? 1 : min(1, 0.4 + 0.15 * Float(hits.count)), heat: Float(max(0, 1 - last / 6)), time: PlanetSpin.frozen ? 0 : Float(t - set.start))
                if fell > 0.12 {
                    pose.wreck = Float(0.95 * (1 - exp(-(fell - 0.12) * 1.1)))
                    pose.heat = Float(1.8 * exp(-fell * 0.9))
                    pose.light = Float(1 - min(1, max(0, (fell - 0.9) / 1.9)))   // los restos se pierden en la oscuridad
                }
                let half = Float(AssaultStage.structure) * unit * 1.75
                hull = gpu.draw(model, pose: pose, side: Int(half * 2), in: cb).map { ($0, half) }
            }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
            if let skin = set.skin, let (tex, flags) = spin.texture(biomeKey: skin) {
                // Detrás de una estructura el planeta va más grande, corrido y a media luz
                let a = ColonySwfAssets.atmosphereRGB(for: skin.lowercased()), glow = PlanetSpin.glow(skin, at: CACurrentMediaTime()), ring = PlanetSpin.ring(skin)
                let far = set.model != nil, R = Float(AssaultStage.planet) * unit * (far ? ring > 0 ? 0.92 : 1.25 : 1)
                let at = far ? c + SIMD2(set.fromLeft ? 1 : -1, 1) * (ring > 0 ? 190 : 240) * unit : c
                let turn = PlanetSpin.frozen ? 0 : Float(((t - set.start) * PlanetSpin.degreesPerSecond / 360).truncatingRemainder(dividingBy: 1) * 2 * .pi)
                spin.encode(enc, viewport: size, items: [(tex, SpinInstance(center: at, radius: R, phase: PlanetSpin.face(skin) + turn, atm: SIMD3(a.0, a.1, a.2), alpha: far ? 0.45 : 1, flags: flags,
                                                                           reach: ring > 0 ? 2.32 : glow > 0 ? 1.55 : 1 / 0.9, glow: glow, tilt: PlanetSpin.tilt(skin), ring: ring))])
            }
            if let gpu = AssaultRenderer.shared {
                var f = AssaultFrame(set: set, script: script, t: t, c: c, r: Float(set.model != nil ? AssaultStage.structure : AssaultStage.planet) * unit, k: unit, tilt: set.skin.map(PlanetSpin.tilt) ?? 0,
                                     gas: set.skin.map { PlanetSpin.giant($0) > 0 } ?? false, art: art)
                f.build(hull: hull)
                gpu.encode(enc, f.quads, batches: f.batches, hits: f.hits, viewport: size, time: Float(t - set.start))
            }
            enc.endEncoding()
        }

        func renderOffscreen(_ view: MTKView, scale: CGFloat, colorSpace: CGColorSpace) -> CGImage? {
            MainActor.assumeIsolated {
                guard let stage, let spin = PlanetSpinRenderer.shared, let cb = spin.queue.makeCommandBuffer() else { return nil }
                var t = stage.clock()
                let first = ([stage.script.bombs.first?.hitAt, stage.script.landings.first?.at].compactMap { $0 }).min()
                if let first, !strip.isEmpty { t = first + (strip.count > 1 ? strip.removeFirst() : strip[0]) }
                let w = Int((view.bounds.width * scale).rounded()), h = Int((view.bounds.height * scale).rounded())
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
                d.usage = .renderTarget
                d.storageMode = .shared
                guard w > 0, h > 0, let tex = spin.device.makeTexture(descriptor: d) else { return nil }
                encode(to: tex, t: t, in: cb)
                cb.commit()
                cb.waitUntilCompleted()
                var px = [UInt8](repeating: 0, count: w * h * 4)
                tex.getBytes(&px, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
                return CGDataProvider(data: Data(px) as CFData).flatMap {
                    CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
                }
            }
        }
    }
}
