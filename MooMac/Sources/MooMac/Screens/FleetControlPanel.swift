import AppKit
import SwiftUI

/// Panel de la flota elegida (abajo a la izquierda) y sus órdenes (abajo, a la derecha del panel).
/// Hasta 6 naves se ven como tarjetas; con más, una fila por diseño.
struct FleetControlPanel: View {
    @ObservedObject var store: GameStore
    @ObservedObject private var motion = FleetMotion.shared
    /// Lo que miden el panel y las órdenes (si vuelven a la mitad de su salida nadie los mide de nuevo).
    @State private var panel = CGSize.zero
    @State private var bar = CGSize.zero

    var body: some View {
        ZStack {
            if let fc = store.fleetControl {
                HStack(alignment: .bottom, spacing: 12) {
                    FleetPanel(store: store, fc: fc, tabs: store.visibleFleetTabs(for: fc, systemView: motion.systemFleetView).tabs)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { panel = $0; Self.panelSize = $0 }
                    if fc.isPlayerOwned {
                        FleetOrderBar(store: store, fc: fc)
                            .onGeometryChange(for: CGSize.self) { $0.size } action: { bar = $0; Self.barSize = $0 }
                            .onDisappear { if !MooStyle.restyling { bar = .zero; Self.barSize = .zero } }   // pasó a una flota ajena
                    }
                }
                .mooOnLeave(back: { Self.panelSize = panel; Self.barSize = bar }) { if !MooStyle.restyling { Self.panelSize = .zero; Self.barSize = .zero } }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .mooTransition(MooAnim.bottomPanelTransition())
                .task(id: fc.fleetId) { await openDebugOrder(fc) }
            }
        }
    }

    private static var panelSize = CGSize.zero, barSize = CGSize.zero

    /// Lo que el panel y la fila de órdenes tapan de un mapa de ese tamaño.
    static func covered(_ map: CGSize, ui: CGFloat) -> [CGRect] {
        var x = 12 * ui, out: [CGRect] = []
        for s in [panelSize, barSize] where s != .zero {
            out.append(CGRect(x: x, y: map.height - (12 + s.height) * ui, width: s.width * ui, height: (12 + s.height) * ui))
            x += (s.width + 12) * ui
        }
        return out
    }

    /// MOO_FLEET_ORDER=build|upgrade|scrap — abre esa ventana al elegir la flota (capturas del arnés).
    /// MOO_PREVIEW_NODE=<nodo> — muestra la ruta estimada hacia ese nodo, como al pasar el mouse.
    private func openDebugOrder(_ fc: FleetControlDto) async {
        let env = ProcessInfo.processInfo.environment
        if let node = env["MOO_PREVIEW_NODE"].flatMap(Int.init) {
            try? await Task.sleep(for: .milliseconds(600))
            await store.previewFleetRoute(to: node)
        }
        guard let id = env["MOO_FLEET_ORDER"], let action = fc.actions.first(where: { $0.id == id && $0.enabled }) else { return }
        try? await Task.sleep(for: .milliseconds(600))
        await store.performFleetAction(action, panelFleetId: fc.fleetId)
    }
}

// MARK: - Panel

private struct FleetPanel: View {
    @ObservedObject var store: GameStore
    let fc: FleetControlDto
    let tabs: [FleetTabDto]
    @State private var expanded: Set<String> = []
    @State private var beforeTyping: Set<Int> = []

    /// Naves iguales: mismo diseño y mismo nombre (los cargueros llevan la raza de sus colonos en el nombre).
    private struct Design: Identifiable {
        let name: String
        let ships: [FleetShipCardDto]
        var id: String { "\(ships[0].blueprintId) \(name)" }
        /// Las que se eligen primero al pedir solo algunas: con movimiento y casco sano.
        var ranked: [Int] {
            ships.sorted { ($0.hasMovesLeft ? 1 : 0, $0.hullIntegrity) > ($1.hasMovesLeft ? 1 : 0, $1.hullIntegrity) }.map(\.id)
        }
    }

    private var designs: [Design] {
        var order: [String] = [], groups: [String: [FleetShipCardDto]] = [:]
        for s in fc.ships {
            let key = "\(s.blueprintId) \(s.name)"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(s)
        }
        return order.map { Design(name: groups[$0]![0].name, ships: groups[$0]!) }
    }

    private var small: Bool { fc.ships.count <= 6 }
    private var canPick: Bool { fc.isPlayerOwned && fc.canSplit }
    private var fleet: FleetSummary? { store.snapshot?.fleets.first { $0.id == fc.fleetId } }
    private func starName(_ id: Int?) -> String? { store.snapshot?.stars.first { $0.id == id }?.name }
    private func fleetTitle(_ f: FleetSummary?) -> String { (f?.placeTitle { starName($0) } ?? "Fleet").uppercased() }

