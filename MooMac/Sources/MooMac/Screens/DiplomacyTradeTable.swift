import SwiftUI

// Mesa de negociación: lo que das a la izquierda, lo que recibes a la derecha y el trato en una frase al centro.

/// Algo puesto en la mesa. `param` es la cantidad o el id de lo elegido, según el tipo.
struct TradePick: Equatable {
    let typeKey: String
    var param: Int?
}

/// El trato que se está armando. Un tratado que firman ambos va solo en `get`.
struct TradeDraft: Equatable {
    var give: [TradePick] = []
    var get: [TradePick] = []

    var isEmpty: Bool { give.isEmpty && get.isEmpty }

    /// Los recursos cuentan como un solo tipo, como en el original.
    private static func group(_ key: String) -> String { key.hasPrefix("resource:") ? "resource" : key }
    private static let oncePerSide: Set<String> = ["credits_payment", "long_term_payment", "gmf_shares_exchange", "prisoner_exchange", "resource"]

    mutating func toggle(_ row: TradeRow, give side: Bool) {
        var (mine, other) = side ? (give, get) : (get, give)
        if let i = mine.firstIndex(where: { row.matches($0) }) {
            mine.remove(at: i)
        } else {
            let g = Self.group(row.typeKey)
            if Self.oncePerSide.contains(g) { mine.removeAll { Self.group($0.typeKey) == g } }
            if row.uniqueInDeal { other.removeAll { Self.group($0.typeKey) == g } }
            mine.append(TradePick(typeKey: row.typeKey, param: row.max > 0 ? row.firstAmount : row.choice))
        }
        (give, get) = side ? (mine, other) : (other, mine)
    }

    mutating func setAmount(_ n: Int, _ row: TradeRow, give side: Bool) {
        let v = min(row.max, max(1, n))
        if side { if let i = give.firstIndex(where: { row.matches($0) }) { give[i].param = v } }
        else if let i = get.firstIndex(where: { row.matches($0) }) { get[i].param = v }
    }

    static func payload(_ picks: [TradePick]) -> [[String: Any]] {
        picks.map { p in
            var d: [String: Any] = ["typeKey": p.typeKey]
            if let v = p.param { d["param"] = v }
            return d
        }
    }
}

/// Mesas a medio armar por raza: sobreviven a BACK y GOODBYE hasta que termina el turno.
@MainActor enum TradeDrafts {
    private static var key = ""
    private static var byCiv: [Int: TradeDraft] = [:]
    private static func sync(_ store: GameStore) {
        let k = "\(store.sessionGeneration)|\(store.snapshot?.turn ?? -1)"
        if k != key { key = k; byCiv = [:] }
    }
    static func load(_ civ: Int, _ store: GameStore) -> TradeDraft { sync(store); return byCiv[civ] ?? TradeDraft() }
    static func save(_ draft: TradeDraft, _ civ: Int, _ store: GameStore) { sync(store); byCiv[civ] = draft }
}

/// Una fila de la mesa: una tecnología, una colonia, un tratado o una cantidad.
struct TradeRow: Identifiable {
    let typeKey: String
    var choice: Int?
    let title: String
    var caption = ""
    var help = ""
    var max = 0            // > 0: se elige una cantidad
    var uniqueInDeal = false
    var off = false
    var rank = 0

    var id: String { "\(typeKey):\(choice ?? -1)" }
    var firstAmount: Int { min(max, typeKey == "credits_payment" ? 50 : typeKey == "long_term_payment" ? 5 : 1) }

    func caption(_ amount: Int?) -> String {
        guard let amount, typeKey == "credits_payment" else { return caption }
        return "\(Moo.num(amount)) BC of \(caption.hasPrefix("You") ? "your" : "their") \(Moo.num(max))"
    }

    func matches(_ p: TradePick) -> Bool { p.typeKey == typeKey && (max > 0 || p.param == choice) }

