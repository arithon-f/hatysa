import SwiftUI

// MARK: - Un rival se acerca a ganar (GameSession.AmenazaVictoria.cs): fila en las alertas, franja sobre el mapa y ventana

/// kind: economic, scientific, diplomatic, excellence o antaran. urgent: gana en pocos turnos; isNew: cruzó un escalón en el último turno.
struct VictoryThreatDto: Codable, Identifiable, Hashable {
    let id: String
    let kind: String
    let civId: Int
    let name: String
    let colorHex: String
    let raceAssetFolder: String
    let logoPath: String
    let urgent: Bool
    let isNew: Bool
    let popup: Bool
    let turns: Int?
    let title: String
    let value: String
    let detail: String
    let counter: String
    let starId: Int?
    let starName: String?

    /// Clave con que el jugador oculta sus filas.
    var hideKey: String { "victory:\(kind):\(civId)" }
    var victoryName: String {
        ["economic": "Economic", "scientific": "Technological", "diplomatic": "Diplomatic", "excellence": "Score", "antaran": "Antaran"][kind, default: ""] + " victory"
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, civId, name, colorHex, raceAssetFolder, logoPath, urgent, popup, turns, title, value, detail, counter, starId, starName
        case isNew = "new"
    }
}

extension GameStore {
    /// Se llama al terminar el turno, con la instantánea nueva ya puesta.
    func queueVictoryThreats() {
        let threats = snapshot?.news?.victory ?? []
        if threats.contains(where: \.isNew) { AudioManager.shared.play("NOTIFICATION_PATH_TO_VICTORY_FAIL") }
        for t in threats where t.popup { enqueueEvent(.victoryThreat(t)) }
    }

    /// Las que van sobre el mapa: la cuenta regresiva todos los turnos; el resto, solo el turno en que ocurre.
    var victoryBanners: [VictoryThreatDto] {
        let news = NewsState.shared, game = snapshot?.gameId ?? ""
        return Array((snapshot?.news?.victory ?? []).filter {
            ($0.urgent || $0.isNew) && !news.closedVictory.contains($0.id) && ($0.urgent || !news.isHidden($0.hideKey, game: game))
        }.prefix(3))
    }
}

struct VictoryThreatBanners: View {
    @ObservedObject var store: GameStore
    @ObservedObject private var news = NewsState.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let row: CGFloat = 44, gap: CGFloat = 6
    /// Lo que ocupan, para que los mensajes breves (MooToast) bajen.
    @MainActor static func height(_ store: GameStore) -> CGFloat { CGFloat(store.victoryBanners.count) * (row + gap) }

    var body: some View {
        let list = store.victoryBanners
        VStack(spacing: Self.gap) {
            ForEach(list) { t in
                VictoryThreatBanner(threat: t, open: { store.openByHand(.victoryThreat(t)) }, close: { news.closedVictory.insert(t.id) })
                    .frame(height: Self.row)
                    .mooTransition(MooAnim.noticeTransition())
            }
        }
        .padding(.top, Moo.topBarHeight + 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(MooAnim.popup(reduceMotion), value: list.map(\.id))
    }
}

private struct VictoryThreatBanner: View {
    let threat: VictoryThreatDto
    let open: () -> Void
    let close: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: 10) {
                    PostTurnRaceHexBadge(logoPath: threat.logoPath, raceName: threat.name, color: Color(hex: threat.colorHex), size: 26)
                    Text(threat.title.uppercased()).font(Moo.title(threat.urgent ? 16 : 13)).foregroundStyle(Moo.text)
                    if !threat.urgent { Text(threat.value).font(Moo.body(13)).foregroundStyle(Moo.warning) }
                }
                .padding(.leading, 12).padding(.trailing, 8)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mooTip("How to stop them")
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Moo.textSoft)
                    .frame(width: 36).frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mooTip("Hide for this turn")
        }
        .fixedSize(horizontal: true, vertical: false)
        .background(threat.urgent ? (hovered ? Moo.dangerHover : Moo.dangerFill) : (hovered ? Moo.raised : Moo.panel))
        .mooClip(MooStyle.tile(99))
        .overlay { MooStyle.tile(99).strokeBorder(threat.urgent ? Moo.danger : Moo.warning, lineWidth: 1).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
        .onHover { hovered = $0 }
    }
}

extension GameStore {
    /// Path to Victory en la condición amenazada.
    func openVictory(_ kind: String, exchange: Bool = false) {
        victoryStart = (kind == "antaran" ? "antarans" : kind, exchange)
        open(.pathToVictory)
    }
}

struct VictoryThreatPanel: View {
    let store: GameStore
    let threat: VictoryThreatDto

    var body: some View {
        MooPopup(title: threat.title, width: 560, headerFill: threat.urgent ? Moo.dangerFill : Moo.raised, onCancel: close) {
            HStack(alignment: .top, spacing: 20) {
                GameAssetImage(AssetCatalog.shared.racePortrait(folder: threat.raceAssetFolder), fallback: "person.fill", color: Moo.textDim)
                    .frame(width: 120, height: 200).frame(height: 160, alignment: .top).clipped()
                VStack(alignment: .leading, spacing: 14) {
                    Text(threat.detail).font(Moo.body(16)).foregroundStyle(Moo.text)
                    VStack(alignment: .leading, spacing: 4) {
                        MooLabel("How to stop them")
                        Text(threat.counter)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        } buttons: {
            if let star = threat.starId, let name = threat.starName { MooButton("Show \(name)") { close { store.centerOnStar(star) } } }
            MooButton("Path to Victory", key: "p") { close { store.openVictory(threat.kind) } }
            if threat.kind == "economic" { MooButton("Stock Exchange", .buy, key: "s") { close { store.openVictory(threat.kind, exchange: true) } } }
            ContinueButton(action: close)
        }
    }

    private func close() { close {} }
    private func close(then: @escaping @MainActor () -> Void) {
        guard store.frontAcceptsInput else { return }
        Task { await store.dismissPostTurn(PostTurnItem.victoryThreat(threat).id); then() }
    }
}
