import AppKit
import SwiftUI

// MARK: - Búsqueda universal de la galaxia (⌘F): paleta de comandos sobre el mapa
// Estrellas, colonias propias, planetas conocidos, flotas, civilizaciones y tecnologías en una sola lista.

enum GalaxySearchCategory: String, CaseIterable, Identifiable {
    case all = "All", stars = "Stars", colonies = "Colonies", planets = "Planets"
    case fleets = "Fleets", civs = "Races", techs = "Technologies"
    var id: String { rawValue }
}

enum GalaxySearchKind: Int {
    case colony, star, fleet, planet, civ, tech

    var category: GalaxySearchCategory {
        switch self {
        case .colony: return .colonies
        case .star: return .stars
        case .fleet: return .fleets
        case .planet: return .planets
        case .civ: return .civs
        case .tech: return .techs
        }
    }

    var symbol: String {
        switch self {
        case .colony: return "house.fill"
        case .star: return "sun.max.fill"
        case .fleet: return "paperplane.fill"
        case .planet: return "globe.americas.fill"
        case .civ: return "person.2.fill"
        case .tech: return "atom"
        }
    }
}

enum GalaxySearchTarget {
    case star(Int)
    case colony(colonyId: Int, starId: Int)
    case planet(planetId: Int, starId: Int)
    case fleet(Int)
    case civ(Int)
    case tech(String)
}

struct GalaxySearchResult: Identifiable {
    let id: String
    let kind: GalaxySearchKind
    let title: String
    let subtitle: String
    /// Texto adicional que también se busca (dueño, sistema, tipo).
    let keywords: String
    let colorHex: String?
    let imagePath: String?
    let biomeKey: String?
    let target: GalaxySearchTarget
}

/// Tecnología mínima para la búsqueda (de `research_get_overview`).
struct GalaxySearchTech {
    let key: String
    let name: String
    let state: String
    let icon: String
    let turnsLeft: Int
}

@MainActor
final class GalaxySearchState: ObservableObject {
    static let shared = GalaxySearchState()

    @Published var isOpen = false
    @Published var query = ""
    @Published var category: GalaxySearchCategory = .all
    @Published var selection = 0
    @Published fileprivate(set) var results: [GalaxySearchResult] = []
    /// Resultados antes de recortar la lista.
    fileprivate var found = 0

    fileprivate var index: [GalaxySearchResult] = []
    fileprivate var techs: [GalaxySearchTech] = []
    fileprivate var techsGameId: String?
    /// Civilización y tecnología elegidas en la búsqueda: las toman DiplomacyScreen y ResearchScreen, que las dejan en nil.
    @Published var focusCivId: Int?
    @Published var focusTechKey: String?

    func toggle() { isOpen ? close() : open() }

    func open() {
        query = ""
        category = .all
        selection = 0
        isOpen = true
    }

    func close() { isOpen = false }

    fileprivate func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        selection = (selection + delta + results.count) % results.count
    }

    fileprivate func cycleCategory(_ delta: Int) {
        let all = GalaxySearchCategory.allCases
        let i = all.firstIndex(of: category) ?? 0
        category = all[(i + delta + all.count) % all.count]
    }

    // MARK: Índice

    fileprivate func rebuildIndex(_ store: GameStore) {
        // Las de otra partida no se muestran mientras llegan las de esta
        index = GalaxySearchIndex.build(snapshot: store.snapshot, techs: techsGameId == store.snapshot?.gameId ? techs : [])
        refilter()
    }

    /// Trae las tecnologías cada vez que se abre la búsqueda o cambia el turno: la investigación en curso cambia dentro del turno.
    fileprivate func loadTechs(_ store: GameStore) async {
        guard let snap = store.snapshot else { return }
        let session = store.sessionGeneration
        func show(_ ov: ResearchOverviewDto) {
            techs = ov.nodes.filter { !$0.isFutureTech }.map {
                GalaxySearchTech(key: $0.key, name: $0.name, state: $0.state, icon: $0.icon, turnsLeft: $0.turnsLeft)
            }
            techsGameId = snap.gameId
            if isOpen { rebuildIndex(store) }
        }
        if let last = store.researchOverview { show(last) }
        guard let ov: ResearchOverviewDto = try? await store.client.call("research_get_overview"), session == store.sessionGeneration else { return }
        store.researchOverview = ov
        show(ov)
    }

    fileprivate func refilter() {
        let pool = category == .all ? index : index.filter { $0.kind.category == category }
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty {
            // Sin texto: lo más útil primero (colonias, flotas propias, civilizaciones), luego el resto
            found = pool.count
            results = Array(pool.sorted(by: GalaxySearchIndex.defaultOrder).prefix(category == .all ? 60 : 300))
        } else {
            let scored = pool
                .compactMap { r -> (GalaxySearchResult, Int)? in
                    guard let s = GalaxySearchIndex.score(q, r) else { return nil }
                    return (r, s)
                }
            found = scored.count
            results = scored
                .sorted {
                    if $0.1 != $1.1 { return $0.1 > $1.1 }
                    if $0.0.kind != $1.0.kind { return $0.0.kind.rawValue < $1.0.kind.rawValue }
                    return $0.0.title.localizedCaseInsensitiveCompare($1.0.title) == .orderedAscending
                }
                .prefix(100)
                .map(\.0)
        }
        selection = min(selection, max(0, results.count - 1))
    }

    fileprivate func count(for c: GalaxySearchCategory) -> Int {
        c == .all ? index.count : index.reduce(0) { $0 + ($1.kind.category == c ? 1 : 0) }
    }
}

