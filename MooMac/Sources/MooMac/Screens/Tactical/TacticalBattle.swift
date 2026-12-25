import AppKit
import Combine
import simd

// MARK: - Sesión de la batalla dirigida: reloj, órdenes y selección
//
// El motor manda cuadros de 33 ms de batalla. Aquí se piden con un cuadro de adelanto, se van entregando a `TacticalField` al ritmo de
// la pantalla y se mandan las órdenes con el pedido siguiente (en pausa, con un pedido de 0 ticks: el motor las guarda hasta que corra).

/// Cierre de la batalla: lo mismo que devuelven `combat_attack` (`order`) o `battle_retreat_answer` (`turn`).
struct TacticalOutcome: Decodable {
    let battleId: Int
    /// El motor falló y peleó la batalla en automático.
    let aborted: Bool
    let order: FleetOrderResult?
    let turn: EndTurnResult?
}

/// Cuadros del motor en vivo.
struct TacticalServerFeed: TacticalFeed {
    let client: ServerClient
    let battleId: Int
    private struct Answer: Decodable { let frame: TacticalFrame?; let rejected: [TacticalRejected]?; let outcome: TacticalOutcome? }

    func step(ticks: Int, orders: [[String: Any]]) async throws -> TacticalStep {
        var params: [String: Any] = ["battleId": battleId, "ticks": ticks]
        if !orders.isEmpty { params["orders"] = orders }
        let r: Answer = try await client.call("tactical_step", params: params)
        return TacticalStep(frame: r.frame, rejected: r.rejected ?? [], outcome: r.outcome)
    }
}

/// Lo que cambia en cada cuadro de pantalla: solo lo observan las capas que siguen a las naves.
@MainActor
final class TacticalPulse: ObservableObject {
    @Published var frame = 0
}

@MainActor
final class TacticalBattle: ObservableObject {
    /// De dónde salió la batalla: decide qué se hace con el resultado.
    enum Source {
        case attack(params: [String: Any], keepFleet: Int)
        case retreat(RetreatOfferDto)
        case recording
    }
    enum Aim: Equatable { case move, attack, special(String) }
    struct Report: Identifiable {
        enum Tone { case good, ready, bad, info }
        let id = UUID()
        let key: String
        let tone: Tone
        var text: (Int) -> String
        var count = 1
        let place: SIMD3<Float>?
        var born = CACurrentMediaTime()
    }
    enum Leg { case move(SIMD3<Float>), attack(ship: Int) }
    /// Lo ordenado a un escuadrón, en pantalla desde el mismo clic.
    struct Plan { var legs: [Leg]; var tick: Int; var shown = CACurrentMediaTime(); var hold = false }
    /// Botones que cambian de inmediato, hasta que el motor lo confirma.
    struct Override { var tick: Int; var ceaseFire: Bool?; var formation: String?; var automatic: Bool?; var weapons: [Int: Bool] = [:] }
    struct Totals { var ships = 0, defenses = 0, hull: Float = 0 }

    let field: TacticalField
    let camera = TacticalCamera()
    let marks = TacticalMarks()
    let pulse = TacticalPulse()
    let source: Source
    private let feed: TacticalFeed
    /// La batalla terminó en el motor antes de tiempo (falló), o el reloj ya no puede seguir.
    var onOutcome: (TacticalOutcome) -> Void = { _ in }
    var onFailure: (Error) -> Void = { _ in }

    static let speeds: [Double] = [0.5, 1, 2, 4]
    @Published var paused = true { didSet { if paused != oldValue { audio.setPaused(paused) } } }
    @Published var speed: Double = 1
    @Published var captains: Bool
    @Published var aim: Aim?
    @Published private(set) var selection: [Int] = []
    /// Escuadrón enemigo a la vista en el panel.
    @Published private(set) var inspected: Int?
    @Published private(set) var reports: [Report] = []
    @Published private(set) var notice: String?
    /// Se ve el título del final.
    @Published private(set) var over = false
    /// Cerrando: el motor pelea lo que falta o arma el resultado.
    @Published var closing = false
    @Published var menuOpen = false
    @Published var alwaysBars = 0
    /// Avisa a los paneles que el estado cambió, unas diez veces por segundo como mucho.
    @Published private(set) var rev = 0
    @Published private(set) var groups: [Int: Set<Int>] = [:] {
        didSet {
            groupOfShip = [:]
            for (n, g) in groups { for id in g { groupOfShip[id] = min(n, groupOfShip[id] ?? n) } }
        }
    }
    private var groupOfShip: [Int: Int] = [:]
    private(set) var start: [Int: Totals] = [:]
    private(set) var plans: [Int: Plan] = [:]
    private(set) var overrides: [Int: Override] = [:]

    /// Puntero sobre el campo, en puntos de la ventana.
    var pointer: CGPoint?
    var box: CGRect?
    var showAllOrders = false
    var heldArrows = Set<Int>()
    var hoveredWeapon: (ship: Int, range: Float)?

