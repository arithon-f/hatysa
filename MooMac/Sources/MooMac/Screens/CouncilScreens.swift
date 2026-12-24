import SwiftUI

// MARK: - Consejo Galáctico: los votos de los demás a pantalla completa, con su emperador en 3D (Options ▸ EVENTS puede quitarlos), la votación y el resultado (maqueta council-B)

struct CouncilScreenView: View {
    @ObservedObject var store: GameStore
    let election: CouncilElectionDto
    /// Muestra uno a uno los votos de los demás imperios antes de la votación.
    let showBallots: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// StageGalacticCouncilView: los independientes juntos, los demás de a uno, el jugador, su propio voto y el resultado.
    private enum Step: Equatable { case independents, voter(Int), vote, own, result }
    @State private var step: Step
    /// Emperador en escena y si ya se pronunció: recién ahí aparecen su frase y sus votos.
    @State private var speaker: CouncilVoterDto?
    @State private var cast = false
    /// Personaje 3D del votante, con los que siguen armándose por detrás.
    @State private var busts = CharacterBusts(capacity: 2, size: CouncilFigure<EmptyView>.voterSize, scale: 0.8, keepsModels: false)
    @State private var figure: CouncilVoterDto?
    @State private var figureShown = false
    @State private var readyFolder: String?
    @State private var speech: CharacterSpeech?
    @State private var voiceToken: Int?
    /// Sube con cada voto saltado: corta la espera en curso.
    @State private var skips = 0
    @State private var submitting = false
    @State private var result: CouncilVoteResultDto?
    /// Opción que pide confirmación porque termina la partida para el jugador (0 = abstenerse).
    @State private var confirming: Int?

    init(store: GameStore, election: CouncilElectionDto, showBallots: Bool) {
        self.store = store
        self.election = election
        self.showBallots = showBallots
        let independents = election.independentVotesA + election.independentVotesB + election.independentVotesAbstain > 0
        _step = State(initialValue: !showBallots || election.aiVoters.isEmpty ? .vote : independents ? .independents : .voter(0))
        _figure = State(initialValue: election.aiVoters.first)
    }

    private var itemId: String { PostTurnItem.council(election).id }
    private var a: CouncilCandidateDto { election.candidateA }
    private var b: CouncilCandidateDto { election.candidateB }
    private var me: CouncilVoterDto? { election.members.first(where: \.isLocal) }
    private var beforeVote: Bool { if case .voter = step { true } else { step == .independents } }

    var body: some View {
        ZStack {
            if step != .vote && showBallots { backdrop }
            if step == .result, showBallots, let result {
                CouncilFinalists(election: election, result: result)
            }
            if showBallots, step != .result { voterFigure }
            switch step {
            case .independents, .voter, .own: ballotScene
            case .vote, .result: panel
            }
        }
        .onAppear {
            // StageGalacticCouncilView + EmperorController: música y fanfarria de llegada al Consejo
            AudioManager.shared.setMusicOverride("MUSIC_GALACTIC_COUNCIL")
            AudioManager.shared.play("COUNCIL_ARRIVING")
            busts.tone = { [election] folder in
                (election.members.first { $0.raceAssetFolder.lowercased() == folder }?.gestureRace).map { "council:\($0):idle" } ?? "friendly"
            }
        }
        .mooOnLeave {
            AudioManager.shared.endMusicOverride("MUSIC_GALACTIC_COUNCIL")
            stopVoice()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { UnityShading.release() }   // cuando ya se soltaron los emperadores
        }
        .onChange(of: covered) { _, covered in
            guard let voiceToken else { return }
            if covered { AudioManager.shared.pauseVoice(token: voiceToken) } else { AudioManager.shared.resumeVoice(token: voiceToken) }
        }
        .task { await showEachBallot() }
    }

    // MARK: - Votos de los demás

    private func showEachBallot() async {
        guard beforeVote else { return }
        store.fullScreenItem = itemId
        if step == .independents {
            line(up: 0)
            await hold(2.4)
        }
        for i in election.aiVoters.indices {
            guard beforeVote, !Task.isCancelled else { return }
            line(up: i)
            await present(election.aiVoters[i], as: .voter(i))
        }
        if beforeVote, !Task.isCancelled { openVote() }
    }

