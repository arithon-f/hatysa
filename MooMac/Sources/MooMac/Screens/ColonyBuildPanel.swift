import AppKit
import SwiftUI

/// Lista de construcción dentro de la pantalla de colonia: lo construible, las naves y lo ya construido.
/// Las naves llevan su propio «− N +» para armar grupos. «+», Add, doble clic o arrastrar a la cola agregan; en BUILT cada fila se puede desmantelar.
struct ColonyBuildPanel: View {
    let colony: ColonyViewDto
    let info: [String: ColonyItemInfoDto]
    @Binding var list: MooListState
    let onQueue: (ColonyBuildableDto, Int) -> Void
    let onScrap: (ColonyStructureDto) -> Void
    /// Arrastre de una fila en coordenadas de la pantalla; nil al soltar o salir.
    let onDrag: (ColonyBuildableDto, Int, CGPoint) -> Void
    let onDrop: (ColonyBuildableDto, Int, CGPoint) -> Void

    static let frame = CGRect(x: 340, y: 532, width: 700, height: 334)
    /// Con cuántas naves parten todas las filas, y las que el jugador cambió en alguna.
    @State private var quantity = 1
    @State private var counts: [String: Int] = [:]

    /// Tipos de edificio del original (Colony.BuildingType), con su ícono.
    private static let kinds: [(id: String, label: String, cat: Int, icon: String)] = [
        ("research", "Research", 2, "research"), ("food", "Food", 1, "food"), ("production", "Production", 0, "production"),
        ("credits", "Credits", 3, "credits"), ("military", "Military", 5, "marines"), ("morale", "Morale", 4, "morale"), ("pollution", "Pollution", 6, "pollution"),
    ]

    private enum Tab: String { case build = "all", ships, built }
    private var tab: Tab { Tab(rawValue: list.filter) ?? .build }

    private struct Row: Identifiable {
        let id: String
        let key: String
        let name: String
        let icon: String
        let upkeep: Float
        let cats: [Int]
        var turns = 0
        var item: ColonyBuildableDto?
        var structure: ColonyStructureDto?
    }

    private var buildings: [ColonyBuildableDto] { colony.availableStructures + colony.availableProjects }

    private var rows: [Row] {
        var base: [Row]
        switch tab {
        case .built:
            base = colony.structures.map { Row(id: $0.key, key: $0.key, name: $0.name, icon: $0.icon, upkeep: $0.upkeep, cats: $0.categories ?? [], structure: $0) }
        case .build, .ships:
            base = (tab == .ships ? colony.availableShips : buildings)
                .map { Row(id: $0.id, key: $0.key, name: $0.title, icon: $0.icon, upkeep: $0.upkeep, cats: $0.categories ?? [], turns: turns($0), item: $0) }
        }
        if tab != .ships, let kind = Self.kinds.first(where: { $0.id == list.group }) { base = base.filter { $0.cats.contains(kind.cat) } }
        let text = list.search.trimmingCharacters(in: .whitespaces)
        let found = text.isEmpty ? base : base.filter { $0.name.localizedCaseInsensitiveContains(text) }
        let up = list.sort.ascending
        func by(_ f: (Row) -> Double) -> [Row] { found.enumerated().sorted { a, b in f(a.element) == f(b.element) ? a.offset < b.offset : (f(a.element) < f(b.element)) == up }.map(\.element) }
        switch list.sort.key {
        case "name": return found.sorted { ($0.name.localizedStandardCompare($1.name) == .orderedAscending) == up }
        case "type": return by { r in Double(Self.kinds.firstIndex { $0.cat == r.cats.first } ?? Self.kinds.count) }
        case "upkeep": return by { Double($0.upkeep) }
        case "turns": return by { $0.turns > 0 ? Double($0.turns) : 9999 }
        case "attack": return by { Double(info[$0.key]?.attack ?? 0) }
        case "defense": return by { Double(info[$0.key]?.defense ?? 0) }
        // Orden del juego, con lo que recomiendan los consejeros primero
        default: return tab == .built ? found : found.filter { advised($0) } + found.filter { !advised($0) }
        }
    }

