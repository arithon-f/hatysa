import Metal
import simd

/// Efectos de la batalla: disparos, rayos, impactos, explosiones, escudos y nubes. El renderizador le entrega un encoder ya abierto,
/// después de dibujar fondo y naves, con la profundidad cargada; aquí nada escribe profundidad.
///
/// Qué efecto toca en cada momento sale de `looks` y `events` de fx.json; cómo se ve cada uno lo resuelve FXPlayer.
@MainActor
final class TacticalFX {
    /// Punto de una nave, en el mundo: cañón más cercano al objetivo, centro o punto de daño. Lo pone el renderizador, que conoce los modelos.
    var muzzle: (_ ship: Int, _ toward: SIMD3<Float>) -> SIMD3<Float>? = { _, _ in nil }

    let player: FXPlayer
    private let field: TacticalField
    private let looks: [String: [String: Any]]
    private let weapons: [String: [String: Any]]
    private let deaths: [String: [Any]]
    private let events: [String: Any]
    private let obstacles: [String: Any]
    private var listening = true

    init(device: MTLDevice, field: TacticalField, color: MTLPixelFormat, depth: MTLPixelFormat, samples: Int) throws {
        self.field = field
        player = try FXPlayer(device: device, color: color, depth: depth, samples: samples)
        let raw = player.library.raw
        looks = raw["looks"] as? [String: [String: Any]] ?? [:]
        weapons = Dictionary((raw["weapons"] as? [String: [String: Any]] ?? [:]).values.compactMap { w in (w["model"] as? String).map { ($0, w) } }, uniquingKeysWith: { a, _ in a })
        deaths = raw["ships"] as? [String: [Any]] ?? [:]
        events = raw["events"] as? [String: Any] ?? [:]
        obstacles = raw["obstacles"] as? [String: Any] ?? [:]
        for o in field.objects.values { create(o.info) }
        field.onFrame.append { [weak self] f, gone in self?.receive(f, gone) }
    }

    // MARK: Estado de cada proyectil

    private final class Shot {
        enum Phase { case waiting, flying, closing, passing, done }
        let info: TacticalCreated, look: [String: Any], weapon: [String: Any]
        let shown: Bool
        let heavy, overloaded, enveloping, fragment: Bool
        var phase = Phase.waiting
        var travel: FXInstance?
        var extras: [FXInstance] = []       // blindaje, interferencia y sobrecarga, pegados al proyectil
        var atMuzzle: [FXInstance] = []
        var head = SIMD3<Float>(), way = SIMD3<Float>(1, 0, 0), from = SIMD3<Float>()
        var offset = SIMD3<Float>(), offsetRun: Float = 1
        var length: Float = 0
        var clock: Float = 0
        var hit: TacticalHit?
        /// Punto de la nave al que va este disparo, para que una andanada no pegue toda en el mismo lugar (−1…1 por eje).
        let spread: SIMD3<Float>
        var beam: (surface: SIMD3<Float>?, at: Float, reach: Float) = (nil, 0, 0)

        init(_ info: TacticalCreated, _ look: [String: Any], _ weapon: [String: Any], shown: Bool, spread: SIMD3<Float>) {
            self.info = info; self.look = look; self.weapon = weapon; self.shown = shown; self.spread = spread
            let mods = info.mods ?? []
            heavy = mods.contains("modifier_heavy_mount"); overloaded = mods.contains("modifier_overloaded")
            enveloping = mods.contains("modifier_enveloping"); fragment = mods.contains("fragment")
        }
        func effect(_ slot: String) -> String? { (heavy || overloaded ? look[slot + "HM"] as? String : nil) ?? look[slot] as? String }
        var kind: String { look["class"] as? String ?? "" }
        var speed: Float { max((weapon["maxVelocity"] as? NSNumber)?.floatValue ?? 30, 5) }
    }

    private var shots: [Int: Shot] = [:]
    /// Los proyectiles que ya no existen en el motor pero todavía se apagan en pantalla.
    private var leftovers: [Shot] = []
    /// Reparto de las andanadas: una de cada tantas, como el original (`launchRate`).
    private var volleys: [String: Float] = [:]

    // MARK: Efectos pegados a una nave