    /// Quién se arma: el votante `i` y el que sigue, con el jugador al final. Los demás se sueltan: cada uno ocupa cerca de 100 MB.
    private func line(up i: Int) {
        busts.wanted = (election.aiVoters.dropFirst(i) + [me].compactMap { $0 }).prefix(2)
            .map { $0.raceAssetFolder.lowercased() }.filter(CouncilFigure<EmptyView>.available)
        busts.prune()
    }

    /// Un voto: entra el emperador, hace su gesto, suma sus votos y dice su frase; termina cuando calla.
    private func present(_ voter: CouncilVoterDto, as next: Step) async {
        let turn = skips
        stopVoice()
        if figureShown {
            withAnimation(MooAnim.panel(reduceMotion)) { figureShown = false }
            try? await Task.sleep(for: .milliseconds(180))
            guard turn == skips, !Task.isCancelled else { return }
        }
        withAnimation(MooAnim.screen(reduceMotion)) {
            step = next
            speaker = voter
            cast = false
        }
        figure = voter
        // El modelo ya viene armado de atrás; el tope es por si alguno tardara, para no detener la votación
        let folder = voter.raceAssetFolder.lowercased()
        for _ in 0..<120 where CouncilFigure<EmptyView>.available(folder) && readyFolder != folder && turn == skips && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard turn == skips, !Task.isCancelled else { return }
        withAnimation(MooAnim.screen(reduceMotion)) {
            figureShown = true
            cast = true
        }
        guard let words = voter.speech else {
            AudioManager.shared.play("COUNCIL_EMPERORS")
            return await hold(2.4)
        }
        speech = CharacterSpeech(id: (speech?.id ?? 0) + 1, state: "council:\(voter.gestureRace):\(words.gesture)")
        await hold(words.delay)
        guard turn == skips, !Task.isCancelled else { return }
        let length = AudioManager.shared.voiceDuration(words.clip)
        fputs("[consejo] \(voter.name): \(words.gesture) «\(words.text)» \(words.clip) (retardo \(String(format: "%.2f", words.delay)) s, voz \(String(format: "%.2f", length)) s)\n", stderr)
        voiceToken = AudioManager.shared.playVoice(words.clip)
        await hold(max(length, 1.8) + 0.6)
    }

    private var covered: Bool { store.menuRoute != nil || store.loadingOverlay != nil }