    var body: some View {
        let chosen = Set(store.fleetShipSelection)
        VStack(alignment: .leading, spacing: 0) {
            header(chosen.count)
            ForEach(store.fleetExtraIds, id: \.self) { extraRow($0) }
            if tabs.count > 1 { tabStrip }
            stats
            if small { cards(chosen) } else { rows(chosen) }
            footer(chosen.count)
        }
        .frame(width: 312 + 2 * (MooStyle.inset - 12))
        .mooSwap(on: fc.fleetId).clipped()
        .mooPanel(floating: true)
        .contentShape(Rectangle())
        .onTapGesture {}
        .onChange(of: fc.fleetId) { expanded = [] }
    }

    private func header(_ chosen: Int) -> some View {
        HStack(spacing: 8) {
            if let race = fleet?.ownerRaceAssetFolder {
                PostTurnRaceHexBadge(logoPath: "assets/races/\(race)/logo_big.png", raceName: fc.ownerTitle, color: Color(hex: fc.ownerColorHex), size: 24)
            }
            if fc.isPlayerOwned {
                VStack(alignment: .leading, spacing: 0) {
                    Text(fleetTitle(fleet)).font(Moo.title(16)).foregroundStyle(Moo.text).lineLimit(1).minimumScaleFactor(0.8)
                    Text("Your fleet").font(Moo.body(12, weight: .bold)).raceText(Moo.race(fc.ownerColorHex))
                }
            } else {
                Text(fc.ownerTitle).font(Moo.title(16)).raceText(Moo.race(fc.ownerColorHex)).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            Text(chosen > 0 ? "\(chosen) of \(fc.ships.count) selected" : Moo.plural(fc.ships.count, "ship"))
                .font(Moo.body(11)).foregroundStyle(Moo.textDim).fixedSize()
        }
        .padding(.horizontal, MooStyle.inset)
        .frame(height: 44)
        .mooHeaderBand()
        .overlay(alignment: .bottom) { if !MooStyle.glass { Rectangle().fill(Moo.line).frame(height: 1) } }
    }

    /// Flota sumada con ⇧-clic.
    private func extraRow(_ id: Int) -> some View {
        let f = store.snapshot?.fleets.first { $0.id == id }
        return HStack(spacing: 8) {
            Text("+ " + fleetTitle(f)).font(Moo.title(13)).foregroundStyle(Moo.text).lineLimit(1)
            Spacer(minLength: 0)
            Text(Moo.plural(f?.shipCount ?? 0, "ship")).font(Moo.body(11)).foregroundStyle(Moo.textDim)
            Button { Task { await store.toggleExtraFleet(id) } } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Moo.accent)
                    .frame(width: 20, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, MooStyle.inset).padding(.trailing, MooStyle.inset - 6)
        .mooRow(height: 28, hoverable: false)
    }

    /// Otras flotas del mismo dueño en el mismo lugar.
    private var tabStrip: some View {
        let long = tabs.count <= 3
        return ScrollView(.horizontal, showsIndicators: false) {
            MooSegments(items: tabs.map { tab in
                let f = store.snapshot?.fleets.first { $0.id == tab.fleetId }
                let letter = String(tab.label.split(separator: " ").last ?? "")
                return .init(id: tab.fleetId, label: long && f?.lead == nil ? tab.label : letter, count: f?.shipCount,
                             image: f?.lead.flatMap { AssetCatalog.shared.image(relativePath: $0.icon) }, tip: f.map { tabTip(tab.label, $0) })
            }, selection: Binding(get: { fc.fleetId }, set: { id in Task { await store.selectFleet(id) } }), height: 28, expand: tabs.count <= 5)
            .frame(minWidth: 288)
        }
        .padding(.horizontal, MooStyle.inset).padding(.top, 10)
    }

    private func tabTip(_ label: String, _ f: FleetSummary) -> MooTipData {
        var names: [String] = []
        for s in f.ships.sorted(by: { $0.firepower > $1.firepower }) where !names.contains(s.name) { names.append(s.name) }
        let list = names.prefix(3).map { n in "\(f.ships.filter { $0.name == n }.count) \(n)" }.joined(separator: ", ") + (names.count > 3 ? " and others" : "")
        return MooTipData(title: label.uppercased(), text: list + "\n" + fleetStateLine(f) { starName($0) })
    }

    private var stats: some View {
        let s = fc.stats
        func stat(_ v: Int, _ label: String) -> some View {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(Moo.num(v)).font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text)
                Text(label).font(Moo.body(11)).foregroundStyle(Moo.textDim)
            }
        }
        // La flota propia quieta dice lo mismo que la lista; en viaje, el servidor agrega el destino
        let still = fleet.flatMap { $0.isPlayerOwned && $0.destinationNodeId == nil ? fleetStatusLabel($0.statusKey) : nil }
        let status = Text(still ?? fc.status).font(Moo.body(11)).foregroundStyle(Moo.textSoft).lineLimit(1)
        let second = s.bombs > 0 || s.troops > 0
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 14) {
                stat(s.attack, "attack")
                stat(s.defense, "defense")
                Spacer(minLength: 0)
                if !second { status }
            }
            if second {
                HStack(spacing: 14) {
                    if s.bombs > 0 { stat(s.bombs, s.bombs == 1 ? "bomb" : "bombs") }
                    if s.troops > 0 { stat(s.troops, "troops") }
                    Spacer(minLength: 0)
                    status
                }
            }
        }
        .padding(.horizontal, MooStyle.inset)
        .padding(.top, 10)
    }

    // MARK: Tarjetas (hasta 6 naves)

    private func cards(_ chosen: Set<Int>) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(92), spacing: 8), count: 3), alignment: .leading, spacing: 8) {
            ForEach(fc.ships) { ship in
                let on = canPick && chosen.contains(ship.id)
                Button { pick([ship.id], all: chosen) } label: { card(ship, on: on) }
                    .buttonStyle(.plain)
                    .disabled(!canPick || fc.ships.count == 1)
                    .mooTip { shipTip(ship) }
            }
        }
        .padding(.horizontal, MooStyle.inset - 2).padding(.vertical, 10)
    }

    private func card(_ ship: FleetShipCardDto, on: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(ship.colonists.map { ship.name.replacingOccurrences(of: " (\($0))", with: "") } ?? ship.name).font(Moo.title(11)).textCase(.uppercase).foregroundStyle(Moo.text)
                .lineLimit(2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            if let race = ship.colonists { Text(race).font(Moo.body(11)).foregroundStyle(Moo.accent).lineLimit(1) }
            ZStack {
                if let img = AssetCatalog.shared.image(relativePath: ship.icon) {
                    Image(nsImage: img).resizable().interpolation(.high).scaledToFit().frame(maxWidth: 62, maxHeight: 46)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            FleetHullBar(value: ship.hullIntegrity)
        }
        .padding(7)
        .frame(width: 92, height: 88)
        .overlay(alignment: .bottomLeading) { ShipFlagIconView(flagType: ship.flagType, tint: Moo.race(fc.ownerColorHex)).padding(.leading, 7).padding(.bottom, 13) }
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 3) {
                if ship.hasLeader { FleetLeaderIcon() }
                if !ship.hasMovesLeft { OutOfMovesBadge() }
            }
            .padding(.trailing, 6).padding(.bottom, 14)
        }
        .background(RoundedRectangle(cornerRadius: MooStyle.card).fill(on ? Moo.selected : Moo.raised))
        .overlay(RoundedRectangle(cornerRadius: MooStyle.card).strokeBorder(on ? Moo.accent : Moo.line, lineWidth: 1))
        .contentShape(Rectangle())
    }

    private func shipTip(_ ship: FleetShipCardDto) -> MooTipData {
        MooTipData(title: ship.name.uppercased(), text: [
            "\(Moo.num(ship.attack)) attack, \(Moo.num(ship.defense)) defense. Hull at \(Int((ship.hullIntegrity * 100).rounded()))%.",
            ship.hasLeader ? "A leader is on board." : nil,
            ship.hasMovesLeft ? nil : "No moves left this turn.",
        ].compactMap { $0 }.joined(separator: " "))
    }

    // MARK: Filas por diseño

    private enum Preset: Hashable { case all, war, troops, damaged, none }

    private func presetShips(_ p: Preset) -> Set<Int> {
        Set(fc.ships.filter { p == .all || (p == .war && $0.isWar) || (p == .troops && $0.carriesTroops) || (p == .damaged && $0.isDamaged) }.map(\.id))
    }

    private func rows(_ chosen: Set<Int>) -> some View {
        let list = designs
        let lines = list.count + list.filter { expanded.contains($0.id) }.reduce(0) { $0 + $1.ships.count }
        let presets: [(Preset, String)] = [(.all, "All"), (.war, "War"), (.troops, "Troops"), (.damaged, "Damaged")]
        return VStack(spacing: 0) {
            if canPick {
                MooSegments(items: presets.map { p, label in
                    let n = presetShips(p).count
                    return .init(id: p, label: label, count: n, enabled: n > 0)
                }, selection: Binding(
                    get: { presets.first { !chosen.isEmpty && presetShips($0.0) == chosen }?.0 ?? .none },
                    set: { p in Task { await store.chooseFleetShips(presetShips(p) == chosen ? [] : presetShips(p)) } }
                ), padding: 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, MooStyle.inset)
            }
            ScrollView(showsIndicators: lines > 14) {
                LazyVStack(spacing: 0) {
                    ForEach(list) { d in
                        designRow(d, chosen)
                        if expanded.contains(d.id) { ForEach(d.ships) { shipRow($0, chosen) } }
                    }
                }
            }
            .frame(height: CGFloat(min(lines, 14)) * 28)
            .padding(.top, 8)
        }
        .padding(.top, 10)
    }

    private func designRow(_ d: Design, _ chosen: Set<Int>) -> some View {
        let n = d.ships.filter { chosen.contains($0.id) }.count, total = d.ships.count
        let hull = d.ships.map(\.hullIntegrity).reduce(0, +) / Float(total)
        return HStack(spacing: 0) {
            Button {
                if NSEvent.modifierFlags.contains(.option) { Task { await store.chooseFleetShips(Set(d.ships.map(\.id))) } }
                else { pick(d.ships.map(\.id), all: chosen) }
            } label: {
                HStack(spacing: 6) {
                    Text(d.name).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(1).minimumScaleFactor(0.8)
                    if d.ships.contains(where: \.hasLeader) { FleetLeaderIcon() }
                    if d.ships.contains(where: { !$0.hasMovesLeft }), fc.ships.contains(where: \.hasMovesLeft) { OutOfMovesBadge() }
                    if hull < 1 { FleetHullBar(value: hull).frame(width: 24) }
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canPick)
            .mooTip { designTip(d) }
            if total > 1 {
                Button { expanded.formSymmetricDifference([d.id]) } label: {
                    Image(systemName: expanded.contains(d.id) ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Moo.textDim).frame(width: 18, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if canPick, n > 0, total > 1 {
                let ids = Set(d.ships.map(\.id))
                FleetCountStepper(value: n, total: total, began: { beforeTyping = chosen.intersection(ids) },
                                  undo: { Task { await store.chooseFleetShips(chosen.subtracting(ids).union(beforeTyping)) } }) { new in
                    Task { await store.chooseFleetShips(chosen.subtracting(ids).union(d.ranked.prefix(new))) }
                }
            } else {
                Text(n > 0 ? "\(n) / \(total)" : Moo.num(total)).font(Moo.body(13)).foregroundStyle(chosen.isEmpty || n > 0 ? Moo.text : Moo.textDim).padding(.trailing, canPick ? 22 : MooStyle.inset)
            }
        }
        .padding(.leading, MooStyle.inset)
        .mooRow(selected: canPick && n > 0, height: 28)
    }

    private func designTip(_ d: Design) -> MooTipData {
        let s = d.ships[0], hurt = d.ships.filter(\.isDamaged).count, still = d.ships.filter { !$0.hasMovesLeft }.count
        return MooTipData(title: d.name.uppercased(), text: [
            "Each has \(Moo.num(s.attack)) attack and \(Moo.num(s.defense)) defense.",
            hurt > 0 ? "\(hurt) damaged." : nil,
            still > 0 ? "\(still == d.ships.count ? "No" : "\(still) with no") moves left this turn." : nil,
            canPick ? "Option-click to select only this design." : nil,
        ].compactMap { $0 }.joined(separator: " "))
    }

    private func shipRow(_ ship: FleetShipCardDto, _ chosen: Set<Int>) -> some View {
        Button { pick([ship.id], all: chosen) } label: {
            HStack(spacing: 8) {
                FleetHullBar(value: ship.hullIntegrity).frame(width: 60)
                Text("Hull \(Int((ship.hullIntegrity * 100).rounded()))%").font(Moo.body(11)).foregroundStyle(Moo.textSoft)
                if ship.hasLeader { FleetLeaderIcon() }
                if !ship.hasMovesLeft { OutOfMovesBadge() }
                Spacer(minLength: 0)
                if canPick, chosen.contains(ship.id) {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .black)).foregroundStyle(Moo.accent)
                }
            }
            .padding(.leading, MooStyle.inset + 16).padding(.trailing, MooStyle.inset)
            .mooRow(selected: canPick && chosen.contains(ship.id), height: 28)
        }
        .buttonStyle(.plain)
        .disabled(!canPick)
    }

    /// Clic en una nave o un diseño: lo quita si estaba completo; si no, lo agrega.
    private func pick(_ ids: [Int], all chosen: Set<Int>) {
        let set = Set(ids)
        Task { await store.chooseFleetShips(set.isSubset(of: chosen) ? chosen.subtracting(set) : chosen.union(set)) }
    }

    @ViewBuilder private func footer(_ chosen: Int) -> some View {
        let text = footerText(chosen)
        if !text.isEmpty {
            Text(text).font(Moo.body(11)).foregroundStyle(Moo.textDim).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: canPick ? 30 : nil, alignment: .topLeading)   // dos líneas siempre: elegir naves no mueve el panel
                .padding(.horizontal, MooStyle.inset).padding(.top, small ? 0 : 10).padding(.bottom, 12)
        } else if !small {
            Color.clear.frame(height: 8)
        }
    }

    private func footerText(_ chosen: Int) -> String {
        guard fc.isPlayerOwned else { return "" }
        let click = store.pendingMoveFleetId == nil ? "Right-click" : "Click"
        if !store.fleetExtraIds.isEmpty {
            let ships = store.orderedShips(fc.fleetId) + store.fleetExtraIds.compactMap { id in store.snapshot?.fleets.first { $0.id == id }?.shipCount }.reduce(0, +)
            return "\(click) a star to send \(store.fleetExtraIds.count + 1) fleets, \(ships) ships.\nThe orders apply only to the first fleet."
        }
        if !fc.canSplit { return small ? "" : "Fleets cannot be split in transit." }
        let rest = fc.ships.count - chosen
        if fc.ships.count == 1 { return "" }
        let all = "\(click) a star to send \(fc.ships.count == 2 ? "both" : "all \(fc.ships.count)") ships."
        if chosen == 0 { return all + "\nSelect ships to send only those." }
        if rest == 0 { return all }
        // El resto conserva la orden que ya tenía la flota
        let others = fleet?.destinationNodeId != nil
            ? "The other \(rest == 1 ? "one continues" : "\(rest) continue")\(starName(fleet?.destinationStarId).map { " to \($0)" } ?? " on their way")."
            : "The other \(rest == 1 ? "one stays" : "\(rest) stay")\(starName(fleet?.orbitingStarId).map { " at \($0)" } ?? "")."
        return "\(click) a star to send the \(chosen == 1 ? "selected ship" : "\(chosen) selected ships").\n" + others
    }
}