    private struct Attached {
        let effect: FXInstance, ship: Int
        /// En los ejes de la nave: lugar, giro y, si va en el escudo, su tamaño.
        var place: FXPlace
        var shield = false
        var key = ""
        /// Crece o se encoge: hora de inicio y si se va.
        var growth: (since: Float, leaving: Bool)?
    }
    private var attached: [Attached] = []
    private var nextSpark: [Int: Float] = [:]
    private var hullSeen: [Int: Float] = [:]
    private struct Mine { var parts: [FXInstance]; let places: [SIMD3<Float>] }
    private var mines: [Int: Mine] = [:]
    private var pending: [(at: Float, name: String, place: FXPlace)] = []
    private var seed = FXRandom(state: 77)

    /// Quita todo (batalla cerrada).
    func stop() { listening = false; player.removeAll(); shots = [:]; leftovers = []; attached = []; mines = [:]; pending = [] }

    // MARK: Cuadros del motor

    private func receive(_ f: TacticalFrame, _ gone: [Int: TacticalField.Object]) {
        guard listening else { return }
        for c in f.created { create(c) }
        var primary: Set<Int> = []
        for h in f.hits {
            if let s = shots[h.projectile] {
                if s.kind == "beam" { pulse(s, h) }
                else if primary.insert(h.projectile).inserted, s.hit == nil, s.phase != .done { s.hit = h }
                else { splash(s, h) }
            }
        }
        for s in f.shots { if let shot = shots[s.id] { advance(shot, to: s.state) } }
        for b in f.beams { if let shot = shots[b.id] { advance(shot, to: b.state) } }
        for e in f.events { react(e) }
        for r in f.removed {
            if let s = shots.removeValue(forKey: r.id) {
                if s.phase == .flying || s.phase == .waiting { finish(s) }
                leftovers.append(s)
            } else if let o = gone[r.id] { remove(o, r.reason) }
        }
        for s in f.ships { repairs(s) }
        // Terminada la batalla nadie mueve los disparos que quedaban en el aire
        if f.state == "end" {
            for s in shots.values where s.phase != .done { finish(s); s.travel?.stop(player.time, fade: 0.3); s.travel?.line = nil }
        }
    }

    private func create(_ c: TacticalCreated) {
        switch c.kind {
        case "shot", "beam":
            guard let model = c.model else { return }
            let mods = c.mods ?? [], weapon = weapons[model] ?? [:]
            let pd = mods.contains("modifier_point_defense") ? (weapon["lookPD"] as? String).flatMap { looks[$0] } : nil
            guard let look = pd ?? (weapon["look"] as? String).flatMap({ looks[$0] }) ?? looks[model] else { return }
            shots[c.id] = Shot(c, look, weapon, shown: shows(c), spread: SIMD3(seed.next(), seed.next(), seed.next()) * 2 - 1)
        case "nebula":
            let names = (obstacles["nebula"] as? [String: Any])?["effects"] as? [String] ?? []
            guard !names.isEmpty else { return }
            player.play(names[c.id % names.count], at: FXPlace(p: tacticalPoint(c.pos ?? []), q: simd_quatf(angle: Float(c.id), axis: SIMD3(0, 1, 0)), s: SIMD3(repeating: c.scale?.first ?? 1)))?.opacity = 0.4   // más tenue que el original: tapaba las naves que pasan por dentro
        case "mine":
            guard let m = obstacles["mines"] as? [String: Any], let at = (m["at"] as? [Any])?.compactMap(fxFloats) else { return }
            let centre = tacticalPoint(c.pos ?? []), k = (m["scale"] as? NSNumber)?.floatValue ?? 1
            let places = at.map { centre + SIMD3($0[0], $0[1], $0[2]) }
            var parts = places.compactMap { player.play(m["mine"] as? String, at: FXPlace(p: $0, s: SIMD3(repeating: k))) }
            if c.side != field.setup.playerSide { parts += places.compactMap { player.play(m["activated"] as? String, at: FXPlace(p: $0)) } }   // las ajenas llegan ya activadas
            mines[c.id] = Mine(parts: parts, places: places)
        default: break
        }
    }

    private func shows(_ c: TacticalCreated) -> Bool {
        guard let owner = c.owner else { return true }
        if let parent = shots[owner] { return parent.shown }
        guard let o = field.objects[owner], let d = field.design(o) else { return true }
        let mods = Set(c.mods ?? []), same = d.weapons.filter { $0.key == c.weapon }
        guard let slot = same.first(where: { Set($0.mods) == mods }) ?? same.first, slot.count > 0 else { return true }
        let key = "\(owner)|\(slot.index)", share = min(1, powf(Float(slot.count) + 5, 2.0 / 3).rounded(.up) / Float(slot.count))
        let sum = (volleys[key] ?? 1 - share) + share
        volleys[key] = sum >= 0.999 ? sum - 1 : sum
        return sum >= 0.999
    }