    private static func clean(_ reason: String) -> String {
        let t = reason.trimmingCharacters(in: .whitespaces)
        return (t.hasSuffix("!") || t.hasSuffix(".") ? String(t.dropLast()) : t).replacingOccurrences(of: "! ", with: ". ")
    }

    static func rows(_ aud: DiplomacyAudienceStateDto, give: Bool) -> [TradeRow] {
        var rows: [TradeRow] = []
        let options = give ? aud.offerOptions : aud.demandOptions
        for o in options where !(give && o.isSymmetric) {
            func row(_ title: String, _ caption: String, rank: Int, choice: Int? = nil, max: Int = 0) {
                rows.append(TradeRow(typeKey: o.typeKey, choice: choice, title: title.uppercased(), caption: o.available ? caption : clean(o.unavailableReason),
                                     help: o.description, max: o.available ? max : 0, uniqueInDeal: o.isUniqueInDeal == true, off: !o.available,
                                     rank: o.available ? rank : 100 + rank))
            }
            switch o.typeKey {
            case "credits_payment":
                row("Credits", give ? "You have \(Moo.num(o.maxAmount)) BC" : "They have \(Moo.num(o.maxAmount)) BC", rank: 0, max: o.maxAmount)
            case "long_term_payment":
                row(o.label, "Up to \(Moo.num(o.maxAmount)) BC per turn", rank: 1, max: o.maxAmount)
            case "accept_embassy":
                row(give ? "Their embassy" : "Your embassy", give ? "You accept their embassy" : "They accept your embassy", rank: 3)
            case _ where o.paramKind == "amount":
                row(o.label, give ? "You have \(Moo.num(o.maxAmount))" : "They have \(Moo.num(o.maxAmount))", rank: 4, max: o.maxAmount)
            case _ where o.paramKind == "none":
                row(o.label, o.description, rank: 2)
            case _ where !o.available || o.choices.isEmpty:
                row(["tech": "Technology", "colony": "Colony", "civ": "War on another race", "prisoner": "Prisoner"][o.paramKind] ?? o.label, "", rank: 9)
            default:
                let lack = give ? "They lack it" : "You lack it"
                for c in o.choices {
                    let extra = c.caption ?? ""
                    switch o.paramKind {
                    case "tech":
                        row(c.label, c.kind.map { "\($0). \(lack)" } ?? lack, rank: 5, choice: c.id)
                        rows[rows.count - 1].help = extra
                    case "colony":
                        row(c.label, give ? (extra.isEmpty ? "Your colony" : "Your colony. \(extra)") : "Their colony", rank: 6, choice: c.id)
                    case "civ":
                        row("War on \(c.label)", give ? "You would declare war" : "They would declare war", rank: 8, choice: c.id)
                    default:
                        row(c.label, o.label, rank: 7, choice: c.id)
                    }
                }
            }
        }
        // Entre razas repulsivas el juego ni siquiera ofrece los tratados comerciales: se dice por qué faltan
        if !give, let why = aud.repulsiveReason, !why.isEmpty, !options.contains(where: { $0.typeKey == "trade_treaty" }) {
            rows.append(TradeRow(typeKey: "trade_treaty", title: "TRADE TREATY", caption: why, off: true, rank: 100))
        }
        return rows.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element)
    }
}

/// Frases de un trato: «You give 200 BC.», «Both sign a PEACE TREATY.»
enum TradeSpeech {
    static func join(_ parts: [String]) -> String {
        parts.count < 2 ? parts.first ?? "" : parts.dropLast().joined(separator: ", ") + " and " + parts.last!
    }

    static func article(_ s: String) -> String { ("AEIOU".contains(s.prefix(1).uppercased()) ? "an " : "a ") + s }

    /// Lo que se entrega: 200 BC, 5 BC per turn, 3 × ORICHALCUM, FUSION DRIVE.
    static func noun(_ p: TradePick, _ title: String) -> String {
        switch p.typeKey {
        case "credits_payment": return "\(Moo.num(p.param ?? 0)) BC"
        case "long_term_payment": return "\(Moo.num(p.param ?? 0)) BC per turn"
        case _ where p.typeKey.hasPrefix("resource:") || p.typeKey == "gmf_shares_exchange": return "\(Moo.num(p.param ?? 0)) × \(title)"
        default: return title
        }
    }

