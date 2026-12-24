import SwiftUI

/// Path to Victory: a la izquierda las condiciones de esta partida con tu avance y el del mejor rival; a la derecha, la elegida
/// con lo que pide, las posiciones y de dónde sale tu puntaje. La otra pestaña es la historia de la partida.
struct PathToVictoryScreen: View {
    @ObservedObject var store: GameStore

    @State private var data: VictoryProgressDto?
    @State private var stock: StockExchangeDto?
    @State private var selectedKey = "excellence"
    @State private var showHistory = false
    @State private var showStockExchange = false

    private var selected: VictoryCategoryDto? { data?.categories.first { $0.key == selectedKey } }

    var body: some View {
        ZStack(alignment: .topLeading) {
            MooScreenBackdrop()
            if let vp = data { content(vp) }
            if showStockExchange {
                StockExchangePopup(store: store) { showStockExchange = false; Task { await load() } }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: "\(store.snapshot?.turn ?? 0)-\(store.revealAll)") { await load() }
        .mooWhileShown(showStockExchange) { store.modalPopupOpen = $0 }
        // Un clic en la barra superior atenuada pide cerrar el popup
        .onChange(of: store.modalPopupOpen) { _, open in if !open { showStockExchange = false } }
        .onAppear {
            guard let start = store.victoryStart else { return }
            (selectedKey, showStockExchange, store.victoryStart) = (start.key, start.exchange, nil)
        }
        .mooOnLeave { store.modalPopupOpen = false }
    }

    private func content(_ vp: VictoryProgressDto) -> some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 32) {
                MooHeader(text: "Path to victory")
                if !vp.timeline.isEmpty { MooTabs(items: [(false, "Victories"), (true, "History")], selection: $showHistory) }
            }
            .frame(height: 32).offset(x: 24, y: 58)
            Text(calendar(vp)).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                .frame(width: 1392, height: 32, alignment: .trailing).offset(x: 24, y: 58)
            if showHistory {
                VictoryHistory(series: vp.timeline).frame(width: 1392, height: 712).mooPanel().mooEnter(0).offset(x: 24, y: 104)
            } else {
                paths(vp).frame(width: 640, height: 712, alignment: .top).mooPanel().mooEnter(0).offset(x: 24, y: 104)
                Group { if let c = selected { detail(c, vp) } }.mooSwap(on: selected?.key).frame(width: 736, height: 712, alignment: .top).mooPanel().mooEnter(1).offset(x: 680, y: 104)
            }
            MooDoneButton(escape: !showStockExchange && store.postTurnQueue.isEmpty) { store.closeScreen() }
                .frame(width: 1392, height: 40, alignment: .trailing).offset(x: 24, y: 832)
        }
        .frame(width: Moo.design.width, height: Moo.design.height, alignment: .topLeading)
    }

    private func calendar(_ vp: VictoryProgressDto) -> String {
        var parts = ["Turn \(vp.turn)"]
        if vp.categories.first(where: { $0.key == "excellence" })?.enabled == true { parts.append("\(Moo.plural(vp.remainingTurns, "turn")) left") }
        else if vp.isSandboxMode { parts.append("Sandbox, no turn limit") }
        if vp.councilNextVoteTurns >= 0 { parts.append("Council vote \(vp.councilNextVoteTurns == 0 ? "this turn" : "in \(Moo.plural(vp.councilNextVoteTurns, "turn"))")") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Condiciones

    private func paths(_ vp: VictoryProgressDto) -> some View {
        let off = vp.categories.filter { !$0.enabled }
        return VStack(spacing: 0) {
            ForEach(vp.categories.filter(\.enabled)) { path($0, vp) }
            Spacer(minLength: 0)
            if !off.isEmpty {
                HStack(spacing: 14) {
                    Text("Off in this match").font(Moo.body(13)).foregroundStyle(Moo.textDim)
                    ForEach(off) { c in
                        Button { select(c.key) } label: {
                            HStack(spacing: 6) { if off.count < 4 { icon(c.key, 18) }; Text(c.title).font(Moo.title(13)).textCase(.uppercase).lineLimit(1).fixedSize().foregroundStyle(c.key == selectedKey ? Moo.accent : Moo.textSoft) }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).frame(height: 44).mooHeaderBand()
            }
        }
    }

    private func path(_ c: VictoryCategoryDto, _ vp: VictoryProgressDto) -> some View {
        let me = c.rankings.first(where: \.isLocal)
        let rival = c.rankings.first { !$0.isLocal && $0.isAlive }
        return Button { select(c.key) } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 10) {
                    icon(c.key, 24)
                    Text(c.title).font(Moo.title(16)).textCase(.uppercase).foregroundStyle(Moo.text)
                    Text(goal(c, vp)).font(Moo.body(13)).foregroundStyle(c.active ? Moo.textSoft : Moo.warning)
                    Spacer(minLength: 0)
                    if started(c), let me, me.isAlive {
                        Text(ordinal(me.rank)).font(Moo.title(18)).foregroundStyle(me.rank == 1 ? Moo.accent : Moo.text)
                        Text("of \(c.rankings.filter(\.isAlive).count)").font(Moo.body(12)).foregroundStyle(Moo.textDim)
                    }
                }
                .lineLimit(1)
                if let me { measure(me, c, vp) }
                if let rival { measure(rival, c, vp) }
            }
            .padding(.horizontal, 16)
            .mooRow(selected: c.key == selectedKey, height: 108)
        }
        .buttonStyle(.plain)
    }

    private func measure(_ r: VictoryRankingRowDto, _ c: VictoryCategoryDto, _ vp: VictoryProgressDto) -> some View {
        HStack(spacing: 12) {
            Text(r.isLocal ? "You" : r.isKnown ? r.name : "Unknown empire").font(Moo.title(12)).textCase(.uppercase)
                .raceText(r.isKnown ? Moo.race(r.colorHex) : Moo.textDim).lineLimit(1).frame(width: 128, alignment: .leading)
            VictoryBar(value: r.metricValue, goal: target(c, vp), scale: scale(c, vp), color: r.isKnown ? Moo.race(r.colorHex) : Moo.textDim)
            Text(text(r, c)).font(Moo.body(13, weight: r.isLocal ? .bold : .regular)).foregroundStyle(r.isLocal ? Moo.text : Moo.textSoft).frame(width: 74, alignment: .trailing)
        }
    }

    // MARK: - La condición elegida

    private func detail(_ c: VictoryCategoryDto, _ vp: VictoryProgressDto) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    icon(c.key, 28)
                    Text("\(c.title) victory").font(Moo.title(20)).textCase(.uppercase).foregroundStyle(Moo.text)
                    Spacer(minLength: 0)
                    if !c.enabled { MooBadge(text: "Off in this match") }
                    if c.key == "economic", c.enabled, stock?.isActive == true {
                        MooButton("Stock Exchange") { AudioManager.shared.play("BUTTON_SELECTION"); showStockExchange = true }
                    }
                }
                .frame(height: 32)
                Text(c.description).font(Moo.body(13)).foregroundStyle(Moo.textDim).fixedSize(horizontal: false, vertical: true)
                Text(requirement(c, vp)).font(Moo.body(14)).foregroundStyle(Moo.text).fixedSize(horizontal: false, vertical: true)
                facts(c, vp)
            }
            .padding(16)
            HStack(alignment: .top, spacing: 0) {
                standings(c, vp).frame(width: 440)
                Rectangle().fill(Moo.line).frame(width: 1)
                breakdown(c)
            }
            .frame(maxHeight: .infinity)
            .overlay(alignment: .top) { Rectangle().fill(Moo.line).frame(height: 1) }
        }
    }

    /// Lo que te falta, con las cifras del juego.
    @ViewBuilder private func facts(_ c: VictoryCategoryDto, _ vp: VictoryProgressDto) -> some View {
        let me = c.rankings.first(where: \.isLocal)
        HStack(spacing: 32) {
            switch c.key {
            case "excellence":
                if !vp.isSandboxMode { fact(Moo.num(vp.remainingTurns), "turns left") }
                if let next = c.rankings.first(where: { !$0.isLocal && $0.isAlive }), let me {
                    let gap = me.metricValue - next.metricValue
                    fact(Moo.num(abs(gap)), gap >= 0 ? "points ahead" : "points behind", gap >= 0 ? Moo.positive : Moo.warning)
                }
            case "military":
                fact("\(c.rankings.filter { !$0.isLocal && !$0.isAlive }.count) of \(c.rankings.count - 1)", "rivals eliminated")
            case "economic":
                fact(me.map { text($0, c) } ?? "", "of galactic GDP", met((me?.metricValue ?? 0) >= vp.economicShareTargetPct))
                if let s = stock, s.isActive { fact(String(format: "%.1f%%", s.playerSharePercent), "of all shares", met(s.playerSharePercent >= s.winThresholdPercent)) }
                if let left = stock?.victoryTurnsRemaining { fact(Moo.num(left), left == 1 ? "turn to win" : "turns to win", Moo.accent) }
            case "diplomatic" where vp.councilVotesNeeded > 0:
                fact(me.map { text($0, c) } ?? "", "votes of your own")
                fact(Moo.num(vp.councilVotesNeeded), "votes to win")
            default: EmptyView()
            }
        }
    }

    private func met(_ ok: Bool) -> Color { ok ? Moo.positive : Moo.warning }

    private func fact(_ value: String, _ label: String, _ color: Color = Moo.text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(value).font(Moo.title(20)).foregroundStyle(color)
            Text(label).font(Moo.body(13)).foregroundStyle(Moo.textDim)
        }
    }

    private func standings(_ c: VictoryCategoryDto, _ vp: VictoryProgressDto) -> some View {
        let first = c.rankings.first?.metricValue ?? 0
        // La económica pide las dos cosas: en vez de la distancia al primero, las acciones de cada uno
        let shares: [Int: Double]? = c.key == "economic" && stock?.isActive == true ? Dictionary(uniqueKeysWithValues: stock!.holders.map { ($0.civId, $0.sharePercent) }) : nil
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                MooCaps("Standings")
                Spacer(minLength: 0)
                MooCaps(shares == nil ? "Behind first" : "Shares").frame(width: 96, alignment: .trailing)
                MooCaps(c.metricLabel).frame(width: 90, alignment: .trailing)
            }
            .padding(.horizontal, 16).frame(height: 28).background(Moo.raised)
            ForEach(c.rankings) { r in
                VStack(spacing: 6) {
                    HStack(spacing: 10) {
                        Text(r.isAlive ? "\(r.rank)" : "–").font(Moo.body(13)).foregroundStyle(Moo.textDim).frame(width: 14, alignment: .leading)
                        logo(r.logoPath, r.raceAssetFolder, r.colorHex, known: r.isKnown)
                        Text(r.isKnown ? r.name : "Unknown empire").font(Moo.title(14)).textCase(.uppercase).raceText(r.isKnown ? Moo.race(r.colorHex) : Moo.textDim)
                        if r.isLocal { MooBadge(text: "You") }
                        Spacer(minLength: 0)
                        let gap = first - r.metricValue
                        if let shares {
                            let own = shares[r.civId] ?? 0
                            Text(r.isAlive ? String(format: "%.1f%%", own) : "").foregroundStyle(own >= vp.economicShareTargetPct ? Moo.warning : Moo.text).frame(width: 86, alignment: .trailing)
                        } else { Text(!r.isAlive || !started(c) || r.rank == 1 ? "" : c.key == "economic" ? String(format: "%.1f%%", gap) : Moo.num(gap)).foregroundStyle(Moo.textDim).frame(width: 86, alignment: .trailing) }
                        Text(r.isAlive ? text(r, c) : "Eliminated").fontWeight(r.isLocal ? .bold : .regular)
                            .foregroundStyle(r.isAlive ? Moo.text : Moo.danger).frame(width: 80, alignment: .trailing)
                    }
                    VictoryBar(value: r.isAlive ? r.metricValue : 0, goal: target(c, vp), scale: scale(c, vp), color: r.isKnown ? Moo.race(r.colorHex) : Moo.textDim).padding(.leading, 24)
                }
                .font(Moo.body(13)).lineLimit(1)
                .padding(.horizontal, 16)
                .mooRow(selected: r.isLocal, height: 54, hoverable: false)
            }
            Spacer(minLength: 0)
        }
    }

    private func breakdown(_ c: VictoryCategoryDto) -> some View {
        VStack(spacing: 0) {
            MooCaps("Your score").padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).background(Moo.raised)
            ForEach(Array(c.breakdown.enumerated()), id: \.offset) { _, r in
                HStack(spacing: 8) {
                    Text(r.label).foregroundStyle(Moo.textSoft).lineLimit(2)
                    Spacer(minLength: 0)
                    Text(Moo.num(r.value)).fontWeight(.medium).foregroundStyle(r.value < 0 ? Moo.danger : r.value > 0 ? Moo.text : Moo.textDim)
                }
                .font(Moo.body(13)).padding(.horizontal, 16)
                .mooRow(height: 40, hoverable: false)
            }
            HStack {
                MooLabel(c.key == "excellence" ? "Total" : "\(c.title) score")
                Spacer(minLength: 0)
                Text(Moo.num(c.playerScore)).font(Moo.title(20)).foregroundStyle(Moo.accent)
            }
            .padding(.horizontal, 16).frame(height: 48)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Textos y medidas

    private func started(_ c: VictoryCategoryDto) -> Bool { c.rankings.contains { $0.metricValue > 0 } }

    /// El puntaje viene como entero sin separar; los porcentajes y «100/400» ya vienen escritos.
    private func text(_ r: VictoryRankingRowDto, _ c: VictoryCategoryDto) -> String {
        c.key == "economic" || c.key == "antarans" ? r.metricText : Moo.num(r.metricValue)
    }

    /// Meta fija de la condición, en la medida de sus barras. Sin meta, la barra se compara con el primero.
    private func target(_ c: VictoryCategoryDto, _ vp: VictoryProgressDto) -> Double? {
        switch c.key {
        case "economic": vp.economicShareTargetPct
        case "diplomatic": vp.councilVotesNeeded > 0 ? Double(vp.councilVotesNeeded) : nil
        case "antarans": Double((vp.antaranRelicsRequired + 1) * 100)
        default: nil
        }
    }

    private func scale(_ c: VictoryCategoryDto, _ vp: VictoryProgressDto) -> Double {
        max(c.rankings.map(\.metricValue).max() ?? 0, target(c, vp) ?? 0, 1)
    }

    private func goal(_ c: VictoryCategoryDto, _ vp: VictoryProgressDto) -> String {
        switch c.key {
        case "excellence": "Best score on turn \(vp.excellenceTurnLimit)"
        case "military": "Eliminate every rival, \(c.rankings.filter { !$0.isLocal && !$0.isAlive }.count) of \(c.rankings.count - 1) done"
        case "scientific": "Build the three victory structures"
        case "economic": String(format: "%.0f%% of galactic GDP and %.0f%% of all shares", vp.economicShareTargetPct, vp.economicShareTargetPct)
        case "diplomatic": c.active ? "Two-thirds of the Council votes" : "The Council has not convened yet"
        case "antarans": "Defeat the Antaran fleet at Antares"
        default: ""
        }
    }

    private func requirement(_ c: VictoryCategoryDto, _ vp: VictoryProgressDto) -> String {
        switch c.key {
        case "excellence": "Have the highest score when turn \(vp.excellenceTurnLimit) ends."
        case "military": "Be the last major race alive. Conquer or destroy every colony of your rivals."
        case "scientific": "Research the final technologies and build the three victory structures."
        case "economic": String(format: "Hold %.0f%% of galactic GDP and %.0f%% of the Stock Exchange shares for %d turns in a row.", vp.economicShareTargetPct, vp.economicShareTargetPct, vp.economicHoldTurns)
        case "diplomatic": c.active ? "Win a Galactic Council election with two-thirds of the votes. Other races can vote for you." : "Win a Galactic Council election with two-thirds of the votes. The Council convenes some time after all races have met."
        case "antarans": "Build an Antaran Portal Generator, send a war fleet to the portal star and win the battle at Antares."
        default: c.description
        }
    }

    private func ordinal(_ n: Int) -> String {
        switch n { case 1: "1st"; case 2: "2nd"; case 3: "3rd"; default: "\(n)th" }
    }

    private func icon(_ key: String, _ size: CGFloat) -> some View {
        let id: Int? = ["excellence": 143, "military": 145, "scientific": 149, "economic": 151, "diplomatic": 147][key]
        // El arte ocupa la mitad derecha del cuadro original: se dibuja al doble y se corre para que llene el espacio
        return GameAssetImage(id.flatMap { AssetCatalog.shared.swf("PathToVictory", $0) }, fallback: "sparkles", color: Moo.attack)
            .frame(width: id == nil ? size : size * 2, height: id == nil ? size : size * 2)
            .offset(x: id == nil ? 0 : -size * 0.2).frame(width: size, height: size)
    }

    private func select(_ key: String) {
        guard selectedKey != key else { return }
        AudioManager.shared.play("BUTTON_VICTORY")
        selectedKey = key
    }

    private func load() async {
        let session = store.sessionGeneration
        do {
            async let exchange = try? store.fetchStockExchange()
            let res = try await store.fetchVictoryProgress()
            let s = await exchange
            guard session == store.sessionGeneration, !Task.isCancelled else { return }
            stock = s
            data = res
            if selected == nil || (selected?.enabled == false && selectedKey == "excellence") { selectedKey = res.categories.first(where: \.enabled)?.key ?? "excellence" }
        } catch { if session == store.sessionGeneration, !Task.isCancelled { store.errorMessage = error.localizedDescription } }
    }
}