    private func remove(_ o: TacticalField.Object, _ reason: String) {
        if let m = mines.removeValue(forKey: o.info.id) {
            for p in m.parts { p.stop(player.time) }
            guard reason != "expired" else { return }
            let d = obstacles["mines"] as? [String: Any] ?? [:]
            for p in m.places { pending.append((player.time + seed.next() * 0.45, d["explosion"] as? String ?? "", FXPlace(p: p))) }
            player.play(d["destroyed"] as? String, at: FXPlace(p: tacticalPoint(o.info.pos ?? [])))
            return
        }
        for a in attached where a.ship == o.info.id { a.effect.stop(player.time, fade: 0.25) }   // quedan donde estaban y se apagan
        attached.removeAll { $0.ship == o.info.id }
        nextSpark[o.info.id] = nil; hullSeen[o.info.id] = nil
        guard reason == "destroyed" else { return }
        let place = FXPlace(p: o.to.p, q: o.to.rotation)
        if o.info.kind == "obstacle" {
            let model = o.info.model?.lowercased() ?? "", size = model.contains("small") ? "asteroid_small" : model.contains("medium") ? "asteroid_medium" : "asteroid_big"
            let options = (obstacles[size] as? [String: Any])?["models"] as? [[String: Any]]
            player.play(options?.first?["destroyed"] as? String, at: place)
        } else if let name = Self.explosion(field.design(o), deaths) { player.play(name, at: place) }
    }

    /// Muerte que le toca a un modelo de nave: [efecto, segundos, …], con la humana de reserva como hace el original con los modelos.
    static func explosion(_ d: TacticalDesign?, _ deaths: [String: [Any]]) -> String? {
        guard let d else { return nil }
        return (deaths["\(d.race.lowercased())_\(d.model.lowercased())"] ?? deaths["human_\(d.model.lowercased())"])?.first as? String ?? "FX_Generic_Destroyed_Frigate"
    }

    private func react(_ e: TacticalEvent) {
        guard let id = e.ship, let o = field.objects[id], field.isVisible(o) else { return }
        let scale = SIMD3(repeating: field.design(o)?.visualScale ?? 1)
        switch e.type {
        case "ftl_warmup": attach(events["ftlWarmup"] as? String, to: id, FXPlace(s: scale), key: "ftl")
        case "ftl_start":
            for a in attached where a.ship == id && a.key == "ftl" { a.effect.stop(player.time) }
            player.play(events["ftlStart"] as? String, at: FXPlace(p: e.to.map(tacticalPoint) ?? o.from.p, q: o.from.rotation, s: scale))
        case "ftl_end": player.play(events["ftlEnd"] as? String, at: FXPlace(p: e.to.map(tacticalPoint) ?? o.to.p, q: o.to.rotation, s: scale))
        case "matrix_shield", "energy_absorber":
            let name = events[e.type == "matrix_shield" ? "matrixShield" : "energyAbsorber"] as? String
            for k in attached.indices where attached[k].ship == id && attached[k].key == e.type { attached[k].growth = (player.time, true) }
            if e.on ?? true { attach(name, to: id, FXPlace(), shield: true, key: e.type, growing: true) }
        default: break
        }
    }

    /// El motor no avisa de la reparación automática: se nota en que el casco sube.
    private func repairs(_ s: TacticalShipRow) {
        defer { hullSeen[s.id] = s.hull }
        guard let before = hullSeen[s.id], s.hull > before + 0.004, let o = field.objects[s.id], o.info.kind == "ship", field.isVisible(o), let d = field.design(o) else { return }
        guard !attached.contains(where: { $0.ship == s.id && $0.key == "repair" }) else { return }
        let table = events["repair"] as? [String: String] ?? [:], hull = d.hull.replacingOccurrences(of: "hull_", with: "")
        attach(table[hull] ?? table["cruiser"], to: s.id, FXPlace(), key: "repair", lasting: 3)
    }

    // MARK: Proyectiles