    static func deal(_ draft: TradeDraft, give: [TradeRow], get: [TradeRow], symmetric: Set<String>) -> [String] {
        func title(_ p: TradePick, _ rows: [TradeRow]) -> String { rows.first { $0.matches(p) }?.title ?? "" }
        func split(_ picks: [TradePick], _ rows: [TradeRow], _ verb: String, _ embassy: String, _ war: String) -> [String] {
            let plain = picks.filter { !["accept_embassy", "offensive_pact"].contains($0.typeKey) && !symmetric.contains($0.typeKey) }
            return (plain.isEmpty ? [] : ["\(verb) \(join(plain.map { noun($0, title($0, rows)) }))."])
                + (picks.contains { $0.typeKey == "accept_embassy" } ? [embassy] : [])
                + picks.filter { $0.typeKey == "offensive_pact" }.map { "\(war) \(title($0, rows).replacingOccurrences(of: "WAR ON ", with: "war on "))." }
        }
        let both = draft.get.filter { symmetric.contains($0.typeKey) }.map { article(title($0, get)) }
        return split(draft.give, give, "You give", "You accept their embassy.", "You declare")
            + split(draft.get, get, "You get", "They accept your embassy.", "They declare")
            + (both.isEmpty ? [] : ["Both sign \(join(both))."])
    }
}

/// Lo que dice la IA del trato (diplomacy_request_feedback): `accepted` es si lo aceptaría tal como está; `dealUpdated`, si propone otra versión.
enum TradeVerdict {
    case accept, acceptAndGive, more, nothing, refuse

    init?(_ r: MpFeedbackResult, draft: TradeDraft, symmetric: Set<String>) {
        guard r.responded else { return nil }
        let gift = draft.get.isEmpty
        switch (r.accepted, r.dealUpdated) {
        case (_, true) where gift: self = .acceptAndGive
        case (true, _): self = .accept
        case (false, true): self = .more
        case (false, false): self = gift ? .nothing : .refuse
        }
    }

    var text: String {
        switch self {
        case .accept: return "They would accept"
        case .acceptAndGive: return "They would give something in return"
        case .more: return "They want something else"
        case .nothing: return "They would give nothing in return"
        case .refuse: return "They would refuse"
        }
    }

    var color: Color {
        switch self {
        case .accept, .acceptAndGive: return Moo.positive
        case .more, .nothing: return Moo.warning
        case .refuse: return Moo.danger
        }
    }
}

struct DiplomacyTradeTable: View {
    let audience: DiplomacyAudienceStateDto
    @Binding var draft: TradeDraft
    let verdict: TradeVerdict?
    let busy: Bool
    /// Contraoferta a una propuesta de la IA que sigue pendiente.
    let countering: Bool
    /// Sube cuando la IA cambia el trato: las listas vuelven a empezar con lo elegido arriba.
    let revision: Int
    let onBack: () -> Void
    let onAsk: () -> Void
    let onPropose: () -> Void

