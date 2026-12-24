import SwiftUI

/// Planetas conocidos que no son tuyos, a la derecha sobre el mapa. Un clic elige el planeta y lleva el mapa a su sistema.
struct PlanetsPanel: View {
    @ObservedObject var store: GameStore

    @State private var data: PlanetsKnownDto?
    @State private var loadError: String?

    static var width: CGFloat { 836 + 2 * (MooStyle.inset - 12) }
    private static let filters: [(id: String, label: String)] = [("all", "All"), ("free", "Free"), ("colonize", "Colonizable"), ("owned", "Owned"), ("flagged", "Flagged")]
    // Las filas dejan libre la barra de desplazamiento; el encabezado usa el mismo ancho para quedar alineado
    private static var rowWidth: CGFloat { width - 17 }
    private enum Col {
        static let pop: CGFloat = 58, size: CGFloat = 66, biome: CGFloat = 86, minerals: CGFloat = 78, gravity: CGFloat = 60
        static let specials: CGFloat = 62, turns: CGFloat = 60, rating: CGFloat = 54, flag: CGFloat = 34
    }

    var body: some View {
        // `group` guarda el dueño elegido ("" = cualquiera)
        let state = store.list("planets", default: .init(sort: MooSort(key: "pop", ascending: false)))
        let all = data?.planets ?? []
        let owners = (data?.civilizations ?? []).filter { c in c.hasContact && all.contains { $0.ownerRaceKey == c.raceKey } }
        // El filtro se recuerda entre partidas: un dueño que no está en esta no cuenta
        let owner = owners.contains { $0.raceKey == state.wrappedValue.group } ? state.wrappedValue.group : ""
        let found = all.filter { matches($0, owner: owner, search: state.wrappedValue.search) }
        let shown = sorted(found.filter { passes($0, state.wrappedValue.filter) }, by: state.wrappedValue.sort)
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                MooHeader(text: "Known planets", size: 20)
                Spacer(minLength: 0)
                MooCloseButton { store.rightPanel = .none }
            }
            .padding(.leading, MooStyle.inset).padding(.trailing, MooStyle.inset - 6).frame(height: 48).mooHeaderBand()
            HStack(spacing: 8) {
                MooSearchField(placeholder: "Search planet, biome or special", text: state.search, width: 205)
                MooDropdown(title: "Owner", options: [("", "Any owner")] + owners.map { ($0.raceKey, $0.name.uppercased()) }, selection: Binding(get: { owner }, set: { state.wrappedValue.group = $0 })).frame(width: 124)
                MooSegments(items: Self.filters.map { f in .init(id: f.id, label: f.label, count: found.filter { passes($0, f.id) }.count) },
                            selection: state.filter, padding: 8)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, MooStyle.inset).padding(.vertical, 12)
            columns(state.sort)
            if let loadError {
                MooEmptyState(title: "The list could not be loaded", text: loadError, button: "Try again") { Task { await reload() } }
            } else if shown.isEmpty, data != nil {
                if all.isEmpty { MooEmptyState(title: "No known planets yet") }
                else { MooEmptyState(title: "No planets match", button: "Show all") { state.wrappedValue.filter = "all"; state.wrappedValue.group = ""; state.wrappedValue.search = "" } }
            } else {
                ScrollView { LazyVStack(alignment: .leading, spacing: 0) { ForEach(shown) { row($0, state) } } }
            }
        }
        .frame(width: Self.width)
        .frame(maxHeight: 740)
        .mooPanel(floating: true)
        .contentShape(Rectangle())
        .onTapGesture {}
        .padding(.top, Moo.topBarHeight + 12)
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .task(id: "\(store.sessionGeneration)-\(store.snapshot?.turn ?? 0)") { await reload() }
    }

    private func matches(_ p: PlanetsRowDto, owner: String, search: String) -> Bool {
        (owner.isEmpty || p.ownerRaceKey == owner)
            && (search.isEmpty || p.name.localizedCaseInsensitiveContains(search) || p.biomeName.localizedCaseInsensitiveContains(search)
                || p.specials.contains { $0.name.localizedCaseInsensitiveContains(search) })
    }

    /// Lleva puntaje: podría ser tuyo, aunque antes haya que echar a quien lo custodia.
    private func suitable(_ p: PlanetsRowDto) -> Bool { p.colonizableByPlayer == true && p.ownerRaceKey == nil }
    private func canColonize(_ p: PlanetsRowDto) -> Bool { suitable(p) && p.guardedBy == nil }

    private func passes(_ p: PlanetsRowDto, _ filter: String) -> Bool {
        switch filter {
        case "free": return p.ownerRaceKey == nil
        case "colonize": return canColonize(p)
        case "owned": return p.ownerRaceKey != nil
        case "flagged": return p.isFlagged
        default: return true
        }
    }

    private func sorted(_ list: [PlanetsRowDto], by sort: MooSort) -> [PlanetsRowDto] {
        func value(_ p: PlanetsRowDto) -> Int {
            switch sort.key {
            case "size": return p.sizeLevel
            case "biome": return p.biomeRating
            case "minerals": return p.mineralRating
            case "gravity": return ["Low", "Normal", "High"].firstIndex(of: p.gravity) ?? 1
            case "specials": return p.specials.count
            case "capital": return p.distance
            case "nearest": return p.nearestColonyEta ?? -1
            case "rating": return suitable(p) ? p.advisorRating ?? 0 : -1
            case "flag": return p.isFlagged ? 1 : 0
            default: return p.estimatedMaxPop ?? 0
            }
        }
        let missing = ["capital", "nearest", "rating"].contains(sort.key)   // sin dato: siempre al final
        return list.sorted { a, b in
            let byName = a.name.localizedStandardCompare(b.name) == .orderedAscending
            if sort.key == "name" { return a.name == b.name ? a.id < b.id : byName == sort.ascending }
            let (x, y) = (value(a), value(b))
            if missing, (x < 0) != (y < 0) { return y < 0 }
            return x == y ? byName : (x < y) == sort.ascending
        }
    }

    private func columns(_ sort: Binding<MooSort>) -> some View {
        HStack(spacing: 0) {
            MooColumnHeader(key: "name", text: "Planet", sort: sort)
            MooColumnHeader(key: "pop", icon: ColonyIcon.image(ColonyIcon.population), numeric: true, tip: "Maximum population your race can support here.", sort: sort).frame(width: Col.pop).padding(.trailing, 14)
            MooColumnHeader(key: "size", text: "Size", sort: sort).frame(width: Col.size)
            MooColumnHeader(key: "biome", text: "Biome", sort: sort).frame(width: Col.biome)
            MooColumnHeader(key: "minerals", text: "Minerals", sort: sort).frame(width: Col.minerals)
            MooColumnHeader(key: "gravity", text: "Gravity", sort: sort).frame(width: Col.gravity)
            MooColumnHeader(key: "specials", text: "Specials", sort: sort).frame(width: Col.specials)
            MooColumnHeader(key: "nearest", text: "Nearest", numeric: true, tip: "Turns for a colony ship from your nearest colony", sort: sort).frame(width: Col.turns)
            MooColumnHeader(key: "capital", text: "Capital", numeric: true, tip: "Turns for a colony ship from your capital", sort: sort).frame(width: Col.turns)
            MooColumnHeader(key: "rating", text: "Rating", numeric: true, tip: "Suitability for your race relative to your best colonizable planet (100). A guarded planet keeps a quarter of its rating.", sort: sort).frame(width: Col.rating)
            MooColumnHeader(key: "flag", text: "", numeric: true, tip: "Flagged planets", sort: sort).frame(width: Col.flag)
        }
        .padding(.horizontal, MooStyle.inset)
        .frame(width: Self.rowWidth, height: 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Moo.raised)
    }

    private func row(_ p: PlanetsRowDto, _ state: Binding<MooListState>) -> some View {
        Button { select(p, state) } label: {
            HStack(spacing: 0) {
                GameAssetImage(AssetCatalog.shared.planetGlobe(biomeKey: PlanetSpin.skin(p.biomeKey, p.id)) ?? AssetCatalog.shared.image(relativePath: p.biomeIcon), fallback: "globe", color: Moo.textDim)
                    .frame(width: 30, height: 30).padding(.trailing, 10)
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.name).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(Moo.text)
                    if let owner = p.ownerName {
                        Text(owner).font(Moo.title(11)).textCase(.uppercase).raceText(Moo.race(p.ownerColorHex ?? ""))
                    } else if let g = p.guardedBy {
                        Text("\(g) in orbit").font(Moo.body(11)).foregroundStyle(Moo.danger)
                    } else if canColonize(p) {
                        Text("Colonizable").font(Moo.body(11)).foregroundStyle(Moo.positive)
                    }
                }
                Spacer(minLength: 4)
                number(p.estimatedMaxPop ?? 0, Moo.text).frame(width: Col.pop, alignment: .trailing).padding(.trailing, 14)
                rated(p.sizeName, p.sizeRating).frame(width: Col.size, alignment: .leading)
                rated(p.biomeName, p.biomeRating).frame(width: Col.biome, alignment: .leading)
                rated(p.mineralName, p.mineralRating).frame(width: Col.minerals, alignment: .leading)
                Text(p.gravity).font(Moo.body(12)).foregroundStyle(store.mapPlanet(p.id)?.hover?.gravityBad == true ? Moo.danger : Moo.textSoft).frame(width: Col.gravity, alignment: .leading)
                HStack(spacing: 4) {
                    ForEach(p.specials.prefix(3)) { s in
                        GameAssetImage(AssetCatalog.shared.image(relativePath: s.icon), fallback: "sparkles", color: Moo.textSoft).frame(width: 20, height: 20).help(s.name)
                    }
                }
                .frame(width: Col.specials, alignment: .leading)
                number(p.nearestColonyEta ?? 0, Moo.text).frame(width: Col.turns, alignment: .trailing)
                number(p.distance, Moo.textSoft).frame(width: Col.turns, alignment: .trailing)
                number(suitable(p) ? p.advisorRating ?? 0 : 0, p.guardedBy == nil ? Moo.positive : Moo.danger).frame(width: Col.rating, alignment: .trailing)
                Color.clear.frame(width: Col.flag, height: 1)
            }
            .lineLimit(1)
            .padding(.horizontal, MooStyle.inset)
            .frame(width: Self.rowWidth)
            .mooRow(selected: state.wrappedValue.current == p.id, height: 44)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            Button { toggleFlag(p) } label: {
                Image(systemName: p.isFlagged ? "flag.fill" : "flag").font(.system(size: 13)).foregroundStyle(p.isFlagged ? Moo.accent : Moo.textDim)
                    .frame(width: 36, height: 42).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(p.isFlagged ? "Remove the flag" : "Flag this planet")
            .padding(.trailing, 4)
        }
    }

    private func rated(_ text: String, _ rating: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(text).font(Moo.body(12)).foregroundStyle(Moo.textSoft)
            ColonySegmentBar(rating: rating)
        }
    }

    private func number(_ v: Int, _ color: Color) -> some View {
        Text(v > 0 ? Moo.num(v) : "–").font(Moo.body(13, weight: .medium)).foregroundStyle(v > 0 ? color : Moo.textDim)
    }

    private func select(_ p: PlanetsRowDto, _ state: Binding<MooListState>) {
        AudioManager.shared.click()
        state.wrappedValue.current = p.id
        store.centerTargetStarId = p.starId
        Task { await store.selectStar(p.starId) }
    }

    private func reload() async {
        do { data = try await store.planetsGetKnown(); loadError = nil } catch { loadError = error.localizedDescription }
    }

    private func toggleFlag(_ p: PlanetsRowDto) {
        Task {
            do {
                data = try await store.planetsSetFlag(planetId: p.id, flagged: !p.isFlagged)
                AudioManager.shared.play("BUTTON_SELECTION")
            } catch { store.errorMessage = error.localizedDescription }
        }
    }
}
