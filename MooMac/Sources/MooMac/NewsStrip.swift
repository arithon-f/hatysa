import SwiftUI

// MARK: - Franja de novedades en el borde derecho del mapa: un ícono con su cuenta por grupo; al pulsarlo se despliega su lista
// (filas y destinos: GameStore+Avisos.swift). V la abre y la cierra.

struct NewsStrip: View {
    @ObservedObject var store: GameStore
    @ObservedObject private var state = NewsState.shared
    @Environment(\.mooStageSize) private var stage

    var body: some View {
        let sections = Self.sections(store)
        ZStack(alignment: .topTrailing) {
            if !sections.isEmpty, MooStyle.glass {   // pestaña pegada al borde
                VStack(spacing: 0) {
                    ForEach(sections, id: \.0.rawValue) { section, rows in
                        NewsStripCell(section: section, count: rows.count, open: state.open == section) { state.toggle(section, available: []) }
                    }
                }
                .padding(.vertical, 15)
                .clipShape(GlassTabShape())
                .background { GlassPiece(shape: GlassTabShape(), line: GlassTabShape(open: true), edge: Glass.edge(curve: 0.82, from: .bottom, to: .top)) }
                .padding(.top, -4)
            } else if !sections.isEmpty {
                VStack(spacing: 0) {
                    ForEach(sections, id: \.0.rawValue) { section, rows in
                        NewsStripCell(section: section, count: rows.count, open: state.open == section) { state.toggle(section, available: []) }
                    }
                }
                .frame(width: 46)
                .mooPanel(floating: true)
                .padding(.trailing, 12)
            }
            if let (section, rows) = sections.first(where: { $0.0 == state.open }) {
                NewsPopup(store: store, state: state, section: section, rows: rows, maxHeight: stage.height - 58 - 130)
                    .padding(.trailing, MooStyle.glass ? 70 : 66)
                    .mooTransition(MooAnim.panelTransition())
            }
        }
        .padding(.top, 58)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    /// Solo los grupos que tienen algo; el de noticias queda también si hay tipos ocultos, para poder mostrarlos de nuevo.
    static func sections(_ store: GameStore) -> [(NewsSection, [NewsRow])] {
        let hidden = NewsState.shared.hiddenCount(game: store.snapshot?.gameId ?? "") > 0
        return [NewsSection.alerts, .news, .fleets, .colonies].map { ($0, store.newsRows($0)) }.filter { !$0.1.isEmpty || ($0.0 == .news && hidden) }
    }
}

private struct NewsStripCell: View {
    let section: NewsSection
    let count: Int
    let open: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                icon.frame(width: 20, height: 20)
                if count == 0 { Image(systemName: "eye.slash").font(.system(size: 11, weight: .semibold)).foregroundStyle(Moo.textDim).frame(height: 15) }   // todo oculto
                else {
                    Text(Moo.num(count)).font(Moo.body(13, weight: .bold))
                        .foregroundStyle(section == .alerts ? Moo.danger : section == .fleets ? Moo.warning : Moo.text)
                }
            }
            .frame(width: MooStyle.glass ? 56 : 46, height: 54)
            .background {
                if MooStyle.glass, open { LinearGradient(colors: [Glass.mint.opacity(0.32), Glass.mint.opacity(0.06)], startPoint: .leading, endPoint: .trailing) }
                else { open ? Moo.selected : (hovered ? Moo.raised : .clear) }
            }
            .overlay(alignment: .leading) { MooRowMark(on: open) }
            .overlay(alignment: .bottom) { if !MooStyle.glass { Rectangle().fill(Moo.line).frame(height: 1) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .mooTip(title, key: "V")
    }

    private var title: String {
        switch section {
        case .alerts: "Alerts"
        case .news: "Since last turn"
        case .fleets: "Fleets without orders"
        case .colonies: "Colonies without a project"
        }
    }

    @ViewBuilder private var icon: some View {
        switch section {
        case .alerts:
            // El dibujo ocupa el centro del bitmap
            GameAssetImage(AssetCatalog.shared.image(relativePath: "assets/fleet_controls/attack.png"), fallback: "scope", color: Moo.danger)
                .frame(width: 50, height: 50).frame(width: 20, height: 20).clipped()
        case .news: GameAssetImage(AssetCatalog.shared.image(relativePath: "assets/icons/clock_icon.png"), fallback: "clock", color: Moo.text)
        case .fleets: GameAssetImage(topBarIcon(166), fallback: "paperplane.fill", color: Moo.tealIcon)
        case .colonies: GameAssetImage(AssetCatalog.shared.swf("EmpireManagement", 132), fallback: "hammer.fill", color: Moo.production)
        }
    }
}

struct NewsPopup: View {
    static var width: CGFloat { 320 + 2 * (MooStyle.inset - 12) }
    @ObservedObject var store: GameStore
    @ObservedObject var state: NewsState
    let section: NewsSection
    let rows: [NewsRow]
    let maxHeight: CGFloat
    /// Fila con «Hide rows like this» a la vista (clic derecho).
    @State private var menuRow: String?
    @State private var height: CGFloat = 0