    var body: some View {
        let give = TradeRow.rows(audience, give: true), get = TradeRow.rows(audience, give: false)
        ZStack(alignment: .topLeading) {
            TradeList(title: "You give", rows: give, picks: draft.give,
                      onToggle: { draft.toggle($0, give: true) }, onAmount: { draft.setAmount($1, $0, give: true) })
                .id("give\(revision)")
                .offset(x: 32, y: 300)
            TradeList(title: "You get", rows: get, picks: draft.get,
                      onToggle: { draft.toggle($0, give: false) }, onAmount: { draft.setAmount($1, $0, give: false) })
                .id("get\(revision)")
                .offset(x: 968, y: 300)
            deal(give, get)
                .frame(width: 440)
                .frame(height: 280, alignment: .top)
                .offset(x: 500, y: 540)
            HStack(spacing: 8) {
                MooButton("Back", size: .large, key: .escape, action: onBack)
                Spacer()
                Button(draft.get.isEmpty && !draft.give.isEmpty ? "What would they give?" : "What would they want?", action: onAsk)
                    .buttonStyle(.moo(.secondary, .large)).disabled(draft.isEmpty || busy)
                // DEMAND y OFFER son los nombres del original para un trato de un solo lado
                Button(draft.isEmpty || (!draft.give.isEmpty && !draft.get.isEmpty) || symmetric ? "Propose" : draft.give.isEmpty ? "Demand" : "Offer", action: onPropose)
                    .buttonStyle(.moo(.primary, .large)).disabled(draft.isEmpty || busy)
            }
            .frame(width: 1376)
            .offset(x: 32, y: 832)
        }
    }

    private var symmetricKeys: Set<String> { Set(audience.demandOptions.filter(\.isSymmetric).map(\.typeKey)) }
    private var symmetric: Bool { draft.get.contains { symmetricKeys.contains($0.typeKey) } }

    private func deal(_ give: [TradeRow], _ get: [TradeRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                MooCaps("The deal")
                Spacer()
                if !draft.isEmpty { MooButton("Clear", .plain, size: .small) { draft = TradeDraft() } }
            }
            .frame(height: 24)
            .padding(.bottom, 8)
            if !draft.isEmpty {
                let lines = TradeSpeech.deal(draft, give: give, get: get, symmetric: symmetricKeys)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(lines, id: \.self) { Text($0).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
                }
                .font(Moo.title(16)).foregroundStyle(Moo.text)
                HStack(spacing: 10) {
                    Circle().fill(verdict?.color ?? Moo.textOff).frame(width: 9, height: 9)
                    Text(verdict?.text ?? "Asking them…").font(Moo.body(13, weight: .bold)).foregroundStyle(verdict?.color ?? Moo.textDim)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 38)
                .background(verdict?.color.opacity(0.14) ?? Moo.well, in: MooStyle.tile)
                .padding(.top, 14)
            }
            if countering {
                Text("Proposing this withdraws their offer.").font(Moo.body(13)).foregroundStyle(Moo.textSoft).padding(.top, 10)
            }
        }
        .padding(16)
        .mooPanel(floating: true)
    }
}

// MARK: - Un lado de la mesa

private struct TradeList: View {
    let title: String
    let rows: [TradeRow]
    let picks: [TradePick]
    let onToggle: (TradeRow) -> Void
    let onAmount: (TradeRow, Int) -> Void
    @State private var search = ""
    /// Lo que ya venía elegido al abrir la mesa va arriba; después el orden no cambia bajo el mouse.
    @State private var pinned: Set<String>?
    @State private var openColonies = false

    var body: some View {
        let first = pinned ?? []
        let shown = (search.isEmpty ? rows : rows.filter { $0.title.localizedCaseInsensitiveContains(search) || $0.caption.localizedCaseInsensitiveContains(search) })
        let list = shown.filter { first.contains($0.id) } + shown.filter { !first.contains($0.id) }
        // Un imperio grande trae decenas de colonias: una sola fila que se abre. Las elegidas quedan a la vista.
        let colonies = search.isEmpty ? list.filter { $0.typeKey == "give_colony" && !$0.off && !first.contains($0.id) } : []
        let grouped = colonies.count > 3
        VStack(spacing: 0) {
            HStack {
                MooLabel(title)
                Spacer()
                MooSearchField(text: $search, width: 170)
            }
            .padding(.horizontal, 12)
            .frame(height: 50)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(list) { row in
                        let pick = picks.first { row.matches($0) }
                        if grouped, row.id == colonies[0].id { header(colonies.count) }
                        if !grouped || openColonies || pick != nil || row.typeKey != "give_colony" || first.contains(row.id) {
                            TradeRowView(row: row, pick: pick, onToggle: { onToggle(row) }, onAmount: { onAmount(row, $0) })
                        }
                    }
                    if shown.isEmpty { Text("Nothing found").font(Moo.body(13)).foregroundStyle(Moo.textDim).padding(20) }
                }
            }
        }
        .frame(width: 440, height: 480, alignment: .top)
        .mooPanel()
        .onAppear { pinned = Set(rows.filter { r in picks.contains { r.matches($0) } }.map(\.id)) }
    }

    private func header(_ count: Int) -> some View {
        Button { openColonies.toggle() } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("COLONIES").font(Moo.title(13)).foregroundStyle(Moo.text)
                    Text("\(Moo.num(count)) to choose from").font(Moo.body(11)).foregroundStyle(Moo.textSoft)
                }
                Spacer()
                MooChevron(up: openColonies)
            }
            .padding(.horizontal, 12)
            .frame(height: 47)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mooRow(height: 48)
    }
}

