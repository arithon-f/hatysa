import SwiftUI

/// Árbol tecnológico. «Names»: tarjetas con nombre e íconos, se recorre a lo ancho. «Whole tree»: las 24 columnas a la vez, solo miniaturas.
struct TechTreeView: View {
    let overview: ResearchOverviewDto
    let whole: Bool
    let highlight: ResearchHighlightFilter
    let query: String
    /// Tecnología bajo el mouse (aquí o en el plan): marca su tarjeta.
    @Binding var hovered: String?
    /// Mouse sobre el árbol.
    @Binding var inside: Bool
    /// Pide centrar una tecnología (búsqueda ⌘F o clic en el plan).
    @Binding var focus: String?
    let onClick: (ResearchTechNodeDto) -> Void

    static let size = CGSize(width: 1392, height: 560)
    private static let barHeight: CGFloat = 8

    /// Medidas de cada vista. `inset`: esquina de la tarjeta dentro de su celda.
    private struct Metrics {
        let dx: CGFloat, dy: CGFloat, card: CGSize, inset: CGPoint
        static let names = Metrics(dx: 214, dy: 41, card: CGSize(width: 188, height: 39), inset: CGPoint(x: 16, y: 11))
        static let whole = Metrics(dx: 58, dy: 42.4, card: CGSize(width: 36, height: 36), inset: CGPoint(x: 11, y: 8))
    }

    private struct Edge { let a: CGPoint, b: CGPoint, color: Color, width: CGFloat }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position = ScrollPosition(edge: .leading)
    @State private var offset: CGFloat = 0
    @State private var dragStart: CGFloat?
    @State private var wheel: Any?

    private var m: Metrics { whole ? .whole : .names }
    private var columns: Int { overview.nodes.map(\.x).max() ?? 24 }
    private var contentWidth: CGFloat { CGFloat(columns) * Metrics.names.dx }

