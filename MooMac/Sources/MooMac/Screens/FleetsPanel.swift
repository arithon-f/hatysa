import SwiftUI

/// Lista de tus flotas, a la derecha sobre el mapa. Un clic elige la flota y lleva el mapa hasta ella.
struct FleetsPanel: View {
    static var width: CGFloat { 480 + 2 * (MooStyle.inset - 12) }
    @ObservedObject var store: GameStore

    @State private var data: FleetsListDto?
    @State private var loadError: String?

    private static let filters: [(id: String, label: String)] = [
        ("all", "All"), ("idle", "Idle"), ("moving", "Moving"), ("damaged", "Damaged"), ("refit", "Refit"),
    ]
    private enum Col { static let status: CGFloat = 104, power: CGFloat = 66 }

    var body: some View {
        let state = store.list("fleets", default: .init(sort: MooSort(key: "attack", ascending: false)))
        let all = data?.fleets ?? []
        let idle = Set((store.snapshot?.fleets ?? []).filter(\.isIdle).map(\.id))
        let found = all.filter { matches($0, state.wrappedValue.search) }
        let shown = sorted(found.filter { passes($0, state.wrappedValue.filter, idle) }, by: state.wrappedValue.sort)
        VStack(spacing: 0) {
            header
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    MooSearchField(placeholder: "Search place or ship", text: state.search)
                    MooButton("Send scouts", size: .small) {
                        Task { await store.exploreAllIdleScouts(); await reload() }
                    }
                    .disabled(!all.contains { $0.fleetKind == "scout" && idle.contains($0.id) } || store.isBusy)
                    .mooTip("SEND SCOUTS", "Send every idle scout to auto-explore.")
                }
                MooSegments(items: Self.filters.map { f in
                    .init(id: f.id, label: f.label, count: found.filter { passes($0, f.id, idle) }.count)
                }, selection: state.filter, expand: true)
            }
            .padding(.horizontal, MooStyle.inset).padding(.vertical, 12)
            columns(state.sort)
            if let loadError {
                MooEmptyState(title: "The list could not be loaded", text: loadError, button: "Try again") { Task { await reload() } }
            } else if shown.isEmpty, data != nil {
                if all.isEmpty { MooEmptyState(title: "You have no fleets") }
                else { MooEmptyState(title: "No fleets match", button: "Show all") { state.wrappedValue.filter = "all"; state.wrappedValue.search = "" } }
            } else {
                ScrollView { LazyVStack(spacing: 0) { ForEach(shown) { row($0, idle: idle.contains($0.id)) } } }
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
        // Las órdenes del panel de flota también cambian la lista
        .task(id: listKey) { await reload() }
    }

    private var listKey: String {
        // Los créditos: una mejora de naves no cambia nada más de la clave
        "\(store.sessionGeneration)-\(store.snapshot?.turn ?? 0)-\(store.snapshot?.player.credits ?? 0)-" + (store.snapshot?.fleets ?? []).filter(\.isPlayerOwned)
            .map { "\($0.id):\($0.shipCount):\($0.statusKey):\($0.destinationNodeId ?? 0)" }.joined(separator: ",")
    }

    private func matches(_ f: FleetsRowDto, _ search: String) -> Bool {
        search.isEmpty || f.locationName.localizedCaseInsensitiveContains(search) || f.locationDetail.localizedCaseInsensitiveContains(search)
            || f.ships.contains { $0.name.localizedCaseInsensitiveContains(search) || $0.hullName.localizedCaseInsensitiveContains(search) }
    }

    private func passes(_ f: FleetsRowDto, _ filter: String, _ idle: Set<Int>) -> Bool {
        switch filter {
        case "idle": return idle.contains(f.id)
        case "moving": return f.eta > 0
        case "damaged": return f.damagedCount > 0
        case "refit": return f.upgradableCount > 0
        default: return true
        }
    }

    private func sorted(_ list: [FleetsRowDto], by sort: MooSort) -> [FleetsRowDto] {
        func before(_ a: FleetsRowDto, _ b: FleetsRowDto) -> Bool {
            switch sort.key {
            case "location": return a.locationName.localizedStandardCompare(b.locationName) == .orderedAscending
            case "status": return (status(a), a.eta) < (status(b), b.eta)
            case "ships": return a.shipCount < b.shipCount
            case "defense": return a.defense < b.defense
            default: return a.attack < b.attack
            }
        }
        return list.sorted { sort.ascending ? before($0, $1) : before($1, $0) }
    }

    private func status(_ f: FleetsRowDto) -> String {
        f.eta > 0 ? Moo.plural(f.eta, "turn") : f.status == "Blockading" ? f.status : fleetStatusLabel(f.statusKey)
    }

    // MARK: Encabezado

