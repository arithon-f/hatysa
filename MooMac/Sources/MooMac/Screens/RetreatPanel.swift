import SwiftUI

// MARK: - Antes de una batalla: retirarse, dejarla a los capitanes o dirigirla
// Cuando te atacan, ni Return ni Esc contestan.

/// Los dos bandos y las probabilidades; abajo, los botones que correspondan.
private struct BattleChoiceCard<Buttons: View>: View {
    let title: String
    let danger: Bool
    let battle: MpBattleDto?
    let odds: String
    var height: CGFloat = 460
    @ViewBuilder var buttons: () -> Buttons

    private var chance: CGFloat { CGFloat(max(0, battle?.victoryChances ?? 0)) }
    private var tone: Color { chance < 0.4 ? Moo.danger : chance < 0.6 ? Moo.warning : Moo.positive }

    var body: some View {
        VStack(spacing: 0) {
            Text(title.uppercased())
                .font(Moo.title(20)).foregroundStyle(Moo.text).lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .background(danger ? Moo.dangerWell : Moo.raised)
            if let battle {
                // El jugador, siempre a la izquierda
                let (mine, theirs) = battle.playerIsAttacker ? (battle.attacker, battle.defender) : (battle.defender, battle.attacker)
                HStack(alignment: .top, spacing: 0) {
                    side(mine, trailing: false)
                    if battle.victoryChances >= 0 { oddsView.frame(width: 170) }
                    side(theirs, trailing: true)
                }
                .padding(.horizontal, 20).padding(.top, 18)
            } else {
                Text("The guardians of the portal are waiting for your fleet.").font(Moo.body(16)).foregroundStyle(Moo.text).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Spacer(minLength: 12)
            buttons().padding(20)
        }
        .frame(width: 760, height: battle == nil ? 280 : height)
        .mooPanel(floating: true)
        .contentShape(Rectangle())
        .mooCard()
    }

    private var oddsView: some View {
        VStack(spacing: 6) {
            Text("YOUR ODDS").font(Moo.title(11)).foregroundStyle(Moo.textSoft)
            Text(odds.uppercased()).font(Moo.title(26)).foregroundStyle(tone).lineLimit(1).minimumScaleFactor(0.6)
            Text("\(Int((chance * 100).rounded()))%").font(Moo.body(16, weight: .bold)).foregroundStyle(Moo.text)
            BattleBar(fraction: chance, color: tone).frame(width: 150, height: 8)
        }
        .padding(.top, 48)
    }

    private func side(_ s: MpBattleSideDto, trailing: Bool) -> some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 8) {
            BattleSideName(side: s, caption: s.composition, trailing: trailing)
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(s.groups) { g in
                        HStack(spacing: 14) {
                            GameAssetImage(AssetCatalog.shared.image(relativePath: g.icon), fallback: "airplane", color: Moo.textSoft).frame(width: 72, height: 38)
                            Text("\(Moo.num(g.ships.count)) × \(g.name.uppercased())").font(Moo.title(13)).foregroundStyle(Moo.text).lineLimit(1).minimumScaleFactor(0.8)
                                .environment(\.layoutDirection, .leftToRight)
                            Spacer(minLength: 0)
                        }
                        .frame(height: 40)
                        .environment(\.layoutDirection, trailing ? .rightToLeft : .leftToRight)
                    }
                }
            }
            .frame(height: 200)
            // Caben cinco clases: lo que queda más abajo se dice
            let hidden = s.groups.dropFirst(5).reduce(0) { $0 + $1.ships.count }
            if hidden > 0 { Text("Scroll for \(Moo.plural(hidden, "more ship"))").font(Moo.body(13)).foregroundStyle(Moo.textSoft) }
        }
        .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
    }
}

/// Botón con su explicación debajo.
private struct BattleChoice<B: View>: View {
    var align: Alignment = .center
    let caption: String
    @ViewBuilder var button: () -> B

    var body: some View {
        VStack(alignment: align.horizontal, spacing: 8) {
            button()
            Text(caption).font(Moo.body(13)).foregroundStyle(Moo.textSoft).lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(align == .leading ? .leading : align == .trailing ? .trailing : .center)
                .frame(maxWidth: 210, alignment: align)
        }
        .frame(maxWidth: .infinity, alignment: align)
    }
}

