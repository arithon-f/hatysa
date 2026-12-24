import SwiftUI

/// Interstellar Stock Exchange: cuánto falta para ganar por economía, comprar y vender acciones, y quién tiene cuántas.
/// Trae su propio velo y su DONE con Esc; quien la abre debe apagar el Esc de su propio DONE mientras está abierta.
struct StockExchangePopup: View {
    @ObservedObject var store: GameStore
    let onClose: () -> Void

    @State private var data: StockExchangeDto?
    @State private var amount = "max"     // "1", "5", "max" o "goal"
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        ZStack {
            Moo.scrim.mooStageScrim(onTap: onClose)
            VStack(spacing: 0) {
                header
                if let d = data, d.isActive {
                    HStack(alignment: .top, spacing: 0) {
                        trade(d).frame(width: 430)
                        Rectangle().fill(Moo.line).frame(width: 1)
                        holders(d)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else if let d = data {
                    MooEmptyState(title: d.economicVictoryEnabled ? "The exchange is not open yet" : "The exchange stays closed",
                                  text: d.economicVictoryEnabled ? "Opens once a major empire joins the exchange."
                                      : "Economic victory is disabled.").frame(height: 260)
                } else if let error {
                    MooEmptyState(title: "The exchange could not be loaded", text: error, button: "Try again") { Task { await load() } }.frame(height: 260)
                } else {
                    Color.clear.frame(height: 260)
                }
                HStack {
                    Spacer()
                    MooButton("Done", key: .escape, action: onClose)
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
            }
            .frame(width: 1100)
            .mooPanel(floating: true)
            .contentShape(Rectangle())
            .onTapGesture {}
            .mooCard()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .mooTransition(MooAnim.popupTransition())
        .task(id: "\(store.snapshot?.turn ?? 0) \(store.revealAll)") { await load() }
    }

    private var header: some View {
        MooHeader(text: "Interstellar stock exchange", size: 18)
            .padding(.leading, 18)
            .frame(maxWidth: .infinity, minHeight: 64, maxHeight: 64, alignment: .leading)
            .background(alignment: .trailing) {
                if let img = AssetCatalog.shared.image(relativePath: "assets/popup_headers/interestella_stock_exchange.png") {
                    Image(nsImage: img).resizable().interpolation(.high).scaledToFill().frame(width: 560, height: 64).clipped()
                        .mask(LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .center))
                }
            }
            .mooHeaderBand()
    }

    // MARK: - Meta, compra y venta

    /// Acciones que faltan para la meta: cada compra crea acciones nuevas, así que también crece el total.
    private func missing(_ d: StockExchangeDto) -> Int {
        let goal = d.winThresholdPercent / 100, own = Double(d.playerShares), total = Double(d.totalShares)
        guard goal < 1, total == 0 || own / total < goal else { return 0 }
        return max(1, Int(((goal * total - own) / (1 - goal)).rounded(.up)))
    }

    private func buying(_ d: StockExchangeDto) -> Int {
        switch amount { case "max": d.maxAffordableBuy; case "goal": missing(d); default: Int(amount) ?? 1 }
    }
    private func selling(_ d: StockExchangeDto) -> Int { amount == "max" || amount == "goal" ? d.playerShares : min(Int(amount) ?? 1, d.playerShares) }

    private func trade(_ d: StockExchangeDto) -> some View {
        let goal = percent(d.winThresholdPercent), need = missing(d), buy = buying(d), sell = selling(d)
        return VStack(alignment: .leading, spacing: 0) {
            MooLabel("Economic victory").padding(.bottom, 12)
            progress("Your shares", d.playerSharePercent, d.winThresholdPercent).padding(.bottom, 16)
            progress("Your economy", d.playerGdpSharePercent, d.winThresholdPercent).padding(.bottom, 16)
            VStack(alignment: .leading, spacing: 4) {
                let (title, text) = advice(d, need: need, goal: goal)
                Text(title).font(Moo.title(16)).foregroundStyle(Moo.text)
                Text(text).font(Moo.body(13)).foregroundStyle(Moo.textSoft).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Moo.raised, in: MooStyle.tile)
            MooLabel("Buy at \(Moo.num(d.buyPrice)) BC each").padding(.top, 22).padding(.bottom, 10)
            MooSegments(items: [
                .init(id: "1", label: "1"), .init(id: "5", label: "5"),
                .init(id: "max", label: "Max \(Moo.num(d.maxAffordableBuy))"),
                .init(id: "goal", label: "To \(goal)", enabled: need > 0 && need <= d.maxAffordableBuy),
            ], selection: $amount, height: 32, padding: 15)
            HStack(spacing: 8) {
                MooButton(buy > 0 ? "Buy \(Moo.num(buy)) for \(Moo.num(buy * d.buyPrice)) BC" : "Buy", .buy, size: .large, expand: true) { order(buy: true, buy) }
                    .disabled(!d.canBuy || busy || buy < 1 || buy > d.maxAffordableBuy)
                MooButton(sell > 0 ? "Sell \(Moo.num(sell))" : "Sell", size: .large) { order(buy: false, sell) }
                    .disabled(!d.canSell || busy || sell < 1)
                    .mooTip("SELL SHARES", sell > 0 ? "\(Moo.num(sell)) at \(Moo.num(d.sellPrice)) BC each: \(Moo.num(sell * d.sellPrice)) BC." : "You have no shares.")
            }
            .padding(.top, 14)
            Text(error ?? d.blockedReason ?? "You have \(Moo.num(d.playerCredits)) BC and \(income). Prices change every turn.")
                .font(Moo.body(12)).foregroundStyle(error == nil ? Moo.textDim : Moo.danger).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
        }
        .padding(.horizontal, 22).padding(.vertical, 20)
    }

    /// Lo mismo que muestra la barra superior: `playerIncome` del servidor es el ingreso bruto.
    private var income: String {
        let v = store.snapshot?.player.topBarNetCredits ?? 0
        return v < 0 ? "lose \(Moo.num(-Double(v))) per turn" : "earn \(Moo.num(Double(v))) per turn"
    }

    private func advice(_ d: StockExchangeDto, need: Int, goal: String) -> (String, String) {
        if let left = d.victoryTurnsRemaining {
            return left <= 1 ? ("You win at the end of this turn", "Keep your shares and your economy above \(goal).")
                : ("You win in \(left) turns", "Keep your shares and your economy above \(goal) until then.")
        }
        let hold = "hold both for \(d.victoryHoldTurns) turns", poor = d.playerGdpSharePercent < d.winThresholdPercent
        if need > 0 {
            return ("\(Moo.plural(need, "more share")) \(need == 1 ? "reaches" : "reach") \(goal)",
                    "About \(Moo.num(need * d.buyPrice)) BC at current prices. " + (poor ? "Your economy also has to reach \(goal), then \(hold)." : "Then \(hold)."))
        }
        return poor ? ("You have enough shares", "Reach \(goal) of galactic GDP, then \(hold).")
            : ("You have reached both", "Now \(hold).")
    }

    private func progress(_ label: String, _ value: Double, _ goal: Double) -> some View {
        let done = value >= goal
        return VStack(spacing: 8) {
            HStack {
                Text(label).foregroundStyle(Moo.text)
                Spacer()
                Text("\(percent(value, 1)) · needs \(percent(goal))").fontWeight(.bold).foregroundStyle(done ? Moo.positive : Moo.text)
            }
            .font(Moo.body(13))
            bar(value, goal, done ? Moo.positive : Moo.credits, height: 8)
        }
    }

    private func bar(_ value: Double, _ goal: Double, _ color: Color, height: CGFloat) -> some View {
        MooProgressBar(value: value / 100, color: color, height: height)
            .overlay {
                GeometryReader { g in Rectangle().fill(Moo.text).frame(width: 2, height: height + 8).position(x: g.size.width * goal / 100, y: height / 2) }
            }
    }

    // MARK: - Accionistas

    private func holders(_ d: StockExchangeDto) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                MooCaps("Empire").padding(.leading, 44)
                Spacer(minLength: 0)
                MooCaps("Economy").frame(width: 80, alignment: .trailing)
                MooCaps("Shares").frame(width: 60, alignment: .trailing)
                MooCaps("Owned").padding(.leading, 20).frame(width: 270, alignment: .leading)
            }
            .frame(height: 28)
            ForEach(d.holders) { h in
                HStack(spacing: 0) {
                    GameAssetImage(h.isKnown ? AssetCatalog.shared.raceLogo(folder: h.raceAssetFolder) : nil, fallback: "questionmark", color: Moo.textDim)
                        .frame(width: 26, height: 26).padding(.leading, 10).frame(width: 44, alignment: .leading)
                    Text(h.isLocal ? "\(h.name) (you)" : h.name).font(Moo.title(14)).textCase(.uppercase).foregroundStyle(h.isKnown ? Moo.text : Moo.textDim)
                    Spacer(minLength: 0)
                    Text(percent(h.gdpSharePercent, 1)).frame(width: 80, alignment: .trailing)
                        .help("\(Moo.num(h.gdp)) BC of \(Moo.num(d.galacticGdp)) BC in the galaxy")
                    Text(Moo.num(h.shares)).frame(width: 60, alignment: .trailing)
                    bar(h.sharePercent, d.winThresholdPercent, Moo.race(h.colorHex), height: 6).frame(width: 180).padding(.leading, 20)
                    Text(percent(h.sharePercent, 1)).frame(width: 60, alignment: .trailing).padding(.trailing, 10)
                }
                .font(Moo.body(13)).foregroundStyle(Moo.text).lineLimit(1)
                .mooRow(selected: h.isLocal, height: 44, hoverable: false)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 20)
    }

    private func percent(_ v: Double, _ decimals: Int = 0) -> String { "\(Moo.num(v, decimals: decimals))%" }

    // MARK: - Servidor

    private func load() async {
        let session = store.sessionGeneration
        do {
            let d = try await store.fetchStockExchange()
            if session == store.sessionGeneration { data = d; error = nil }
        } catch { if session == store.sessionGeneration, !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func order(buy: Bool, _ quantity: Int) {
        guard !busy, quantity > 0 else { return }
        busy = true; error = nil
        let session = store.sessionGeneration
        Task {
            defer { busy = false }
            do {
                let d = buy ? try await store.buyShares(quantity: quantity) : try await store.sellShares(quantity: quantity)
                guard session == store.sessionGeneration else { return }
                AudioManager.shared.play("PRODUCTION_SELECT")
                data = d
            } catch { if session == store.sessionGeneration { self.error = error.localizedDescription } }
        }
    }
}