// MARK: - Piezas

/// «− 12 / 34 +»: el número se escribe con un clic.
struct FleetCountStepper: View {
    let value: Int
    let total: Int
    var minimum = 0
    /// Una cantidad no dice cuáles naves eran: quien elige naves concretas las recuerda al empezar a escribir y las repone al cancelar.
    var began: () -> Void = {}
    var undo: (() -> Void)? = nil
    let set: (Int) -> Void
    @State private var text: String?
    @State private var before = 0
    @State private var typed = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 0) {
            step("minus", value > minimum) { set(value - 1) }
            if text != nil {
                TextField("", text: Binding(get: { text ?? "" }, set: {
                    // Vale desde que se escribe: ni un clic derecho en el mapa ni un botón quitan el foco. El 0 espera a Return
                    text = String($0.filter(\.isNumber).prefix(4))
                    if text != "" { typed = true }
                    if let t = text, let n = Int(t), n > 0 { set(min(max(n, minimum), total)) }
                }))
                    .textFieldStyle(.plain).multilineTextAlignment(.trailing).frame(width: 34)
                    .focused($focused)
                    .onSubmit { focused = false }
                    .onExitCommand { restore(); text = nil }
                    .onChange(of: focused) { _, on in if !on { commit() } }
                    .onAppear { focused = true }
                Text(" / \(total)")
            } else {
                Button { before = value; typed = false; began(); text = "" } label: { Text("\(value) / \(total)").frame(minWidth: 40, alignment: .trailing).frame(height: 24).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
            }
            step("plus", value < total) { set(value + 1) }
        }
        .onChange(of: total) { _, _ in text = nil }   // la flota se separó: lo escrito era para la otra parte
        .font(Moo.body(13)).foregroundStyle(Moo.text).monospacedDigit()
    }

    private func commit() {
        if let t = text { if let n = Int(t) { set(min(max(n, minimum), total)) } else { restore() } }
        text = nil
    }

    /// Esc, o lo escrito borrado: como antes del clic.
    private func restore() {
        guard typed else { return }
        if let undo { undo() } else { set(before) }
    }

    private func step(_ symbol: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(on ? Moo.accent : Moo.textOff)
                .frame(width: 24, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!on)
    }
}