    private var buffer: [TacticalFrame] = []
    private var orders: [(order: TacticalOrder, squadrons: [Int])] = []
    private var busy = false
    private var exhausted = false
    private var elapsed = 0.0
    private var span = 0.0
    private var lastTick: Int
    private var endTick: Int?
    private var endedAt: Double?
    private var selectedShips: Set<Int> = []
    private var refreshAt = 0.0
    private var names: [Int: String] = [:]
    /// Alguno de nuestros escuadrones alcanzó a retirarse.
    private(set) var escaped = false
    private var killers: [Int: Int] = [:]
    private var noticeAt = 0.0
    /// Módulos que disparó el jugador y aún no vuelven a estar listos: los que usan los capitanes no se avisan.
    private var spent: [String: Bool] = [:]
    private var lastGroup: (key: Int, at: Double)?
    private let tickSeconds: Double
    private var framed = false
    /// Naves en el campo (sin cazas ni disparos), para no recorrer todos los objetos en cada cuadro.
    private(set) var fleet: [Int] = []
    private lazy var audio = TacticalAudio(field: field, camera: camera)

    init(setup: TacticalSetup, feed: TacticalFeed, source: Source, captains: Bool) {
        field = TacticalField(setup)
        self.feed = feed
        self.source = source
        self.captains = captains
        tickSeconds = Double(setup.tickMs) / 1000
        lastTick = setup.frame.tick
        field.blend = 1
        start = [0: totals(0), 1: totals(1)]
        remember()
        listShips()
        fillGroups()
        field.onFrame.append { [weak self] in self?.received($0, gone: $1) }
    }

    func opened() { audio.start(); audio.setPaused(true) }
    func closed() { audio.stop() }

    var side: Int { field.setup.playerSide }
    var ended: Bool { endTick != nil }
    var won: Bool { field.frame.winnerSide == side }
    var started: Bool { field.frame.tick > 0 || !paused }
    var enemyName: String { field.setup.sides.first { $0.side != side }?.name ?? "" }

    // MARK: Reloj

    /// Una vez por cuadro de pantalla, antes de dibujar. Devuelve los segundos de batalla que pasaron.
    func tick(_ dt: Float) -> Float {
        let real = Double(min(dt, 0.1))
        if !framed { framed = true; frameAll() }
        if !heldArrows.isEmpty { panWithArrows(Float(real)) }
        var done = 0.0
        if !paused || ended {
            var left = real * (ended ? 1 : speed)
            while left > 0 {
                if span - elapsed > left { elapsed += left; done += left; break }
                done += span - elapsed; left -= span - elapsed
                guard !buffer.isEmpty else { elapsed = span; break }
                let f = buffer.removeFirst()
                span = Double(f.tick - field.frame.tick) * tickSeconds
                elapsed = 0
                field.ingest(f)
            }
            field.blend = span > 0 ? Float(elapsed / span) : 1
            // Después del último cuadro los efectos siguen hasta apagarse
            if ended, exhausted, buffer.isEmpty { done = real }
        }
        request()
        updateMarks()
        let now = CACurrentMediaTime()
        if let t = endedAt, !over, now - t > 3 { over = true }
        if notice != nil, now - noticeAt > 4 { notice = nil }
        if now - refreshAt > 0.1, !paused || ended { refresh() }
        pulse.frame &+= 1
        return Float(done)
    }

    private func request() {
        guard !busy, !exhausted, !closing else { return }
        let running = !paused || ended
        let wanted = speed > 1 && !ended ? 2 : 1
        let need = running && buffer.count < wanted
        guard need || !orders.isEmpty else { return }
        let sent = orders
        orders = []
        busy = true
        let ticks = running ? (ended ? 1 : max(1, Int(speed))) : 0
        Task { [weak self, feed] in
            do {
                let r = try await feed.step(ticks: ticks, orders: sent.map(\.order.body))
                self?.arrived(r, ticks: ticks, sent: sent)
            } catch { self?.busy = false; self?.exhausted = true; self?.onFailure(error) }
        }
    }

    private func arrived(_ r: TacticalStep, ticks: Int, sent: [(order: TacticalOrder, squadrons: [Int])]) {
        busy = false
        if let o = r.outcome { exhausted = true; if !closing { onOutcome(o) }; return }
        for bad in r.rejected {
            say(bad.reason)
            if sent.indices.contains(bad.index) { for s in sent[bad.index].squadrons { plans[s] = nil; overrides[s] = nil } }
        }
        guard let f = r.frame else { if ticks > 0 { exhausted = true; if endedAt == nil { finishView(field.frame.tick) } }; return }
        lastTick = f.tick
        buffer.append(f)
        if f.state == "end", let e = endTick ?? Optional(f.tick), f.tick >= e + 90 { exhausted = true }
        if f.state == "end", endTick == nil { endTick = f.tick; paused = false }
    }

    private func finishView(_ tick: Int) { endTick = tick; endedAt = CACurrentMediaTime(); aim = nil; objectWillChange.send() }

    func say(_ text: String) { notice = text; noticeAt = CACurrentMediaTime() }