    private func advised(_ r: Row) -> Bool { info[r.key]?.advisors.isEmpty == false }

    private func batch(_ item: ColonyBuildableDto) -> Int { item.batch(counts[item.id] ?? quantity) }

    private func queue(_ item: ColonyBuildableDto) {
        guard item.fits else { return }
        onQueue(item, batch(item))
        counts[item.id] = nil
    }

    private func turns(_ item: ColonyBuildableDto) -> Int {
        item.turns(batch(item), in: colony)
    }

    /// En la cola: las estructuras y proyectos se encargan una sola vez; las naves, cuantas se quiera.
    private func queued(_ item: ColonyBuildableDto) -> Bool {
        item.itemType != "ship" && (item.alreadyQueued || colony.queue.contains { $0.itemType == item.itemType && $0.key == item.key })
    }

    var body: some View {
        let rows = rows
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                MooSegments(items: [
                    .init(id: "all", label: "Can build", count: buildings.count),
                    .init(id: "ships", label: "Ships", count: colony.availableShips.count),
                    .init(id: "built", label: "Built", count: colony.structures.count),
                ], selection: $list.filter)
                if tab == .ships {
                    MooDropdown(title: "Ships per order", options: quantities.map { ($0, Moo.plural($0, "ship")) }, selection: $quantity).frame(width: 116)
                } else {
                    MooDropdown(title: "Type", options: [("", "All types")] + Self.kinds.map { ($0.id, $0.label) }, selection: $list.group).frame(width: 116)
                }
                Spacer(minLength: 0)
                MooSearchField(text: $list.search, width: 150)
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            ScrollView {
                // Encabezado dentro de la lista: queda alineado con las filas aunque aparezca la barra de desplazamiento
                LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                    Section { ForEach(rows) { row($0) } } header: { header }
                }
            }
            .id(list.filter)
            .overlay {
                if rows.isEmpty { MooEmptyState(title: list.search.isEmpty ? (tab == .build && list.group.isEmpty ? "Everything is built" : "Nothing here") : "No match for “\(list.search)”") }
            }
        }
        .frame(width: Self.frame.width, height: Self.frame.height, alignment: .top)
        .mooPanel(overArt: true)
        .clipped()
        .onChange(of: quantity) { counts = [:] }
        .onChange(of: colony.id) { counts = [:] }
    }

    /// Ancho de los botones de la derecha.
    private var tail: CGFloat { tab == .built ? 76 : tab == .ships ? 142 : 44 }

    private var quantities: [Int] {
        let cap = colony.availableShips.map { $0.maxBulkCount ?? 1 }.max() ?? 1
        return [1, 2, 3, 4, 5, 10, 15, 20, 25, 50, 100].filter { $0 <= max(1, cap) }
    }

    // MARK: Columnas

    private var header: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: 50)
            MooColumnHeader(key: "name", text: tab == .ships ? "Ship" : "Building", sort: $list.sort).frame(maxWidth: .infinity)
            if tab == .ships {
                MooColumnHeader(key: "attack", text: "Attack", numeric: true, sort: $list.sort).frame(width: 66)
                MooColumnHeader(key: "defense", text: "Defense", numeric: true, sort: $list.sort).frame(width: 74)
            } else {
                MooColumnHeader(key: "type", text: "Type", sort: $list.sort).frame(width: 116, alignment: .leading)
                MooCaps("Does").frame(width: 170, alignment: .leading)
                MooColumnHeader(key: "upkeep", text: "Upkeep", numeric: true, sort: $list.sort).frame(width: 56)
            }
            if tab != .built { MooColumnHeader(key: "turns", text: "Turns", numeric: true, sort: $list.sort).frame(width: 54) }
            Color.clear.frame(width: tail)
        }
        .padding(.trailing, 10)
        .frame(height: 28)
        .background(MooStyle.glass ? Moo.sheet : Moo.raised)
    }

    @ViewBuilder private func row(_ r: Row) -> some View {
        let inQueue = r.item.map(queued) ?? false
        let data = info[r.key]
        HStack(spacing: 0) {
            GameAssetImage(AssetCatalog.shared.image(relativePath: r.icon), fallback: "cube.fill", color: Moo.textDim)
                .frame(width: 36, height: 30).frame(width: 50)
            HStack(spacing: 8) {
                Text(r.name).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(inQueue ? Moo.textDim : Moo.text).lineLimit(2).minimumScaleFactor(0.85)
                if tab != .built, advised(r) { MooBadge(text: "Advisor", fill: Moo.selected, color: Moo.accent) }
                if let p = r.item?.progress, p > 0 { MooBadge(text: "\(max(1, Int(p * 100)))% built", fill: Moo.selected, color: Moo.production).fixedSize() }
            }
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            if tab == .ships {
                number(data?.attack ?? 0).frame(width: 66, alignment: .trailing)
                number(data?.defense ?? 0).frame(width: 74, alignment: .trailing)
            } else {
                type(r.cats).frame(width: 116, alignment: .leading)
                HStack(spacing: 0) { ColonyGainsView(info: data) }.frame(width: 170, alignment: .leading)
                Text(r.upkeep > 0 ? Moo.num(Double(-r.upkeep), decimals: 1) : "–").font(Moo.body(13)).foregroundStyle(Moo.textSoft).frame(width: 56, alignment: .trailing)
            }
            if tab != .built {
                Text(r.turns > 0 ? Moo.num(r.turns) : "–").font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.text).frame(width: 54, alignment: .trailing)
            }
            HStack(spacing: 0) {   // un Group vacío perdería el ancho de la columna
                if let item = r.item {
                    if inQueue {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Moo.accent)
                    } else if colony.isPlayerOwned {
                        if item.itemType == "ship" {
                            HStack(spacing: 10) {
                                if !item.isGroup, (item.maxBulkCount ?? 1) > 1 { ShipCountStepper(count: batch(item), max: item.maxBulkCount!) { counts[item.id] = $0 } }
                                MooButton("Add", size: .small) { queue(item) }.fixedSize().disabled(!item.fits)
                            }
                        } else {
                            ColonyRowButton(symbol: "plus") { queue(item) }
                        }
                    }
                } else if let s = r.structure, s.canScrap, colony.isPlayerOwned {
                    MooButton("Scrap", .danger, size: .small) { onScrap(s) }
                }
            }
            .frame(width: tail, alignment: .trailing)
        }
        .padding(.trailing, 10)
        .mooRow(height: 36)
        .overlay(alignment: .leading) {
            // Deja libre el botón de la derecha
            if let item = r.item, !inQueue, item.fits, colony.isPlayerOwned {
                ColonyDragArea(onDoubleClick: { queue(item) }, onDrag: { onDrag(item, batch(item), $1) }, onDrop: { onDrop(item, batch(item), $0); counts[item.id] = nil })
                    .padding(.trailing, tail + 10)
            }
        }
        .mooTip {
            .colonyItem(name: r.name, info: data, cost: r.item.map { $0.cost(batch($0)) }, turns: r.turns, upkeep: r.upkeep,
                        warning: inQueue ? "Already in the queue." : r.item?.fits == false ? "Not enough colonists or marines for this order." : nil,
                        key: r.key == ColonyKeys.tradeGoods ? (inQueue ? "⌃I" : "⌃T") : nil)
        }
    }

    /// Ícono de cada tipo y el nombre del principal.
    private func type(_ cats: [Int]) -> some View {
        let mine = cats.compactMap { c in Self.kinds.first { $0.cat == c } }
        return HStack(spacing: 4) {
            ForEach(mine, id: \.id) { GameAssetImage(ColonyIcon.gain($0.icon)).frame(width: 16, height: 16) }
            if mine.count < 3, let first = mine.first { Text(first.label).font(Moo.body(13)).foregroundStyle(Moo.textSoft).fixedSize() }
        }
        .help(mine.map(\.label).joined(separator: ", "))
    }

    private func number(_ v: Int) -> some View {
        Text(v > 0 ? Moo.num(v) : "–").font(Moo.body(13)).foregroundStyle(v > 0 ? Moo.text : Moo.textDim)
    }
}