struct FleetHullBar: View {
    let value: Float
    var body: some View {
        GeometryReader { geo in
            MooStyle.bar.fill(Moo.track)
            MooStyle.bar.fill(value > 0.6 ? Moo.positive : value > 0.3 ? Moo.warning : Moo.danger)
                .frame(width: geo.size.width * CGFloat(max(0, min(1, value))))
        }
        .frame(height: 4)
    }
}

private struct FleetLeaderIcon: View {
    var body: some View {
        if let img = AssetCatalog.shared.swf("FleetControl", 22) {
            Image(nsImage: img).resizable().interpolation(.high).scaledToFit().frame(width: 12, height: 12)
        }
    }
}

// MARK: - Órdenes

/// Solo las órdenes que esta flota puede cumplir ahora, con el ícono del juego y su tecla; UPGRADE queda siempre, apagada si no se puede.
/// Las variantes de una misma orden comparten lugar.
private struct FleetOrderBar: View {
    @ObservedObject var store: GameStore
    let fc: FleetControlDto
    /// Hay un campo de texto con el foco: las letras son para él.
    @State private var typing = false

    private struct Slot: Identifiable {
        let key: String, ids: [String], icon: String
        var control = false
        /// Depende del lugar o del tipo de nave; van juntas a la izquierda.
        var here = false
        var id: String { ids[0] }
    }
    private static let slots: [Slot] = [
        .init(key: "A", ids: ["attack"], icon: "attack", here: true), .init(key: "U", ids: ["unload"], icon: "unload", here: true),
        .init(key: "C", ids: ["colonize"], icon: "colonize", here: true), .init(key: "B", ids: ["build"], icon: "build", here: true),
        .init(key: "E", ids: ["explore"], icon: "autoexplore", here: true), .init(key: "T", ids: ["travel", "antares"], icon: "goThrough", here: true),
        .init(key: "G", ids: ["guard", "block", "blockade", "unguard", "disengage"], icon: "guard"), .init(key: "Y", ids: ["rally"], icon: "rally"),
        .init(key: "Y", ids: ["rally_marked"], icon: "rally", control: true),
        .init(key: "S", ids: ["skip"], icon: "skip"), .init(key: "Z", ids: ["sleep"], icon: "sleep"),
        .init(key: "R", ids: ["upgrade"], icon: "retrofit"), .init(key: "X", ids: ["scrap"], icon: "scrap"),
    ]