    func togglePause() { guard !ended else { return }; paused.toggle(); refresh() }
    func shiftSpeed(_ by: Int) {
        let i = Self.speeds.firstIndex(of: speed) ?? 1
        speed = Self.speeds[min(max(i + by, 0), Self.speeds.count - 1)]
    }

    private func refresh() {
        refreshAt = CACurrentMediaTime()
        reports.removeAll { refreshAt - $0.born > 8 }
        rev &+= 1
    }

    // MARK: Cuadros recibidos

    private func listShips() { fleet = field.objects.values.filter { $0.info.kind == "ship" }.map(\.info.id) }

    private func received(_ f: TacticalFrame, gone: [Int: TacticalField.Object]) {
        if !f.created.isEmpty || !f.removed.isEmpty { listShips() }
        if f.squadrons != nil {
            for (id, plan) in plans where f.tick >= plan.tick + 4 { reconcile(id, plan) }
            overrides = overrides.filter { f.tick < $0.value.tick + 4 }
            remember()
            refreshSelection()
            noteSpecials()
        }
        for e in f.events where e.type == "notice" { report(e) }
        losses(f, gone)
        if f.state == "end", endedAt == nil { finishView(f.tick) }
    }

    /// Quita del plan los tramos que el motor ya cumplió.
    private func reconcile(_ id: Int, _ plan: Plan) {
        guard let q = field.squadron(id) else { plans[id] = nil; return }
        var p = plan
        var moves = p.legs.reduce(0) { if case .move = $1 { $0 + 1 } else { $0 } }
        while moves > q.route.count, let i = p.legs.firstIndex(where: { if case .move = $0 { true } else { false } }) { p.legs.remove(at: i); moves -= 1 }
        p.legs.removeAll { if case .attack(let ship) = $0 { field.objects[ship] == nil } else { false } }
        if p.legs.isEmpty && !(p.hold && q.order == "HoldPosition") { plans[id] = nil } else { plans[id] = p }
    }

    private func remember() { for q in field.squadrons { names[q.id] = name(q) } }

    private func totals(_ side: Int) -> Totals {
        var t = Totals()
        for o in field.objects.values where o.info.kind == "ship" && o.info.side == side && field.isVessel(o) {
            guard let d = field.design(o) else { continue }
            if d.structure { t.defenses += 1 } else { t.ships += 1 }
            t.hull += (o.ship?.hull ?? 0) * d.maxHull
        }
        return t
    }
    func now(_ side: Int) -> Totals { totals(side) }

    // MARK: Informe de la batalla

    private func report(_ e: TacticalEvent) {
        let name = e.squadron.flatMap { names[$0] } ?? "", text = e.text ?? ""
        let place = e.squadron.flatMap { field.squadron($0)?.lead }.flatMap { field.pose($0)?.p }
        switch e.key {
        case "squadron_is_destroyed": add("dead\(name)\(e.squadron ?? 0)", .bad, place) { _ in "The \(name) squadron has been destroyed." }
        case "squadron_is_retreated":
            escaped = true
            add("left\(name)\(e.squadron ?? 0)", .info, nil) { _ in "The \(name) squadron has left the battle." }
        case "enemy_squadron_attempting_retreat":
            let who = text.replacingOccurrences(of: "Enemy ", with: "").components(separatedBy: " is attempting").first ?? ""
            add("flee\(who)", .info, place) { _ in "The enemy \(who) squadron is trying to retreat." }
        case "lead_ship_is_destroyed": add("lead", .bad, place) { _ in "We lost the ship of our leader." }
        case "enemy_lead_ship_is_destroyed": add("elead", .good, place) { _ in "The ship of an enemy leader has been destroyed." }
        default: break   // «squadron_destroyed_target» sale de los impactos (`losses`), que cuentan todas las naves
        }
    }

    private func losses(_ f: TacticalFrame, _ gone: [Int: TacticalField.Object]) {
        for h in f.hits where h.destroyed { killers[h.target] = field.objects[h.attacker]?.info.squadron ?? gone[h.attacker]?.info.squadron }
        for r in f.removed where r.reason == "destroyed" {
            guard let o = gone[r.id], o.info.kind == "ship" else { continue }
            if o.info.side != side, let who = killers[r.id].flatMap({ names[$0] }), let d = field.design(o) {
                add("kill\(who)\(d.id)", .good, o.to.p) { $0 > 1 ? "The \(who) squadron destroyed \(TacticalWords.count($0)) enemy \(d.name) ships." : "The \(who) squadron destroyed an enemy \(d.name)." }
            }
            guard o.info.side == side, let q = o.info.squadron, field.squadron(q)?.ships.contains(where: { $0 != r.id }) == true else { continue }
            let n = names[q] ?? ""
            add("lost\(q)", .bad, o.to.p) { $0 > 1 ? "The \(n) squadron lost \(TacticalWords.count($0)) ships." : "The \(n) squadron lost a ship." }
        }
    }

