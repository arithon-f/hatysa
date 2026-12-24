import SwiftUI

// MARK: - Asalto a una colonia: bombardear e invadir (SWFCombatColony); a una estructura de nodo, solo bombardear
// Como en el original, cada bomba se ve caer y se puede parar cuando se quiera; el motor calcula el mismo resultado que
// después aplica la orden, que se manda al salir.

@MainActor
private final class AssaultRun: ObservableObject {
    enum Mode { case idle, explosive, biological, salvo, landing }

    let a: AssaultDto
    unowned let store: GameStore
    /// Lo que se ve: se adelanta paso a paso hasta el estado que calculó el motor.
    @Published private(set) var shown: AssaultStateDto
    @Published private(set) var mode = Mode.idle
    /// Lo que se dibuja: bombas, desembarcos y escudo, en la hora de ProcessInfo.systemUptime.
    @Published private(set) var script = AssaultScript()
    let start = ProcessInfo.processInfo.systemUptime
    /// Modelo de la estructura de nodo que se bombardea; nulo si es una colonia.
    let model: String?
    private var serial = 0
    private var lastSound: TimeInterval = 0
    /// Infantes propios en tierra durante el desembarco.
    @Published private(set) var ashore: Int?
    @Published private(set) var landingFailed = false
    private(set) var sequence = ""
    private var played = 0
    private var task: Task<Void, Never>?
    /// Se pidió parar: la bomba que va cayendo termina y recién ahí se acepta otra orden.
    private var stopping = false
    private var germs = false

    init(_ a: AssaultDto, store: GameStore) {
        self.a = a; self.store = store; shown = a.state
        model = a.isColony ? nil : store.snapshot?.map?.developments?.first { $0.nodeId == a.planetId }.map(MapObjects.spriteName) ?? "outpost"
        if a.state.shieldTotal > 0 { script.shield = [(start, Double(a.state.shield) / Double(a.state.shieldTotal))] }
        if a.state.marines + a.state.tanks == 0 { script.silencedAt = start }
    }

    var over: Bool {
        shown.captured || shown.destroyed
            || (shown.explosive + shown.biological == 0 && !(a.canLand && shown.transports > 0 && !shown.shieldBlocks) && !(a.canMind && !shown.shieldBlocks) && !a.canDestroy)
    }
    var busy: Bool { mode != .idle }

    /// Tira bombas de a una hasta que se pare o se acaben.
    func bomb(biological: Bool) {
        guard mode == .idle, !over else { return }
        mode = biological ? .biological : .explosive
        germs = biological
        stopping = false
        task = Task {
            while !Task.isCancelled, !stopping, !over, (biological ? shown.biological : shown.explosive) > 0 {
                guard await advance(biological ? "b" : "n", step: 0.3) else { break }
            }
            mode = .idle
        }
    }

    func dropAll(biological: Bool) {
        let n = biological ? shown.biological : shown.explosive
        guard mode == .idle, n > 0 else { return }
        germs = biological
        run(.salvo, String(repeating: biological ? "b" : "n", count: n), step: min(0.0375, 1.2 / Double(n)))   // SWFCombatColony: 0,3 s / dropAllSpeedMultiplier (8)
    }

    func land(_ transports: Int) {
        guard mode == .idle else { return }
        ashore = transports * shown.troopsPerTransport
        landingFailed = false
        run(.landing, String(repeating: "t", count: transports), step: 0.12)
    }

    func mindControl() { if mode == .idle { run(.landing, "m", step: 0.3) } }

    func stop() { stopping = true }
    func cancel() { task?.cancel() }

    private func run(_ m: Mode, _ add: String, step: Double) {
        mode = m
        task = Task { _ = await advance(add, step: step); mode = .idle }
    }