    var body: some View {
        let shown = Self.slots.filter { $0.id == "upgrade" || live($0) != nil }
        let firstGeneral = shown.first { !$0.here }?.id
        HStack(alignment: .top, spacing: 6) {
            ForEach(shown) { slot in
                button(slot).padding(.leading, slot.id == firstGeneral && shown[0].here ? 12 : 0)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didUpdateNotification)) { note in
            let now = (note.object as? NSWindow)?.firstResponder is NSTextView
            if now != typing { typing = now }
        }
        .onChange(of: fc.fleetId) { Task { await FleetReachState.shared.hoverRally(false, store) } }
        .onDisappear { Task { await FleetReachState.shared.hoverRally(false, store) } }
    }

    private func live(_ slot: Slot) -> FleetActionDto? {
        fc.actions.first { slot.ids.contains($0.id) && $0.enabled && $0.supported }
    }

    private func button(_ slot: Slot) -> some View {
        let live = live(slot)
        let keys = live != nil && !typing && !store.turnBlocked && !store.isBusy
        return FleetOrderButton(icon: live?.icon ?? "assets/fleet_controls/\(slot.icon).png", key: slot.control ? "⌃\(slot.key)" : slot.key, enabled: live != nil) {
            if let live { Task { await store.performFleetAction(live, panelFleetId: fc.fleetId) } }
        }
        .keyboardShortcut(keys ? KeyboardShortcut(KeyEquivalent(Character(slot.key.lowercased())), modifiers: slot.control ? .control : []) : nil)
        .mooTip { tip(live?.id ?? slot.id, live, key: slot.control ? "⌃\(slot.key)" : slot.key) }
        .modifier(FleetHover { inside in
            if slot.key == "Y" { Task { await FleetReachState.shared.hoverRally(inside, marked: slot.control, store) } }
        })
        .onDisappear { if slot.key == "Y" { Task { await FleetReachState.shared.hoverRally(false, store) } } }   // la orden dejó de valer con el mouse encima
    }