    /// Un módulo especial que se usó y volvió a estar listo.
    private func noteSpecials() {
        for q in ours {
            for s in q.specials ?? [] where activeSpecial(q, s.key) {
                let k = "\(q.id)/\(s.key)"
                guard let empty = spent[k] else { continue }
                if s.ready == 0 { spent[k] = true } else if empty, let d = special(q, s.key), let n = names[q.id] {
                    spent[k] = nil
                    add("ready\(k)", .ready, q.lead.flatMap { field.pose($0)?.p }) { _ in "The \(n) squadron can use its \(d.name.lowercased()) again." }
                }
            }
        }
    }

    private func add(_ key: String, _ tone: Report.Tone, _ place: SIMD3<Float>?, _ text: @escaping (Int) -> String) {
        let now = CACurrentMediaTime()
        if let i = reports.firstIndex(where: { $0.key == key && now - $0.born < 2 }) { reports[i].count += 1; reports[i].born = now; return }
        reports.insert(Report(key: key, tone: tone, text: text, place: place), at: 0)
        if reports.count > 3 { reports.removeLast(reports.count - 3) }
    }

    // MARK: Escuadrones

    var ours: [TacticalSquadron] { field.squadrons.filter { $0.side == side && !$0.fighters && !$0.ships.isEmpty } }
    var selected: [TacticalSquadron] { selection.compactMap { field.squadron($0) }.sorted { weight(Set($0.ships)) > weight(Set($1.ships)) } }
    /// Lo que muestra el panel: los elegidos, o el enemigo que se está mirando.
    var shown: [TacticalSquadron] { inspected.flatMap { field.squadron($0) }.map { [$0] } ?? selected }

    func design(_ q: TacticalSquadron) -> TacticalDesign? { (q.lead ?? q.ships.first).flatMap { field.objects[$0] }.flatMap(field.design) }
    func name(_ q: TacticalSquadron) -> String { design(q)?.name ?? names[q.id] ?? "" }
    func ship(_ id: Int) -> TacticalField.Object? { field.objects[id] }

    func special(_ q: TacticalSquadron, _ key: String) -> TacticalSpecial? { design(q)?.specials.first { $0.key == key } }
    private func activeSpecial(_ q: TacticalSquadron, _ key: String) -> Bool { special(q, key)?.passive == false }

    func ceaseFire(_ q: TacticalSquadron) -> Bool { overrides[q.id]?.ceaseFire ?? q.ceaseFire ?? false }
    func automatic(_ q: TacticalSquadron) -> Bool { overrides[q.id]?.automatic ?? q.autoFormation ?? false }
    func formation(_ q: TacticalSquadron) -> String? { overrides[q.id]?.formation ?? q.formation }
    func weaponOn(_ q: TacticalSquadron, _ index: Int) -> Bool {
        overrides[q.id]?.weapons[index] ?? (q.weapons?.first { Int($0[0]) == index }.map { $0[2] != 0 } ?? true)
    }

    private func selectable(_ q: TacticalSquadron) -> Bool {
        q.side == side && !q.fighters && q.ships.contains { id in ship(id)?.ship.map { $0.flags.isDisjoint(with: [.destroyed, .retreated, .retreating, .inBlackHole]) } ?? false }
    }

    // MARK: Selección

    func select(_ ids: [Int], add: Bool = false) {
        let ok = ids.filter { id in field.squadron(id).map(selectable) ?? false }
        inspected = nil
        if add { selection += ok.filter { !selection.contains($0) } } else { selection = ok }
        keepShips()
    }
    func toggle(_ id: Int) { if selection.contains(id) { drop(id) } else { select([id], add: true) } }
    func drop(_ id: Int) { selection.removeAll { $0 == id }; keepShips() }
    func inspect(_ id: Int) { selection = []; keepShips(); inspected = id }
    func clear() { selection = []; inspected = nil; keepShips() }
    private func keepShips() {
        selectedShips = Set(selected.flatMap(\.ships))
        if selection.isEmpty { aim = nil }
        hoveredWeapon = nil
        refresh()
    }

    /// Los escuadrones se unen y se dividen: la selección sigue a las naves.
    private func refreshSelection() {
        if let i = inspected, field.squadron(i) == nil { inspected = nil }
        guard !selectedShips.isEmpty else { return }
        let ids = ours.filter { selectable($0) && $0.ships.contains(where: selectedShips.contains) }.map(\.id)
        let kept = selection.filter(ids.contains) + ids.filter { !selection.contains($0) }
        if kept != selection { selection = kept }
        selectedShips = Set(selected.flatMap(\.ships))
        if kept.isEmpty { aim = nil }
    }

    func selectAll() { select(ours.filter { design($0)?.unarmed == false }.map(\.id)) }
    func cycle(_ by: Int) {
        let all = ours.filter(selectable).map(\.id)
        guard !all.isEmpty else { return }
        let i = selection.first.flatMap(all.firstIndex)
        select([all[((i ?? (by > 0 ? -1 : 0)) + by + all.count) % all.count]])
    }
    /// Doble clic: todos los del mismo diseño que se ven en pantalla.
    func selectAlike(_ id: Int) {
        guard let q = field.squadron(id), let d = design(q)?.id else { return }
        let view = CGRect(x: 0, y: 0, width: CGFloat(camera.viewport.x), height: CGFloat(camera.viewport.y))
        select(ours.filter { o in design(o)?.id == d && o.ships.contains { screen($0).map(view.contains) ?? false } }.map(\.id))
    }
    func selectBox(_ r: CGRect, add: Bool) {
        select(ours.filter { $0.ships.contains { screen($0).map(r.contains) ?? false } }.map(\.id), add: add)
    }