// MARK: - Construcción del índice y puntaje

enum GalaxySearchIndex {
    static func build(snapshot snap: GalaxySnapshot?, techs: [GalaxySearchTech]) -> [GalaxySearchResult] {
        guard let snap else { return [] }
        var out: [GalaxySearchResult] = []
        let starName = Dictionary(snap.stars.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })

        // Estrellas con nombre visible
        for s in snap.stars where s.discovered && (s.nameVisible ?? s.explored) && !s.name.isEmpty {
            var parts = [s.isBlackHole ? "Wormhole" : s.starTypeName == "Black Holes" ? "Black hole" : (s.starTypeName.isEmpty ? "Star" : s.starTypeName.replacingOccurrences(of: " Stars", with: " Star"))]
            if s.explored { parts.append(s.planetCount == 1 ? "1 planet" : "\(s.planetCount) planets") } else { parts.append("Unexplored") }
            if s.hasPlayerColony { parts.append("Your system") }
            if s.hasHostileFleet { parts.append("Hostile fleet") }
            out.append(GalaxySearchResult(
                id: "star:\(s.id)", kind: .star, title: s.name, subtitle: parts.joined(separator: " · "),
                keywords: s.starTypeName, colorHex: GalaxyTerritory.ownerHex(s), imagePath: nil, biomeKey: nil, target: .star(s.id)))
        }

        // Colonias propias y planetas conocidos
        for p in snap.map?.planets ?? [] where p.explored {
            let sys = starName[p.starId] ?? ""
            if let c = p.colony, c.isOwn {
                var parts = [c.isCapital ? "Capital" : "Your colony", "Population \(c.population)"]
                if c.isBuilding && !c.prodName.isEmpty {
                    parts.append("Building \(c.prodName)" + (c.prodEta > 0 ? " (\(Moo.plural(c.prodEta, "turn")))" : ""))
                } else {
                    parts.append("No project")
                }
                if c.blockaded { parts.append("Blockaded") }
                if c.popEta < 0 { parts.append("Starving") }
                out.append(GalaxySearchResult(
                    id: "colony:\(c.colonyId)", kind: .colony, title: c.name, subtitle: parts.joined(separator: " · "),
                    keywords: "\(p.name) \(sys) \(p.hover?.biomeName ?? "")", colorHex: c.ownerColorHex,
                    imagePath: nil, biomeKey: PlanetSpin.skin(p.biomeKey, p.id), target: .colony(colonyId: c.colonyId, starId: p.starId)))
            } else if !p.isAsteroid {
                let h = p.hover
                var parts = ["Planet"]
                if let h, !h.sizeName.isEmpty { parts.append(h.sizeName) }
                if let h, !h.biomeName.isEmpty { parts.append(h.biomeName) }
                if let c = p.colony {
                    parts.append(h?.ownerLogo.contains("SPACE_PIRATE") == true ? "Pirate base" : c.name.isEmpty ? (h?.ownerRaceName ?? "Foreign colony") : "\(h?.ownerRaceName ?? "Foreign") colony")
                } else if let h, h.maxPopulation > 0 {
                    parts.append("Maximum population \(h.maxPopulation)")
                }
                if !sys.isEmpty { parts.append(sys) }
                let title = p.colony?.name.isEmpty == false ? p.colony!.name : (h?.name.isEmpty == false ? h!.name : p.name)
                out.append(GalaxySearchResult(
                    id: "planet:\(p.id)", kind: .planet, title: title, subtitle: parts.joined(separator: " · "),
                    keywords: "\(p.name) \(sys) \(h?.ownerRaceName ?? "") \(h?.mineralName ?? "")",
                    colorHex: p.colony?.ownerColorHex, imagePath: nil, biomeKey: PlanetSpin.skin(p.biomeKey, p.id),
                    target: .planet(planetId: p.id, starId: p.starId)))
            }
        }