    private var header: some View {
        HStack(spacing: 16) {
            MooHeader(text: "Fleets", size: 20)
            Spacer(minLength: 0)
            power(111, data?.totalAttack, Moo.attack).mooTip("TOTAL ATTACK")
            power(114, data?.totalDefense, Moo.defense).mooTip("TOTAL DEFENSE")
            MooCloseButton { store.rightPanel = .none }
        }
        .padding(.leading, MooStyle.inset).padding(.trailing, MooStyle.inset - 6)
        .frame(height: 48)
        .mooHeaderBand()
    }

    private func power(_ icon: Int, _ value: Int?, _ color: Color) -> some View {
        HStack(spacing: 5) {
            if let img = ColonySwfAssets.shared.swf("FleetManagement", icon) { Image(nsImage: img).resizable().scaledToFit().frame(width: 16, height: 16) }
            Text(value.map { Moo.num($0) } ?? "").font(Moo.body(13, weight: .bold)).foregroundStyle(color)
        }
    }

    private func columns(_ sort: Binding<MooSort>) -> some View {
        HStack(spacing: 0) {
            MooColumnHeader(key: "location", text: "Location", sort: sort)
            MooColumnHeader(key: "ships", text: "Ships", numeric: true, sort: sort).frame(width: 52)
            MooColumnHeader(key: "status", text: "Status", sort: sort).padding(.leading, 14).frame(width: Col.status)
            MooColumnHeader(key: "attack", text: "Attack", numeric: true, sort: sort).frame(width: Col.power)
            MooColumnHeader(key: "defense", text: "Defense", numeric: true, sort: sort).frame(width: Col.power)
        }
        .padding(.horizontal, MooStyle.inset)
        .frame(height: 28)
        .background(Moo.raised)
    }

    // MARK: Fila

    private func row(_ f: FleetsRowDto, idle: Bool) -> some View {
        let picked = store.selectedFleetId == f.id || store.fleetExtraIds.contains(f.id)
        return VStack(spacing: 0) {
            Button { select(f) } label: {
                HStack(spacing: 0) {
                    GameAssetImage(AssetCatalog.shared.image(relativePath: f.locationIcon), fallback: "circle.fill", color: Moo.textDim)
                        .frame(width: 22, height: 22).padding(.trailing, 10)
                    Text(f.eta > 0 ? "To \(f.locationName)" : f.locationName).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(f.locationIsExplored ? Moo.text : Moo.textDim).lineLimit(1)
                    Spacer(minLength: 6)
                    number(f.shipCount, Moo.text).frame(width: 40, alignment: .trailing)
                    HStack(spacing: 5) {
                        if idle { Circle().fill(Moo.warning).frame(width: 7, height: 7) }
                        Text(status(f))
                            .font(Moo.body(13)).foregroundStyle(f.eta > 0 ? Moo.text : Moo.textSoft).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 14).frame(width: Col.status)
                    number(f.attack, Moo.attack).frame(width: Col.power, alignment: .trailing)
                    number(f.defense, Moo.defense).frame(width: Col.power, alignment: .trailing)
                }
                .padding(.bottom, 16)
                .overlay(alignment: .bottomLeading) {
                    Text((f.locationDetail.isEmpty ? "" : f.locationDetail.uppercased() + " · ") + f.composition).font(Moo.title(11)).foregroundStyle(Moo.textDim).lineLimit(1).padding(.leading, 32)
                }
                .padding(.horizontal, MooStyle.inset)
                .mooRow(selected: picked, height: 44)
            }
            .buttonStyle(.plain)
            if f.upgradableCount > 0 {
                HStack {
                    Text("\(Moo.plural(f.upgradableCount, "ship")) can be refitted here").font(Moo.body(11)).foregroundStyle(Moo.textDim)
                    Spacer(minLength: 0)
                    Button(f.affordableCount == 0 ? "Not enough credits" : "Refit \(Moo.num(f.affordableCount)) for \(Moo.num(f.affordableCost)) BC") { Task { await store.openFleetRefit(f.id) } }
                        .buttonStyle(.moo(.buy, .small))
                        .disabled(f.affordableCount == 0 || store.isBusy)
                }
                .padding(.leading, MooStyle.inset + 32).padding(.trailing, MooStyle.inset)
                .mooRow(selected: picked, height: 34, hoverable: false)
            }
        }
    }

    private func number(_ v: Int, _ color: Color) -> some View {
        Text(Moo.num(v)).font(Moo.body(13, weight: .medium)).foregroundStyle(color)
    }

    private func select(_ f: FleetsRowDto) {
        AudioManager.shared.play("FLEET_SELECT")   // GalaxyViewUserInput: sonido propio al seleccionar una flota
        if ClickHarness.shiftDown { Task { await store.toggleExtraFleet(f.id) }; return }
        if let s = store.snapshot?.fleets.first(where: { $0.id == f.id }) { store.centerTargetPoint = SIMD2<Float>(s.x, s.y) }
        Task { await store.selectFleet(f.id) }
    }

    private func reload() async {
        do { data = try await store.fleetsGetList(); loadError = nil } catch { loadError = error.localizedDescription }
    }
}
