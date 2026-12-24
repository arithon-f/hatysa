import AppKit
import SwiftUI

// MARK: - Salón de la Fama (HallOfFame.ucp, el mismo archivo del juego original)

struct HallOfFameView: View {
    @ObservedObject var store: GameStore
    /// La partida que acaba de terminar: su puntaje sale destacado o, si no entró, al pie.
    var game: EndGameDto?
    @State private var entries: [HallOfFameEntryDto]?
    @State private var error: String?

    var body: some View {
        let list = entries ?? []
        let mine = game.flatMap { g in g.isDefeat ? nil : list.first { !$0.isClassicDefault && $0.score == g.score && $0.emperorName == g.emperorName } }
        let victories = list.contains { !($0.victoryType ?? "").isEmpty }, turns = list.contains { $0.turns != nil }
        MenuPage(title: "Hall of Fame") {
            VStack(spacing: 0) {
                if let error {
                    MooEmptyState(title: "The Hall of Fame could not be loaded", text: error, button: "Try again") { Task { await load() } }
                } else if entries == nil {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if list.isEmpty {
                    MooEmptyState(title: "No finished games yet", text: "Win a game to see its score here.")
                } else {
                    HStack(spacing: 16) {
                        MooCaps("Rank").frame(width: 56, alignment: .trailing)
                        MooCaps("Leader").frame(maxWidth: .infinity, alignment: .leading)
                        MooCaps("Race").frame(width: 240, alignment: .leading)
                        if victories { MooCaps("Victory").frame(width: 150, alignment: .leading) }
                        if turns { MooCaps("Turns").frame(width: 80, alignment: .trailing) }
                        MooCaps("Difficulty").frame(width: 150, alignment: .leading)
                        MooCaps("Score").frame(width: 120, alignment: .trailing)
                    }
                    .padding(.horizontal, 16).frame(height: 28).background(Moo.raised)
                    ScrollView {
                        LazyVStack(spacing: 0) { ForEach(list) { row($0, victories: victories, turns: turns, current: $0.id == mine?.id) } }
                    }
                }
                if let game, entries != nil, mine == nil {
                    HStack(spacing: 16) {
                        Text(game.isDefeat || !game.localWon ? "Only victories enter the Hall of Fame." : "This game did not reach the top ten.")
                        Spacer(minLength: 0)
                        if !game.isDefeat {   // un imperio caído termina en cero
                            Text("Your score")
                            Text(Moo.num(game.score)).font(Moo.body(16, weight: .bold)).foregroundStyle(Moo.text).monospacedDigit()
                        }
                    }
                    .font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                    .padding(.horizontal, 16).frame(height: 48).mooHeaderBand()
                }
            }
            .frame(width: 1384, height: 720)
            .mooPanel()
            .offset(x: 28, y: 96)
        } leading: {
            MooButton("Back", size: .large, key: .escape) { store.menuRoute = .main }
        } trailing: { }
        .task { await load() }
    }

    private func row(_ e: HallOfFameEntryDto, victories: Bool, turns: Bool, current: Bool) -> some View {
        HStack(spacing: 16) {
            Text("\(e.rank)").font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text).frame(width: 56, alignment: .trailing)
            HStack(spacing: 10) {
                Text(e.emperorName).font(Moo.body(16, weight: .medium)).foregroundStyle(Moo.text).lineLimit(1)
                if current { MooBadge(text: "This game", fill: Moo.accent, color: Moo.space) }
                else if !e.isClassicDefault { MooBadge(text: "Yours", fill: Moo.primary, color: .white) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                GameAssetImage(AssetCatalog.shared.raceLogo(folder: e.raceAssetFolder), fallback: "shield.fill").frame(width: 28, height: 28)
                Text(e.raceName).font(Moo.body(13, weight: .medium)).raceText(Moo.race(e.colorHex)).lineLimit(1)
            }
            .frame(width: 240, alignment: .leading)
            if victories { Text(e.victoryType ?? "–").font(Moo.body(13)).foregroundStyle(e.victoryType == nil ? Moo.textDim : Moo.textSoft).lineLimit(1).frame(width: 150, alignment: .leading) }
            if turns { Text(e.turns.map { "\($0)" } ?? "–").font(Moo.body(13)).foregroundStyle(e.turns == nil ? Moo.textDim : Moo.textSoft).monospacedDigit().frame(width: 80, alignment: .trailing) }
            Text(e.difficultyName).font(Moo.body(13)).foregroundStyle(Moo.textSoft).lineLimit(1).frame(width: 150, alignment: .leading)
            Text(Moo.num(e.score)).font(Moo.body(16, weight: .bold)).foregroundStyle(Moo.text).monospacedDigit().frame(width: 120, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .mooRow(selected: current, height: 48, hoverable: false)
    }

    private func load() async {
        error = nil
        do { entries = try await store.loadHallOfFame().entries } catch { self.error = error.localizedDescription }
    }
}
