import AppKit
import SwiftUI

// Piezas comunes de Colony y Empire: íconos de recursos, efecto de un edificio, trabajadores y ventanas.

/// Íconos originales de los recursos (EmpireManagement.swf).
enum ColonyIcon {
    static let population = 87, credits = 104, research = 133, production = 132, food = 134
    static let marines = 98, security = 101, morale = 91, pollution = 95

    static func image(_ id: Int) -> NSImage? { AssetCatalog.shared.swf("EmpireManagement", id) }

    static func gain(_ kind: String) -> NSImage? {
        switch kind {
        case "food": image(food)
        case "research": image(research)
        case "production": image(production)
        case "credits": image(credits)
        case "population": image(population)
        case "morale": image(morale)
        case "pollution": image(pollution)
        case "security": image(security)
        case "marines": image(marines)
        default: AssetCatalog.shared.image(relativePath: "assets/icons/tooltip/icon_commandpoint.png")
        }
    }
}

/// Ícono de recurso del juego a un tamaño dado.
struct ColonyResourceIcon: View {
    let id: Int
    var size: CGFloat = 16
    init(_ id: Int, size: CGFloat = 16) { self.id = id; self.size = size }
    var body: some View { GameAssetImage(ColonyIcon.image(id)).frame(width: size, height: size) }
}

/// Las tres tareas de los colonos, en el orden en que se muestran.
struct ColonyJob: Identifiable {
    let id: Int          // workType del servidor
    let name: String
    let icon: Int
    let color: Color
    static var all: [ColonyJob] { [   // calculada: el color de producción cambia con «Interface style»
        ColonyJob(id: 2, name: "Research", icon: ColonyIcon.research, color: Moo.research),
        ColonyJob(id: 1, name: "Food", icon: ColonyIcon.food, color: Moo.food),
        ColonyJob(id: 0, name: "Production", icon: ColonyIcon.production, color: Moo.production),
    ] }

    func slots(_ v: ColonyViewDto) -> [ColonyWorkerSlotDto] { id == 2 ? v.researchSlots : (id == 1 ? v.foodSlots : v.productionSlots) }
    func total(_ v: ColonyViewDto) -> Int { id == 2 ? v.researchPoints : (id == 1 ? v.foodNetDelta : v.productionPoints) }
    func total(_ p: ColonyMovePreviewDto) -> Int { id == 2 ? p.researchPoints : (id == 1 ? p.foodNetDelta : p.productionPoints) }
}

enum ColonyText {
    /// «pollution, 12 cleaned per turn»; si sube, cuánto sube y cuánto se limpia.
    static func pollution(net: Int, cleaned: Int?) -> String {
        let clean = cleaned ?? 0
        if net > 0 { return "pollution, \(Moo.signed(net)) per turn" + (clean > 0 ? ", \(Moo.num(clean)) cleaned" : "") }
        return clean > 0 ? "pollution, \(Moo.num(clean)) cleaned per turn" : "pollution"
    }

    static func when(_ turns: Int) -> String { turns == 1 ? "next turn" : "in \(turns) turns" }

    static func growth(turns: Int, full: Bool) -> String {
        if full { return "Full" }
        if turns > 0 { return "New colonist \(when(turns))" }
        return turns < 0 ? "Starving, loses one \(when(-turns))" : "Not growing"
    }

    static func production(_ v: ColonyViewDto, turns: Int) -> String {
        guard let cur = v.queue.first else { return "Nothing in production" }
        return turns > 0 && cur.buyoutCost > 0 ? "\(cur.title), \(turns == 1 ? "next turn" : "\(turns) turns")" : cur.title
    }

    /// «Moon Laboratory» → «2 turns»; los proyectos sin fin (Trade Goods, Export) no tienen plazo.
    static func turns(_ t: Int) -> String { t > 0 ? Moo.plural(t, "turn") : "" }
}

/// Lo que da un edificio en esta colonia: ícono y cantidad. Sin efecto medible aquí, el primer texto del juego, atenuado.
struct ColonyGainsView: View {
    let info: ColonyItemInfoDto?