    private func tip(_ id: String, _ live: FleetActionDto?, key: String) -> MooTipData {
        let detail = fc.actions.first { $0.id == id }?.tooltip.split(separator: "\n").dropFirst().first.map(String.init)
        var (title, text): (String, String) = switch id {
        case "attack": ("ATTACK", "Attack the enemy ships, colony or base here.")
        case "unload": ("UNLOAD", "Unload colonists onto this colony.")
        case "colonize": ("COLONIZE", "Found a colony on this planet.")
        case "build": ("BUILD", "Build an outpost or another structure here.")
        case "explore": detail.map { ("STOP EXPLORING", $0) } ?? ("EXPLORE", "Auto-explore until you stop it.")
        case "travel": ("TRAVEL", "Jump to the linked wormhole.")
        case "antares": ("TRAVEL TO ANTARES", "Attack the Antarans through the portal.")
        case "block": ("BLOCK", "Keep other empires from passing through here.")
        case "blockade": ("BLOCKADE", "Cut this enemy colony off.")
        case "unguard": ("STOP GUARDING", "Wait here for new orders.")
        case "disengage": ("DISENGAGE", "Stop blocking this position.")
        case "rally": ("RALLY", "Go to your last fleet destination.")
        case "rally_marked": ("RALLY POINT", "Go to your rally point.")
        case "skip": ("SKIP", "Wait for orders next turn.")
        case "upgrade": ("REFIT", "Refit these ships to their newest design.")
        case "sleep": ("SLEEP", "Skip this fleet until given new orders.")
        case "scrap": ("SCRAP", "Dismantle these ships for credits.")
        default: ("GUARD", "Guard this position until given new orders.")
        }
        if id == "rally", live != nil, let r = fc.rally { text = "Go to \(r.name.uppercased()), \(Moo.plural(r.turns, "turn"))." }
        if id == "rally_marked", live != nil, let r = fc.rallyMarked { text = "Go to \(r.name.uppercased()), \(Moo.plural(r.turns, "turn"))." }
        // Colonos que caben, costos, y por qué no se puede mejorar
        if ["unload", "upgrade", "scrap"].contains(id), let detail {
            text = live == nil ? detail : text + " " + detail
        }
        return MooTipData(title: title, key: key, text: text)
    }
}

