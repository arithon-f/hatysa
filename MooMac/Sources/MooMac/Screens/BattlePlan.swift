import SwiftUI

// MARK: - Coreografía de la batalla
//
// El motor solo entrega qué nave recibe cada golpe. Aquí se decide, siempre igual para el mismo combate, quién dispara, con
// qué arma de las que lleva su diseño y cuándo. Los disparos de relleno (al escudo o que fallan) no cambian ningún dato.

struct BattleWeapon {
    enum Kind { case bolt, beam, missile, torpedo, fighter }
    let kind: Kind
    let color: Color
    /// TSND_<sound>_FIRE y _HIT_SHIELD del original.
    let sound: String
    /// Segundos entre el disparo y el golpe.
    var flight: TimeInterval {
        switch kind {
        case .bolt: 0.28
        case .beam: 0.22
        case .missile: 0.95
        case .torpedo: 0.8
        case .fighter: 1.1
        }
    }

    /// «laser_cannon:TacticalLaser» del servidor; nulo si no se usa contra naves (bombas) o no dispara.
    @MainActor init?(_ raw: String) {
        let p = raw.split(separator: ":").map(String.init)
        guard p.count == 2, !p[0].hasSuffix("_bomb"), p[0] != "death_spores" else { return nil }
        switch p[1] {
        case "TacticalLaser": kind = .bolt
        case "TacticalBeam": kind = .beam
        case "TacticalMissile": kind = .missile
        case "TacticalTorpedo": kind = .torpedo
        case "TacticalFighter": kind = .fighter
        default: return nil
        }
        color = Color(hex: Self.colors[p[0]] ?? Self.fallback(kind).color)
        let own = p[0].uppercased()
        sound = AudioManager.shared.has("TSND_\(own)_FIRE") ? own : Self.fallback(kind).sound
    }

    private static let colors: [String: String] = [
        "laser_cannon": "#FF5A4A", "mass_driver": "#FFE9B0", "neutron_blaster": "#7CFF9A", "graviton_beam": "#B48CFF", "phasors": "#FFA14D",
        "gauss_cannon": "#A8D8FF", "disruptor_cannon": "#6BFFC8", "mauler_device": "#FF6BD0",
        "fusion_beam": "#FF9A3D", "ion_pulse_beam": "#5CC8FF", "plasma_cannon": "#8CFF6B", "death_ray": "#FF4D88", "stellar_converter": "#FFF3C4",
        "particle_beam": "#7FA8FF", "proton_torpedo": "#5CA8FF", "antimatter_torpedo": "#E07BFF", "plasma_torpedo": "#7DFF8A", "quantum_torpedo": "#FFD36B",
    ]

    private static func fallback(_ k: Kind) -> (color: String, sound: String) {
        switch k {
        case .bolt: ("#FF5A4A", "LASER_CANNON")
        case .beam: ("#FF9A3D", "FUSION_BEAM")
        case .missile: ("#FFB45C", "ZEON_MISSILE")
        case .torpedo: ("#5CA8FF", "PROTON_TORPEDO")
        case .fighter: ("#CFE4FF", "")   // el original no trae la clave de despegue
        }
    }
}

struct BattleShot: Identifiable {
    enum Effect { case hull, shield, miss }
    let id: Int
    let from: CombatTileKey
    let to: CombatTileKey
    let weapon: BattleWeapon
    let hitAt: TimeInterval
    let effect: Effect
    /// −1…1: curva de los misiles, desvío de los que fallan y punto del casco donde pega.
    let spread: CGFloat
    var fireAt: TimeInterval { hitAt - weapon.flight }
}

/// Una bomba sobre un planeta o una estructura (AssaultStage la dibuja).
struct BattleBomb: Identifiable {
    enum Effect { case ground, shield, miss }
    let id: Int
    let hitAt: TimeInterval
    let effect: Effect
    /// Lo que tarda en caer.
    var flight: TimeInterval = 0.55
    var biological = false
    /// Tamaño de la explosión: las que derriban un edificio son más grandes.
    var power: Float = 1
    /// Ángulo áureo: puntos repartidos sin repetirse, dentro del disco.
    var point: CGPoint {
        let a = Double(id) * 2.399963, r = 40 + CGFloat((id * 37) % 130)
        return CGPoint(x: r * cos(a), y: r * sin(a))
    }
}

struct BattlePlan {
    /// Las naves llegan antes de que empiece el fuego.
    static let intro: TimeInterval = 1.2
    let stepAt: [TimeInterval]
    let end: TimeInterval
    private(set) var shots: [BattleShot] = []
    private(set) var assault = AssaultScript()
    private(set) var weapons: [Int: [BattleWeapon]] = [:]