    var body: some View {
        if let info {
            // Un escudo planetario o un búnker que solo mueve la contaminación hace algo más: va también el texto
            let only = !info.gains.isEmpty && info.gains.allSatisfy { $0.kind == "pollution" }
            VStack(alignment: .leading, spacing: 1) {
                if !info.gains.isEmpty { gains(info) }
                if info.gains.isEmpty || only { effect(info, lines: only ? 1 : 2) }
            }
        }
    }

    @ViewBuilder private func effect(_ info: ColonyItemInfoDto, lines: Int) -> some View {
        if let e = info.effects.first(where: { !Self.isRequirement($0) }) {
            ColonyRichRunsText(runs: e.map { MpRunDto(text: $0.text, color: nil, icon: $0.icon) }, fallback: "").lineLimit(lines)
        } else if !info.description.isEmpty {
            ColonyRichRunsText(runs: info.description.map { MpRunDto(text: $0.text, color: nil, icon: $0.icon) }, fallback: "", fontSize: 11).lineLimit(lines)
        }
    }

    private func gains(_ info: ColonyItemInfoDto) -> some View {
        HStack(spacing: 8) {
            ForEach(info.gains.prefix(3), id: \.self) { g in
                HStack(spacing: 3) {
                    GameAssetImage(ColonyIcon.gain(g.kind)).frame(width: 16, height: 16)
                    Text(Moo.signed(Double(g.amount), decimals: 1) + (g.kind == "morale" || g.kind == "security" ? "%" : ""))
                        .font(Moo.body(13)).foregroundStyle(Self.isBad(g) ? Moo.danger : Moo.text).fixedSize()
                }
            }
        }
    }

    static func isBad(_ g: ColonyGainDto) -> Bool { g.kind == "pollution" ? g.amount > 0 : g.amount < 0 }

    /// «Upgrades: …», «System Unique» y «Restricted to: …» no dicen qué hace el edificio.
    private static func isRequirement(_ runs: [MpRunDto]) -> Bool {
        runs.contains { r in ["icon_upgrades", "icon_unique", "icon_restricted", "icon_unbuyable"].contains { r.icon?.contains($0) == true } }
    }
}

extension MooTipData {
    /// Tooltip de algo construible o construido: costo, plazo, armas y los textos del juego.
    static func colonyItem(name: String, info: ColonyItemInfoDto?, cost: Float? = nil, turns: Int? = nil, upkeep: Float, warning: String? = nil, key: String? = nil) -> MooTipData {
        func row(_ l: String, _ r: String) -> BarraLineaDto {
            BarraLineaDto(indent: 0, left: [MpRunDto(text: l, color: nil, icon: nil)], center: [], right: [MpRunDto(text: r, color: nil, icon: nil)], separator: false)
        }
        func paragraph(_ runs: [MpRunDto]) -> BarraLineaDto { BarraLineaDto(indent: 0, left: runs, center: [], right: [], separator: false) }
        let gap = BarraLineaDto(indent: 0, left: [], center: [], right: [], separator: true)
        var lines: [BarraLineaDto] = []
        if let cost, cost > 0 { lines.append(row("Production cost", Moo.num(Double(cost)))) }
        if let turns, turns > 0 { lines.append(row("Time", ColonyText.turns(turns))) }
        if upkeep > 0 { lines.append(row("Upkeep", "\(Moo.num(Double(upkeep))) BC per turn")) }
        if let info {
            if info.attack + info.defense > 0 { lines += [row("Attack", Moo.num(info.attack)), row("Defense", Moo.num(info.defense))] }
            for w in info.weapons ?? [] { lines.append(row(w.name, "×\(w.count)")) }
            if !info.effects.isEmpty { lines += (lines.isEmpty ? [] : [gap]) + info.effects.map(paragraph) }
            if !info.description.isEmpty { lines += (lines.isEmpty ? [] : [gap]) + [paragraph(info.description)] }
            if !info.advisors.isEmpty {
                lines += [gap, paragraph([MpRunDto(text: "Recommended by your \(info.advisors.joined(separator: " and ")) advisor\(info.advisors.count == 1 ? "" : "s").", color: Moo.accentHex, icon: nil)])]
            }
        }
        return MooTipData(title: name, key: key, lines: lines, warning: warning, width: 320)
    }
}