    // MARK: Grupos

    private func fillGroups() {
        var sets = ours.map { Set($0.ships) }
        if sets.count > 9 {   // uno por diseño
            sets = Dictionary(grouping: ours) { design($0)?.id ?? 0 }.sorted { $0.key < $1.key }.map { Set($0.value.flatMap(\.ships)) }
        }
        let ordered = sets.sorted { weight($0) > weight($1) }
        for (i, s) in ordered.prefix(9).enumerated() { groups[i + 1] = s }
    }
    private func weight(_ s: Set<Int>) -> Int { (s.first.flatMap(ship).flatMap(field.design)?.hullClass ?? 0) * 1000 - (s.min() ?? 0) }
    func storeGroup(_ n: Int) {
        guard !selection.isEmpty else { return }
        for k in groups.keys { groups[k]?.subtract(selectedShips) }
        groups[n] = selectedShips
        groups = groups.filter { !$0.value.isEmpty }
        say("Group \(n) now holds \(Moo.plural(selectedShips.count, "ship")).")
    }
    /// Un escuadrón es de un solo grupo: si dos se juntaron, manda el de número más bajo.
    func group(_ n: Int) -> [TacticalSquadron] { ours.filter { groupOf($0) == n } }
    /// La segunda vez seguida centra la vista.
    func recallGroup(_ n: Int, add: Bool = false) {
        let g = group(n), now = CACurrentMediaTime()
        guard !g.isEmpty else { return }
        select(g.map(\.id), add: add)
        if let l = lastGroup, l.key == n, now - l.at < 0.5 { center() }
        lastGroup = (n, now)
    }
    func groupOf(_ q: TacticalSquadron) -> Int? { q.ships.compactMap { groupOfShip[$0] }.min() }

    func center() {
        let at = shown.flatMap(\.ships).compactMap { field.pose($0)?.p }
        guard !at.isEmpty else { return }
        camera.center(on: at.reduce(.zero, +) / Float(at.count))
    }
    /// Vista inicial: nuestra flota a la izquierda y todas las naves en la parte del campo que los paneles dejan libre.
    private func frameAll() {
        let at = fleet.compactMap { field.objects[$0] }.filter(field.isVisible).map { field.pose($0).p }, view = camera.viewport
        guard at.count > 1, view.x > 10 else { return }
        camera.yaw = side == 1 ? .pi : 0
        camera.pitch = 0.62
        let low = at.reduce(at[0], simd_min), high = at.reduce(at[0], simd_max)
        camera.focus = (low + high) / 2
        let k = min(view.x / Float(Moo.design.width), view.y / Float(Moo.design.height))
        for d in stride(from: Float(25), through: 400, by: 5) {
            camera.distance = d
            camera.snap()
            // El centro de la zona libre queda más arriba que el de la ventana
            for _ in 0..<3 {
                let s = at.compactMap(camera.project), lo = s.reduce(s.first ?? .zero, simd_min), hi = s.reduce(s.first ?? .zero, simd_max)
                camera.pan(points: SIMD2(view.x / 2, view.y / 2 - 75 * k) - (lo + hi) / 2)
                camera.snap()
            }
            if at.allSatisfy({ p in camera.project(p).map { $0.x > 130 * k && $0.x < view.x - 130 * k && $0.y > 110 * k && $0.y < view.y - 260 * k } ?? false }) { break }
        }
    }

    private func panWithArrows(_ dt: Float) {
        var d = SIMD2<Float>()
        if heldArrows.contains(NSLeftArrowFunctionKey) { d.x += 1 }
        if heldArrows.contains(NSRightArrowFunctionKey) { d.x -= 1 }
        if heldArrows.contains(NSUpArrowFunctionKey) { d.y += 1 }
        if heldArrows.contains(NSDownArrowFunctionKey) { d.y -= 1 }
        camera.pan(points: d * 900 * dt)
    }

    // MARK: Órdenes

    private var orderable: [Int] { ended || closing ? [] : selection }

    private func send(_ order: TacticalOrder, _ squadrons: [Int]) { orders.append((order, squadrons)) }

    private func plan(_ id: Int, _ leg: Leg, queue: Bool) {
        var p = queue ? plans[id] ?? Plan(legs: field.squadron(id)?.route.map { .move($0) } ?? [], tick: lastTick) : Plan(legs: [], tick: lastTick)
        p.legs.append(leg); p.tick = lastTick; p.shown = CACurrentMediaTime(); p.hold = false
        plans[id] = p
    }

