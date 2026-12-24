import SwiftUI

// MARK: - Sucesos del turno como ventana sobre el mapa (Options ▸ EVENTS ▸ Panel); la escena completa se abre desde un botón

/// Continue responde a Return y a Esc.
struct ContinueButton: View {
    let action: () -> Void
    var body: some View {
        MooButton("Continue", .primary, key: .return, action: action)
            .background { Button("", action: action).keyboardShortcut(.escape, modifiers: []).opacity(0) }
    }
}

struct ResearchPanel: View {
    let store: GameStore
    let research: MpResearchCompletedDto
    @State private var chosen: String?

    var body: some View {
        MooPopup(title: MooStyle.glass ? research.techName.uppercased() : "\(research.techName.uppercased()) researched", width: 640,
                 icon: MooStyle.glass ? ColonyIcon.image(ColonyIcon.research) : nil, suffix: "researched", onCancel: close) {
            VStack(alignment: .leading, spacing: MooStyle.glass ? 0 : 14) {
                ForEach(research.apps) { app in
                    HStack(alignment: .top, spacing: 14) {
                        GameAssetImage(AssetCatalog.shared.image(relativePath: app.icon), fallback: "atom", color: Moo.research).frame(width: 48, height: 48)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.name.uppercased()).font(Moo.title(13)).foregroundStyle(Moo.text)
                            // Las cifras del juego; si no trae ninguna (modificaciones de armas), la descripción
                            let effects = ResearchTechAppDto.effects(app.positiveRuns)
                            PostTurnRichText(runs: effects.isEmpty ? app.descriptionRuns : effects, fallbackText: app.description, fontSize: 13, weight: .regular, defaultColor: Moo.textSoft)
                        }
                    }
                    .modifier(UnlockRow(app: app, chosen: chosen ?? research.apps.first?.id, choose: { chosen = app.id }))
                }
            }
        } buttons: {
            MooButton("See details", key: "d") { if store.frontAcceptsInput { store.openByHand(.research(research)) } }
            ContinueButton(action: close)
        }
    }

    private func close() {
        guard store.frontAcceptsInput else { return }
        Task { await store.dismissPostTurn(PostTurnItem.research(research).id) }
    }
}

/// En «Glass» cada tecnología obtenida es una fila: la que está bajo el mouse se marca y su descripción sale al lado de la ventana.
private struct UnlockRow: ViewModifier {
    let app: MpResearchAppDto
    let chosen: String?
    let choose: () -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if MooStyle.glass {
            let on = chosen == app.id
            content
                .padding(.horizontal, 10).padding(.vertical, 9)
                .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
                .background { if on { MooStyle.tile.fill(Glass.row) } }
                .overlay(alignment: .leading) { if on { MooRowMark() } }
                .contentShape(Rectangle())
                .onHover { if $0 { choose() } }.onTapGesture(perform: choose)
                .mooSideCard(on && !app.effectless) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(app.name.uppercased()).font(Moo.title(13)).foregroundStyle(Moo.text)
                        Rectangle().fill(Moo.line).frame(height: 1)
                        PostTurnRichText(runs: app.descriptionRuns, fallbackText: app.description, fontSize: 13, weight: .regular, defaultColor: Moo.textSoft)
                    }
                    .padding(16).frame(width: 280, alignment: .leading)
                }
        } else { content }
    }
}

private extension MpResearchAppDto {
    /// Sin cifras del juego la fila ya muestra la descripción: la tarjeta la repetiría.
    var effectless: Bool { ResearchTechAppDto.effects(positiveRuns).isEmpty }
}

struct GnnPanel: View {
    let store: GameStore
    let broadcast: GnnBroadcastDto

    private var ranking: GnnRankingCategoryDto? {
        broadcast.rankings.flatMap { r in r.categories.first { $0.key == r.featuredCategoryKey } ?? r.categories.first }
    }