    /// Espera que corta saltar el voto; bajo un menú el tiempo no corre.
    private func hold(_ seconds: Double) async {
        let turn = skips
        var left = seconds
        while (left > 0 || covered) && turn == skips && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
            if !covered { left -= 0.05 }
        }
    }

    private func stopVoice() {
        if let voiceToken { AudioManager.shared.stopVoice(token: voiceToken) }
        voiceToken = nil
    }

    private func skipBallot() {
        guard store.frontAcceptsInput else { return }
        store.frontChanged()   // la tecla que saltó el último voto no puede saltar también lo que sigue
        skips += 1
        stopVoice()
    }

    private func openVote() {
        skips += 1
        stopVoice()
        store.fullScreenItem = nil
        store.frontChanged()   // la tecla que saltó los votos no puede votar
        figureShown = false
        step = .vote
        // El propio emperador se arma mientras el jugador decide
        if let me {
            busts.wanted = [me.raceAssetFolder.lowercased()]
            busts.prune()
            figure = me
        }
    }

    /// Siempre montado durante la votación: así el que sigue se arma sin que se vea el retrato 2D antes que el modelo.
    @ViewBuilder private var voterFigure: some View {
        if let figure {
            CouncilFigure(folder: figure.raceAssetFolder, tone: "council:\(figure.gestureRace):idle", busts: busts,
                          speech: speech.flatMap { $0.state.hasPrefix("council:\(figure.gestureRace):") ? $0 : nil },   // no el gesto del anterior
                          onReady: { readyFolder = figure.raceAssetFolder.lowercased() }) {
                portrait(figure.bigPortraitPath, folder: figure.raceAssetFolder).frame(width: 560, height: 860)
            }
            .frame(width: CouncilFigure<EmptyView>.voterSize.width, height: CouncilFigure<EmptyView>.voterSize.height, alignment: .bottom)
            .opacity(figureShown ? 1 : 0)
            .allowsHitTesting(false)
            .frame(width: Moo.design.width, height: Moo.design.height, alignment: .bottomLeading)
            .mooStageAnchor(.bottomLeading)
            .mooDesignScreen()
        }
    }

    private var backdrop: some View {
        ZStack {
            Moo.space
            if step == .result {
                RadialGradient(colors: [Moo.race(a.colorHex).opacity(0.2), .clear], center: UnitPoint(x: 0.1, y: 0.5), startRadius: 0, endRadius: 560)
                RadialGradient(colors: [Moo.race(b.colorHex).opacity(0.2), .clear], center: UnitPoint(x: 0.9, y: 0.5), startRadius: 0, endRadius: 560)
            } else if let speaker {
                RadialGradient(colors: [Moo.race(speaker.colorHex).opacity(0.2), .clear], center: UnitPoint(x: 0.25, y: 0.5), startRadius: 0, endRadius: 620)
            }
        }
        .mooStageFill()
        .mooDesignScreen()
    }

    private var ballotScene: some View {
        let t = shownTally
        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(Moo.title(26)).foregroundStyle(Moo.text)
                Text(election.description).font(Moo.body(16)).foregroundStyle(Moo.textSoft)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                CouncilTrack(election: election, votesA: t.a, votesB: t.b, pending: 0).padding(.top, 60)
                Group {
                    if let speaker {
                        Text(speaker.name.uppercased()).font(Moo.title(42)).raceText(Moo.race(speaker.colorHex))
                    } else {
                        Text("INDEPENDENT PLANETS").font(Moo.title(42)).foregroundStyle(Moo.text)
                    }
                }
                .padding(.top, 60)
                Group {
                    if let words = speaker?.speech?.text, !words.isEmpty { Text("“\(words)”").font(Moo.body(26)).foregroundStyle(Moo.text) }
                    Text(speaker.map(ballotText) ?? independentsText).font(Moo.body(20))
                        .foregroundStyle(speaker?.speech?.text.isEmpty ?? true ? Moo.text : Moo.textSoft)
                }
                .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                .opacity(speaker == nil || cast ? 1 : 0)
            }
            .animation(nil, value: speaker?.civId)   // sin fundir un nombre sobre otro
            .frame(width: 640, alignment: .leading)
            .offset(x: 720, y: 150)
            HStack(spacing: 12) {
                if step == .own {
                    MooButton("See the result", .primary, size: .large, key: .return, action: skipBallot)
                        .background { Button("", action: skipBallot).keyboardShortcut(.escape, modifiers: []).opacity(0) }
                } else {
                    MooButton("Skip to the vote", .secondary, size: .large, key: .escape, action: skipAll)
                    MooButton("Next", .primary, size: .large, key: .return, action: skipBallot)
                }
            }
            .fixedSize()
            .frame(width: 1400, height: 860, alignment: .bottomTrailing)
            .mooStageAnchor(.bottomTrailing)
        }
        .mooDesignScreen()
    }

    private func skipAll() {
        guard store.frontAcceptsInput else { return }
        openVote()
    }

    private var independentsText: String {
        let votes = [(election.independentVotesA, a), (election.independentVotesB, b)].filter { $0.0 > 0 }
            .map { "\(Moo.plural($0.0, "vote")) to \($0.1.name.uppercased())" }
        let gives = votes.isEmpty ? [] : ["give " + votes.joined(separator: " and ")]
        let abstain = election.independentVotesAbstain > 0 ? ["abstain with \(Moo.plural(election.independentVotesAbstain, "vote"))"] : []
        return (gives + abstain).joined(separator: ", and ")
    }

    /// Lo emitido hasta ahora: el votante en escena suma al hacer su gesto.
    private var shownTally: (a: Int, b: Int) {
        switch step {
        case .independents: return tally(upTo: -1)
        case .voter(let i): return tally(upTo: cast ? i : i - 1)
        case .own, .vote, .result:
            var t = tally()
            if cast, let me = speaker, me.isLocal { if me.choiceCivId == a.civId { t.a += me.votes } else if me.choiceCivId == b.civId { t.b += me.votes } }
            return t
        }
    }

    private func ballotText(_ v: CouncilVoterDto) -> String {
        guard let c = [a, b].first(where: { $0.civId == v.choiceCivId }) else { return "abstains with \(Moo.plural(v.votes, "vote"))" }
        return "gives \(Moo.plural(v.votes, "vote")) to \(c.name.uppercased())"
    }

    /// Votos ya emitidos: los independientes y los primeros `i` imperios (todos si nil).
    private func tally(upTo i: Int? = nil) -> (a: Int, b: Int) {
        var t = (a: election.independentVotesA, b: election.independentVotesB)
        for v in election.aiVoters.prefix((i ?? election.aiVoters.count - 1) + 1) {
            if v.choiceCivId == a.civId { t.a += v.votes } else if v.choiceCivId == b.civId { t.b += v.votes }
        }
        return t
    }

    // MARK: - Ventana

    private var title: String { election.isFirstElection ? "GALACTIC COUNCIL FOUNDED" : "GALACTIC COUNCIL" }

    private var panel: some View {
        ZStack {
            if result == nil || !showBallots { Moo.scrim.mooStageScrim() }
            VStack(spacing: 0) {
                HStack {
                    Text(result.map(resultTitle) ?? title).font(Moo.title(20)).foregroundStyle(Moo.text)
                    Spacer()
                    if result != nil { Text("\(Moo.num(election.votesNeeded)) votes win the game.").font(Moo.body(13)).foregroundStyle(Moo.textSoft) }
                }
                .padding(.horizontal, 18).frame(height: 56).mooHeaderBand()
                if let result { resultContent(result) } else { voteContent }
            }
            .frame(width: 900)
            .mooPanel(floating: true)
            .contentShape(Rectangle())
            .mooCard()
        }
        .mooTransition(MooAnim.popupTransition())
    }

    private var voteContent: some View {
        let t = tally()
        return VStack(spacing: 22) {
            if election.isFirstElection {
                Text(election.description).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            CouncilTrack(election: election, votesA: t.a, votesB: t.b, pending: election.localVotes, hasVote: true)
            HStack(spacing: 20) {
                card(a, option: 1, tally: t)
                card(b, option: 2, tally: t)
            }
            VStack(spacing: 8) {
                voteButton(0, "Abstain", outcome: outcome(nil, t), size: .medium) { submit(nil) }
                    .fixedSize()
                Text(abstainText(t)).font(Moo.body(13)).foregroundStyle(outcome(nil, t).losesGame ? Moo.danger : Moo.textSoft)
            }
        }
        .padding(.horizontal, 40).padding(.top, 26).padding(.bottom, 22)
    }

    private func card(_ c: CouncilCandidateDto, option: Int, tally t: (a: Int, b: Int)) -> some View {
        let isYou = c.civId == election.localCivId
        let now = c.civId == a.civId ? t.a : t.b
        let o = outcome(c, t)
        return VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            Text(c.name.uppercased()).font(Moo.title(20)).raceText(Moo.race(c.colorHex))
            Text("\(isYou ? "You" : c.emperorName) · \(Moo.plural(now, "vote")) now").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
            Text("With yours: \(Moo.num(now + election.localVotes)) of \(Moo.num(election.votesNeeded)). \(o.text)")
                .font(Moo.body(13, weight: .medium)).foregroundStyle(o.color).padding(.top, 10)
            Text(opinionText(c)).font(Moo.body(13)).foregroundStyle(breaksPact(c) ? Moo.danger : Moo.textSoft).padding(.top, 2).padding(.bottom, 12)
            voteButton(option, "Vote for \(c.name)", outcome: o, size: .large) { submit(c) }
        }
        .padding(.horizontal, 18).padding(.bottom, 16)
        .frame(width: 400, height: 420, alignment: .leading)
        .background {
            ZStack(alignment: .top) {
                Moo.well
                portrait(c.bigPortraitPath, folder: c.raceAssetFolder).frame(height: 470)
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12), .init(color: .black, location: 0.86), .init(color: .clear, location: 1)],
                                         startPoint: .leading, endPoint: .trailing))   // Gnolam llega cortado al borde de su imagen
                    .offset(y: 10)
                    .frame(height: 419, alignment: .top).clipped()   // un punto menos que la tarjeta: su borde se asomaba abajo
                LinearGradient(stops: [.init(color: .clear, location: 0.36), .init(color: Moo.panel, location: 0.62)], startPoint: .top, endPoint: .bottom)
            }
            .frame(width: 400, height: 420, alignment: .top)
            .clipped()
        }
    }

    /// 1, 2 y 0 votan; Return no vota nunca. Un voto que hace ganar a un rival pide confirmación en el mismo botón.
    private func voteButton(_ option: Int, _ title: String, outcome o: Outcome, size: MooButtonStyle.Size, action: @escaping () -> Void) -> some View {
        let asks = o.losesGame && confirming != option
        return MooButton(o.losesGame && !asks ? "Confirm: you lose the game" : title,
                         o.winsGame ? .buy : o.losesGame ? (asks ? .danger : .confirmDanger) : .secondary,
                         size: size, key: KeyEquivalent(Character(String(option))), expand: size == .large) {
            guard store.frontAcceptsInput, !submitting else { return }
            if asks { confirming = option } else { action() }
        }
    }

    // MARK: Consecuencias (GalacticCouncil.ProcessVotes y AnnounceVote)

    private struct Outcome {
        var text: String
        var color = Moo.textSoft
        var winsGame = false
        var losesGame = false
    }

    private func outcome(_ choice: CouncilCandidateDto?, _ t: (a: Int, b: Int)) -> Outcome {
        let mine = election.localVotes, need = election.votesNeeded
        let va = t.a + (choice?.civId == a.civId ? mine : 0), vb = t.b + (choice?.civId == b.civId ? mine : 0)
        if let winner = va >= need ? a : vb >= need ? b : nil {
            return winner.civId == election.localCivId
                ? Outcome(text: "You win the game.", color: Moo.credits, winsGame: true)
                : Outcome(text: "\(winner.name.uppercased()) wins and you lose.", color: Moo.danger, losesGame: true)
        }
        let short = need - (choice?.civId == b.civId ? vb : va)
        return choice != nil && short * 10 <= need ? Outcome(text: "\(Moo.num(short)) short.", color: Moo.warning) : Outcome(text: "No one wins.")
    }

    private func breaksPact(_ choice: CouncilCandidateDto?) -> Bool { [a, b].contains { $0.pledged && $0.civId != choice?.civId } }

    /// Votar por uno mismo solo ofende al rival cuando el rival es el primer candidato: así está en AnnounceVote.
    private func opinionText(_ choice: CouncilCandidateDto) -> String {
        if let p = [a, b].first(where: { $0.pledged && $0.civId != choice.civId }) { return "Breaks your vote pact with \(p.name.uppercased())." }
        let you = election.localCivId
        if choice.civId == you {
            return choice.civId == b.civId ? "\(a.name.uppercased()) will resent this." : "No effect on relations."
        }
        let other = choice.civId == a.civId ? b : a
        return "\(choice.name.uppercased()) will be pleased" + (other.civId == you ? "." : ", \(other.name.uppercased()) will resent it.")
    }

    private func abstainText(_ t: (a: Int, b: Int)) -> String {
        if let p = [a, b].first(where: \.pledged) { return "\(outcome(nil, t).text) Breaks your vote pact with \(p.name.uppercased())." }
        let names = [a, b].filter { $0.civId != election.localCivId }.map { $0.name.uppercased() }.joined(separator: " and ")
        return "\(outcome(nil, t).text) Relations with \(names) will drop slightly."
    }

    // MARK: Voto y resultado

    private func submit(_ choice: CouncilCandidateDto?) {
        submitting = true
        AudioManager.shared.play("BUTTON_SELECTION")
        let session = store.sessionGeneration
        Task {
            let res = await store.submitCouncilVote(candidateCivId: choice?.civId, abstain: choice == nil)
            submitting = false
            guard let res, session == store.sessionGeneration else { return }
            store.frontChanged()
            // El emperador del jugador también vota en escena (StageGalacticCouncilView.OnMessage) antes del resultado
            if showBallots, let mine = (res.votersForA + res.votersForB + res.abstainers).first(where: \.isLocal) {
                store.fullScreenItem = itemId
                await present(mine, as: .own)
                stopVoice()
                guard session == store.sessionGeneration else { return }   // se cargó otra partida mientras hablaba
                store.frontChanged()
            }
            if res.victoryAchieved { AudioManager.shared.setMusicOverride("VICTORY_DIPLOMATIC") } else { AudioManager.shared.play("COUNCIL_EMPERORS") }
            withAnimation(MooAnim.screen(reduceMotion)) {
                result = res
                step = .result
            }
            busts.wanted = []   // en el resultado salen los dos candidatos, con sus propios modelos
            busts.prune()
        }
    }

    private func resultTitle(_ r: CouncilVoteResultDto) -> String {
        guard let w = r.winner else { return "NO WINNER ELECTED" }
        return r.playerWonGame ? "YOU WERE ELECTED" : "\(w.name.uppercased()) WAS ELECTED"
    }

    private func resultContent(_ r: CouncilVoteResultDto) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            CouncilTrack(election: election, votesA: r.candidateAVotes, votesB: r.candidateBVotes, pending: 0)
            HStack(alignment: .top, spacing: 20) {
                voters("For \(a.name)", r.votersForA, color: Moo.race(a.colorHex))
                voters("For \(b.name)", r.votersForB, color: Moo.race(b.colorHex))
                voters("Abstained", r.abstainers, color: Moo.textSoft)
            }
            HStack {
                Text(resultText(r)).font(Moo.body(16)).foregroundStyle(r.winner == nil ? Moo.textSoft : r.playerWonGame ? Moo.credits : Moo.danger)
                Spacer()
                MooButton("Continue", .primary, key: .return, action: close)
                    .background { Button("", action: close).keyboardShortcut(.escape, modifiers: []).opacity(0) }
            }
        }
        .padding(.horizontal, 40).padding(.top, 26).padding(.bottom, 22)
    }

    private func resultText(_ r: CouncilVoteResultDto) -> String {
        guard let w = r.winner else { return "The Council will reconvene." }
        return r.playerWonGame ? "You win the game." : "\(w.name.uppercased()) wins the game."
    }

    private func voters(_ title: String, _ list: [CouncilVoterDto], color: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            MooLabel(title, color: color).padding(.bottom, 8)
            if list.isEmpty { Text("Nobody").font(Moo.body(13)).foregroundStyle(Moo.textDim).padding(.vertical, 6) }
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(list) { v in
                        HStack(spacing: 10) {
                            PostTurnRaceHexBadge(logoPath: v.logoPath, raceName: v.name, color: Color(hex: v.colorHex), size: 24)
                            Text(v.name.uppercased()).font(Moo.title(13)).foregroundStyle(Moo.text).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(Moo.num(v.votes)).font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.textSoft).monospacedDigit()
                        }
                        .mooRow(height: 36, hoverable: false)
                    }
                }
            }
            .frame(height: min(288, CGFloat(max(1, list.count)) * 36))
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func close() {
        guard store.frontAcceptsInput else { return }
        Task { await store.finishCouncilScreen(voted: true) }
    }

    private func portrait(_ path: String, folder: String) -> some View {
        GameAssetImage(AssetCatalog.shared.image(relativePath: path) ?? AssetCatalog.shared.racePortrait(folder: folder), fallback: "person.fill", color: Moo.textDim)
    }
}