/// Cifra de la cabecera de una colonia o planeta: ícono, valor y qué es.
struct ColonyMetric: View {
    let icon: NSImage?
    let value: String
    let caption: String
    var color = Moo.text
    var captionColor = Moo.textDim
    var font = Moo.body(16, weight: .bold)

    var body: some View {
        HStack(spacing: 8) {
            if let icon { GameAssetImage(icon).frame(width: 24, height: 24) }
            VStack(alignment: .leading, spacing: 1) {
                Text(value).font(font).foregroundStyle(color)
                Text(caption).font(Moo.body(11)).foregroundStyle(captionColor)
            }
        }
        .fixedSize()
        .contentShape(Rectangle())
    }
}

/// Panel «Planet» de Colony y de un planeta sin colonia propia.
struct ColonyPlanetPanel: View {
    let size, biome, minerals: (name: String, rating: Int)
    let gravity: String
    let gravityBad: Bool
    let specials: [ColonySpecialDto]
    var large = false

    private var type: CGFloat { large ? 15 : 13 }

    var body: some View {
        VStack(alignment: .leading, spacing: large ? 16 : 8) {
            MooLabel("Planet").padding(.bottom, 2)
            row("Size", size.name, size.rating)
            row("Biome", biome.name, biome.rating)
            row("Minerals", minerals.name, minerals.rating)
            row("Gravity", gravity, nil, gravityBad ? Moo.danger : Moo.text)
            HStack(alignment: .top) {
                Text("Specials").font(Moo.body(type)).foregroundStyle(Moo.textSoft)
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    if specials.isEmpty { Text("None").font(Moo.body(type)).foregroundStyle(Moo.textDim) }
                    ForEach(specials) { s in
                        HStack(spacing: 6) {
                            GameAssetImage(AssetCatalog.shared.image(relativePath: s.icon), fallback: "sparkles").frame(width: 18, height: 18)
                            Text(s.name).font(Moo.body(type)).foregroundStyle(Moo.text)
                        }
                        .contentShape(Rectangle())
                        .mooTip { MooTipData(title: s.name, lines: s.tip ?? []) }
                    }
                }
            }
        }
        .padding(large ? 20 : 14)
        .frame(width: large ? 310 : 276, alignment: .leading)
        .mooPanel(overArt: true)
    }

    private func row(_ label: String, _ value: String, _ rating: Int?, _ color: Color = Moo.text) -> some View {
        HStack(spacing: 10) {
            Text(label).font(Moo.body(type)).foregroundStyle(Moo.textSoft)
            Spacer()
            Text(value).font(Moo.body(type)).foregroundStyle(color)
            if let rating { ColonySegmentBar(rating: rating) } else { Color.clear.frame(width: MooSegmentBar.width, height: 3) }
        }
    }
}

/// Plataforma inclinada de un puesto de trabajo.
struct ColonyPost: View {
    let color: Color
    let available: Bool
    let filled: Bool
    var width: CGFloat = 36
    var height: CGFloat = 12

    var body: some View {
        ColonyParallelogramShape(skew: height * 0.45)
            .fill(available ? color.opacity(filled ? 0.42 : 0.16) : Moo.lineRow.opacity(0.7))
            .frame(width: width, height: height)
    }
}

/// Barra de avance con lo que sumará el próximo turno.
struct ColonyBar: View {
    let value: Float
    let next: Float
    let color: Color
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                MooStyle.bar.fill(Moo.track)
                MooStyle.bar.fill(color.opacity(0.4)).frame(width: geo.size.width * CGFloat(max(0, min(1, next))))
                MooStyle.bar.fill(color).frame(width: geo.size.width * CGFloat(max(0, min(1, value))))
            }
        }
        .frame(height: height)
    }
}