    func move(to point: SIMD3<Float>, queue: Bool) {
        let ids = orderable
        guard !ids.isEmpty else { return }
        let r = field.setup.moveRadius, l = simd_length(SIMD2(point.x, point.z))
        let p = l > r ? point * (r / l) : point
        send(TacticalOrder("move", squadrons: ids, queue ? ["enqueue": true] : [:], at: p), ids)
        for id in ids { plan(id, .move(p), queue: queue) }
        AudioManager.shared.play("FLEET_ORDER")
        refresh()
    }
    func attack(_ target: Int, queue: Bool) {
        let ids = orderable
        guard !ids.isEmpty else { return }
        send(TacticalOrder("attack", squadrons: ids, queue ? ["target": target, "enqueue": true] : ["target": target]), ids)
        for id in ids { plan(id, .attack(ship: target), queue: queue) }
        AudioManager.shared.play("FLEET_ORDER")
        refresh()
    }
    func hold() {
        let ids = orderable
        guard !ids.isEmpty else { return }
        aim = nil
        send(TacticalOrder("hold", squadrons: ids), ids)
        for id in ids { plans[id] = Plan(legs: [], tick: lastTick, hold: true) }
        refresh()
    }
    /// El motor lo alterna: solo va a los que hace falta cambiar.
    func toggleCeaseFire() {
        let on = !selected.allSatisfy(ceaseFire), ids = orderable.filter { id in field.squadron(id).map { ceaseFire($0) != on } ?? false }
        guard !ids.isEmpty else { return }
        send(TacticalOrder("cease_fire", squadrons: ids), ids)
        for id in ids { override(id) { $0.ceaseFire = on } }
        refresh()
    }
    func toggleWeapon(_ index: Int) {
        guard let q = selected.first, selected.count == 1, !ended else { return }
        let on = !weaponOn(q, index)
        send(TacticalOrder("weapon", squadrons: [q.id], ["index": index]), [q.id])
        override(q.id) { $0.weapons[index] = on }
        refresh()
    }
    func setFormation(_ key: String) {
        if key == "formation_automatic" {
            let on = !selected.allSatisfy(automatic), ids = orderable.filter { id in field.squadron(id).map { automatic($0) != on } ?? false }
            guard !ids.isEmpty else { return }
            send(TacticalOrder("formation", squadrons: ids, ["key": "automatic"]), ids)
            for id in ids { override(id) { $0.automatic = on } }
        } else {
            let least = field.setup.formations.first { $0.key == key }?.minShips ?? 1
            let ids = orderable.filter { (field.squadron($0)?.ships.count ?? 0) >= least }
            guard !ids.isEmpty else { return }
            send(TacticalOrder("formation", squadrons: ids, ["key": key]), ids)
            for id in ids { override(id) { $0.formation = key; $0.automatic = false } }
        }
        refresh()
    }
    private func override(_ id: Int, _ change: (inout Override) -> Void) {
        var o = overrides[id] ?? Override(tick: lastTick)
        o.tick = lastTick
        change(&o)
        overrides[id] = o
    }
    func setCaptains(_ on: Bool) {
        guard !ended else { return }
        captains = on
        send(TacticalOrder("admiral", ["on": on]), [])
    }

    var retreatIn: Int { Int(field.frame.retreatIn.rounded(.up)) }
    var canRetreat: Bool { field.setup.sides.first { $0.side == side }?.canRetreat ?? false }
    func retreat() {
        let ids = orderable.filter { id in field.squadron(id).flatMap(design)?.structure == false }
        guard !ids.isEmpty, canRetreat, retreatIn <= 0 else { return }
        aim = nil
        send(TacticalOrder("retreat", squadrons: ids), ids)
        for id in ids { plans[id] = nil }
        say("The ships are warming up their engines to leave.")
        clear()
    }

    // MARK: Módulos especiales

    struct SpecialSlot: Identifiable { let info: TacticalSpecial; var ready: Int; var wait: Float; var squadrons: [Int]; var id: String { info.key } }

    var specialSlots: [SpecialSlot] {
        var out: [SpecialSlot] = []
        for q in selected {
            for d in design(q)?.specials ?? [] where !d.passive {
                guard let s = q.specials?.first(where: { $0.key == d.key }) else { continue }
                let ready = s.canUse ? s.ready : 0
                if let i = out.firstIndex(where: { $0.id == d.key }) {
                    out[i].ready += ready; out[i].wait = min(out[i].wait, s.cooldown); out[i].squadrons.append(q.id)
                } else { out.append(SpecialSlot(info: d, ready: ready, wait: s.cooldown, squadrons: [q.id])) }
            }
        }
        return out
    }

    func pressSpecial(_ key: String) {
        guard !ended, let s = specialSlots.first(where: { $0.id == key }) else { return }
        guard s.ready > 0 else { say(s.wait > 0 ? "\(s.info.name) will be ready in \(Moo.plural(Int(s.wait.rounded(.up)), "second"))." : "No ship can use \(s.info.name) right now."); return }
        switch s.info.targeting {
        case "ship", "space", "direction": aim = aim == .special(key) ? nil : .special(key)
        default:
            send(TacticalOrder("module", squadrons: s.squadrons, ["key": key]), s.squadrons)
            for id in s.squadrons { spent["\(id)/\(key)"] = false }
            say("\(s.info.name): order given.")
        }
    }