    @MainActor init(battle: MpBattleDto, steps: [CombatAnimation.Step], rng: inout CombatRandom) {
        let n = Double(max(steps.count, 1))
        guard battle.kind != "colony" else {
            // Como SWFCombatColony, más rápido mientras más pasos (0,3 / máx(1, mín(pasos/20, 8))); los cortos se alargan para que se vean
            let pace = max(0.3 / max(1, min(n / 20, 8)), min(0.55, 2.4 / n)), raid = battle.colony
            var at: [TimeInterval] = [], t: TimeInterval = 1.2
            for (i, s) in steps.enumerated() {
                // Entre la última bomba y las primeras bajas en tierra bajan los transportes
                if s.invading, i == 0 || !steps[i - 1].invading {
                    let down = i == 0 ? 1.4 : t + AssaultScript.Landing.descent - 0.3
                    assault.landings.append(.init(at: down, transports: raid?.troopTransportsUsed ?? 1))
                    t = down + 0.35
                }
                at.append(t)
                t += pace
            }
            stepAt = at
            for (i, s) in steps.enumerated() {
                let id = s.identifier.replacingOccurrences(of: "COMBAT_RESULT_", with: "")
                let effect: BattleBomb.Effect
                if s.invading {
                    assault.landings[assault.landings.count - 1].losses.append((at[i], s.attacker))
                    continue
                } else if id.hasSuffix("_BOMBS") {
                    // La bomba gastada: el paso siguiente dice qué golpeó. Si no hay, no acertó
                    guard i + 1 >= steps.count || steps[i + 1].identifier == s.identifier else { continue }
                    effect = .miss
                } else {
                    effect = id.contains("SHIELD") ? .shield : id.contains("MISS") ? .miss : .ground
                }
                if effect == .shield {
                    if assault.shield.isEmpty { assault.shield.append((-1, 1)) }
                    assault.shield.append((at[i], Double(s.health)))
                }
                assault.bombs.append(BattleBomb(id: i, hitAt: at[i], effect: effect, biological: id.contains("BIOLOGICAL") || ((battle.steps ?? []).indices.contains(i) ? battle.steps?[i].author : nil)?.contains("BIOLOGICAL") == true,
                                                power: id == "STRUCTURES" ? 1.35 : 1))
            }
            // Las baterías callan cuando cae el último defensor
            let troops = battle.defender.items.filter { $0.identifier.hasSuffix("_MARINES") || $0.identifier.hasSuffix("_ARMOR") }.reduce(0) { $0 + $1.quantity }
            let fallen = steps.indices.filter { !steps[$0].attacker && (steps[$0].identifier.hasSuffix("_MARINES") || steps[$0].identifier.hasSuffix("_ARMOR")) }
            assault.silencedAt = troops == 0 ? 0 : fallen.count >= troops ? at[fallen[troops - 1]] : nil
            let last = at.last ?? 0
            if !assault.landings.isEmpty { assault.landings[assault.landings.count - 1].end = (last + 0.2, raid?.colonyInvaded == true) }
            if raid?.colonyDestroyed == true { assault.fellAt = last + 0.15 }
            end = last + (assault.landings.isEmpty && assault.fellAt == nil ? 1.3 : 2)
            return
        }
        let fight = min(9, max(4, n * 0.3)), first = Self.intro + 1
        stepAt = steps.indices.map { first + (Double($0) + 0.5) / n * (fight - 1) }
        end = Self.intro + fight + 1.4

        var shielded: [CombatTileKey: Bool] = [:], groupOf: [CombatTileKey: Int] = [:]
        for (attacker, side) in [(true, battle.attacker), (false, battle.defender)] {
            for g in side.groups {
                weapons[g.blueprintId] = (g.weapons ?? []).compactMap { BattleWeapon($0) }
                for (i, s) in g.ships.enumerated() {
                    let k = CombatTileKey(attacker: attacker, blueprintId: g.blueprintId, index: i)
                    shielded[k] = s.hasShield; groupOf[k] = g.blueprintId
                }
            }
        }
        var diesAt: [CombatTileKey: TimeInterval] = [:]
        for (i, s) in steps.enumerated() { if s.health <= 0, let t = s.tile, diesAt[t] == nil { diesAt[t] = stepAt[i] } }
        let all = shielded.keys.sorted { ($0.attacker ? 0 : 1, $0.blueprintId, $0.index) < ($1.attacker ? 0 : 1, $1.blueprintId, $1.index) }
        let armed = all.filter { !(weapons[groupOf[$0] ?? 0] ?? []).isEmpty }
        func alive(_ k: CombatTileKey, at t: TimeInterval) -> Bool { (diesAt[k] ?? .infinity) > t }
        func pick<T>(_ a: [T]) -> T? { a.isEmpty ? nil : a[min(a.count - 1, Int(rng.next() * Double(a.count)))] }
        func add(_ from: CombatTileKey, _ to: CombatTileKey, _ w: BattleWeapon, _ t: TimeInterval, _ e: BattleShot.Effect) {
            shots.append(BattleShot(id: shots.count, from: from, to: to, weapon: w, hitAt: t, effect: e, spread: CGFloat(rng.next() * 2 - 1)))
        }

        // Un disparo por cada golpe del motor
        for (i, s) in steps.enumerated() {
            guard let target = s.tile, (diesAt[target] ?? .infinity) >= stepAt[i] else { continue }
            guard let shooter = pick(armed.filter { $0.attacker != target.attacker && alive($0, at: stepAt[i] - 0.3) }),
                  let w = pick(weapons[groupOf[shooter] ?? 0] ?? []) else { continue }
            add(shooter, target, w, stepAt[i], (s.shield ?? 0) > 0.02 && s.health > 0 ? .shield : .hull)
        }
        // Y el resto del combate: cada nave armada dispara mientras vive, hasta unos 60 disparos entre todas
        let gap = max(1.1, Double(armed.count) * (fight - 0.6) / 60)
        let last = Self.intro + fight
        for k in armed {
            var t = Self.intro + 0.5 + rng.next() * gap
            while t < last {
                defer { t += gap * (0.7 + rng.next() * 0.6) }
                guard let w = pick(weapons[groupOf[k] ?? 0] ?? []) else { break }
                let hit = max(t, Self.intro + 0.15 + w.flight)
                guard alive(k, at: hit - w.flight), let target = pick(all.filter { $0.attacker != k.attacker && alive($0, at: hit + 0.1) }) else { continue }
                add(k, target, w, hit, shielded[target] == true && rng.next() < 0.6 ? .shield : .miss)
            }
        }
        shots.sort { $0.fireAt < $1.fireAt }
    }
}

/// SplitMix64: el mismo combate se ve siempre igual.
struct CombatRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
}
