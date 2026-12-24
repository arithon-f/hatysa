import SwiftUI

// MARK: - Animación del daño en la pantalla de resultado de combate (SWFCombat.OnStepTick / SWFCombatFleet.OnTacticalStep)
//
// El original reproduce los pasos del motor uno a uno: cada paso marca un impacto (OnHit), baja la barra de casco y la
// de escudo (SetHealth / SetShield) y deja la nave en gris al destruirla (blackAndWhite); el asalto a colonia descuenta
// bombas, marines o población y baja el escudo planetario. Al terminar aparece el resultado («Victory» / «Defeat»).
//
// Los pasos vienen del servidor (MpBattleDto.steps): en el autoresuelto estadístico son solo las naves destruidas, en
// el orden intercalado que sorteó el motor con la semilla del combate. El motor no registra el daño de las naves que
// sobreviven: esos impactos se reparten en la línea de tiempo con un sorteo determinista según el combate (combatId).

/// Una nave de la pantalla: lado, plano y posición dentro del grupo.
struct CombatTileKey: Hashable {
    let attacker: Bool
    let blueprintId: Int
    let index: Int
}

/// Estado visible de una nave en un momento de la animación.
struct CombatShipState: Equatable {
    var health: CGFloat
    var shield: CGFloat
    var destroyed: Bool
    /// Valores antes del último impacto (las barras bajan desde ahí) y momento del impacto.
    var fromHealth: CGFloat
    var fromShield: CGFloat
    var hitAt: TimeInterval = -10
    /// Casco perdido en el último impacto (0…1) para la cifra flotante.
    var lastLoss: CGFloat = 0
}

@MainActor
final class CombatAnimation: ObservableObject {
    struct Step {
        let attacker: Bool
        let identifier: String
        let tile: CombatTileKey?
        let health: CGFloat
        let shield: CGFloat?
        let invading: Bool
    }

    /// Duración del destello del impacto y de la bajada de las barras.
    static let hitDuration: TimeInterval = 0.45

    let battle: MpBattleDto
    let steps: [Step]
    let plan: BattlePlan
    /// Doble velocidad, elegida en la animación.
    @Published var fast = false { willSet { rebase() } }
    @Published private(set) var applied = 0
    @Published private(set) var finished = true
    @Published private(set) var ships: [CombatTileKey: CombatShipState] = [:]
    /// Asalto a colonia: unidades perdidas hasta ahora por «A:<id>» / «D:<id>» y escudo planetario por lado.
    @Published private(set) var colonyLost: [String: Int] = [:]
    @Published private(set) var colonyShield: [Bool: CGFloat] = [:]
    /// «Bombarding» / «Invading» mientras dura el asalto (SWFCombatColony.SetAttackLabel).
    @Published private(set) var attackLabel: String?
    /// Detenida por MOO_BATTLE_ANIM_STOP o MOO_BATTLE_ANIM_AT.
    @Published private(set) var frozen = false
    /// Tiempo de la batalla (0 = aparecen las naves) en el instante `since`. Todo lo que se dibuja depende solo de él.
    private var base: TimeInterval = 0
    private var since: TimeInterval = 0
    private var firedShots = 0
    /// Hasta cuándo ya sonaron los lanzamientos, los desembarcos y el derrumbe del asalto.
    private var heardAt: TimeInterval = 0
    private var lastShotSound: TimeInterval = -1
    /// Un menú opaco (Cargar, menú principal…) tapa la pantalla: los pasos y sus sonidos esperan hasta destaparla.
    private var covered = false

    private var initial: [CombatTileKey: CombatShipState] = [:]
    private var initialShield: [Bool: CGFloat] = [:]
    private var finals: [CombatTileKey: CombatShipState] = [:]
    private var task: Task<Void, Never>?
    /// MOO_BATTLE_ANIM_STOP=N: la animación se detiene tras N pasos (capturas del arnés a mitad del combate).
    private let stopAt: Int? = ProcessInfo.processInfo.environment["MOO_BATTLE_ANIM_STOP"].flatMap(Int.init)
    /// MOO_BATTLE_ANIM_AT=S: se detiene en el segundo S de la batalla.
    private let stopTime: TimeInterval? = ProcessInfo.processInfo.environment["MOO_BATTLE_ANIM_AT"].flatMap(Double.init)