    private func advance(_ s: Shot, to state: Int) {
        guard s.shown, s.phase == .waiting || s.phase == .flying else { return }
        if state >= 2, s.phase == .waiting, s.atMuzzle.isEmpty, state == 2 {
            // Una nave enemiga oculta no delata que está cargando
            let hidden = s.info.owner.flatMap { field.objects[$0] }.map { !field.isVisible($0) } ?? false
            if !hidden, let p = muzzlePoint(s), let w = player.play(s.effect("warmup"), at: FXPlace(p: p, q: aim(s, from: p))) {
                w.end = min(w.end, player.time + (w.def.ttl ?? 3))   // se apaga a su hora aunque ya haya disparado
                s.atMuzzle.append(w)
            }
        }
        if state >= 4, s.phase == .waiting { fire(s) }
        if state >= 16, s.phase == .flying { land(s, state) }
    }

    private func target(_ s: Shot) -> SIMD3<Float> {
        if let t = s.info.target, let p = field.pose(t)?.p { return p }
        return s.info.to.map(tacticalPoint) ?? s.head + s.way * 10
    }
    private func aim(_ s: Shot, from p: SIMD3<Float>) -> simd_quatf {
        let d = target(s) - p
        return simd_length(d) > 0.01 ? Self.facing(simd_normalize(d)) : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    }
    private func muzzlePoint(_ s: Shot) -> SIMD3<Float>? {
        guard let id = s.info.owner, let o = field.objects[id] else { return s.fragment ? field.pose(s.info.id)?.p : nil }
        guard o.info.isVessel else { return field.pose(o).p }
        let reach = field.design(o)?.shieldSize.map { ($0.max() ?? 2) } ?? 2
        return muzzle(id, target(s) + s.spread * reach) ?? field.pose(o).p
    }

    private func fire(_ s: Shot) {
        s.phase = .flying
        guard let o = field.objects[s.info.id] else { return }
        let still = ["blackhole", "plasmaweb", "lightningfield", "pulsar"].contains(s.kind)
        // Lo que queda quieto usa el lugar nuevo: antes de dispararse el motor manda uno sin sentido
        let raw = s.kind == "beam" ? o.beam?.origin ?? o.to.p : still ? o.to.p : field.pose(o).p
        let from = still ? raw : muzzlePoint(s) ?? raw
        s.from = from; s.head = from
        s.way = o.info.kind == "beam" ? Self.unit(target(s) - from) : o.to.rotation.act(SIMD3(1, 0, 0))
        s.offset = from - raw
        s.offsetRun = max(min(simd_distance(target(s), raw) * 0.6, 14), 0.5)
        let gun = still ? muzzlePoint(s) : from
        let flash = s.fragment ? s.look["flashMIRV"] as? String ?? s.effect("flash") : s.effect("flash")
        if let gun {
            if let f = player.play(flash, at: FXPlace(p: gun, q: aim(s, from: gun))) { s.atMuzzle.append(f) }
            if let f = player.play(s.look["flashConstant"] as? String, at: FXPlace(p: gun, q: aim(s, from: gun))) { s.atMuzzle.append(f) }
        }
        let hull = s.info.owner.flatMap { field.objects[$0] }.flatMap { field.design($0)?.hullClass } ?? 1
        switch s.kind {
        case "rammingimpact": return
        case "pulsar", "lightningfield":
            let k = Float(max(hull, 1)) * ((s.weapon["visualScale"] as? NSNumber)?.floatValue ?? 1)
            s.travel = player.play(s.effect("travel"), at: FXPlace(p: from, s: SIMD3(repeating: k)))
        case "blackhole", "plasmaweb": s.travel = player.play(s.effect("travel"), at: FXPlace(p: from))
        case "torpedo":
            s.travel = player.play(s.look["travel"] as? String, at: FXPlace(p: from, q: Self.facing(s.way)))
            if s.overloaded, let e = player.play(s.look["travelHM"] as? String, at: s.travel?.place ?? FXPlace(p: from)) { s.extras.append(e) }
        case "missile" where s.fragment: s.travel = player.play(s.look["travelMIRV"] as? String ?? s.look["travel"] as? String, at: FXPlace(p: from, q: Self.facing(s.way)))
        default:
            s.travel = player.play(s.kind == "missile" ? s.look["travel"] as? String : s.effect("travel"), at: FXPlace(p: from, q: Self.facing(s.way)))
            for (mod, slot) in [("modifier_heavy_armor", "travelHA"), ("modifier_eccm", "travelECCM")] where s.info.mods?.contains(mod) == true && s.kind == "missile" {
                if let e = player.play(s.look[slot] as? String, at: s.travel?.place ?? FXPlace(p: from)) { s.extras.append(e) }
            }
        }
        if s.travel?.end != .infinity { s.travel?.end = max(s.travel?.end ?? 0, player.time + 1) }
    }