private struct FleetOrderButton: View {
    let icon: String
    /// Los íconos de órdenes del juego traen margen; el alfiler del mapa no.
    private var iconSize: CGFloat { icon.hasPrefix("assets/fleet_controls/") ? 52 : 24 }
    let key: String
    let enabled: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Circle().fill(enabled ? (hovered ? Moo.primary : Moo.selected) : Moo.well)
                    .overlay {
                        if let img = AssetCatalog.shared.image(relativePath: icon) {
                            Image(nsImage: enabled ? img : FleetArt.dimmed(img, icon)).resizable().interpolation(.high).scaledToFit().frame(width: iconSize, height: iconSize)
                        }
                    }
                    .overlay(Circle().strokeBorder(enabled ? (hovered ? Moo.accent : Moo.primaryHover) : Moo.lineRow, lineWidth: 1))
                    .frame(width: 44, height: 44)
                Text(key).font(Moo.body(12, weight: .bold)).foregroundStyle(enabled ? Moo.textSoft : Moo.textOff)
                    .shadow(color: .black, radius: 2)
                    .frame(height: 14)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovered = $0 }
        .animation(MooAnim.hover(reduceMotion), value: hovered)
    }
}

/// `onHover` que también responde al mouse simulado del arnés.
private struct FleetHover: ViewModifier {
    let change: (Bool) -> Void
    @State private var frame = CGRect.zero
    @State private var simulated = false
    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MooKit.stage)) } action: { frame = $0 }
            .onHover(perform: change)
            .onReceive(ClickHarness.hoverPoint) { p in
                let now = frame.contains(p)
                if now != simulated { simulated = now; change(now) }
            }
    }
}

// MARK: - Insignia de clase de casco (SWF FleetControl sprite 59 / ShipsIcons sprite 29)

private struct ShipFlagIconView: View {
    let flagType: String
    let tint: Color

    private struct FlagSpec {
        let bitmapId: Int
        let hasStarAbove: Bool
        let isHammer: Bool
    }