    /// Pide el resultado de sumar `add` a la secuencia y muestra los pasos nuevos.
    private func advance(_ add: String, step: Double) async -> Bool {
        do {
            let s: AssaultStateDto = try await store.client.call("assault_preview", params: ["fleetId": a.fleetId, "sequence": sequence + add])
            sequence += add
            let fresh = s.steps.dropFirst(played)
            played = s.steps.count
            // De a una siempre van con pausa, también con las animaciones reducidas: si no, no se alcanza a parar
            let single = mode == .explosive || mode == .biological, timed = single || !MooAnim.disabled()
            let now = ProcessInfo.processInfo.systemUptime, ground = add.first == "t"
            let flight = single ? step : 0.5, touch = now + (add.first == "n" || add.first == "b" ? 0 : ground ? AssaultScript.Landing.descent : 0.1), first = now + (ground ? AssaultScript.Landing.descent + 0.35 : flight)
            stage(Array(fresh), s, transports: ground ? add.count : 0, touch: touch, first: first, step: step, flight: flight)
            for (i, x) in fresh.enumerated() {
                let wait = first + Double(i) * step - ProcessInfo.processInfo.systemUptime
                if timed, wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard !Task.isCancelled else { break }
                apply(x)
            }
            // El desenlace se anuncia cuando se ve
            if timed, !Task.isCancelled, ground || fresh.isEmpty { try? await Task.sleep(for: .seconds(ground ? 0.3 : flight)) }
            shown = s
            if add.first == "t" { landingFailed = !s.captured; ashore = s.captured ? ashore : nil }
            return !Task.isCancelled
        } catch {
            store.errorMessage = error.localizedDescription
            return false
        }
    }