// MARK: - Personajes 3D

/// Emperador del Consejo: el modelo de la audiencia con los gestos del Consejo (tools/extraer_consejo.py), o `portrait` si la
/// raza no tiene modelo. Mientras el modelo se arma no se ve nada.
private struct CouncilFigure<Portrait: View>: View {
    let folder: String
    let tone: String
    let busts: CharacterBusts
    let speech: CharacterSpeech?
    var onReady: () -> Void = {}
    @ViewBuilder let portrait: Portrait
    @State private var failed: Set<String> = []

    var body: some View {
        if CouncilFigure<EmptyView>.available(folder), !failed.contains(folder) {
            DiplomacyCharacter3D(raceFolder: folder, tone: tone, onFailure: { failed.insert(folder); onReady() }, bust: true, speech: speech,
                                 reduceAnimations: MooAnim.disabled(), busts: busts, onReady: onReady)
        } else {
            portrait
        }
    }
}

extension CouncilFigure where Portrait == EmptyView {
    static var voterSize: CGSize { CGSize(width: 720, height: 900) }
    static func available(_ folder: String) -> Bool { DiplomacyCharacter3D.enabled && DiplomacyCharacter3D.available(folder) }
}

/// Los dos candidatos a los lados del resultado (EmperorController.PoseForTally y PlayResults): el elegido celebra y el otro
/// asiente; sin elegido, asienten los dos.
private struct CouncilFinalists: View {
    let election: CouncilElectionDto
    let result: CouncilVoteResultDto
    private static let size = CGSize(width: 420, height: 900)