    /// Quién dispara: todo escuadrón que lo tenga listo o, si basta una nave, el más cercano.
    func casters(_ s: SpecialSlot, toward p: SIMD3<Float>) -> [TacticalSquadron] {
        let able = s.squadrons.compactMap { field.squadron($0) }.filter { q in q.specials?.contains { $0.key == s.id && $0.ready > 0 && $0.canUse } ?? false }
        guard !s.info.wholeSquadron else { return able }
        func far(_ q: TacticalSquadron) -> Float { q.lead.flatMap { field.pose($0)?.p }.map { simd_distance($0, p) } ?? .infinity }
        return able.min { far($0) < far($1) }.map { [$0] } ?? []
    }

    func fireSpecial(_ key: String, at point: SIMD3<Float>, ship target: Int?) {
        guard let s = specialSlots.first(where: { $0.id == key }) else { aim = nil; return }
        let ids = casters(s, toward: point).map(\.id)
        guard !ids.isEmpty else { aim = nil; return }
        var extra: [String: Any] = ["key": key]
        if s.info.targeting == "ship" {
            guard let target else { say("Choose an enemy ship."); return }
            extra["target"] = target
            send(TacticalOrder("module", squadrons: ids, extra), ids)
        } else { send(TacticalOrder("module", squadrons: ids, extra, at: point), ids) }
        for id in ids { spent["\(id)/\(key)"] = false }
        aim = nil
        AudioManager.shared.play("FLEET_ORDER")
    }

    /// Lo que se está apuntando ahora, para la etiqueta y los círculos.
    struct Aiming { let info: TacticalSpecial; let from: SIMD3<Float>; let at: SIMD3<Float>; let target: Int?; let inRange: Bool; let enemies: [Int]; let friends: [Int] }
    var aiming: Aiming? {
        guard case .special(let key) = aim, let s = specialSlots.first(where: { $0.id == key }), let p = pointer, let g = camera.ground(SIMD2(Float(p.x), Float(p.y))) else { return nil }
        let hit = s.info.targeting == "ship" ? pick(p).flatMap { id in field.objects[id].map(field.isOurs) == false ? id : nil } : nil
        var at = hit.flatMap { field.pose($0)?.p } ?? g
        guard let q = casters(s, toward: at).first, let from = q.lead.flatMap({ field.pose($0)?.p }) else { return nil }
        let far = simd_distance(SIMD2(from.x, from.z), SIMD2(at.x, at.z))
        let jump = s.info.category == "displacement"
        if jump, far > s.info.range { at = from + (at - from) * (s.info.range / far) }   // el motor acorta el salto
        var enemies: [Int] = [], friends: [Int] = []
        if s.info.area > 0, s.info.targeting != "ship" {
            for id in fleet {
                guard let o = field.objects[id], field.isVisible(o) else { continue }
                let q = field.pose(o).p
                if simd_distance(SIMD2(q.x, q.z), SIMD2(at.x, at.z)) <= s.info.area { if field.isOurs(o) { friends.append(id) } else { enemies.append(id) } }
            }
        }
        return Aiming(info: s.info, from: from, at: at, target: hit, inRange: far <= s.info.range || s.info.range <= 0 || jump, enemies: enemies, friends: friends)
    }

    // MARK: Pantalla

    func screen(_ id: Int) -> CGPoint? {
        guard let o = field.objects[id], field.isVisible(o) else { return nil }
        return camera.project(field.pose(o).p).map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
    }

    /// Medio ancho y medio alto de una nave en pantalla, a partir de su caja.
    func extent(_ o: TacticalField.Object, at s: SIMD2<Float>) -> SIMD2<Float> {
        let pose = field.pose(o), size = field.design(o)?.size ?? [1, 1, 1]
        let right = SIMD3<Float>(cos(camera.yaw), 0, sin(camera.yaw)), ahead = SIMD3<Float>(sin(camera.yaw), 0, -cos(camera.yaw))
        guard size.count == 3, let e = camera.project(pose.p + right) else { return SIMD2(8, 6) }
        let unit = simd_distance(e, s), along = abs(simd_dot(pose.heading, right)), deep = abs(simd_dot(pose.heading, ahead))
        return SIMD2((size[0] * along + size[1] * deep) / 2, (size[0] * deep + size[1] * along) / 2 * sin(camera.pitch) + size[2] / 2 * cos(camera.pitch)) * unit
    }

    /// Nave bajo ese punto: la más cercana, con al menos 12 puntos de tolerancia. Los cazas no se eligen.
    func pick(_ p: CGPoint) -> Int? {
        var best: (id: Int, d: Float)?
        for id in fleet {
            guard let o = field.objects[id], field.isVisible(o), let s = camera.project(field.pose(o).p) else { continue }
            let e = simd_max(extent(o, at: s), SIMD2(12, 12)), d = simd_length((SIMD2(Float(p.x), Float(p.y)) - s) / e)
            if d < 1, d < best?.d ?? 2 { best = (id, d) }
        }
        return best?.id
    }