    init(battle: MpBattleDto) {
        self.battle = battle
        let isColony = battle.kind == "colony"
        var initial: [CombatTileKey: CombatShipState] = [:]
        var finals: [CombatTileKey: CombatShipState] = [:]
        var byShipId: [Int: CombatTileKey] = [:]
        var tilesByGroup: [String: [CombatTileKey]] = [:]
        for (attacker, side) in [(true, battle.attacker), (false, battle.defender)] {
            for group in side.groups {
                for (i, ship) in group.ships.enumerated() {
                    let key = CombatTileKey(attacker: attacker, blueprintId: group.blueprintId, index: i)
                    let start = CGFloat(min(1, max(0, ship.startHealth)))
                    let shield: CGFloat = ship.hasShield ? 1 : 0
                    initial[key] = CombatShipState(health: start, shield: shield, destroyed: false, fromHealth: start, fromShield: shield)
                    let endH = ship.destroyed ? 0 : CGFloat(min(1, max(0, ship.endHealth)))
                    let endS = ship.destroyed ? 0 : CGFloat(min(1, max(0, ship.endShield)))
                    finals[key] = CombatShipState(health: endH, shield: endS, destroyed: ship.destroyed, fromHealth: endH, fromShield: endS)
                    if ship.id >= 0 { byShipId[ship.id] = key }
                    tilesByGroup["\(attacker):\(group.blueprintId)", default: []].append(key)
                }
            }
        }

        // Pasos reales del motor, en orden; los informes sin ID de nave se asignan a una nave del grupo que termina destruida
        var real: [Step] = []
        var touched = Set<CombatTileKey>()
        var anonymousUsed = Set<CombatTileKey>()
        for s in battle.steps ?? [] {
            var tile: CombatTileKey?
            if !isColony {
                if s.shipId >= 0, let k = byShipId[s.shipId] {
                    tile = k
                } else if let bp = Int(s.identifier),
                          let k = tilesByGroup["\(s.onAttacker):\(bp)"]?.first(where: {
                              finals[$0]?.destroyed == true && !touched.contains($0) && !anonymousUsed.contains($0) }) {
                    tile = k
                    anonymousUsed.insert(k)
                }
                guard let tile else { continue }
                touched.insert(tile)
            }
            real.append(Step(attacker: s.onAttacker, identifier: s.identifier, tile: tile, health: CGFloat(min(1, max(0, s.health))),
                             shield: s.shield >= 0 ? CGFloat(s.shield) : nil, invading: s.invading))
        }

        // Naves cuyo estado final cambia sin pasos del motor (daño de las sobrevivientes): impactos repartidos con un
        // sorteo determinista según el combate
        var rng = CombatRandom(seed: UInt64(bitPattern: battle.combatId) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(battle.nodeId))
        var keyed: [(Double, Step)] = real.enumerated().map { (Double($0.offset) + 0.5, $0.element) }
        let span = Double(max(real.count, 1))
        if !isColony {
            for key in finals.keys.sorted(by: { ($0.attacker ? 0 : 1, $0.blueprintId, $0.index) < ($1.attacker ? 0 : 1, $1.blueprintId, $1.index) })
            where !touched.contains(key) {
                guard let a = initial[key], let z = finals[key] else { continue }
                let loss = a.health - z.health
                guard z.destroyed || loss > 0.01 || a.shield - z.shield > 0.01 else { continue }
                let hits = z.destroyed ? 1 + Int(rng.next() * 2) : min(3, 1 + Int(loss * 4))
                let times = (0..<hits).map { _ in rng.next() * span }.sorted()
                for (h, t) in times.enumerated() {
                    let f = CGFloat(h + 1) / CGFloat(hits)
                    let last = h == hits - 1
                    let hp = last ? z.health : a.health - (a.health - max(z.health, 0.05)) * f * 0.85
                    keyed.append((t, Step(attacker: key.attacker, identifier: "\(key.blueprintId)", tile: key,
                                          health: z.destroyed && last ? 0 : hp, shield: a.shield - (a.shield - z.shield) * f, invading: false)))
                }
            }
        }
        steps = keyed.sorted { $0.0 < $1.0 }.map(\.1)
        self.finals = finals

        plan = BattlePlan(battle: battle, steps: steps, rng: &rng)
        self.initial = initial
        ships = finals
        // El escudo planetario parte de su valor previo al primer impacto
        for atk in [true, false] {
            let hs = real.filter { $0.attacker == atk && $0.identifier == "COMBAT_RESULT_SHIELD" }.map(\.health)
            guard let first = hs.first else { continue }
            initialShield[atk] = hs.count > 1 ? min(1, first + max(0, first - hs[1])) : min(1, first + 0.25)
        }
    }

