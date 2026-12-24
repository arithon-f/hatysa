import SwiftUI

// MARK: - Ventanas de órdenes de flota: construir (SWFBuildPopup con nave obrera), mejorar (SWFShipUpgradePopup),
// desguazar (SWFFleetScrapPopup) y el aviso al colonizar. Las dibuja CombatOverlay, de a una.

struct FleetOrderPopupView: View {
    @ObservedObject var store: GameStore
    let popup: FleetOrderPopup

    var body: some View {
        switch popup {
        case .build(let o):
            FleetBuildPopup(options: o, onBuild: { key in
                close()
                Task { await store.fleetBuild(fleetId: o.fleetId, key: key) }
            }, onClose: close)
            .onAppear { AudioManager.shared.play("COLONY_OPEN_BUILDING") }   // SWFBuildPopup.OnBuildPopupOpen
            .onDisappear { AudioManager.shared.play("COLONY_CLOSE_BUILDING") }
        case .upgrade(let o, _):
            FleetUpgradePopup(options: o, onUpgrade: { ships in
                close()
                Task { await store.fleetUpgrade(fleetId: o.fleetId, shipIds: ships) }
            }, onClose: close)
        case .scrap(let o, let ships):
            FleetScrapPopup(options: o, onScrap: { q in
                close()
                Task { await store.fleetScrap(fleetId: o.fleetId, shipIds: ships, quantity: q) }
            }, onClose: close)
        case .colonize(let c, let fleetId, let ships):
            MooPopup(title: c.title, onCancel: close) {
                Text(c.message).fixedSize(horizontal: false, vertical: true)
            } buttons: {
                MooButton("Cancel", key: .escape, action: close)
                MooButton("Colonize", .confirmDanger) {
                    close()
                    Task { await store.confirmColonize(fleetId: fleetId, shipIds: ships) }
                }
            }
        case .partialMove(let fleetId, let nodeId, let place, let go, let stay):
            let ships = go.map(store.orderedShips).reduce(0, +)
            MooPopup(title: stay.count == 1 ? "One fleet can't join the move" : "\(stay.count) fleets can't join the move", onCancel: close) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Can't go to \(place):")
                    ForEach(stay, id: \.fleetId) { Text("\(line($0.fleetId)), \(store.whyNotGoing($0) ?? "")").foregroundStyle(Moo.warning) }
                    Text("Ready to go:")
                    ForEach(go, id: \.self) { Text(line($0)).foregroundStyle(Moo.text) }
                }
                .fixedSize(horizontal: false, vertical: true)
            } buttons: {
                MooButton("Cancel", key: .escape, action: close)
                MooButton("Send \(Moo.plural(ships, "ship"))", .primary, key: .return) {
                    close()
                    guard store.selectedFleetId == fleetId else { return }
                    Task { await store.sendFleets(go, to: nodeId) }
                }
            }
        }
    }

    private func line(_ id: Int) -> String {
        "\(store.fleetPlace(id)), \(Moo.plural(store.orderedShips(id), "ship"))"
    }

    private func close() { store.fleetOrderPopup = nil }
}

@MainActor private func orderIcon(_ path: String, side: CGFloat, dim: Bool = false) -> some View {
    Group {
        if let img = AssetCatalog.shared.image(relativePath: path) {
            Image(nsImage: dim ? FleetArt.dimmed(img, path) : img).resizable().interpolation(.high).scaledToFit()
        } else {
            Color.clear
        }
    }
    .frame(width: side, height: side)
}

// MARK: - Construir

private struct FleetBuildPopup: View {
    let options: FleetBuildOptionsDto
    let onBuild: (String) -> Void
    let onClose: () -> Void

    @State private var chosen: String?
    @State private var confirming: FleetBuildItemDto?

    private var focus: FleetBuildItemDto? {
        options.items.first { $0.key == chosen } ?? options.items.first(where: \.available) ?? options.items.first
    }