/// Emblema de una raza; un signo de pregunta si todavía no la conoces.
@MainActor private func logo(_ path: String, _ folder: String, _ hex: String, known: Bool) -> some View {
    GameAssetImage(known ? AssetCatalog.shared.image(relativePath: path) ?? AssetCatalog.shared.raceLogo(folder: folder) : nil,
                   fallback: "questionmark.circle", color: known ? Moo.race(hex) : Moo.textDim).frame(width: 20, height: 20)
}

/// Barra de avance con la meta marcada.
private struct VictoryBar: View {
    let value: Double, goal: Double?, scale: Double, color: Color
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                MooStyle.bar.fill(Moo.track)
                MooStyle.bar.fill(color).frame(width: value > 0 ? max(3, geo.size.width * min(1, value / scale)) : 0)
            }
            .frame(height: 6)
            .overlay(alignment: .leading) {
                if let goal { Rectangle().fill(Moo.text).frame(width: 2, height: 12).offset(x: min(geo.size.width - 2, geo.size.width * goal / scale)) }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 12)
    }
}

/// Historia de la partida: una curva por imperio y seis medidas.
private struct VictoryHistory: View {
    let series: [VictoryTimelineSeriesDto]
    @State private var metric = "score"
    @State private var hidden: Set<Int> = []

