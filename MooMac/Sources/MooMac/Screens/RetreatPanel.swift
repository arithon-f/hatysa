import SwiftUI

// MARK: - Te atacan una flota: retirarse o pelear (maqueta retreat-A). Ni Return ni Esc contestan.

struct RetreatPanel: View {
    let store: GameStore
    let offer: RetreatOfferDto
    @State private var busy = false

    private var battle: MpBattleDto { offer.battle }
    private var chance: CGFloat { CGFloat(max(0, battle.victoryChances)) }
    private var tone: Color { chance < 0.4 ? Moo.danger : chance < 0.6 ? Moo.warning : Moo.positive }

    var body: some View {
        ZStack {
            Moo.scrim.mooStageScrim {}
            VStack(spacing: 0) {
                Text("THE \(battle.attacker.pluralName.uppercased()) ATTACK YOUR FLEET AT \(battle.locationName.uppercased())")
                    .font(Moo.title(20)).foregroundStyle(Moo.text).lineLimit(1)
                    .padding(.horizontal, 18)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .background(Moo.dangerWell)
                HStack(alignment: .top, spacing: 0) {
                    side(battle.defender, trailing: false)
                    odds.frame(width: 170)
                    side(battle.attacker, trailing: true)
                }
                .padding(.horizontal, 20).padding(.top, 18)
                Spacer(minLength: 12)
                HStack(alignment: .top) {
                    choice(.leading, exit) { MooButton("Retreat", size: .large, key: "r") { answer(true) } }
                    Spacer()
                    choice(.trailing, "") { MooButton("Fight", .danger, size: .large, key: "f") { answer(false) } }
                }
                .disabled(busy)
                .padding(20)
            }
            .frame(width: 760, height: 460)
            .mooPanel(floating: true)
            .contentShape(Rectangle())
            .mooCard()
        }
        .mooTransition(MooAnim.popupTransition())
    }

    private var exit: String {
        let to = offer.destination.map { "To \($0.uppercased())" + (offer.turns > 0 ? ", \(Moo.plural(offer.turns, "turn")) away" : "") } ?? "To a nearby system"
        return "\(to). Some ships may be lost in the escape."
    }

    private var odds: some View {
        VStack(spacing: 6) {
            Text("YOUR ODDS").font(Moo.title(11)).foregroundStyle(Moo.textSoft)
            Text(offer.odds.uppercased()).font(Moo.title(26)).foregroundStyle(tone).lineLimit(1).minimumScaleFactor(0.6)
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

    private func choice(_ align: HorizontalAlignment, _ caption: String, @ViewBuilder button: () -> some View) -> some View {
        VStack(alignment: align, spacing: 8) {
            button()
            Text(caption).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
        }
    }

    private func answer(_ retreat: Bool) {
        guard !busy, store.frontAcceptsInput else { return }
        busy = true
        Task {
            await store.answerRetreat(offer, retreat: retreat)
            busy = false
        }
    }
}