/// Botón cuadrado de una fila: agregar, quitar, repetir.
struct ColonyRowButton: View {
    let symbol: String
    var color = Moo.accent
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(hovered ? .white : color)
                .frame(width: 24, height: 24)
                .background(MooStyle.Box(radius: MooStyle.control).fill(hovered ? Moo.controlHover : Moo.control))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

// MARK: - Cuántas naves

/// «− N +»: cuántas naves lleva un encargo. Con ⇧ va de 5 en 5.
struct ShipCountStepper: View {
    let count: Int
    let max: Int
    let onChange: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            step("minus", -1, enabled: count > 1)
            Text(Moo.num(count)).font(Moo.body(13, weight: .medium)).monospacedDigit().foregroundStyle(count > 1 ? Moo.text : Moo.textSoft)
                .frame(width: 26)
            step("plus", 1, enabled: count < max)
        }
        .fixedSize()
    }

    private func step(_ symbol: String, _ d: Int, enabled: Bool) -> some View {
        ColonyRowButton(symbol: symbol) {
            onChange(Swift.max(1, Swift.min(max, count + d * (NSEvent.modifierFlags.contains(.shift) ? 5 : 1))))
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .help(d > 0 ? "One more ship (⇧ for 5)" : "One less ship (⇧ for 5)")
    }
}

/// El «− N +» de una nave que ya está en la cola: el número cambia al instante y las órdenes salen de a una, sin perder clics.
struct QueueCountStepper: View {
    let item: ColonyQueueItemDto
    /// Cuántas lleva y cuántas debe llevar.
    let onChange: (Int, Int) async -> Void
    @State private var wanted: Int?
    @State private var sending = false

    static func applies(_ item: ColonyQueueItemDto) -> Bool {
        item.itemType == "ship" && item.blueprintId != nil && !item.isBought && ((item.maxQuantity ?? 1) > 1 || (item.quantity ?? 1) > 1)
    }

    var body: some View {
        ShipCountStepper(count: wanted ?? item.quantity ?? 1, max: item.maxQuantity ?? 1) { n in
            wanted = n
            guard !sending else { return }
            sending = true
            Task {
                var sent = item.quantity ?? 1
                while let w = wanted, w != sent {
                    await onChange(sent, w)
                    sent = w
                }
                wanted = nil
                sending = false
            }
        }
    }
}

// MARK: - Ventanas

/// Confirmación antes de desmantelar: qué se recupera y qué se pierde.
struct ColonyScrapPopup: View {
    let structure: ColonyStructureDto
    let info: ColonyItemInfoDto?
    let onScrap: () -> Void
    let onCancel: () -> Void

    var body: some View {
        MooPopup(title: "Scrap \(structure.name.uppercased())?", onCancel: onCancel) {
            VStack(alignment: .leading, spacing: 10) {
                row("Refund", "\(Moo.num(structure.scrapValue)) BC", Moo.credits)
                if structure.upkeep > 0 { row("Upkeep saved", "\(Moo.num(Double(structure.upkeep))) BC per turn", Moo.text) }
                if let gains = info?.gains, !gains.isEmpty {
                    HStack(spacing: 10) {
                        Text("Colony loses")
                        Spacer()
                        ForEach(gains, id: \.self) { g in
                            HStack(spacing: 3) {
                                GameAssetImage(ColonyIcon.gain(g.kind)).frame(width: 16, height: 16)
                                Text(Moo.signed(Double(-g.amount), decimals: 1) + (g.kind == "morale" || g.kind == "security" ? "%" : "")).font(Moo.body(13, weight: .medium))
                                    .foregroundStyle(ColonyGainsView.isBad(ColonyGainDto(kind: g.kind, amount: -g.amount)) ? Moo.danger : Moo.positive)
                            }
                        }
                    }
                } else if let effects = info?.effects, !effects.isEmpty {
                    Text("Colony loses")
                    ForEach(Array(effects.enumerated()), id: \.offset) { _, e in ColonyRichRunsText(runs: e, fallback: "").padding(.leading, 12) }
                }
            }
        } buttons: {
            MooButton("Cancel", key: .escape, action: onCancel)
            MooButton("Scrap", .confirmDanger, action: onScrap)
        }
    }

