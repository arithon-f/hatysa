import SwiftUI

/// Plan de investigación por objetivos: cada uno con sus pasos en orden y sus turnos. Arrastrar un objetivo o un paso lo cambia de lugar
/// (un paso queda como objetivo propio); un clic lo busca en el árbol.
struct ResearchPlanPanel: View {
    let overview: ResearchOverviewDto
    @Binding var hovered: String?
    /// Tecnología recién agregada: la deja a la vista y destaca su fila.
    @Binding var reveal: String?
    let onMove: (String, Int) -> Void
    /// nil: deja solo la investigación en curso.
    let onRemove: (String?) -> Void
    let onFind: (String) -> Void

    private struct Row: Identifiable {
        var id: String { (isGoal ? "g:" : "s:") + key }
        let key: String, goal: Int, isGoal: Bool, y: CGFloat, height: CGFloat
        let step: ResearchGoalDto.Step?
    }

    /// Objetivos abiertos o cerrados a mano; sin tocar, solo el primero muestra sus pasos.
    @State private var toggled: Set<String> = []
    @State private var drag: (id: String, start: CGFloat, delta: CGFloat)?
    @State private var dropped = Date.distantPast
    /// Tecnología cuya × está bajo el mouse.
    @State private var removing: String?
    @State private var flash: String?
    @State private var position = ScrollPosition(edge: .top)
    @State private var visible = CGRect.zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let rows = rows
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                MooLabel("Plan")
                Spacer()
                if overview.queueKeys.count > 1 {
                    let also = removing.flatMap(overview.alsoRemoves)
                    Text(also ?? "Drag to reorder").font(Moo.body(11)).foregroundStyle(also == nil ? Moo.textDim : Moo.warning).lineLimit(1)
                    MooButton("Clear queue", size: .small) { onRemove(nil) }.help("The current project stays.")
                }
            }
            .frame(height: 24)
            Group {
                if rows.isEmpty {
                    Color.clear
                } else {
                    ScrollView(.vertical) { list(rows) }
                        .scrollPosition($position)
                        .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, r in visible = r }
                }
            }
            .background(Moo.raised)
            .mooClip()
        }
        .onChange(of: reveal) { _, key in
            guard let key else { return }
            reveal = nil
            show(key)
        }
        .task(id: flash) {
            guard flash != nil else { return }
            try? await Task.sleep(for: .milliseconds(800))
            if !Task.isCancelled { withAnimation(MooAnim.releaseFlash(reduceMotion)) { flash = nil } }
        }
    }

    /// Abre el objetivo si la tecnología es un paso suyo y mueve la lista lo justo para verla.
    private func show(_ key: String) {
        guard let i = overview.plan.firstIndex(where: { g in g.key == key || g.steps.contains { $0.key == key } }) else { return }
        if overview.plan[i].key != key && !rowsOpen(i) { toggled.formSymmetricDifference([overview.plan[i].key]) }
        let rows = rows
        guard let row = rows.first(where: { $0.key == key }) else { return }
        flash = row.id
        guard visible.height > 0 else { return }
        let last = row.isGoal ? rows.last { $0.goal == i }! : row
        let top = row.y - 4, bottom = min(last.y + last.height + 4, top + visible.height)
        guard top < visible.minY || bottom > visible.maxY else { return }
        withAnimation(MooAnim.tab(reduceMotion)) { position.scrollTo(y: top < visible.minY ? top : bottom - visible.height) }
    }

    private var rows: [Row] {
        var res: [Row] = [], y: CGFloat = 4
        for (i, g) in overview.plan.enumerated() {
            func add(_ key: String, _ isGoal: Bool, _ h: CGFloat, _ step: ResearchGoalDto.Step?) {
                res.append(Row(key: key, goal: i, isGoal: isGoal, y: y, height: h, step: step)); y += h
            }
            // Un objetivo de un solo paso es él mismo: una fila basta
            if g.steps.count == 1 { add(g.key, true, 32, g.steps[0]) } else {
                add(g.key, true, 36, nil)
                if (i == 0) != toggled.contains(g.key) { g.steps.forEach { add($0.key, false, 28, $0) } }
            }
            y += 4
        }
        return res
    }

    private func list(_ rows: [Row]) -> some View {
        let order = overview.planOrder, gone = removing.map(overview.removedWith) ?? []
        return ZStack(alignment: .topLeading) {
            ForEach(rows) { row in
                let moving = drag?.id == row.id
                let mover = DragGesture(minimumDistance: 5, coordinateSpace: .named("researchPlan"))
                    .onChanged { v in drag = (row.id, v.startLocation.y, v.translation.height) }
                    .onEnded { v in
                        drag = nil
                        dropped = Date()
                        let to = target(row, at: v.location.y, rows)
                        if !row.isGoal || to != row.goal { onMove(row.key, to) }
                    }
                rowView(row, order[row.key])
                    .frame(height: row.height)
                    .background {
                        // El arrastre va sobre un botón (dentro de un ScrollView un gesto suelto no recibe los clics del arnés); soltar no es un clic
                        Button { if drag == nil && Date().timeIntervalSince(dropped) > 0.2 { onFind(row.key) } } label: { (gone.contains(row.key) ? Moo.dangerWell : moving || hovered == row.key ? Moo.control : Moo.raised).mooClip().contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .simultaneousGesture(mover)
                    }
                    .overlay {
                        MooStyle.tile.strokeBorder(gone.contains(row.key) ? Moo.dangerLine : flash == row.id ? Moo.research : .clear, lineWidth: 1).allowsHitTesting(false)
                    }
                    .researchHover { hovered = $0 ? row.key : (hovered == row.key ? nil : hovered) }
                    .offset(y: row.y + (moving ? drag!.delta : 0))
                    .zIndex(moving ? 1 : 0)
            }
            if let d = drag, let row = rows.first(where: { $0.id == d.id }) {
                MooStyle.bar.fill(Moo.accent).frame(height: 2).offset(y: lineY(target(row, at: d.start + d.delta, rows), moving: row, rows) - 3).allowsHitTesting(false)
            }
        }
        .animation(drag == nil ? MooAnim.queue(false) : nil, value: rows.map(\.id))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: (rows.last.map { $0.y + $0.height } ?? 0) + 4, alignment: .topLeading)
        .coordinateSpace(.named("researchPlan"))
    }

    // MARK: - Arrastre

    private func blocks(_ rows: [Row]) -> [(top: CGFloat, bottom: CGFloat)] {
        overview.plan.indices.map { i in
            let r = rows.filter { $0.goal == i }
            return (r.first!.y, r.last!.y + r.last!.height)
        }
    }

    /// Lugar en el plan según la altura del mouse. Un objetivo pasa a otro al entrar en él; un paso soltado dentro de uno va justo antes.
    private func target(_ row: Row, at y: CGFloat, _ rows: [Row]) -> Int {
        blocks(rows).enumerated().filter { i, b in row.isGoal ? i != row.goal && y > (i < row.goal ? b.bottom - 8 : b.top + 8) : y > b.bottom }.count
    }

    /// Borde donde quedará lo que se arrastra: `to` no cuenta al propio objetivo.
    private func lineY(_ to: Int, moving row: Row, _ rows: [Row]) -> CGFloat {
        var b = blocks(rows)
        if row.isGoal { b.remove(at: row.goal) }
        return to < b.count ? b[to].top : (b.last?.bottom ?? 0) + 4
    }

    // MARK: - Filas

    private func rowView(_ row: Row, _ order: Int?) -> some View {
        let node = overview.node(row.key), goal = overview.plan[row.goal]
        return HStack(spacing: 10) {
            if row.isGoal {
                GameAssetImage(AssetCatalog.shared.image(relativePath: node?.icon ?? ""), fallback: "atom", color: Moo.textDim)
                    .scaledToFill().frame(width: 28, height: 28).clipShape(MooStyle.tile(14))
            }
            if row.step != nil {
                if let order { ResearchOrderBox(number: order, on: row.key == overview.currentResearchKey) } else { Color.clear.frame(width: 17, height: 17) }
            }
            Text(node?.name ?? "").font(Moo.title(13)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(1).allowsHitTesting(false)
            Spacer(minLength: 4)
            if row.step == nil {
                let last = goal.steps.last?.doneIn ?? 0
                Button { toggled.formSymmetricDifference([goal.key]) } label: {
                    HStack(spacing: 6) {
                        Text("\(goal.steps.count) steps" + (last > 0 ? " · in \(Moo.plural(last, "turn"))" : ""))
                            .font(Moo.body(11)).foregroundStyle(Moo.textSoft).fixedSize()
                        MooChevron(up: rowsOpen(row.goal))
                    }
                    .frame(maxHeight: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if let s = row.step, s.turns > 0 {
                let current = row.key == overview.currentResearchKey
                Text(current ? "\(Moo.plural(s.turns, "turn")) left" : "in \(Moo.plural(s.doneIn, "turn"))")
                    .font(Moo.body(11)).foregroundStyle(Moo.textSoft).fixedSize()
                    .mooTip { current ? MooTipData() : MooTipData(text: "Takes \(Moo.plural(s.turns, "turn"))", width: 130) }
            }
            if overview.removalImpact[row.key] != nil {
                Button { removing = nil; onRemove(row.key) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(removing == row.key ? Moo.danger : Moo.textDim)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .researchHover { removing = $0 ? row.key : (removing == row.key ? nil : removing) }
                // Con más filas afectadas lo dice la cabecera: el tooltip las taparía
                .mooTip { overview.alsoRemoves(row.key) == nil ? MooTipData(text: "Remove from the plan.", width: 180) : MooTipData() }
            } else { Color.clear.frame(width: 24, height: 24) }
        }
        .padding(.leading, 10).padding(.trailing, 2)
        .frame(maxWidth: .infinity)
    }

    private func rowsOpen(_ i: Int) -> Bool { (i == 0) != toggled.contains(overview.plan[i].key) }
}