    // MARK: Reloj

    func time(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        covered || frozen || finished ? base : base + (uptime - since) * (fast ? 2 : 1)
    }

    /// Antes de cambiar la velocidad o de parar: lo transcurrido queda sumado.
    private func rebase() {
        let now = ProcessInfo.processInfo.systemUptime
        base = time(at: now)
        since = now
    }

    /// Reproduce la batalla desde el principio.
    func play() {
        guard finished, !steps.isEmpty else { return }
        fputs("[combate] animación de \(steps.count) pasos, \(plan.shots.count + plan.assault.bombs.count) disparos (\(String(format: "%.1f", plan.end)) s)\n", stderr)
        applied = 0
        firedShots = 0
        heardAt = 0
        lastShotSound = -1
        ships = initial
        colonyShield = initialShield
        colonyLost = [:]
        frozen = false
        base = 0
        since = ProcessInfo.processInfo.systemUptime
        finished = false
        task = Task { [weak self] in
            while let self, !Task.isCancelled, !self.finished {
                self.advance()
                if self.frozen { return }
                try? await Task.sleep(for: .milliseconds(12))
            }
        }
    }

    private func advance() {
        let t = time()
        while firedShots < plan.shots.count, plan.shots[firedShots].fireAt <= t {
            let w = plan.shots[firedShots].weapon
            firedShots += 1
            if t - lastShotSound > 0.14, !w.sound.isEmpty { AudioManager.shared.play("TSND_\(w.sound)_FIRE"); lastShotSound = t }
        }
        for sound in plan.assault.sounds(from: heardAt, to: t, model: battle.assaultModel) where t - lastShotSound > 0.14 || !sound.hasSuffix("_FIRE") {
            AudioManager.shared.play(sound)
            if sound.hasSuffix("_FIRE") { lastShotSound = t }
        }
        heardAt = t
        while applied < steps.count, plan.stepAt[applied] <= t {
            applyNext()
            if let stopAt, applied >= stopAt { freeze(at: plan.stepAt[applied - 1] + 0.15); return }
        }
        if let stopTime, t >= stopTime { freeze(at: stopTime); return }
        if t >= plan.end { fputs("[combate] animación terminada\n", stderr); finish() }
    }

    private func freeze(at t: TimeInterval) { base = t; frozen = true }

    /// SKIP TO THE RESULT: deja el estado final, que ya venía del servidor.
    func skip() {
        guard !finished else { return }
        task?.cancel()
        finish()
    }

    func stop() { task?.cancel() }

    /// Lo fija PostTurnBattleView según `GameStore.mapaTapado`.
    func setCovered(_ value: Bool) {
        guard value != covered else { return }
        rebase()
        covered = value
        if !finished { fputs("[combate] animación \(value ? "en pausa (menú opaco encima)" : "reanudada") en el paso \(applied)/\(steps.count)\n", stderr) }
    }

    /// Unidades perdidas hasta ahora en un renglón del asalto (nil sin animación: se usa el dato final).
    func colonyLostSoFar(attacker: Bool, identifier: String) -> Int? {
        finished ? nil : colonyLost["\(attacker ? "A" : "D"):\(identifier)"] ?? 0
    }

