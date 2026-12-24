import SwiftUI

// MARK: - Fin de la partida (maqueta end-A): el líder que ganó, el puntaje por turno y qué hacer ahora

/// Va en ContentView, encima de la barra superior. Espera a que se vean las pantallas del turno (combate, Consejo, GNN…)
/// y se esconde mientras se mira el historial.
struct EndGamePopupOverlay: View {
    @ObservedObject var store: GameStore
    @ObservedObject private var cinema = VictoryCinema.shared

    var body: some View {
        if let game = store.endGame, store.postTurnQueue.isEmpty, store.screen == .galaxy, store.menuRoute == nil, cinema.pending(store) == nil {
            EndGameScreen(store: store, game: game).id(game.id)
        }
    }
}

private struct EndGameScreen: View {
    let store: GameStore
    let game: EndGameDto
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: VictoryProgressDto?
    @State private var shownAt = ProcessInfo.processInfo.systemUptime
    @State private var busy = false
    @State private var voice: Int?

    private static let nebula = MooPaths.free + "/nebulas/webb_carina_cosmic_cliffs.jpg"
    /// Ganar otro es perder, aunque la partida pueda seguir.
    private var won: Bool { !game.isDefeat && game.localWon }
    private var mine: VictoryTimelineSeriesDto? { progress?.timeline.first(where: \.isLocal) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ZStack {
                Moo.space
                if let img = AssetCatalog.shared.image(absolutePath: Self.nebula) {
                    Image(nsImage: img).resizable().scaledToFill()
                }
                Moo.scrim
                LinearGradient(colors: [Moo.scrim, .clear], startPoint: .leading, endPoint: .trailing)
            }
            .clipped()
            .contentShape(Rectangle()).onTapGesture {}
            .mooStageFill()

            GameAssetImage(AssetCatalog.shared.racePortrait(folder: game.raceAssetFolder), fallback: "person.fill", color: Moo.textDim)
                .saturation(game.isDefeat ? 0.25 : 1)
                // El retrato viene cortado a los lados
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08), .init(color: .black, location: 0.92),
                                             .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
                .frame(width: 560, height: 860)
                .offset(x: 30, y: 120)
                .frame(width: Moo.design.width, height: Moo.design.height, alignment: .topLeading)
                .clipped()
                .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 0) {
                Text(won ? "VICTORY" : "DEFEAT").font(Moo.title(54)).foregroundStyle(won ? Moo.credits : Moo.danger)
                Text(cause).font(Moo.body(16)).foregroundStyle(Moo.text).lineLimit(1)
                if let progress, let mine {
                    ScoreChart(series: progress.timeline)
                        .padding(22)
                        .frame(width: 780, height: 470)
                        .mooPanel(floating: true)
                        .padding(.top, 32)
                    HStack(spacing: 56) {
                        figure(game.turn, "turns")
                        // Un imperio caído termina en cero: se muestra lo más que tuvo
                        let points = game.isDefeat ? mine.points[...] : mine.points.suffix(1)
                        figure(points.map(\.colonies).max() ?? 0, game.isDefeat ? "most colonies" : "colonies")
                        figure(points.map(\.population).max() ?? 0, game.isDefeat ? "most population" : "population")
                        figure(points.map(\.score).max() ?? 0, game.isDefeat ? "highest score" : "score")
                    }
                    .padding(.top, 26)
                }
            }
            .frame(width: 780, alignment: .leading)
            .offset(x: 620, y: 64)

            VStack(alignment: .trailing, spacing: 12) {
                if game.canContinue { Text(game.continueNoticeText).font(Moo.body(13)).foregroundStyle(Moo.textSoft) }
                HStack(spacing: 8) {
                    if game.canContinue { mainMenu(.secondary) }
                    if let c = game.victoryCinematic, VictoriaEscena.disponible(c) {
                        MooButton("Watch again", size: .large) { leave { VictoryCinema.shared.replay(store, game) } }
                    }
                    MooButton("Match history", size: .large) { store.endGameOpenHistory() }
                    MooButton("New game", size: .large) { leave { store.endGameBackToMenu(); store.menuRoute = .raceSelection } }
                    if game.canContinue {
                        MooButton("Continue playing", .primary, size: .large, key: .return, action: keepPlaying)
                    } else {
                        mainMenu(.primary)   // sin Return: es la tecla de Next Turn y se saltaría la derrota
                    }
                }
            }
            .frame(width: 1400, height: 866, alignment: .bottomTrailing)
        }
        .mooDesignScreen()
        .mooTransition(MooAnim.fadeTransition())
        .task { progress = try? await store.fetchVictoryProgress() }
        .onDisappear { if let voice { AudioManager.shared.stopVoice(token: voice) } }
        // Con un pequeño retraso: la pantalla del Consejo, al irse, deja la música en su contexto y no debe pisar la de victoria.
        // Si la espera se cancela (la pantalla se fue o cambió la partida) no suena nada
        .task {
            let session = store.sessionGeneration
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard session == store.sessionGeneration, store.endGame?.id == game.id else { return }
            if won, !game.audioKey.isEmpty { AudioManager.shared.setMusicOverride(game.audioKey) } else { AudioManager.shared.play("TACTICAL_DEFEAT_ANIMATION") }
            // El narrador, si no habló ya en la cinemática
            if let clip = game.voicePath, VictoryCinema.shared.claimVoice(store, game, clip) { voice = AudioManager.shared.playVoice(clip) }
        }
    }

    private var accepts: Bool { !busy && ProcessInfo.processInfo.systemUptime - shownAt > 0.4 }

    private func mainMenu(_ kind: MooButtonStyle.Kind) -> some View {
        MooButton("Finish game", kind, size: .large) { leave { store.endGameToHallOfFame(game) } }
    }

    private func leave(_ action: () -> Void) { if accepts { action() } }

    private func keepPlaying() {
        guard accepts else { return }
        busy = true
        Task { await store.endGameContinue(); busy = false }
    }

    private func figure(_ value: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Moo.num(value)).font(Moo.body(26, weight: .bold)).foregroundStyle(Moo.text).monospacedDigit()
            Text(label).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
        }
    }

    // MARK: Causa

    private var cause: String {
        if game.isDefeat { return "Your empire fell on turn \(Moo.num(game.turn))." }
        let how: String
        switch game.victoryType {
        case "Excellence": how = "by score"
        case "Military": how = "by conquest"
        case "Scientific": how = "by technology"
        case "Economic": how = "economically"
        case "Diplomatic": how = "in the Galactic Council"
        case "Antarans": how = "by defeating the ANTARANS"
        default: how = ""
        }
        let first = "\(won ? "You" : "The \(game.raceName.uppercased())") won \(how) on turn \(Moo.num(game.turn))."
        guard game.victoryType == "Excellence", let rest = runnerUp else { return first }
        return "\(first) \(rest)"
    }

    /// Solo en la victoria por puntaje, con los puntajes del turno final.
    private var runnerUp: String? {
        guard let timeline = progress?.timeline else { return nil }
        let table = timeline.filter { $0.isAlive }.map { ($0, $0.points.last?.score ?? 0) }.sorted { $0.1 > $1.1 }
        guard table.count > 1, let top = table.first(where: { $0.0.civId == game.winnerCivId }) else { return nil }
        if won {
            guard let second = table.first(where: { $0.0.civId != game.winnerCivId }) else { return nil }
            return "\(second.0.isKnown ? second.0.name.uppercased() : "An unknown empire") finished second, \(Moo.num(top.1 - second.1)) points behind."
        }
        guard let i = table.firstIndex(where: { $0.0.isLocal }) else { return nil }
        let place = NumberFormatter.localizedString(from: NSNumber(value: i + 1), number: .ordinal)
        return "You finished \(place), \(Moo.num(top.1 - table[i].1)) points behind."
    }
}