    /// El motor da el proyectil por terminado: pegó, falló, lo derribaron o se partió en fragmentos.
    private func land(_ s: Shot, _ state: Int) {
        switch s.kind {
        case "beam", "blackhole", "plasmaweb", "lightningfield", "pulsar": finish(s)
        case "rammingimpact": ram(s); finish(s)
        case "anticloakingdevice":
            let area = s.info.area ?? (s.weapon["splashArea"] as? NSNumber)?.floatValue ?? 30
            player.play(s.look["area"] as? String, at: FXPlace(p: s.head, s: SIMD3(repeating: area / 2)))
            finish(s)
        default:
            if let h = s.hit { s.phase = h.missed ? .passing : .closing; s.clock = 0 }
            else {
                let split = s.info.mods?.contains("modifier_mirv") == true && !s.fragment && state < 48
                player.play(split ? s.look["destroyedMIRV"] as? String : s.look["destroyed"] as? String, at: FXPlace(p: s.head, q: Self.normal(-s.way)))
                finish(s)
            }
        }
    }

    private func finish(_ s: Shot) {
        s.phase = .done; s.clock = 0
        let fade: Float = s.kind == "beam" ? (s.look["fadeTime"] as? NSNumber)?.floatValue ?? 0.25 : s.kind == "blackhole" || s.kind == "plasmaweb" ? 0.6 : 0.5
        // La línea del láser se recoge sola en el punto de impacto
        if s.kind != "laser" { s.travel?.stop(player.time, fade: fade) }
        for e in s.extras + s.atMuzzle { e.stop(player.time, fade: 0.05) }
    }

    private func impact(_ s: Shot, _ h: TacticalHit) {
        if h.onShield { shieldHit(s, h, from: s.head - s.way) }
        else { hullHit(s, h, at: s.head, normal: -s.way) }
        if s.kind != "laser" { player.play(s.look["destroyed"] as? String, at: FXPlace(p: s.head, q: Self.normal(-s.way))) }
        finish(s)
    }

    /// Otras naves alcanzadas por la misma onda.
    private func splash(_ s: Shot, _ h: TacticalHit) {
        guard s.shown, !h.missed, let p = field.pose(h.target)?.p else { return }
        let way = Self.unit(p - h.point)
        if s.kind == "plasmaweb" {
            if let k = attached.firstIndex(where: { $0.ship == h.target && $0.key == "web" }) { attached[k].effect.end = player.time + 1.5 }
            else { attach(looks["plasma_web_damage"]?["travel"] as? String, to: h.target, FXPlace(), key: "web", lasting: 1.5) }
        } else if h.onShield { shieldHit(s, h, from: p - way * 20) }
        else if s.kind != "lightningfield" && s.kind != "pulsar" { hullHit(s, h, at: surface(h.target, from: p - way * 20, shield: false, spread: s.spread).p, normal: -way) }
        else if let own = player.library.effects["FX_beam-IonPulse_damage"]?.name { hullHit(s, h, at: p, normal: -way, name: own) }
    }

    private func pulse(_ s: Shot, _ h: TacticalHit) {
        guard s.shown, !h.missed, field.objects[h.target] != nil else { return }
        if s.phase == .waiting { fire(s) }
        let from = s.info.owner.flatMap { field.pose($0)?.p } ?? s.from, hit = surface(h.target, from: from, shield: h.onShield, spread: s.spread * 0.5)
        s.beam.surface = hit.local
        if h.onShield { shieldHit(s, h, from: from) }
        else { hullHit(s, h, at: hit.p, normal: hit.n) }
        attachWorld(s.look["flashConstant"] as? String, to: h.target, FXPlace(p: hit.p, q: Self.normal(hit.n)))
        if h.onShield { attachWorld(s.look["destroyed"] as? String, to: h.target, FXPlace(p: hit.p, q: Self.normal(hit.n))) }
    }