private struct TradeRowView: View {
    let row: TradeRow
    let pick: TradePick?
    let onToggle: () -> Void
    let onAmount: (Int) -> Void

    var body: some View {
        let amount = row.max > 0 ? pick?.param : nil
        VStack(spacing: 0) {
            Button(action: onToggle) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title).font(Moo.title(13)).foregroundStyle(row.off ? Moo.textOff : Moo.text).lineLimit(1)
                    if !row.caption.isEmpty { Text(row.caption(amount)).font(Moo.body(11)).foregroundStyle(row.off ? Moo.textOff : Moo.textSoft).lineLimit(1) }
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 47)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(row.off)
            .help(row.help)
            if let amount {
                TradeAmount(value: amount, max: row.max, unit: row.typeKey == "credits_payment" ? "BC" : row.typeKey == "long_term_payment" ? "BC per turn" : "", onChange: onAmount)
                    .padding(.horizontal, 12)
                    .frame(height: 38, alignment: .top)
            }
        }
        .mooRow(selected: pick != nil, height: amount == nil ? 48 : 86, hoverable: !row.off)
    }
}

/// Cantidad de un ítem: barra para arrastrar y campo para escribir el número exacto.
private struct TradeAmount: View {
    let value: Int
    let max: Int
    let unit: String
    let onChange: (Int) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            GeometryReader { geo in
                let w = geo.size.width - 12
                let x = max > 1 ? w * CGFloat(value - 1) / CGFloat(max - 1) : w
                ZStack(alignment: .leading) {
                    MooStyle.bar.fill(Moo.track).frame(height: 4)
                    MooStyle.bar.fill(Moo.accent).frame(width: x + 6, height: 4)
                    MooStyle.Box(radius: MooStyle.control).fill(.white).frame(width: 12, height: MooStyle.on ? 12 : 16).offset(x: x)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    focused = false
                    onChange(1 + Int((Double(min(w, Swift.max(0, g.location.x - 6)) / w) * Double(max - 1)).rounded()))
                })
            }
            .frame(height: 28)
            TextField("", text: $text)
                .textFieldStyle(.plain).font(Moo.body(13)).monospacedDigit().foregroundStyle(Moo.text).multilineTextAlignment(.trailing)
                .focused($focused)
                .padding(.horizontal, 8)
                .frame(width: 76, height: 28)
                .mooField(focused: focused)
                .onChange(of: text) { _, t in if focused, let n = Int(t.filter(\.isNumber)) { onChange(n) } }
                .onSubmit { focused = false }
                .onExitCommand { focused = false }
            if !unit.isEmpty { Text(unit).font(Moo.body(11)).foregroundStyle(Moo.textSoft).fixedSize() }
            MooButton("Max", .plain, size: .small) { focused = false; onChange(max) }
        }
        .onChange(of: value, initial: true) { _, v in if !focused { text = String(v) } }
        .onChange(of: focused) { _, on in if !on { text = String(value) } }
    }
}