    /// Mapeo exacto extraído de los FRAMELABEL del sprite 0059 de FleetControl.swf (y 0029 de ShipsIcons.swf):
    /// colony→34, settler→37, marines→39, scout→41, worker→43(34×35),
    /// frigate→star+45, destroyer→star+49, cruiser→star+51, battleship→star+53, titan→star+55, doomstar→star+57.
    private static func spec(for flagType: String) -> FlagSpec? {
        switch flagType.lowercased() {
        case "colony":     return FlagSpec(bitmapId: 34, hasStarAbove: false, isHammer: false)
        case "settler":    return FlagSpec(bitmapId: 37, hasStarAbove: false, isHammer: false)
        case "marines":    return FlagSpec(bitmapId: 39, hasStarAbove: false, isHammer: false)
        case "scout":      return FlagSpec(bitmapId: 41, hasStarAbove: false, isHammer: false)
        case "worker":     return FlagSpec(bitmapId: 43, hasStarAbove: false, isHammer: true)
        case "frigate":    return FlagSpec(bitmapId: 45, hasStarAbove: true,  isHammer: false)
        case "destroyer":  return FlagSpec(bitmapId: 49, hasStarAbove: true,  isHammer: false)
        case "cruiser":    return FlagSpec(bitmapId: 51, hasStarAbove: true,  isHammer: false)
        case "battleship": return FlagSpec(bitmapId: 53, hasStarAbove: true,  isHammer: false)
        case "titan":      return FlagSpec(bitmapId: 55, hasStarAbove: true,  isHammer: false)
        case "doomstar":   return FlagSpec(bitmapId: 57, hasStarAbove: true,  isHammer: false)
        default:           return nil
        }
    }

    var body: some View {
        if let spec = Self.spec(for: flagType) {
            if spec.hasStarAbove {
                // En sprite 0059: estrella vectorial (shape 47) en profundidad 2 encima del bitmap (45..57)
                VStack(spacing: 0) {
                    SwfFivePointStarShape()
                        .fill(tint)
                        .frame(width: 7.2, height: 6.8)
                    if let img = AssetCatalog.shared.swf("FleetControl", spec.bitmapId) {
                        Image(nsImage: img)
                            .resizable()
                            .renderingMode(.template)
                            .interpolation(.high)
                            .scaledToFit()
                            .foregroundStyle(tint)
                            .frame(width: 9.0, height: 8.0)
                            .offset(y: -1.25)
                    }
                }
                .frame(width: 9.0, height: 13.5, alignment: .top)
            } else if spec.isHammer {
                if let img = AssetCatalog.shared.swf("FleetControl", spec.bitmapId) {
                    Image(nsImage: img)
                        .resizable()
                        .renderingMode(.template)
                        .interpolation(.high)
                        .scaledToFit()
                        .foregroundStyle(tint)
                        .frame(width: 9.0, height: 9.0)
                        .offset(x: 0.25, y: 1.75)
                }
            } else if let img = AssetCatalog.shared.swf("FleetControl", spec.bitmapId) {
                Image(nsImage: img)
                    .resizable()
                    .renderingMode(.template)
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(tint)
                    .frame(width: 9.0, height: 8.0)
                    .offset(y: 2.5)
            }
        }
    }
}

/// Estrella de 5 puntas exacta del shape 0047 de FleetControl.swf (0..13.10 × 0..12.45).
private struct SwfFivePointStarShape: Shape {
    func path(in rect: CGRect) -> Path {
        let pts: [(CGFloat, CGFloat)] = [
            (6.55 / 13.10, 0.00 / 12.45),
            (8.25 / 13.10, 4.55 / 12.45),
            (13.10 / 13.10, 4.75 / 12.45),
            (9.30 / 13.10, 7.75 / 12.45),
            (10.60 / 13.10, 12.45 / 12.45),
            (6.55 / 13.10, 9.75 / 12.45),
            (2.50 / 13.10, 12.45 / 12.45),
            (3.80 / 13.10, 7.75 / 12.45),
            (0.00 / 13.10, 4.75 / 12.45),
            (4.85 / 13.10, 4.55 / 12.45),
        ]
        var p = Path()
        for (i, pt) in pts.enumerated() {
            let cg = CGPoint(x: rect.minX + pt.0 * rect.width, y: rect.minY + pt.1 * rect.height)
            if i == 0 { p.move(to: cg) } else { p.addLine(to: cg) }
        }
        p.closeSubpath()
        return p
    }
}

/// Indicador de nave sin movimientos restantes (SWF sprite 0029: bitmap 25 blanco + prohibición roja #C14636).
struct OutOfMovesBadge: View {
    var body: some View {
        ZStack {
            if let arrows = AssetCatalog.shared.swf("FleetControl", 25) {
                Image(nsImage: arrows)
                    .resizable()
                    .renderingMode(.template)
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 8.5, height: 8.5)
            }
            Circle()
                .stroke(Color(hex: "#C14636"), lineWidth: 1.4)
                .frame(width: 10.5, height: 10.5)
            Path { p in
                p.move(to: CGPoint(x: 8.8, y: 1.8))
                p.addLine(to: CGPoint(x: 1.8, y: 8.8))
            }
            .stroke(Color(hex: "#C14636"), lineWidth: 1.4)
            .frame(width: 10.5, height: 10.5)
        }
        .frame(width: 11, height: 11)
    }
}