    private func hullHit(_ s: Shot, _ h: TacticalHit, at p: SIMD3<Float>, normal n: SIMD3<Float>, name: String? = nil) {
        let place = FXPlace(p: p, q: Self.normal(n))
        if s.kind == "torpedo", s.overloaded { attachWorld(s.look["hullHM"] as? String, to: h.target, place) }
        attachWorld(name ?? (s.kind == "torpedo" ? s.look["hull"] as? String : s.effect("hull")), to: h.target, place)
        if s.enveloping { wave(s, h, n) }
    }

    private func shieldHit(_ s: Shot, _ h: TacticalHit, from: SIMD3<Float>) {
        let hit = surface(h.target, from: from, shield: true, spread: s.spread)
        attachWorld(s.look["shield"] as? String, to: h.target, FXPlace(p: hit.p, q: Self.normal(hit.n)))
        let bubbles = events["shieldHit"] as? [String] ?? []
        guard bubbles.count > 1, let o = field.objects[h.target] else { return }
        // La burbuja es media esfera del tamaño del escudo, vuelta hacia el golpe. Muchas juntas no se distinguen: hasta tres por nave
        if attached.reduce(0, { $0 + ($1.ship == h.target && $1.key == "bubble" ? 1 : 0) }) < 3 {
            attach(bubbles[h.shieldDamage > 0.03 ? 0 : 1], to: h.target, FXPlace(q: Self.normal(field.pose(o).rotation.inverse.act(hit.n))), shield: true, key: "bubble")
        }
        if s.enveloping { wave(s, h, hit.n) }
    }

    private func wave(_ s: Shot, _ h: TacticalHit, _ n: SIMD3<Float>) {
        guard let o = field.objects[h.target] else { return }
        attach(s.look["envelop"] as? String, to: h.target, FXPlace(q: Self.normal(field.pose(o).rotation.inverse.act(n))), shield: true, key: "wave")
    }

    private func ram(_ s: Shot) {
        guard let id = s.info.owner, let a = field.pose(id)?.p ?? s.from as SIMD3<Float>? else { return }
        let b = s.info.target.flatMap { field.pose($0)?.p } ?? s.hit?.point ?? a, hull = field.objects[id].flatMap { field.design($0)?.hullClass } ?? 1
        player.play(s.look[hull <= 2 ? "small" : hull <= 4 ? "medium" : "big"] as? String, at: FXPlace(p: (a + b) / 2, q: Self.normal(Self.unit(b - a))))
    }

    /// Dónde toca la nave un disparo que viene de `from`: sobre la elipsoide del escudo, o apenas más adentro si es el casco (más, y la nave taparía el golpe).
    private func surface(_ ship: Int, from: SIMD3<Float>, shield: Bool, spread: SIMD3<Float>) -> (p: SIMD3<Float>, n: SIMD3<Float>, local: SIMD3<Float>) {
        guard let o = field.objects[ship] else { return (from, SIMD3(0, 1, 0), .zero) }
        let pose = field.pose(o), size = shieldSize(o) / 2 * (shield ? 1 : 0.85), q = pose.rotation
        let aim = spread * size * 0.45, start = (q.inverse.act(from - pose.p) - aim) / size, to = -start
        // Esfera unidad con el blanco corrido: basta la primera raíz
        let c = aim / size, a = simd_dot(to, to), b = simd_dot(start + c, to), e = simd_dot(start + c, start + c) - 1
        let k = max(0, (-b - max(b * b - a * e, 0).squareRoot()) / max(a, 1e-6))
        let unit = simd_length(start + c) > 1 ? start + c + to * k : simd_normalize(start + c + SIMD3(1e-4, 0, 0))
        let n = simd_normalize(q.act(simd_normalize(unit / size)))
        return (pose.p + q.act(unit * size), n, unit * size)
    }
    private func shieldSize(_ o: TacticalField.Object) -> SIMD3<Float> {
        let d = field.design(o), s = d?.shieldSize ?? d?.size ?? []
        return s.count == 3 ? simd_max(SIMD3(s[0], s[1], s[2]), SIMD3(repeating: 0.2)) : SIMD3(repeating: 0.7)
    }

    // MARK: Pegados