    /// Pone en escena los pasos nuevos. Con las animaciones reducidas, solo en qué quedó todo.
    private func stage(_ fresh: [AssaultStepDto], _ s: AssaultStateDto, transports: Int, touch: TimeInterval, first: TimeInterval, step: Double, flight: Double) {
        let still = MooAnim.disabled(), long = -60.0   // hace rato: sin explosiones a medias
        var next = script, shield = shown.shield, troops = shown.marines + shown.tanks
        func at(_ i: Int) -> TimeInterval { still ? start + long : first + Double(i) * step }
        let end = still ? start + long : (fresh.isEmpty ? touch : at(fresh.count - 1)) + 0.2
        if transports > 0 || s.captured { next.landings.append(.init(at: still ? start + long : touch, transports: transports, end: (end, s.captured))) }
        for (i, x) in fresh.enumerated() {
            if !x.onAttacker, x.what.hasSuffix("MARINES") || x.what.hasSuffix("ARMOR") {
                troops -= 1
                if troops == 0 { next.silencedAt = at(i) }
            }
            if x.landing { if !still, !next.landings.isEmpty { next.landings[next.landings.count - 1].losses.append((at(i), x.onAttacker)) }; continue }
            let effect: BattleBomb.Effect = x.what.contains("SHIELD") ? .shield : x.what.contains("MISS") ? .miss : .ground
            if effect == .shield { shield -= 1; next.shield.append((at(i), Double(shield) / Double(max(1, s.shieldTotal)))) }
            serial += 1
            if !still { next.bombs.append(BattleBomb(id: serial, hitAt: at(i), effect: effect, flight: flight, biological: germs, power: x.what.hasSuffix("STRUCTURES") ? 1.35 : 1)) }
        }
        if s.destroyed {
            // Una obra a medio construir cae sin que el motor informe el golpe
            if fresh.isEmpty, !still { serial += 1; next.bombs.append(BattleBomb(id: serial, hitAt: first, effect: .ground, flight: flight)) }
            next.fellAt = fresh.isEmpty && !still ? first + 0.15 : end
        }
        if next.bombs.count > 140 { next.bombs.removeFirst(next.bombs.count - 140) }
        script = next
        guard !still else { return }
        // Lanzamientos, desembarco y derrumbe; el resultado de cada bomba suena en apply()
        Task {
            var heard = ProcessInfo.processInfo.systemUptime - 0.02, fired: TimeInterval = 0
            while heard < max(end, first) + 0.4, !Task.isCancelled {
                let now = ProcessInfo.processInfo.systemUptime
                for sound in next.sounds(from: heard, to: now, model: model) where now - fired > 0.14 || !sound.hasSuffix("_FIRE") {
                    AudioManager.shared.play(sound)
                    if sound.hasSuffix("_FIRE") { fired = now }
                }
                heard = now
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    private func apply(_ x: AssaultStepDto) {
        if !x.landing { if germs { shown.biological = max(0, shown.biological - 1) } else { shown.explosive = max(0, shown.explosive - 1) } }
        let id = x.what.replacingOccurrences(of: "COMBAT_RESULT_", with: "")
        // En la andanada, un sonido cada 70 ms basta
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastSound > 0.07 { lastSound = now; AudioManager.shared.play("SOUND_COMBAT_BOMBARD_\(id)" + (id == "ARMOR" ? "" : x.onAttacker ? "_PLAYER_LOSS" : "_ENEMY_LOSS")) }
        if x.onAttacker { ashore = ashore.map { max(0, $0 - 1) }; return }
        switch id {
        case "SHIELD": shown.shield = max(0, shown.shield - 1)
        case "POPULATION": shown.population = max(0, shown.population - 1)
        case "MARINES": shown.marines = max(0, shown.marines - 1)
        case "ARMOR": shown.tanks = max(0, shown.tanks - 1)
        case "STRUCTURES": shown.structures = max(0, shown.structures - 1)
        default: break
        }
    }
}

struct AssaultScreen: View {
    @ObservedObject var store: GameStore
    let a: AssaultDto
    @StateObject private var run: AssaultRun
    @State private var landing: Int
    @State private var asking: Ask?
    @State private var leaving = false
    @State private var target: MpDevelopmentDto?   // al abrir: el mapa la pierde cuando cae

    private enum Ask { case biological, allBiological, destroy }

    init(store: GameStore, assault: AssaultDto) {
        self.store = store
        a = assault
        _run = StateObject(wrappedValue: AssaultRun(assault, store: store))
        _landing = State(initialValue: assault.state.transports)
        _target = State(initialValue: store.snapshot?.map?.developments?.first { $0.nodeId == assault.planetId })
    }

    private var s: AssaultStateDto { run.shown }
    /// La estructura de nodo que se bombardea, si no es una colonia.
    private var dev: MpDevelopmentDto? { a.isColony ? nil : target }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ZStack {
                Moo.space
                RadialGradient(colors: [Moo.raised, .clear], center: UnitPoint(x: 0.5, y: 0.45), startRadius: 0, endRadius: 700)
            }
            .mooStageFill()
            globe.position(x: 720, y: 430)
            heads
            fleetSide.frame(width: 340).position(x: 56 + 170, y: 430)
            colonySide.frame(width: 340).position(x: 1384 - 170, y: 430)
            footer.frame(width: Moo.design.width).position(x: 720, y: 820)
            if let asking { warning(asking) }
        }
        .frame(width: Moo.design.width, height: Moo.design.height)
        .contentShape(Rectangle())
        .onChange(of: s.transports) { _, n in landing = min(max(landing, 1), max(1, n)) }
        .onDisappear { run.cancel() }
    }

    // MARK: Encabezado y planeta

    private var heads: some View {
        HStack(alignment: .top) {
            side(a.playerName, a.playerLogo, a.playerColorHex, trailing: false)
            Spacer()
            VStack(spacing: 2) {
                MooLabel(status, color: Moo.textSoft)
                Text(a.place).font(Moo.title(26)).foregroundStyle(Moo.text).lineLimit(1)
            }
            Spacer()
            side(a.ownerName, a.ownerLogo, a.ownerColorHex, trailing: true)
        }
        .padding(.horizontal, 56).padding(.top, 30)
    }

    private var status: String {
        switch run.mode {
        case .landing: "Invading"
        case .idle: "Attack on"
        default: "Bombarding"
        }
    }

    private func side(_ name: String, _ logo: String, _ hex: String, trailing: Bool) -> some View {
        HStack(spacing: 12) {
            PostTurnRaceHexBadge(logoPath: logo, raceName: name, color: Color(hex: hex), size: 40)
            Text(name.uppercased()).font(Moo.title(20)).raceText(Moo.race(hex)).lineLimit(1).environment(\.layoutDirection, .leftToRight)
        }
        .environment(\.layoutDirection, trailing ? .rightToLeft : .leftToRight)
        .frame(width: 420, alignment: trailing ? .trailing : .leading)
    }

    private var globe: some View {
        AssaultStage(setup: AssaultSetup(skin: a.isColony ? PlanetSpin.skin(a.biomeKey, a.planetId) : AssaultSetup.world(store, a.planetId), model: run.model,
                                         ships: a.ships, transport: a.transport, attackerHex: a.playerColorHex, defenderHex: a.ownerColorHex, start: run.start),
                     script: run.script, clock: { ProcessInfo.processInfo.systemUptime }, paused: MooAnim.disabled() || store.mapaTapado)
            .frame(width: AssaultStage.size.width, height: AssaultStage.size.height)
            .allowsHitTesting(false)
    }

    // MARK: Lo que trae la flota

    private var fleetSide: some View {
        VStack(alignment: .leading, spacing: 14) {
            if a.state.explosive > 0 { bombs("Explosive bombs", "NUCLEAR_BOMBS", s.explosive, biological: false) }
            if a.state.biological > 0 { bombs("Biological bombs", "BIOLOGICAL_BOMBS", s.biological, biological: true) }
            if a.state.transports > 0, a.attackerMarines != nil || a.landReason != nil { troops }
            if a.canMind {
                weapon("Mind control", image: "assets/combat/COMBAT_MIND_CONTROL.png", note: "Takes the colony without a fight.") {
                    MooButton("Take control", expand: true) { run.mindControl() }.disabled(run.busy || run.over || s.shieldBlocks)
                }
            }
            if a.canDestroy {
                weapon("Stellar converter", image: "assets/combat/COMBAT_STELLAR_CONVERTER.png", note: "Turns the planet into asteroids.") {
                    MooButton("Destroy the planet", .confirmDanger, expand: true) { asking = .destroy }.disabled(run.busy || !run.sequence.isEmpty)
                }
            }
            if a.state.explosive + a.state.biological + a.state.transports == 0, !a.canMind, !a.canDestroy {
                Text("This fleet carries no bombs or troops.").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
            }
        }
    }

    private func bombs(_ name: String, _ icon: String, _ left: Int, biological: Bool) -> some View {
        let mine = run.mode == (biological ? .biological : .explosive)
        let off = left == 0 || run.over || (a.isColony ? s.population + (biological ? s.marines : s.structures) == 0 : biological)
        return weapon("\(Moo.num(left)) × \(name)", image: "assets/combat/COMBAT_RESULT_\(icon).png", note: biological ? "Kill colonists, leave buildings intact." : left > 1 ? "Bombard drops one at a time until stopped." : nil) {
            if mine {
                MooButton("Stop", .primary, key: .space, expand: true) { run.stop() }
            } else {
                MooButton("Bombard", key: biological ? nil : "b", expand: true) { if biological, a.repulsive != nil { asking = .biological } else { run.bomb(biological: biological) } }
                    .disabled(off || run.busy)
            }
            MooButton("Drop all", expand: true) { if biological, a.repulsive != nil { asking = .allBiological } else { run.dropAll(biological: biological) } }
                .disabled(off || run.busy)
        }
    }

    private var troops: some View {
        let ready = a.canLand && s.transports > 0
        let note = a.landReason ?? (s.shieldBlocks ? "Bring down the planetary shield to land troops."
            : run.ashore.map { "\(Moo.plural($0, "marine")) on the ground" }
            ?? (run.landingFailed ? "The landing failed." : ready ? "\(Moo.plural(landing * s.troopsPerTransport, "marine")) will land. \(a.attackerMarines ?? "")" : nil))
        return weapon("\(Moo.num(s.transports)) × Transports", image: a.attackerMarinesIcon, note: note, warn: run.landingFailed && run.ashore == nil) {
            if ready, !run.over { FleetCountStepper(value: landing, total: s.transports, minimum: 1) { landing = $0 }.frame(maxWidth: .infinity) }
            MooButton("Invade", .primary, key: "i", expand: true) { run.land(landing) }
                .disabled(!ready || run.busy || run.over || s.shieldBlocks)
        }
    }

    private func weapon<B: View>(_ name: String, image: String, note: String?, warn: Bool = false, @ViewBuilder buttons: () -> B) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                GameAssetImage(AssetCatalog.shared.image(relativePath: image), fallback: "circle.fill", color: Moo.textSoft).frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name.uppercased()).font(Moo.title(16)).foregroundStyle(Moo.text).monospacedDigit().lineLimit(1)
                    if let note { Text(note).font(Moo.body(13)).foregroundStyle(warn ? Moo.danger : Moo.textSoft).fixedSize(horizontal: false, vertical: true) }
                }
            }
            HStack(spacing: 8) { buttons() }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .mooPanel(floating: true)
    }

    // MARK: La colonia

    private var colonySide: some View {
        VStack(alignment: .leading, spacing: 16) {
            if a.state.shieldTotal > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        MooLabel(a.shieldName.isEmpty ? "Planetary shield" : a.shieldName)
                        Spacer()
                        Text(s.shield > 0 ? "\(s.shield) / \(s.shieldTotal)" : "Down").font(Moo.body(13)).foregroundStyle(s.shield > 0 ? Moo.text : Moo.danger).monospacedDigit()
                    }
                    BattleBar(fraction: CGFloat(s.shield) / CGFloat(max(1, s.shieldTotal)), color: Moo.research).frame(height: 6)
                    if s.shield > 0 { Text("Absorbs 1 bomb per shield point.").font(Moo.body(11)).foregroundStyle(Moo.textDim).fixedSize(horizontal: false, vertical: true) }
                }
            }
            if a.isColony {
                units(a.pirateBase == true ? "Pirates" : "Population", s.population, of: a.state.population) { a.citizens.indices.contains($0) ? a.citizens[$0] : a.citizens.last ?? "" }
                if a.state.marines > 0 { units("Marines", s.marines, of: a.state.marines, note: a.defenderMarines) { _ in a.marinesIcon } }
                if a.state.tanks > 0 { units("Tanks", s.tanks, of: a.state.tanks, note: a.defenderTanks) { _ in a.tanksIcon } }
            }
            VStack(alignment: .leading, spacing: 4) {
                if let dev, a.state.structures <= 1 {
                    Text(dev.name).font(Moo.title(16)).foregroundStyle(Moo.text)
                    if a.state.structures == 0 { Text("Under construction").font(Moo.body(13)).foregroundStyle(Moo.textSoft) }
                } else if a.pirateBase != true || a.state.structures > 0 { count("Buildings", s.structures, of: a.state.structures) }
                if !s.lost.isEmpty {
                    Text("Destroyed: \(s.lost.joined(separator: ", "))").font(Moo.body(13)).foregroundStyle(Moo.danger).lineLimit(5).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .mooPanel(floating: true)
    }

    private func count(_ name: String, _ left: Int, of total: Int) -> some View {
        HStack {
            MooLabel(name)
            Spacer()
            Text(left < total ? "\(left) of \(total) left" : "\(total)").font(Moo.body(13)).foregroundStyle(left < total ? Moo.danger : Moo.text).monospacedDigit()
        }
    }

    /// Una figura por unidad; las perdidas quedan en sombra.
    private func units(_ name: String, _ left: Int, of total: Int, note: String? = nil, icon: @escaping (Int) -> String) -> some View {
        let size: CGFloat = total > 36 ? 18 : total > 20 ? 22 : 28
        return VStack(alignment: .leading, spacing: 6) {
            count(name, left, of: total)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size, maximum: size), spacing: 3)], alignment: .leading, spacing: 3) {
                ForEach(0..<min(total, 60), id: \.self) { i in
                    GameAssetImage(AssetCatalog.shared.image(relativePath: icon(i)), fallback: "person.fill", color: Moo.textSoft)
                        .frame(width: size, height: size)
                        .saturation(i < left ? 1 : 0).opacity(i < left ? 1 : 0.22)
                }
            }
            if let note { Text(note).font(Moo.body(11)).foregroundStyle(Moo.textDim) }
        }
    }

    // MARK: Pie

    private var verdict: (String, Color)? {
        if s.captured { return ("Colony captured", Moo.positive) }
        if s.destroyed { return ("\(dev?.name ?? (a.pirateBase == true ? "Pirate base" : a.isColony ? "Colony" : "Structure")) destroyed", Moo.positive) }
        return run.over && !run.sequence.isEmpty ? (a.pirateBase == true ? "The pirate base still stands" : a.isColony ? "The colony holds out" : "The \(dev?.name ?? "structure") still stands", Moo.warning) : nil
    }

    private var footer: some View {
        VStack(spacing: 12) {
            if let (text, color) = verdict { Text(text.uppercased()).font(Moo.title(26)).foregroundStyle(color) }
            MooButton(verdict != nil ? "Continue" : run.sequence.isEmpty ? "Hold fire" : "End the attack", verdict != nil ? .primary : .secondary, size: .large,
                      key: verdict != nil ? .return : .escape, action: leave)
                .disabled(run.busy || leaving || asking != nil)
        }
    }

    private func leave() {
        guard store.frontAcceptsInput, !leaving else { return }
        leaving = true
        Task { await store.finishAssault(a, sequence: run.sequence) }
    }

    private func warning(_ ask: Ask) -> some View {
        MooPopup(title: a.repulsive?.title ?? "Destroy the planet", headerFill: Moo.dangerWell, onCancel: { asking = nil }) {
            Text(a.repulsive?.message ?? "The planet and its population will be destroyed.").foregroundStyle(Moo.text).fixedSize(horizontal: false, vertical: true)
        } buttons: {
            MooButton("Cancel", key: .escape) { asking = nil }
            MooButton(ask == .destroy ? "Destroy the planet" : "Drop them", .confirmDanger) {
                asking = nil
                switch ask {
                case .biological: run.bomb(biological: true)
                case .allBiological: run.dropAll(biological: true)
                case .destroy: leaving = true; Task { await store.finishAssault(a, sequence: "", destroy: true) }
                }
            }
        }
    }
}