    var body: some View {
        let byKey = Dictionary(uniqueKeysWithValues: overview.nodes.map { ($0.key, $0) })
        let byColumn = Dictionary(grouping: overview.nodes, by: \.x)
        let edges = edges(byKey)
        let order = overview.planOrder
        let matches = matches
        ZStack(alignment: .topLeading) {
            if whole {
                HStack(spacing: 0) {
                    ForEach(1...columns, id: \.self) { column($0, byColumn[$0] ?? [], edges, order, matches) }
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) {
                        ForEach(1...columns, id: \.self) { column($0, byColumn[$0] ?? [], edges, order, matches) }
                    }
                }
                .scrollPosition($position)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, x in offset = x }
                .overlay(alignment: .bottomLeading) { scrollBar }
                .onAppear {
                    let x = left(focus ?? overview.currentResearchKey)
                    scroll(to: x)
                    if focus == nil { reveal(from: x) }
                    focus = nil
                }
            }
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .background(Color(hex: "#0A101C").opacity(0.82))
        .clipShape(MooStyle.tile(MooStyle.panel))
        .researchHover { inside = $0 }
        .onReceive(ClickHarness.hoverPoint) { p in   // hover del arnés: SwiftUI apaga el simulado en cuanto la vista cambia
            let x = p.x - 24 + (whole ? 0 : offset), y = p.y - 104
            hovered = overview.nodes.first { CGRect(origin: origin($0), size: m.card).contains(CGPoint(x: x, y: y)) }?.key
        }
        .onChange(of: focus) { _, key in
            guard let key, !whole else { return }
            withAnimation(MooAnim.tab(reduceMotion)) { scroll(to: left(key)) }
            focus = nil
        }
        .onChange(of: query) { _, _ in reveal(from: offset) }
        .onChange(of: highlight) { _, _ in reveal(from: offset) }
        .onAppear {
            // La rueda vertical recorre el árbol a lo ancho (un trackpad ya lo mueve de lado)
            wheel = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
                guard inside, !whole, abs(e.scrollingDeltaY) > abs(e.scrollingDeltaX) else { return e }
                scroll(to: offset - e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 1 : 24))
                return nil
            }
        }
        .onDisappear { wheel.map(NSEvent.removeMonitor); wheel = nil }
    }

    // MARK: - Columna

    private func column(_ x: Int, _ nodes: [ResearchTechNodeDto], _ edges: [Edge], _ order: [String: Int], _ matches: Set<String>?) -> some View {
        let m = m, left = CGFloat(x - 1) * m.dx
        return ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                ctx.translateBy(x: -left, y: 0)
                for e in edges where e.b.x > left && e.a.x < left + size.width {
                    let mid = (e.a.x + e.b.x) / 2
                    var p = Path()
                    p.move(to: e.a)
                    if e.a.y != e.b.y { p.addLine(to: CGPoint(x: mid - 6, y: e.a.y)); p.addLine(to: CGPoint(x: mid + 6, y: e.b.y)) }
                    p.addLine(to: e.b)
                    ctx.stroke(p, with: .color(e.color), lineWidth: e.width)
                }
            }
            // Con la fila de arriba y la de abajo libres, la tarjeta crece para que el nombre quepa en dos líneas
            let rows = Set(nodes.map(\.y))
            ForEach(nodes) { node in
                let extra: CGFloat = whole || rows.contains(node.y - 1) || rows.contains(node.y + 1) ? 0 : 13
                let origin = origin(node)
                Button { onClick(node) } label: {
                    ResearchTechCard(node: node, size: CGSize(width: m.card.width, height: m.card.height + extra), showName: !whole, order: order[node.key], planned: overview.planned.contains(node.key),
                                     current: node.key == overview.currentResearchKey, hovered: hovered == node.key)
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? node.key : (hovered == node.key ? nil : hovered) }
                .mooTip { whole ? MooTipData(title: node.name.uppercased(), text: overview.status(node), width: 260) : MooTipData() }
                .opacity(hovered == node.key || matches?.contains(node.key) ?? true ? 1 : 0.22)
                .offset(x: origin.x - left, y: origin.y - extra / 2)
            }
        }
        .frame(width: m.dx, height: Self.size.height, alignment: .topLeading)
    }

    /// El juego cuenta las filas de abajo hacia arriba.
    private func origin(_ n: ResearchTechNodeDto) -> CGPoint {
        CGPoint(x: CGFloat(n.x - 1) * m.dx + m.inset.x, y: CGFloat(12 - n.y) * m.dy + m.inset.y)
    }

    private func edges(_ byKey: [String: ResearchTechNodeDto]) -> [Edge] {
        var res: [(rank: Int, edge: Edge)] = []
        for n in overview.nodes {
            for k in n.requires {
                guard let src = byKey[k] else { continue }
                let a = origin(src), b = origin(n), h = m.card.height / 2
                let planned = overview.planned.contains(n.key)
                let known = n.state == "completed"
                res.append((planned ? 2 : known ? 1 : 0, Edge(
                    a: CGPoint(x: a.x + m.card.width, y: a.y + h), b: CGPoint(x: b.x, y: b.y + h),
                    color: planned ? Moo.research : known ? MooStyle.knownEdge : Color(hex: "#33435E"), width: planned ? 2 : 1.4)))
            }
        }
        return res.sorted { $0.rank < $1.rank }.map(\.edge)
    }

    // MARK: - Búsqueda y recorrido

    /// nil: sin filtro.
    private var matches: Set<String>? { overview.matches(highlight, query) }

    /// Desplazamiento que deja a la vista esa tecnología (o la primera disponible).
    private func left(_ key: String?) -> CGFloat {
        let node = overview.nodes.first { $0.key == key } ?? overview.nodes.first { $0.state == "available" }
        return clamp(CGFloat((node?.x ?? 3) - 3) * Metrics.names.dx)
    }

    /// Con el filtro puesto, si desde ese desplazamiento no se ve ninguna coincidencia va a la primera.
    private func reveal(from offset: CGFloat) {
        guard !whole, let matches, !matches.isEmpty else { return }
        let found = overview.nodes.filter { matches.contains($0.key) }
        let visible = found.contains {
            let x = origin($0).x
            return x >= offset && x + m.card.width <= offset + Self.size.width
        }
        if !visible, let first = found.min(by: { $0.x < $1.x }) { scroll(to: left(first.key)) }
    }

    private func clamp(_ x: CGFloat) -> CGFloat { min(max(0, x), contentWidth - Self.size.width) }
    private func scroll(to x: CGFloat) { position.scrollTo(x: clamp(x)) }

    private var scrollBar: some View {
        let k = Self.size.width / contentWidth
        return ZStack(alignment: .leading) {
            MooStyle.bar.fill(Moo.well)
            MooStyle.bar.fill(Moo.lineControl).frame(width: Self.size.width * k).offset(x: offset * k)
        }
        .frame(width: Self.size.width, height: Self.barHeight)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                if dragStart == nil {
                    // Un clic fuera del cursor de la barra lo lleva ahí
                    let thumb = offset * k ... (offset + Self.size.width) * k
                    dragStart = thumb.contains(v.startLocation.x) ? offset : v.startLocation.x / k - Self.size.width / 2
                }
                scroll(to: dragStart! + v.translation.width / k)
            }
            .onEnded { _ in dragStart = nil })
    }
}