    var body: some View {
        MooPopup(title: broadcast.isOnlyRankings ? "Galactic rankings" : "Galactic News Network", width: 640, onCancel: close) {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(broadcast.news.filter { $0.category != "ranking" }) { n in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(n.headline).font(Moo.body(16, weight: .medium)).foregroundStyle(Moo.text)
                        Text(n.body).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                if broadcast.isOnlyRankings, let ranking {
                    VStack(alignment: .leading, spacing: 0) {
                        MooLabel(ranking.title).padding(.bottom, 8)
                        ForEach(ranking.entries) { e in
                            HStack(spacing: 12) {
                                Text(Moo.num(e.rank)).font(Moo.title(13)).foregroundStyle(Moo.textDim).frame(width: 22, alignment: .trailing)
                                PostTurnRaceHexBadge(logoPath: e.logoPath, raceName: e.name, color: Color(hex: e.colorHex), size: 24)
                                Text(e.name.uppercased()).font(Moo.title(13)).raceText(Moo.race(e.colorHex))
                                Spacer()
                                Text(Moo.num(e.score)).font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.text).monospacedDigit()
                            }
                            .mooRow(selected: e.isLocal, height: 36, hoverable: false)
                        }
                    }
                }
            }
        } buttons: {
            MooButton("Watch the broadcast", key: "w") { if store.frontAcceptsInput { store.openByHand(.gnn(broadcast)) } }
            ContinueButton(action: close)
        }
    }

    private func close() {
        guard store.frontAcceptsInput else { return }
        Task { await store.dismissPostTurn(PostTurnItem.gnn(broadcast).id) }
    }
}

/// Declaración de guerra o mensaje de los antaranos.
struct WarDeclaredPanel: View {
    let store: GameStore
    let diplo: AiDiplomacyDto

    private var antaran: Bool { diplo.kind == "antaran" }
    private var civ: CivSummary? { store.snapshot?.civilizations.first { $0.id == diplo.civId } }

    var body: some View {
        MooPopup(title: antaran ? "ANTARAN TRANSMISSION" : "The \(diplo.civName.uppercased()) declared war on you", width: 640, headerFill: Moo.dangerWell, onCancel: close) {
            HStack(alignment: .top, spacing: 20) {
                GameAssetImage(antaran ? AntaranAudienceScreen.still("retrato") : civ.flatMap { AssetCatalog.shared.racePortrait(folder: $0.raceAssetFolder) }, fallback: "person.fill", color: Moo.textDim)
                    .frame(width: 150, height: 250).frame(height: 190, alignment: .top).clipped()
                VStack(alignment: .leading, spacing: 8) {
                    Text(diplo.leaderName.uppercased()).font(Moo.title(20)).raceText(Moo.race(civ?.colorHex))
                    Text(diplo.dialogText).font(Moo.body(16)).foregroundStyle(Moo.text).fixedSize(horizontal: false, vertical: true)
                }
            }
        } buttons: {
            MooButton("Open audience", key: "a") { if store.frontAcceptsInput { store.openByHand(.aiDiplomacy(diplo)) } }
            ContinueButton(action: close)
        }
    }

    private func close() {
        guard store.frontAcceptsInput else { return }
        Task { await store.finishAiDiplomacy(diplo, answered: true) }
    }
}

struct ColonyFoundedPanel: View {
    let store: GameStore
    let info: ColonizacionDto
    @State private var shownAt = ProcessInfo.processInfo.systemUptime

    var body: some View {
        MooPopup(title: "New colony: \(info.name.uppercased())", onCancel: { close(open: false) }) {
            VStack(spacing: 0) {
                ForEach(Array(info.rows.enumerated()), id: \.offset) { _, row in
                    HStack {
                        Text(DiplomacyActiveTreatyDto.sentence((row.first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ": ")))).foregroundStyle(Moo.textSoft)
                        Spacer()
                        Text(row.count > 1 ? row[1] : "").foregroundStyle(Moo.text)
                    }
                    .mooRow(height: 36, hoverable: false)
                }
            }
        } buttons: {
            ContinueButton { close(open: true) }
        }
    }

    private func close(open: Bool) {
        guard ProcessInfo.processInfo.systemUptime - shownAt > 0.4 else { return }
        Task { await store.terminarColonizacion(info, open: open) }
    }
}