    @discardableResult
    private func attach(_ name: String?, to ship: Int, _ place: FXPlace, shield: Bool = false, key: String = "", growing: Bool = false, lasting: Float? = nil) -> FXInstance? {
        guard let o = field.objects[ship], let e = player.play(name, at: FXPlace(p: field.pose(o).p)) else { return nil }
        e.end = min(e.end, growing ? .infinity : player.time + (lasting ?? e.def.ttl ?? 3))
        let a = Attached(effect: e, ship: ship, place: place, shield: shield, key: key, growth: growing ? (player.time, false) : nil)
        attached.append(a)
        _ = follow(a)
        return e
    }
    /// Lo mismo, con el lugar dado en el mundo.
    private func attachWorld(_ name: String?, to ship: Int, _ w: FXPlace) {
        guard let o = field.objects[ship] else { player.play(name, at: w); return }
        let pose = field.pose(o), back = pose.rotation.inverse
        attach(name, to: ship, FXPlace(p: back.act(w.p - pose.p), q: back * w.q, s: w.s))
    }

    /// false = ya no hay nada que seguir.
    private func follow(_ a: Attached) -> Bool {
        guard !a.effect.finished, let o = field.objects[a.ship] else { return false }
        let pose = field.pose(o), q = pose.rotation, d = field.design(o)
        a.effect.hidden = !field.isVisible(o)
        if a.shield {
            let c = d?.shieldOffset ?? [], offset = c.count == 3 ? SIMD3(c[0], c[1], -c[2]) : .zero
            var k: Float = 1
            if let g = a.growth {
                let t = min(player.time - g.since, 1), curve = fxFloats(events["growCurve"]) ?? [0, 1]
                k = fxCurve(curve, g.leaving ? 1 - t : t)
                if g.leaving, t >= 1 { a.effect.end = 0; return false }
            }
            a.effect.place = FXPlace(p: pose.p + q.act(offset), q: a.place.q)
            a.effect.hull = (q, shieldSize(o) * max(k, 0.001))
        } else { a.effect.place = FXPlace(p: pose.p + q.act(a.place.p), q: q * a.place.q, s: a.place.s) }
        return true
    }

    // MARK: Cada cuadro de pantalla

    /// `dt` ya trae la velocidad elegida (0 en pausa).
    func update(_ dt: Float, camera: TacticalCamera) {
        guard listening else { return }
        for s in shots.values where s.shown { move(s, dt) }
        for s in leftovers { move(s, dt) }
        leftovers.removeAll { $0.phase == .done && $0.clock > 0.5 }
        attached.removeAll { !follow($0) }
        sparks(camera)
        for p in pending where p.at <= player.time { player.play(p.name, at: p.place) }
        pending.removeAll { $0.at <= player.time }
        // Con la cámara lejos el humo de un misil ocupa pocos píxeles: se emite menos
        // Y con muchísimos a la vez, también: el gasto queda acotado.
        let crowd = powf(min(1, 30_000 / Float(max(player.liveParticles, 1))), 2)
        player.density = max(0.12, min(1, 45 / max(simd_distance(camera.eye, camera.focus), 1)) * crowd)
        player.update(dt)
    }

    func draw(_ encoder: MTLRenderCommandEncoder, camera: TacticalCamera) {
        guard listening else { return }
        player.draw(encoder, view: camera.view, projection: camera.projection, eye: camera.eye)
    }

    private func move(_ s: Shot, _ dt: Float) {
        s.clock += dt
        if s.phase != .done, !s.atMuzzle.isEmpty, let p = muzzlePoint(s) {
            for e in s.atMuzzle { e.place = FXPlace(p: p, q: aim(s, from: p)) }
        }
        if s.kind == "beam" { return moveBeam(s) }
        guard let travel = s.travel else { return }
        let full = (s.look[s.heavy ? "beamLengthHM" : "beamLength"] as? NSNumber)?.floatValue ?? 0
        switch s.phase {
        case .waiting: return
        case .flying:
            guard !["blackhole", "plasmaweb", "lightningfield", "pulsar"].contains(s.kind), let o = field.objects[s.info.id] else { return }
            let pose = field.pose(o), near = max(0, 1 - simd_distance(pose.p, s.from - s.offset) / s.offsetRun)
            let p = pose.p + s.offset * near, step = p - s.head
            s.way = near > 0 && simd_length(step) > 0.02 ? Self.unit(step) : pose.rotation.act(SIMD3(1, 0, 0))
            s.head = p
            s.length = min(full, simd_distance(p, s.from))
        case .closing:
            guard let h = s.hit else { return finish(s) }
            let hit = surface(h.target, from: s.head - s.way * 0.5, shield: h.onShield, spread: s.spread), there = field.objects[h.target] == nil ? h.point : hit.p
            let d = there - s.head, l = simd_length(d), advance = max(s.speed, 20) * dt
            if l <= max(advance, 0.05) || s.clock > 0.6 { s.head = l < 6 ? there : s.head; impact(s, h) }
            else { s.way = d / l; s.head += s.way * advance; s.length = min(full, s.length + advance) }
        case .passing:   // falló: sigue de largo y se apaga
            s.head += s.way * s.speed * dt
            s.length = min(full, s.length + s.speed * dt)
            travel.solid = max(0, 1 - s.clock / 0.45)
            if s.clock > 0.45 {
                if s.kind != "laser" { player.play(s.look["destroyed"] as? String, at: FXPlace(p: s.head, q: Self.normal(-s.way))) }
                s.length = 0; finish(s)
            }
        case .done:
            guard s.kind == "laser", !travel.stopped else { return }
            s.length -= s.speed * dt
            if s.length <= 0 { travel.stop(player.time, fade: 0.01); travel.line = nil; return }
        }
        travel.place = FXPlace(p: s.head, q: Self.facing(s.way))
        for e in s.extras { e.place = travel.place }
        if s.kind == "laser" { travel.line = (s.head, s.head - s.way * max(s.length, 0.02), nil) }
    }