    var body: some View {
        if let it = confirming {
            MooPopup(title: it.warningTitle ?? "", onCancel: { confirming = nil }) {
                Text(it.warningMessage ?? "").fixedSize(horizontal: false, vertical: true)
            } buttons: {
                MooButton("Cancel", key: .escape) { confirming = nil }
                MooButton(it.warningConfirm ?? "Build", .primary) { onBuild(it.key) }
            }
        } else {
            MooPopup(title: options.title, width: 640, onCancel: onClose) {
                HStack(alignment: .top, spacing: 20) {
                    ScrollView { LazyVStack(spacing: 0) { ForEach(options.items) { row($0) } } }
                        .frame(width: 290)
                    detail.frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 340)
            } buttons: {
                MooButton("Cancel", key: .escape, action: onClose)
                MooButton("Build", .primary, key: .return) {
                    guard let it = focus, it.available else { return }
                    if it.warningMessage != nil { confirming = it } else { onBuild(it.key) }
                }
                .disabled(focus?.available != true)
            }
        }
    }

    private func row(_ it: FleetBuildItemDto) -> some View {
        Button { chosen = it.key } label: {
            HStack(spacing: 10) {
                orderIcon(it.icon, side: 34, dim: !it.available)
                VStack(alignment: .leading, spacing: 2) {
                    Text(it.name).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(it.available ? Moo.text : Moo.textDim).lineLimit(1)
                    Text(it.inProgress ? "In progress" : Moo.plural(it.eta, "turn")).font(Moo.body(11))
                        .foregroundStyle(it.inProgress ? Moo.accent : Moo.textDim)
                }
            }
            .padding(.horizontal, 10)
            .mooRow(selected: focus?.key == it.key, height: 44)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var detail: some View {
        if let it = focus {
            VStack(alignment: .leading, spacing: 10) {
                orderIcon(it.icon, side: 72, dim: !it.available)
                Text(it.name).font(Moo.title(16)).textCase(.uppercase).foregroundStyle(Moo.text)
                ForEach(Array(it.stats.enumerated()), id: \.offset) { _, runs in
                    PostTurnRichText(runs: runs, fontSize: 13, weight: .medium, defaultColor: Moo.text, iconSize: 14)
                }
                ScrollView {
                    PostTurnRichText(runs: it.description, fontSize: 13, weight: .regular, defaultColor: Moo.textSoft, iconSize: 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let r = it.lockReason, !it.available { Text(r).font(Moo.body(13)).foregroundStyle(Moo.textDim) }
            }
        }
    }
}

// MARK: - Mejorar

private struct FleetUpgradePopup: View {
    let options: FleetUpgradeOptionsDto
    let onUpgrade: ([Int]) -> Void
    let onClose: () -> Void

    /// Cuántas naves de cada diseño; al abrir, las que alcanzan los créditos empezando por las más baratas (igual que la lista de flotas).
    @State private var amounts: [Int: Int]

    init(options: FleetUpgradeOptionsDto, onUpgrade: @escaping ([Int]) -> Void, onClose: @escaping () -> Void) {
        self.options = options
        self.onUpgrade = onUpgrade
        self.onClose = onClose
        var left = Double(options.credits), start: [Int: Int] = [:]
        for it in options.items.sorted(by: { Self.each($0) < Self.each($1) }) {
            let cost = Self.each(it), n = cost > 0 ? min(it.count, Int(left / cost)) : it.count
            start[it.id] = n
            left -= Double(n) * cost
        }
        _amounts = State(initialValue: start)
    }

    private static func each(_ it: FleetUpgradeItemDto) -> Double { Double(it.cost) / Double(max(1, it.count)) }
    private func amount(_ it: FleetUpgradeItemDto) -> Int { amounts[it.id] ?? 0 }

    var body: some View {
        let ships = options.items.reduce(0) { $0 + amount($1) }
        let cost = options.items.reduce(0) { $0 + Double(amount($1)) * Self.each($1) }
        let fits = cost <= Double(options.credits)
        MooPopup(title: "Refit ships to their newest design", width: 640, onCancel: onClose) {
            VStack(alignment: .leading, spacing: 14) {
                ScrollView { VStack(spacing: 0) { ForEach(options.items) { row($0) } } }
                    .frame(height: CGFloat(min(options.items.count, 5)) * 72)
                HStack(spacing: 4) {
                    Text("You have \(Moo.num(Double(options.credits.rounded(.down)))) BC.")
                    if !fits { Text("This costs \(Moo.num(cost.rounded(.up))) BC.").foregroundStyle(Moo.danger) }
                }
            }
        } buttons: {
            MooButton("Cancel", key: .escape, action: onClose)
            MooButton("Refit \(Moo.num(ships)) for \(Moo.num(cost.rounded(.up))) BC", .buy, key: .return) {
                onUpgrade(options.items.flatMap { $0.shipIds.prefix(amount($0)) })
            }
            .disabled(ships == 0 || !fits)
        }
    }

    private func row(_ it: FleetUpgradeItemDto) -> some View {
        HStack(spacing: 12) {
            orderIcon(it.icon, side: 52)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(it.name).foregroundStyle(Moo.text)
                    Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Moo.textDim)
                    Text(it.upgradeName).foregroundStyle(Moo.positive)
                }
                .font(Moo.title(13)).textCase(.uppercase).lineLimit(1)
                modules(it)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 2) {
                FleetCountStepper(value: amount(it), total: it.count) { amounts[it.id] = $0 }
                Text("\(Moo.num(Self.each(it).rounded(.up))) BC each").font(Moo.body(11)).foregroundStyle(Moo.credits).padding(.trailing, 8)
            }
        }
        .mooRow(height: 72, hoverable: false)
    }

    /// Módulos que cambian: los viejos atenuados y los nuevos con su marca (nuevo, mejora o más cantidad).
    private func modules(_ it: FleetUpgradeItemDto) -> some View {
        HStack(spacing: 3) {
            ForEach(Array(it.oldModules.prefix(8).enumerated()), id: \.offset) { _, m in
                orderIcon(m.icon, side: 20, dim: true).help(m.name)
            }
            more(it.oldModules)
            if !it.oldModules.isEmpty && !it.newModules.isEmpty {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Moo.textDim).padding(.horizontal, 2)
            }
            ForEach(Array(it.newModules.prefix(8).enumerated()), id: \.offset) { _, m in
                orderIcon(m.icon, side: 20)
                    .overlay(alignment: .topTrailing) {
                        if let badge = badge(m.tag) { Image(nsImage: badge).resizable().frame(width: 9, height: 9).offset(x: 3, y: -3) }
                    }
                    .help(m.name)
            }
            more(it.newModules)
        }
    }