private let captainsCaption = "Your captains fight the battle and you see the result.", commandCaption = "You give the orders. Your captains can finish it at any time."

/// Te atacan una flota, o una colonia con defensas.
struct RetreatPanel: View {
    let store: GameStore
    let offer: RetreatOfferDto
    @State private var busy = false
    /// Hasta que el motor contesta se supone que sí: es lo habitual.
    @State private var command: Bool

    init(store: GameStore, offer: RetreatOfferDto) {
        self.store = store; self.offer = offer
        _command = State(initialValue: store.tacticalOffered)
    }

    private var canRetreat: Bool { offer.canRetreat != false }

    var body: some View {
        let b = offer.battle
        ZStack {
            Moo.scrim.mooStageScrim {}
            BattleChoiceCard(title: "The \(b.attacker.pluralName) attack your \(offer.defenses == true ? "defenses at" : "fleet at") \(b.locationName)", danger: true, battle: b, odds: offer.odds) {
                HStack(alignment: .top, spacing: 0) {
                    if canRetreat { BattleChoice(align: .leading, caption: exit) { MooButton("Retreat", size: .large, key: "r") { answer(true) } } }
                    if command {
                        BattleChoice(align: canRetreat ? .center : .leading, caption: captainsCaption) { MooButton("Auto-resolve", size: .large, key: "a") { answer(false) } }
                        BattleChoice(align: .trailing, caption: commandCaption) { MooButton("Take command", .primary, size: .large, key: "c") { lead() } }
                    } else { BattleChoice(align: .trailing, caption: "") { MooButton("Fight", .danger, size: .large, key: "f") { answer(false) } } }
                }
                .disabled(busy)
            }
        }
        .mooTransition(MooAnim.popupTransition())
        .task { if command { command = await store.canCommand(["retreatId": offer.id]) != nil } }
    }

    private var exit: String {
        let to = offer.destination.map { "To \($0)" + (offer.turns > 0 ? ", \(Moo.plural(offer.turns, "turn")) away" : "") } ?? "To a nearby system"
        return "\(to). Some ships may be lost in the escape."
    }

    private func answer(_ retreat: Bool) {
        guard !busy, store.frontAcceptsInput else { return }
        busy = true
        Task {
            await store.answerRetreat(offer, retreat: retreat)
            busy = false
        }
    }

    private func lead() {
        guard !busy, store.frontAcceptsInput else { return }
        busy = true
        Task {
            await store.startTactical(["retreatId": offer.id], source: .retreat(offer))
            busy = false
        }
    }
}

/// Atacas tú: la batalla espera a que elijas.
struct TacticalChoicePanel: View {
    let store: GameStore
    let choice: TacticalChoice

    var body: some View {
        let cancel = { store.tacticalChoice = nil }
        ZStack {
            Moo.scrim.mooStageScrim(onTap: cancel)
            BattleChoiceCard(title: title, danger: false, battle: choice.battle, odds: choice.odds ?? "") {
                HStack(alignment: .top, spacing: 0) {
                    if !choice.antares { BattleChoice(align: .leading, caption: "Your fleet stays where it is.") { MooButton("Call off", size: .large, key: .escape, action: cancel) } }
                    BattleChoice(align: choice.antares ? .leading : .center, caption: captainsCaption) { MooButton("Auto-resolve", size: .large, key: "a") { answer(false) } }
                    BattleChoice(align: .trailing, caption: commandCaption) { MooButton("Take command", .primary, size: .large, key: "c") { answer(true) } }
                }
            }
        }
        .mooTransition(MooAnim.popupTransition())
    }

    private var title: String {
        guard let b = choice.battle else { return "You attack Antares" }
        return choice.params["kind"] as? String == "defenses" ? "You attack the defenses of \(b.locationName)" : "You attack the \(b.defender.pluralName) at \(b.locationName)"
    }

    private func answer(_ command: Bool) { Task { await store.answerTactical(choice, command: command) } }
}