// MARK: - Puntaje por turno

private struct ScoreChart: View {
    let series: [VictoryTimelineSeriesDto]

    private func color(_ s: VictoryTimelineSeriesDto) -> Color { s.isKnown ? Moo.race(s.colorHex) : Moo.textOff }

    var body: some View {
        let top = Self.ceiling(series.flatMap(\.points).map(\.score).max() ?? 0)
        let turns = series.flatMap(\.points).map(\.turn).max() ?? 1
        VStack(alignment: .leading, spacing: 16) {
            MooLabel("Score by turn", color: Moo.text)
            Canvas { ctx, size in
                let head: CGFloat = 16, plot = size.height - head   // el rótulo del tope va sobre su línea
                for i in 0...3 {
                    let y = head + plot * CGFloat(3 - i) / 3
                    ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(Moo.lineRow))
                    ctx.draw(Text(Moo.num(top * i / 3)).font(Moo.body(11)).foregroundColor(Moo.textDim), at: CGPoint(x: 4, y: y - 9), anchor: .leading)
                }
                // El del jugador al final, encima de los demás
                for s in series.sorted(by: { !$0.isLocal && $1.isLocal }) {
                    var path = Path()
                    path.addLines(s.points.map {
                        CGPoint(x: size.width * CGFloat($0.turn - 1) / CGFloat(max(1, turns - 1)), y: head + plot * (1 - CGFloat($0.score) / CGFloat(top)))
                    })
                    ctx.stroke(path, with: .color(color(s)), style: StrokeStyle(lineWidth: s.isLocal ? 3 : 1.8, lineJoin: .round))
                }
            }
            HStack { Text("Turn 1"); Spacer(); Text("Turn \(turns)") }
                .font(Moo.body(11)).foregroundStyle(Moo.textDim).padding(.top, -10)
            HStack(spacing: 20) {
                ForEach(series) { s in
                    HStack(spacing: 8) {
                        MooStyle.tile(4).fill(color(s)).frame(width: 8, height: 8)
                        Text(s.isKnown ? s.name.uppercased() : "Unknown empire").font(s.isKnown ? Moo.title(13) : Moo.body(13)).foregroundStyle(Moo.text)
                    }
                }
            }
        }
    }

    /// Tope del eje: el menor múltiplo redondo de tres que cubre el máximo.
    private static func ceiling(_ v: Int) -> Int {
        var step = 1
        while true {
            for m in [10, 12, 15, 20, 25, 30, 40, 50, 60, 80] where step * m * 3 >= v { return step * m * 3 }
            step *= 10
        }
    }
}