    @ViewBuilder private func more(_ modules: [FleetUpgradeModuleDto]) -> some View {
        if modules.count > 8 {
            Text("+\(modules.count - 8)").font(Moo.body(11)).foregroundStyle(Moo.textDim).help(modules.dropFirst(8).map(\.name).joined(separator: ", "))
        }
    }

    private func badge(_ tag: String) -> NSImage? {
        switch tag {
        case "new": return AssetCatalog.shared.swf("ShipUpgradePopup", 80)
        case "moduleUpgrade", "quantityUpgrade": return AssetCatalog.shared.swf("ShipUpgradePopup", 78)
        default: return nil
        }
    }
}

// MARK: - Desguazar

private struct FleetScrapPopup: View {
    let options: FleetScrapOptionsDto
    let onScrap: (Int) -> Void
    let onClose: () -> Void

    @State private var quantity: Int

    init(options: FleetScrapOptionsDto, onScrap: @escaping (Int) -> Void, onClose: @escaping () -> Void) {
        self.options = options
        self.onScrap = onScrap
        self.onClose = onClose
        _quantity = State(initialValue: options.count)
    }

    var body: some View {
        let used = Double(abs(options.totalSupportCost)), freed = Double(options.supportCost) * Double(quantity)
        MooPopup(title: options.title, onCancel: onClose) {
            HStack(alignment: .top, spacing: 16) {
                orderIcon(options.icon, side: 96)
                VStack(alignment: .leading, spacing: 10) {
                    Text(options.hullName).foregroundStyle(Moo.textDim)
                    if options.count > 1 {
                        line("Ships") { FleetCountStepper(value: quantity, total: options.count, minimum: 1) { quantity = $0 } }
                    }
                    line("You get") { Text("\(Moo.num(Double(options.scrapValue) * Double(quantity))) BC").foregroundStyle(Moo.credits) }
                    line("Command points") {
                        Text("\(Moo.num(used)) → \(Moo.num(used - freed)) of \(Moo.num(Double(options.supportCapacity)))").foregroundStyle(Moo.text)
                    }
                }
            }
        } buttons: {
            MooButton("Cancel", key: .escape, action: onClose)
            MooButton("Scrap \(Moo.plural(quantity, "ship"))", .confirmDanger) { onScrap(quantity) }
        }
    }

    private func line<V: View>(_ label: String, @ViewBuilder _ value: () -> V) -> some View {
        HStack(spacing: 8) {
            Text(label)
            Spacer(minLength: 0)
            value().font(Moo.body(13, weight: .medium))
        }
        .frame(height: 20)
    }
}