        // Flotas visibles
        for f in snap.fleets {
            var parts = [Moo.plural(f.shipCount, "ship")]
            if f.isPlayerOwned { parts.append(fleetStatusLabel(f.statusKey)) }
            if f.inTransit, let d = f.destinationStarId, let n = starName[d] {
                parts.append("To \(n)" + (f.turnsToArrive > 0 ? " (\(Moo.plural(f.turnsToArrive, "turn")))" : ""))
            } else if let o = f.orbitingStarId, let n = starName[o] {
                parts.append("At \(n)")
            }
            out.append(GalaxySearchResult(
                id: "fleet:\(f.id)", kind: .fleet, title: f.isPlayerOwned ? f.placeTitle { starName[$0] } : "\(f.ownerName) fleet",
                subtitle: parts.joined(separator: " · "),
                keywords: "\(f.ownerName) \(f.ships.map(\.name).joined(separator: " "))",
                colorHex: f.ownerColorHex, imagePath: nil, biomeKey: nil, target: .fleet(f.id)))
        }

        // Civilizaciones conocidas
        for c in snap.civilizations where c.isAlive && (c.isLocal || c.hasContactWithLocal) {
            var parts = [c.isLocal ? "Your empire" : (c.isMajor ? "Civilization" : "Minor civilization")]
            if c.atWarWithLocal { parts.append("At war") }
            // El snapshot trae los totales reales: de las demás civilizaciones serían información que el jugador no tiene
            if c.isLocal {
                parts.append(c.coloniesCount == 1 ? "1 colony" : "\(c.coloniesCount) colonies")
                parts.append("Score \(c.score)")
            }
            out.append(GalaxySearchResult(
                id: "civ:\(c.id)", kind: .civ, title: c.name, subtitle: parts.joined(separator: " · "),
                keywords: c.raceKey.replacingOccurrences(of: "race_", with: ""), colorHex: c.colorHex,
                imagePath: nil, biomeKey: nil, target: .civ(c.id)))
        }

        // Tecnologías
        for t in techs where !t.name.isEmpty {
            var sub = "Technology · " + techState(t.state)
            if t.state == "researching" || t.state == "available", t.turnsLeft > 0 { sub += " · \(Moo.plural(t.turnsLeft, "turn"))" }
            out.append(GalaxySearchResult(
                id: "tech:\(t.key)", kind: .tech, title: t.name, subtitle: sub, keywords: t.key,
                colorHex: nil, imagePath: t.icon, biomeKey: nil, target: .tech(t.key)))
        }
        return out
    }

    private static func techState(_ s: String) -> String {
        switch s {
        case "completed": return "Researched"
        case "researching": return "Researching"
        case "available": return "Available"
        case "locked": return "Locked"
        default: return s.capitalized
        }
    }

    static func defaultOrder(_ a: GalaxySearchResult, _ b: GalaxySearchResult) -> Bool {
        if a.kind != b.kind { return a.kind.rawValue < b.kind.rawValue }
        return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
    }

    /// Prefijo exacto > prefijo de palabra > subcadena > subsecuencia (fuzzy). nil = no coincide.
    static func score(_ query: String, _ r: GalaxySearchResult) -> Int? {
        let q = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let t = r.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        if t == q { return 1000 }
        if t.hasPrefix(q) { return 900 - min(t.count, 80) }
        if t.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(q) }) { return 750 }
        if t.contains(q) { return 600 }
        let k = (r.keywords + " " + r.subtitle).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        if k.contains(q) { return 400 }
        // Subsecuencia: cada letra en orden; premia letras contiguas
        var score = 0, run = 0
        var it = t.makeIterator()
        outer: for qc in q where !qc.isWhitespace {
            while let tc = it.next() {
                if tc == qc { run += 1; score += run; continue outer }
                run = 0
            }
            return nil
        }
        return 100 + min(score * 4, 200)
    }
}

// MARK: - Vista

struct GalaxySearchOverlay: View {
    @ObservedObject var store: GameStore
    @ObservedObject var camera: GalaxyCamera
    @ObservedObject private var state = GalaxySearchState.shared