    private func moveBeam(_ s: Shot) {
        guard let travel = s.travel, !travel.stopped, let b = field.objects[s.info.id]?.beam else { return }
        let a = muzzlePoint(s) ?? b.origin
        var end = b.end
        if let t = s.info.target, let o = field.objects[t] {
            if let p = s.beam.surface { let pose = field.pose(o); end = pose.p + pose.rotation.act(p) }
            else if b.state >= 12 { end = surface(t, from: a, shield: (o.ship?.shield ?? 0) > 0, spread: s.spread * 0.5).p }
        }
        var width: SIMD2<Float>?
        if s.info.mods?.contains("modifier_continuous_fire_beams") == true, let c = fxFloats(s.look[s.heavy ? "widthHM" : "width"]) {
            let steps = (s.weapon["weaponSteps"] as? NSNumber)?.floatValue ?? 4, each = (s.weapon["weaponStepDuration"] as? NSNumber)?.floatValue ?? 0.5
            width = SIMD2(repeating: fxCurve(c, s.clock / (steps * each)))
        }
        travel.line = (a, end, width)
        travel.place = FXPlace(p: a, q: Self.facing(Self.unit(end - a)))
    }

    /// Chispas de un casco dañado: ráfagas en puntos de la nave, más seguidas cuanto peor está.
    private func sparks(_ camera: TacticalCamera) {
        guard let d = events["hullDamaged"] as? [String: Any], let from = (d["from"] as? NSNumber)?.floatValue, simd_distance(camera.eye, camera.focus) < 60 else { return }
        for (id, o) in field.objects where o.info.kind == "ship" {
            guard let s = o.ship, 1 - s.hull > from, field.isVisible(o), player.time > nextSpark[id] ?? 0 else { continue }
            nextSpark[id] = player.time + 0.1 + 0.6 * s.hull * (0.5 + seed.next())
            let pose = field.pose(o), toward = pose.p + (seed.direction() + SIMD3(0, 0.6, 0)) * 8
            let p = muzzle(id, toward) ?? surface(id, from: toward, shield: false, spread: .zero).p, back = pose.rotation.inverse
            attach(d["effect"] as? String, to: id, FXPlace(p: back.act(p - pose.p), q: back * Self.normal(Self.unit(p - pose.p))), key: "spark", lasting: 1.5)
        }
    }

    // MARK: Giros

    /// Lleva +X (hacia donde miran los efectos que viajan) a `d`, sin ladearse.
    private static func facing(_ d: SIMD3<Float>) -> simd_quatf {
        simd_quatf(angle: atan2(-d.z, d.x), axis: SIMD3(0, 1, 0)) * simd_quatf(angle: asin(min(max(d.y, -1), 1)), axis: SIMD3(0, 0, 1))
    }
    /// Lleva −Z (por donde salen los conos) a la normal del golpe.
    private static func normal(_ n: SIMD3<Float>) -> simd_quatf {
        facing(n) * simd_quatf(angle: -.pi / 2, axis: SIMD3(0, 1, 0))
    }
    private static func unit(_ v: SIMD3<Float>) -> SIMD3<Float> { let l = simd_length(v); return l > 1e-5 ? v / l : SIMD3(1, 0, 0) }
}