    private func updateMarks() {
        marks.selected = selectedShips
        let hot = pointer.flatMap { box == nil ? pick($0) : nil }
        marks.hovered = hot
        var targets = Set<Int>(), lines: [TacticalMarks.Line] = []
        let now = CACurrentMediaTime()
        for q in ours {
            let mine = selection.contains(q.id), p = plans[q.id]
            let fresh = p.map { now - $0.shown < 4.25 } ?? false
            guard fresh || showAllOrders || (mine && paused) || mine else { continue }
            guard let lead = q.lead ?? q.ships.first, let from = field.pose(lead)?.p else { continue }
            let legs = p?.legs ?? currentLegs(q)
            if mine { for case .attack(let ship) in legs { targets.formUnion(squad(ship)) } }
            guard fresh || showAllOrders || paused else { continue }
            var at = from, moves: [SIMD3<Float>] = [from]
            func close() { if moves.count > 1 { lines.append(.init(points: moves, attack: false, dimmed: !mine)) } }
            for leg in legs {
                switch leg {
                case .move(let to): moves.append(to); at = to
                case .attack(let ship):
                    guard let o = field.objects[ship], field.isVisible(o) else { continue }
                    close()
                    let to = field.pose(o).p
                    lines.append(.init(points: [at, to], attack: true, dimmed: !mine))
                    at = to; moves = [to]
                }
            }
            close()
        }
        marks.lines = lines
        if let a = aiming {
            if let t = a.target { targets.insert(t) }
            targets.formUnion(a.enemies)
            marks.aim = .init(from: a.from, range: a.info.range, at: a.at, area: a.info.area, valid: a.inRange)
        } else if let w = hoveredWeapon, let p = field.pose(w.ship)?.p {
            marks.aim = .init(from: p, range: w.range, at: p, area: 0, valid: true)
        } else { marks.aim = nil }
        marks.targets = targets
    }

    private func squad(_ ship: Int) -> [Int] { field.squadrons.first { $0.ships.contains(ship) }?.ships ?? [ship] }

    /// Lo que está haciendo según el motor, para los escuadrones a los que no se les ha dicho nada (los llevan los capitanes).
    private func currentLegs(_ q: TacticalSquadron) -> [Leg] {
        var out = q.route.map { Leg.move($0) }
        if q.order == "Attacking", let t = q.target.flatMap({ field.squadron($0)?.lead }) { out.append(.attack(ship: t)) }
        return out
    }

    /// La orden en curso, en una frase.
    func orderText(_ q: TacticalSquadron) -> String {
        if case .special(let k) = aim, selection.contains(q.id), let s = special(q, k) { return "Aiming the \(s.name.lowercased())." }
        if q.ships.contains(where: { ship($0)?.ship?.flags.contains(.retreating) ?? false }) { return "Leaving the battle." }
        let p = plans[q.id]
        if p?.hold == true { return "Holding its position." }
        let legs = p?.legs ?? currentLegs(q), later = legs.count > 1 ? ", then \(Moo.plural(legs.count - 1, "more order"))" : ""
        switch legs.first {
        case .move: return "Moving to a new position\(later)."
        case .attack(let s): return "Attacking the \(field.objects[s].flatMap(field.design)?.name ?? "enemy")\(later)."
        case nil: return q.order == "HoldPosition" ? "Holding its position." : captains ? "Following its captain." : "Waiting for orders."
        }
    }

    /// Paradas de las órdenes en cola a la vista, para numerarlas.
    var stops: [(point: SIMD3<Float>, number: Int)] {
        selection.flatMap { id -> [(SIMD3<Float>, Int)] in
            guard let p = plans[id], p.legs.count > 1, paused || showAllOrders || CACurrentMediaTime() - p.shown < 4.25 else { return [] }
            return p.legs.enumerated().compactMap { i, leg in if case .move(let at) = leg { (at, i + 1) } else { nil } }
        }
    }
}

extension TacticalField {
    func isVessel(_ o: Object) -> Bool { o.info.isVessel && (o.ship?.flags.isDisjoint(with: [.destroyed, .retreated]) ?? true) }
}

enum TacticalWords {
    static func count(_ n: Int) -> String { n < 11 ? ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"][max(n, 0)] : "\(n)" }
    /// «3 battleships»; si el nombre del diseño ya dice la clase, «3 ships».
    static func ships(_ n: Int, _ d: TacticalDesign?) -> String {
        guard let d else { return Moo.plural(n, "ship") }
        if d.structure { return Moo.plural(n, "defense") }
        let kind = d.hull.replacingOccurrences(of: "hull_", with: "").replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "doomstar", with: "doom star")
        return d.name.lowercased().contains(kind) || kind.isEmpty ? Moo.plural(n, "ship") : Moo.plural(n, kind)
    }
}