    var body: some View {
        ZStack {
            if state.isOpen && store.snapshot != nil {
                Moo.scrim.mooStageScrim { state.close() }
                    .mooTransition(MooAnim.popupTransition())
                GalaxySearchPanel(store: store, state: state, onPick: pick)
                    .padding(.top, 120)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .mooTransition(MooAnim.noticeTransition(), z: 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(state.isOpen)
        .onChange(of: store.snapshot == nil) { _, gone in if gone { state.close() } }
    }

    /// Ejecuta el resultado: ↩ abre su pantalla o lo enfoca; ⌘↩ (`onMap`) siempre lo muestra en el mapa.
    private func pick(_ r: GalaxySearchResult, onMap: Bool) {
        state.close()
        switch r.target {
        case .star(let sid):
            showOnMap(star: sid)
        case .colony(let cid, let sid):
            if onMap { showOnMap(star: sid) } else { store.open(.colony(cid)) }
        case .planet(let pid, let sid):
            if onMap { showOnMap(star: sid) } else { Task { await store.openPlanetInfo(pid) } }
        case .fleet(let fid):
            guard let f = store.snapshot?.fleets.first(where: { $0.id == fid }) else { return }
            leaveScreen()
            // Como StageGalaxyView.FocusCameraOnFleetAndSelect (GameStore+Pendientes.focusNextIdleFleet)
            if let sid = f.orbitingStarId, !f.inTransit {
                store.centerTargetFleetId = fid
                Task {
                    await store.selectStar(sid)
                    await store.selectFleet(fid)   // también una ajena: si no, la propia seguiría lista para recibir órdenes
                }
            } else {
                store.centerTargetPoint = SIMD2<Float>(f.x, f.y)
                Task { await store.selectFleet(fid) }
            }
        case .civ(let cid):
            state.focusCivId = cid
            store.open(.diplomacy)
        case .tech(let key):
            state.focusTechKey = key
            Task { await store.openTechTree() }
        }
    }

    private func leaveScreen() {
        if store.screen != .galaxy { store.closeScreen() }
    }

    private func showOnMap(star sid: Int) {
        leaveScreen()
        store.centerTargetStarId = sid
        Task { await store.selectStar(sid) }
    }
}

private struct GalaxySearchPanel: View {
    @ObservedObject var store: GameStore
    @ObservedObject var state: GalaxySearchState
    let onPick: (GalaxySearchResult, Bool) -> Void
    @FocusState private var fieldFocused: Bool
    @State private var keyMonitor: Any?

    private let rowHeight: CGFloat = 44
    private let maxRows = 9

    var body: some View {
        VStack(spacing: 0) {
            searchField
            MooSegments(items: GalaxySearchCategory.allCases.map { .init(id: $0, label: $0.rawValue, count: state.count(for: $0)) },
                        selection: $state.category)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            Rectangle().fill(Moo.line).frame(height: 1)
            resultsList
            footer
        }
        .frame(width: 720)
        .mooPanel(floating: true)
        .onAppear {
            state.rebuildIndex(store)
            fieldFocused = true
            installKeyMonitor()
            Task { await state.loadTechs(store) }
        }
        .onDisappear { removeKeyMonitor() }
        .onChange(of: state.query) { _, _ in state.selection = 0; state.refilter() }
        .onChange(of: state.category) { _, _ in state.selection = 0; state.refilter() }
        .onChange(of: store.snapshot?.turn) { _, _ in
            state.rebuildIndex(store)
            Task { await state.loadTechs(store) }
        }
    }

    private var searchField: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .semibold)).foregroundStyle(Moo.accent)
            TextField("", text: $state.query, prompt: Text("Search stars, colonies, planets, fleets, races and technologies").foregroundStyle(Moo.textDim))
                .textFieldStyle(.plain)
                .font(Moo.body(16))
                .foregroundStyle(Moo.text)
                .focused($fieldFocused)
            MooKeycap("esc")
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
    }