/// Tarjeta de una tecnología. Conocida: marrón y dorado; disponible: borde claro y sus turnos; en el plan: azul con su número;
/// bloqueada: apagada.
struct ResearchTechCard: View {
    let node: ResearchTechNodeDto
    let size: CGSize
    let showName: Bool
    let order: Int?
    let planned: Bool
    let current: Bool
    let hovered: Bool

    private var known: Bool { node.state == "completed" }
    private var open: Bool { node.state == "available" || node.state == "researching" }

    var body: some View {
        let thumb = MooStyle.on ? size.height - 2 : min(size.height - 2, 37), shape = MooStyle.tile(size.height / 2)
        HStack(spacing: 6) {
            GameAssetImage(AssetCatalog.shared.image(relativePath: node.icon), fallback: "atom", color: Moo.textDim)
                .scaledToFill()
                .frame(width: thumb, height: thumb).clipped()
                .overlay(known ? MooStyle.knownFill.opacity(0.55) : open || planned ? .clear : Moo.space.opacity(0.5))
                .modifier(FadeOut(on: MooStyle.on && showName))
            if showName {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 2) {
                        Text(node.name).font(Moo.title(11)).textCase(.uppercase).lineLimit(size.height > 45 ? 2 : 1).minimumScaleFactor(0.75).truncationMode(.middle)   // conserva el número final (II, III…)
                            .foregroundStyle(known ? MooStyle.knownText : open || planned ? Moo.text : Moo.textDim)
                        Spacer(minLength: 0)
                        if open { ForEach(node.advisorPicks, id: \.self, content: ResearchStar.init) }
                    }
                    HStack(spacing: 3) {
                        ForEach(node.unlocks.prefix(6)) { icon($0) }
                        Spacer(minLength: 0)
                        if open && node.turnsLeft > 0 {
                            Text("\(node.turnsLeft)t").font(Moo.body(11, weight: .medium)).foregroundStyle(Moo.research).fixedSize()
                        }
                    }
                }
                .padding(.trailing, MooStyle.on ? 11 : 5)
            }
        }
        .padding(1)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .background(known ? MooStyle.knownFill : planned ? Color(hex: "#10263A") : Moo.panel)
        .mooClip(shape)
        .overlay(shape.strokeBorder(hovered ? Moo.text : planned ? Moo.research : known ? MooStyle.knownLine : open ? Color(hex: "#8FA3BD") : Color(hex: "#33435E"), lineWidth: 1))
        .overlay { if current { MooStyle.tile(size.height / 2 + 2).strokeBorder(Moo.accent, lineWidth: 2).padding(-2) } }
        .overlay(alignment: .topLeading) {
            if let order { ResearchOrderBox(number: order, on: true).offset(x: MooStyle.on ? -5 : -9, y: -8) }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private func icon(_ u: ResearchUnlock) -> some View {
        let image = GameAssetImage(AssetCatalog.shared.image(relativePath: u.app.icon), fallback: "sparkles", color: Moo.textDim)
            .frame(width: 16, height: 16)
            .opacity(u.missed ? 0.25 : known || u.known ? 0.6 : 1)
        // El tooltip solo en la tarjeta bajo el mouse: cada uno sigue su posición en pantalla y al recorrer el árbol serían cientos
        if hovered { image.mooTip { u.app.tip } } else { image }
    }
}

/// La imagen de una tarjeta curva se pierde hacia el nombre en vez de cortarse en un borde recto.
private struct FadeOut: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.mask(LinearGradient(stops: [.init(color: .black, location: 0.6), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing)) } else { content }
    }
}

/// Número de orden en el plan.
struct ResearchOrderBox: View {
    let number: Int
    let on: Bool
    var body: some View {
        Text("\(number)").font(Moo.body(11, weight: .bold)).foregroundStyle(on ? Moo.space : Moo.textSoft)
            .frame(minWidth: 17, minHeight: 17).background(on ? Moo.research : Moo.control, in: MooStyle.tile(99))
    }
}

/// Estrella de una recomendación del juego; el asesor la comenta si el mouse se queda encima.
struct ResearchStar: View {
    let kind: String
    var body: some View {
        let (id, color): (Int, Color) = switch kind {
        case "social": (288, Moo.food)
        case "scientific": (291, Moo.research)
        case "production": (294, Moo.credits)
        default: (297, Moo.command)
        }
        GameAssetImage(AssetCatalog.shared.swf("ResearchManagement", id), fallback: "star.fill", color: color)
            .frame(width: 14, height: 14)
            .onHover { AdvisorVoice.shared.recommendationHover(kind, inside: $0) }
    }
}