    private func applyNext() {
        let step = steps[applied], now = plan.stepAt[applied]
        applied += 1
        let playerLoss = step.attacker == battle.playerIsAttacker
        if battle.kind == "colony" {
            attackLabel = step.invading ? "Invading" : "Bombarding"
            if step.identifier == "COMBAT_RESULT_SHIELD" {
                colonyShield[step.attacker] = step.health
            } else {
                colonyLost["\(step.attacker ? "A" : "D"):\(step.identifier)", default: 0] += 1
            }
            // SWFCombat.PlayCombatSound("BOMBARD", identifier, isAttacker)
            let id = step.identifier.replacingOccurrences(of: "COMBAT_RESULT_", with: "")
            if !id.hasSuffix("_BOMBS") {
                AudioManager.shared.play("SOUND_COMBAT_BOMBARD_\(id)" + (id == "ARMOR" ? "" : playerLoss ? "_PLAYER_LOSS" : "_ENEMY_LOSS"))
            }
            return
        }
        guard let tile = step.tile, var s = ships[tile], !s.destroyed else { return }
        s.fromHealth = displayedHealth(s, now: now)
        s.fromShield = displayedShield(s, now: now)
        s.lastLoss = max(0, s.fromHealth - step.health)
        s.health = step.health
        if let sh = step.shield { s.shield = min(1, max(0, sh)) }
        s.destroyed = step.health <= 0
        if s.destroyed { s.shield = 0 }
        s.hitAt = now
        ships[tile] = s
        // SWFCombatFleet.OnStep / OnTacticalStep: SOUND_COMBAT_SHIP_HIT o _DESTROYED, con la variante de pérdida propia o enemiga
        AudioManager.shared.play("SOUND_COMBAT_SHIP_\(s.destroyed ? "DESTROYED" : "HIT")_\(playerLoss ? "PLAYER_LOSS" : "ENEMY_LOSS")")
        if s.destroyed, let hull = Self.bigHulls[flagTypes[tile.blueprintId] ?? ""] { AudioManager.shared.play("TSND_\(hull)_EXPLOSION") }
    }

    /// Los cascos grandes suman la explosión propia del original.
    private static let bigHulls = ["battleship": "BATTLESHIP", "battlecruiser": "BATTLESHIP", "dreadnought": "TITAN", "titan": "TITAN", "doomstar": "DOOMSTAR", "defense_large": "STARBASE"]
    private lazy var flagTypes: [Int: String] = Dictionary((battle.attacker.groups + battle.defender.groups).map { ($0.blueprintId, $0.flagType) }, uniquingKeysWith: { a, _ in a })

    private func finish() {
        finished = true
        attackLabel = nil
        ships = finals
        colonyLost = [:]
        colonyShield = [:]
    }

    /// Casco que le queda a un lado, como fracción del que traía (barra de la animación).
    func hull(attacker: Bool, now: TimeInterval) -> CGFloat {
        let mine = ships.filter { $0.key.attacker == attacker }
        let total = mine.keys.reduce(0) { $0 + (initial[$1]?.health ?? 0) }
        return total > 0 ? mine.values.reduce(0) { $0 + displayedHealth($1, now: now) } / total : 0
    }

    // MARK: Valores dibujados (las barras bajan en hitDuration desde el valor anterior)

    func progress(_ s: CombatShipState, now: TimeInterval) -> CGFloat {
        CGFloat(min(1, max(0, (now - s.hitAt) / (Self.hitDuration * 0.6))))
    }

    func displayedHealth(_ s: CombatShipState, now: TimeInterval) -> CGFloat {
        let p = progress(s, now: now)
        return s.fromHealth + (s.health - s.fromHealth) * (1 - (1 - p) * (1 - p))
    }

    func displayedShield(_ s: CombatShipState, now: TimeInterval) -> CGFloat {
        let p = progress(s, now: now)
        return s.fromShield + (s.shield - s.fromShield) * (1 - (1 - p) * (1 - p))
    }

    /// Intensidad del destello del impacto (1 → 0).
    func flash(_ s: CombatShipState, now: TimeInterval) -> CGFloat {
        let t = now - s.hitAt
        guard t >= 0, t < Self.hitDuration else { return 0 }
        return CGFloat(1 - t / Self.hitDuration)
    }
}