    private var resultsList: some View {
        Group {
            if state.results.isEmpty {
                Text(state.query.isEmpty ? "Nothing to show in this category." : "Nothing matches “\(state.query)”.")
                    .font(Moo.body(13))
                    .foregroundStyle(Moo.textDim)
                    .frame(maxWidth: .infinity, minHeight: 90)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(state.results.enumerated()), id: \.element.id) { i, r in
                                Button { onPick(r, NSEvent.modifierFlags.contains(.command)) } label: {
                                    row(r, selected: i == state.selection)
                                }
                                .buttonStyle(.plain)
                                .focusable(false)   // el foco se queda en el campo de búsqueda
                                .id(r.id)
                            }
                        }
                    }
                    .frame(height: min(CGFloat(state.results.count), CGFloat(maxRows)) * rowHeight)
                    .onChange(of: state.selection) { _, i in
                        guard state.results.indices.contains(i) else { return }
                        proxy.scrollTo(state.results[i].id)
                    }
                }
            }
        }
    }

    private func row(_ r: GalaxySearchResult, selected: Bool) -> some View {
        HStack(spacing: 12) {
            icon(r).frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(r.title.uppercased()).font(Moo.title(13)).lineLimit(1)
                    .foregroundStyle(r.colorHex.map { Moo.race($0) } ?? Moo.text)
                Text(r.subtitle).font(Moo.body(11)).foregroundStyle(Moo.textSoft).lineLimit(1)
            }
            Spacer(minLength: 8)
            if selected { MooKeycap("⏎") }
        }
        .padding(.horizontal, 16)
        .mooRow(selected: selected, height: rowHeight)
    }

    @ViewBuilder
    private func icon(_ r: GalaxySearchResult) -> some View {
        switch r.kind {
        case .colony, .planet:
            GameAssetImage(r.biomeKey.flatMap { AssetCatalog.shared.planetGlobe(biomeKey: $0) },
                           fallback: r.kind.symbol, color: Moo.tealIcon)
                .scaledToFit()
        case .civ:
            if case .civ(let cid) = r.target,
               let folder = store.snapshot?.civilizations.first(where: { $0.id == cid })?.raceAssetFolder {
                GameAssetImage(AssetCatalog.shared.raceLogo(folder: folder), fallback: r.kind.symbol, color: Moo.tealIcon)
                    .scaledToFit()
            } else {
                symbol(r.kind)
            }
        case .tech:
            GameAssetImage(AssetCatalog.shared.image(relativePath: r.imagePath), fallback: r.kind.symbol, color: Moo.research)
                .scaledToFit()
        case .star:
            if case .star(let sid) = r.target, let s = store.snapshot?.stars.first(where: { $0.id == sid }) {
                let c = starTypeRGBA(s.starTypeKey, isBlackHole: s.isBlackHole, isOrion: s.isOrion)
                Circle().fill(Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))).frame(width: 12, height: 12)
            }
        case .fleet:
            if let img = AssetCatalog.shared.swf("EmpireBottomBar", 193) {
                Image(nsImage: img).resizable().renderingMode(.template).interpolation(.high).scaledToFit()
                    .foregroundStyle(Moo.race(r.colorHex))   // el dibujo ocupa el centro del bitmap
            }
        }
    }

    private func symbol(_ k: GalaxySearchKind) -> some View {
        Image(systemName: k.symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Moo.tealIcon)
    }

    private var footer: some View {
        HStack(spacing: 18) {
            hint("↑↓", "Move")
            hint("⏎", "Open")
            hint("⌘⏎", "Show on the map")
            hint("tab", "Next category")
            Spacer()
            Text(state.results.count < state.found ? "First \(Moo.num(state.results.count)) of \(Moo.num(state.found))" : Moo.plural(state.found, "result")).font(Moo.body(11)).foregroundStyle(Moo.textDim)
        }
        .padding(.horizontal, 16)
        .frame(height: 36)
        .background(Moo.raised)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 6) {
            MooKeycap(key)
            Text(label).font(Moo.body(11)).foregroundStyle(Moo.textSoft)
        }
    }

    // MARK: Teclado
    // Monitor local: corre antes que los atajos de la ventana, así Esc no abre la pausa del mapa y ↑↓ no mueven el cursor del campo.

    private func installKeyMonitor() {
        removeKeyMonitor()
        let state = self.state
        let pick = onPick
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard state.isOpen else { return event }
            switch event.keyCode {
            case 53:   // Esc
                state.close()
                return nil
            case 126:  // ↑
                state.move(-1)
                return nil
            case 125:  // ↓
                state.move(1)
                return nil
            case 48:   // Tab / ⇧Tab
                state.cycleCategory(event.modifierFlags.contains(.shift) ? -1 : 1)
                return nil
            case 36, 76:   // Return / Enter
                if state.results.indices.contains(state.selection) {
                    pick(state.results[state.selection], event.modifierFlags.contains(.command))
                }
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
    }
}