    private static let metrics: [(id: String, label: String)] = [("score", "Score"), ("gdp", "GDP"), ("population", "Population"), ("colonies", "Colonies"), ("army", "Military"), ("wars", "Wars")]

    private func value(_ p: VictoryTimelinePointDto) -> Double {
        switch metric {
        case "gdp": Double(p.gdp)
        case "population": Double(p.population)
        case "colonies": Double(p.colonies)
        case "army": Double(p.army)
        case "wars": Double(p.warfronts)
        default: Double(p.score)
        }
    }

    private func color(_ s: VictoryTimelineSeriesDto) -> Color { s.isKnown ? Moo.race(s.colorHex) : Moo.textDim }

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
                MooSegments(items: Self.metrics.map { .init(id: $0.id, label: $0.label) }, selection: $metric)
                chart
            }
            VStack(spacing: 0) {
                HStack { MooCaps("Empires"); Spacer(minLength: 0); MooCaps("Last turn") }.padding(.horizontal, 12).frame(height: 28).background(Moo.raised)
                ForEach(series) { s in
                    HStack(spacing: 10) {
                        MooCheckbox(isOn: !hidden.contains(s.civId)) { if hidden.remove(s.civId) == nil { hidden.insert(s.civId) } }
                        Rectangle().fill(color(s)).frame(width: 14, height: 3)
                        logo(s.logoPath, s.raceAssetFolder, s.colorHex, known: s.isKnown)
                        Text(s.isKnown ? s.name : "Unknown empire").font(Moo.title(13)).textCase(.uppercase).foregroundStyle(color(s))
                        if s.isLocal { MooBadge(text: "You") }
                        Spacer(minLength: 0)
                        Text(s.isAlive ? s.points.last.map { Moo.num(value($0)) } ?? "" : "Eliminated").font(Moo.body(13)).foregroundStyle(s.isAlive ? Moo.text : Moo.danger)
                    }
                    .lineLimit(1).padding(.horizontal, 12)
                    .mooRow(height: 40, hoverable: false)
                }
            }
            .frame(width: 320)
        }
        .padding(16)
    }

    private var chart: some View {
        let shown = series.filter { !hidden.contains($0.civId) }.sorted { !$0.isLocal && $1.isLocal }   // la tuya, encima
        let last = max(1, series.flatMap(\.points).map(\.turn).max() ?? 1)
        let top = Self.ceiling(shown.flatMap(\.points).map(value).max() ?? 0)
        return Canvas { ctx, size in
            let plot = CGRect(x: 64, y: 12, width: size.width - 80, height: size.height - 44)
            func label(_ s: String, _ at: CGPoint, _ anchor: UnitPoint) { ctx.draw(Text(s).font(Moo.body(12)).foregroundColor(Moo.textDim), at: at, anchor: anchor) }
            for i in 0...4 {
                let y = plot.maxY - plot.height * CGFloat(i) / 4
                ctx.stroke(Path { $0.move(to: CGPoint(x: plot.minX, y: y)); $0.addLine(to: CGPoint(x: plot.maxX, y: y)) }, with: .color(i == 0 ? Moo.lineControl : Moo.lineRow), lineWidth: 1)
                label(Moo.num(top * Double(i) / 4, decimals: top < 10 ? 1 : 0), CGPoint(x: plot.minX - 10, y: y), .trailing)
            }
            let step = max(1, Int(Self.ceiling(Double(last) / 8)))
            for t in stride(from: 0, through: last, by: step) {
                label("\(t)", CGPoint(x: plot.minX + plot.width * CGFloat(t) / CGFloat(last), y: plot.maxY + 16), .center)
            }
            for s in shown {
                let line = Path { p in
                    p.addLines(s.points.map { CGPoint(x: plot.minX + plot.width * CGFloat($0.turn) / CGFloat(last), y: plot.maxY - plot.height * CGFloat(max(0, value($0)) / top)) })
                }
                ctx.stroke(line, with: .color(color(s)), style: StrokeStyle(lineWidth: s.isLocal ? 3 : 1.5, lineJoin: .round))
            }
        }
    }

    /// Número redondo igual o mayor, para el eje.
    private static func ceiling(_ v: Double) -> Double {
        guard v > 0 else { return 4 }
        let e = pow(10, floor(log10(v)))
        return ([1, 1.2, 1.6, 2, 2.4, 3, 4, 5, 6, 8, 10].first { $0 * e >= v } ?? 10) * e
    }
}