    private var game: String { store.snapshot?.gameId ?? "" }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                MooLabel(title)
                Spacer(minLength: 8)
                Text(verbatim: "turn \(Moo.num(store.snapshot?.turn ?? 0))").font(Moo.body(11)).foregroundStyle(Moo.textDim)
            }
            .padding(.horizontal, MooStyle.inset).frame(height: MooStyle.glass ? 38 : 32).mooHeaderBand()
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        rowView(row, indent: false)
                        if state.expanded.contains(row.id) {
                            ForEach(row.children.prefix(8)) { rowView($0, indent: true) }
                            if row.children.count > 8, let all = row.all {
                                rowView(NewsRow(id: row.id + ":all", text: all.label, action: all.open), indent: true)
                            } else {
                                ForEach(row.children.dropFirst(8)) { rowView($0, indent: true) }
                            }
                        }
                    }
                    if section == .news || section == .alerts, state.hiddenCount(game: game) > 0 {
                        HStack {
                            Text("\(Moo.plural(state.hiddenCount(game: game), "kind")) of notice hidden").font(Moo.body(11)).foregroundStyle(Moo.textDim)
                            Spacer(minLength: 8)
                            MooButton("Show", .plain, size: .small) { state.showAll(game: game) }
                        }
                        .padding(.horizontal, MooStyle.inset).frame(height: 28)
                    }
                }
                .padding(.top, 4).padding(.bottom, MooStyle.glass ? 8 : 4)
            }
            .scrollBounceBehavior(.basedOnSize)
            // Si la lista cabe, sin barra: con la ventana achicada una fracción de punto la hacía aparecer y tapaba el borde derecho
            .scrollIndicators(state.popupHeight >= maxHeight - 1 ? .automatic : .never)
            .frame(maxHeight: maxHeight - (MooStyle.glass ? 38 : 32))
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: Self.width)
        .mooSwap(on: section).clipped()
        .mooPanel(floating: true)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0; state.popupHeight = $0 }
        .mooOnLeave(back: { state.popupHeight = height }) { state.ringStarId = nil; if !MooStyle.restyling { state.popupHeight = 0 } }
    }

    private var title: String {
        switch section {
        case .alerts: "Alerts"
        case .news: "Since last turn"
        case .fleets: "Fleets without orders"
        case .colonies: "Colonies without a project"
        }
    }

    @ViewBuilder private func rowView(_ row: NewsRow, indent: Bool) -> some View {
        NewsRowView(row: row, indent: indent, expanded: state.expanded.contains(row.id), current: row.id == store.selectedFleetId.map { "fleet:\($0)" },
                    onHover: { inside in state.ringStarId = inside ? row.starId : (state.ringStarId == row.starId ? nil : state.ringStarId) },
                    onClick: {
                        menuRow = nil
                        if row.children.isEmpty { row.action() }
                        else if state.expanded.contains(row.id) { state.expanded.remove(row.id) } else { state.expanded.insert(row.id) }
                    },
                    onRightClick: { if row.hideKey != nil || row.dismiss != nil { menuRow = menuRow == row.id ? nil : row.id } })
        if menuRow == row.id {
            HStack(spacing: 8) {
                if let dismiss = row.dismiss { MooButton("Dismiss", size: .small, expand: true) { menuRow = nil; store.dismissRow(dismiss) } }
                if let key = row.hideKey { MooButton("Hide similar notices", size: .small, expand: true) { menuRow = nil; state.hide(key, label: row.text, game: game) } }
            }
            .padding(.horizontal, MooStyle.inset).padding(.vertical, 4)
        }
    }
}

private struct NewsRowView: View {
    let row: NewsRow
    let indent: Bool
    let expanded: Bool
    /// La flota elegida ahora.
    let current: Bool
    let onHover: (Bool) -> Void
    let onClick: () -> Void
    let onRightClick: () -> Void
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            line
            if let detail = row.detail {
                Text(detail).font(Moo.body(11)).foregroundStyle(Moo.textSoft).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, MooStyle.inset + (indent ? 12 : 0)).padding(.trailing, MooStyle.inset).padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .background(current ? Moo.selected : hovered ? Moo.raised : .clear)
        .overlay(alignment: .leading) { MooRowMark(on: current) }
        .overlay(alignment: .bottom) { if MooStyle.glass { Rectangle().fill(Moo.lineRow).frame(height: 1).padding(.leading, MooStyle.inset + (indent ? 12 : 0)).padding(.trailing, MooStyle.inset) } }
        .contentShape(Rectangle())
        .onHover { hovered = $0; onHover($0) }
        .overlay { MooClickCatcher(onClick: onClick, onRightClick: onRightClick) }
    }

    private var line: some View {
        HStack(spacing: 8) {
            if let hex = row.swatch { MooStyle.tile(4).fill(Color(hex: hex)).frame(width: 8, height: 8) }
            Text(row.isName ? row.text.uppercased() : row.text)
                .font(row.isName ? Moo.title(13) : Moo.body(13)).foregroundStyle(Moo.text)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            if let sub = row.sub { Text(sub).font(Moo.body(11)).foregroundStyle(Moo.textDim).lineLimit(1) }
            Spacer(minLength: 0)
            Text(row.value).font(Moo.body(13)).foregroundStyle(row.valueColor).multilineTextAlignment(.trailing).lineLimit(2)
                .fixedSize(horizontal: !row.value.contains(" "), vertical: false)   // un nombre no se parte
            if !row.children.isEmpty { MooChevron(up: expanded) }
        }
    }
}

/// Clic izquierdo y derecho sobre la misma fila (SwiftUI no distingue el derecho sin un menú del sistema).
struct MooClickCatcher: NSViewRepresentable {
    let onClick: () -> Void
    let onRightClick: () -> Void

    final class Catcher: NSView {
        var onClick: () -> Void = {}, onRightClick: () -> Void = {}
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() } }
        override func rightMouseDown(with event: NSEvent) { onRightClick() }
    }
    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ v: Catcher, context: Context) { v.onClick = onClick; v.onRightClick = onRightClick }
}