    var body: some View {
        ZStack {
            Finalist(candidate: election.candidateA, side: "l", election: election, result: result, size: Self.size)
                .frame(width: Moo.design.width, height: Moo.design.height, alignment: .bottomLeading).mooStageAnchor(.bottomLeading)
            Finalist(candidate: election.candidateB, side: "r", election: election, result: result, size: Self.size)
                .frame(width: Moo.design.width, height: Moo.design.height, alignment: .bottomTrailing).mooStageAnchor(.bottomTrailing)
        }
        .allowsHitTesting(false)
        .mooDesignScreen()
    }

    private struct Finalist: View {
        let candidate: CouncilCandidateDto
        let side: String
        let election: CouncilElectionDto
        let result: CouncilVoteResultDto
        let size: CGSize
        @State private var busts = CharacterBusts(capacity: 1, size: CouncilFinalists.size, scale: 0.6, keepsModels: false)
        @State private var speech: CharacterSpeech?
        @State private var shown = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let won = result.winner?.civId == candidate.civId
            let race = election.members.first { $0.civId == candidate.civId }?.gestureRace ?? ""
            let has3D = CouncilFigure<EmptyView>.available(candidate.raceAssetFolder)
            CouncilFigure(folder: candidate.raceAssetFolder, tone: "council:\(race):\(won ? "win_idle" : "tie_idle_\(side)")", busts: busts, speech: speech,
                          onReady: {
                withAnimation(MooAnim.screen(reduceMotion)) { shown = true }
                speech = CharacterSpeech(id: 1, state: "council:\(race):\(won ? "win" : "tie_\(side)")")
            }) {
                GameAssetImage(AssetCatalog.shared.image(relativePath: candidate.bigPortraitPath) ?? AssetCatalog.shared.racePortrait(folder: candidate.raceAssetFolder),
                               fallback: "person.fill", color: Moo.textDim)
            }
            .frame(width: size.width, height: size.height, alignment: .bottom)
            .offset(x: side == "l" ? -56 : 56)   // la cara queda fuera de la ventana del resultado
            .opacity(shown || !has3D ? 1 : 0)
        }
    }
}