    private func row(_ l: String, _ r: String, _ color: Color) -> some View {
        HStack { Text(l); Spacer(); Text(r).font(Moo.body(13, weight: .medium)).foregroundStyle(color) }
    }
}

/// Qué construye cada plantilla de autobuild: a la izquierda las plantillas, a la derecha sus edificios con un visto en los que ya están.
struct ColonyTemplatesPopup: View {
    @ObservedObject var store: GameStore
    let colonyId: Int
    let colonyName: String
    let current: Int
    let onUse: (Int) -> Void
    let onUseEverywhere: (Int) -> Void
    let onCancel: () -> Void
    @State private var list: [ColonyTemplateDto] = []
    @State private var shown: Int?

    var body: some View {
        let picked = list.first { $0.id == (shown ?? current) }
        MooPopup(title: "Autobuild template: \(colonyName.uppercased())", width: 640, onCancel: onCancel) {
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 0) {
                    ForEach(list) { t in
                        Button { shown = t.id } label: {
                            HStack {
                                Text(t.name).font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.text)
                                Spacer()
                                if t.id == current { MooBadge(text: "In use") }
                            }
                            .padding(.horizontal, 12)
                            .mooRow(selected: t.id == picked?.id, height: 36)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(width: 210)
                VStack(alignment: .leading, spacing: 10) {
                    if let t = picked {
                        if !t.description.isEmpty { Text(t.description).fixedSize(horizontal: false, vertical: true) }
                        if let notes = t.notes, !notes.isEmpty {
                            Text(notes.joined(separator: " ")).foregroundStyle(Moo.textSoft).fixedSize(horizontal: false, vertical: true)
                        }
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                if t.notes != nil { MooCaps("Next in this colony").frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4).padding(.bottom, 4) }
                                ForEach(Array(t.items.enumerated()), id: \.offset) { _, i in row(i) }
                                if let skipped = t.skipped, !skipped.isEmpty {
                                    MooCaps("Skipped for now").frame(maxWidth: .infinity, alignment: .leading).padding(.top, 14).padding(.bottom, 4)
                                    // Identidad propia: con la misma numeración que la lista de arriba, la pila repetía sus filas
                                    ForEach(Array(skipped.enumerated()).map { (id: "s\($0.offset)", item: $0.element) }, id: \.id) { row($0.item, dim: true) }
                                }
                            }
                        }
                        .id(t.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(height: max(330, CGFloat(list.count) * 36), alignment: .top)
        } buttons: {
            MooButton("Cancel", key: .escape, action: onCancel)
            MooButton("Use in all colonies") { if let id = picked?.id { onUseEverywhere(id) } }
                .disabled(picked == nil).help("Applies this template to every colony. Autobuild stays off where disabled.")
            MooButton("Use this template", .primary, key: .return) { if let id = picked?.id { onUse(id) } }
                .disabled(picked == nil || picked?.id == current)
        }
        .task {
            do { list = try await store.colonyTemplates(colonyId) } catch { store.errorMessage = error.localizedDescription }
        }
    }

    private func row(_ i: ColonyTemplateDto.Item, dim: Bool = false) -> some View {
        HStack(spacing: 10) {
            GameAssetImage(AssetCatalog.shared.image(relativePath: i.icon), fallback: "cube.fill").frame(width: 28, height: 24).opacity(dim ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(i.name).font(Moo.body(13)).foregroundStyle(i.built || dim ? Moo.textDim : Moo.text)
                if let note = i.note { Text(note).font(Moo.body(12)).foregroundStyle(Moo.textDim).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
            if i.built { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Moo.positive) }
        }
        .padding(.trailing, 14)
        .padding(.vertical, i.note == nil ? 0 : 6)
        .mooRow(height: i.note == nil ? 28 : nil, hoverable: false)
    }
}