// MARK: - Recuento: un candidato desde cada extremo; la marca de cada uno es lo que necesita para ganar

private struct CouncilTrack: View {
    let election: CouncilElectionDto
    let votesA: Int
    let votesB: Int
    /// Votos del jugador por emitir: rayados, del lado del candidato al que le faltarían menos con ellos.
    let pending: Int
    var hasVote = false

    var body: some View {
        let a = election.candidateA, b = election.candidateB
        VStack(spacing: 12) {
            GeometryReader { g in
                let unit = g.size.width / CGFloat(max(1, election.totalVotes))
                let mark = CGFloat(election.votesNeeded) * unit
                let wa = CGFloat(votesA) * unit, wb = CGFloat(votesB) * unit
                ZStack(alignment: .leading) {
                    Rectangle().fill(Moo.track)
                    Rectangle().fill(Moo.race(a.colorHex)).frame(width: wa)
                    Rectangle().fill(Moo.race(b.colorHex)).frame(width: wb).offset(x: g.size.width - wb)
                    if pending > 0 {
                        let w = min(CGFloat(pending) * unit, g.size.width - wa - wb), toA = pendingToA
                        CouncilHatch(color: Moo.race((toA ? a : b).colorHex)).frame(width: w).offset(x: toA ? wa : g.size.width - wb - w)
                    }
                }
                .frame(height: 22)
                .mooClip(MooStyle.tile(99))
                ForEach([mark, g.size.width - mark], id: \.self) { x in
                    Rectangle().fill(Moo.text).frame(width: 2, height: 38).offset(x: x - 1, y: -8)
                }
            }
            .frame(height: 22)
            HStack {
                Text("\(a.name.uppercased()) \(Moo.num(votesA))").font(Moo.title(13)).raceText(Moo.race(a.colorHex))
                Spacer()
                Text("\(Moo.num(election.votesNeeded)) votes win the game." + (hasVote ? " You have \(Moo.num(election.localVotes))." : "")).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                Spacer()
                Text("\(Moo.num(votesB)) \(b.name.uppercased())").font(Moo.title(13)).raceText(Moo.race(b.colorHex))
            }
        }
    }

    private var pendingToA: Bool {
        if election.candidateA.civId == election.localCivId { return true }
        if election.candidateB.civId == election.localCivId { return false }
        return votesA >= votesB
    }
}

private struct CouncilHatch: View {
    let color: Color
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(color.opacity(0.13)))
            var stripes = Path()
            for x in stride(from: -size.height, to: size.width, by: 17) {
                stripes.move(to: CGPoint(x: x, y: size.height)); stripes.addLine(to: CGPoint(x: x + size.height, y: 0))
            }
            ctx.stroke(stripes, with: .color(color.opacity(0.33)), lineWidth: 8)
        }
        .clipped()
    }
}
