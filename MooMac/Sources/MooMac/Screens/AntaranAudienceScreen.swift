import SwiftUI

// MARK: - Audiencia del líder antarano (GameSession.Antaranos.cs)
// Solo habla: anuncia un ataque, se burla de su resultado, del portal o de la batalla de Antares. Cada frase trae su voz y su
// clip, y después queda en el idle propio de ese clip («<estado>_idle»), como el Animator de race_antaran_audience.

/// gestos.json (tools/extraer_personajes.py): efectos del cuerpo por instante de cada clip de la audiencia.
struct CharacterGesture: Decodable {
    struct Sound: Decodable { let at: Double; let key: String }
    let duration: Double
    let sounds: [Sound]

    /// Por estado del animador, en minúsculas; vacío si la raza no los tiene.
    static func all(_ race: String) -> [String: CharacterGesture] {
        guard let data = try? Data(contentsOf: DiplomacyCharacter3D.root.appendingPathComponent("\(race.lowercased())/gestos.json")) else { return [:] }
        return (try? JSONDecoder().decode([String: CharacterGesture].self, from: data)) ?? [:]
    }
}

struct AntaranAudienceScreen: View {
    @ObservedObject var store: GameStore
    let diplo: AiDiplomacyDto

    static let folder = DiplomacyCharacter3D.root.appendingPathComponent("antaran")
    /// Cuadros fijos del mismo modelo: la audiencia sin 3D y la ventana.
    static func still(_ name: String) -> NSImage? { NSImage(contentsOf: folder.appendingPathComponent(name + ".png")) }

    @AppStorage(MooAnim.reducirKey) private var reduceAnimationsPref = false
    @Environment(\.mooStageSize) private var stage
    @State private var voice: AudienceVoiceDto?
    @State private var asked = false
    /// El líder ya se ve: empieza la frase.
    @State private var ready = false
    @State private var failed = false
    @State private var voiceToken: Int?

    private var reduced: Bool { _ = reduceAnimationsPref; return MooAnim.disabled() }
    private var uses3D: Bool { DiplomacyCharacter3D.enabled && !failed && DiplomacyCharacter3D.available("antaran") }
    private var colorHex: String? { store.snapshot?.civilizations.first { $0.id == diplo.civId }?.colorHex }
    private var covered: Bool { store.menuRoute != nil || store.loadingOverlay != nil }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.mooStageFill()
            if asked {
                scene
                    // La sala es de 16:10, como en DiplomacyAudienceView
                    .frame(width: stage.width, height: max(stage.height, stage.width / 1.6))
                    .frame(width: stage.width, height: stage.height, alignment: .top)
                    .clipped()
                    .mooStageFill()
                    .allowsHitTesting(false)
            }
            // El original entra desde negro (SWFAudience.BlackFade)
            Color.black.mooStageFill().opacity(ready ? 0 : 1).animation(reduced ? nil : .easeOut(duration: 0.8), value: ready).allowsHitTesting(false)
            // Barra baja y franja corta: en varios clips se agacha y la boca queda cerca del borde
            LinearGradient(stops: [.init(color: Moo.space, location: 0), .init(color: Moo.space, location: 0.1), .init(color: .clear, location: 0.24)],
                           startPoint: .bottom, endPoint: .top)
                .mooStageFill()
                .allowsHitTesting(false)
            subtitle.padding(.leading, 14).padding(.top, 27)
            bottomBar.offset(x: 120, y: 782)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            AudioManager.shared.audienceStarted(raceFolder: "antaran", tone: "hostile")
            voice = try? await store.client.call("audience_voice", params: ["text": diplo.dialogText], as: AudienceVoiceDto.self)
            asked = true
            if !uses3D { ready = true }
        }
        .task(id: ready) { if ready { await speak() } }
        .task(id: ready) { if ready, uses3D, !reduced { await playGestures() } }
        .onChange(of: covered) { _, covered in
            guard let t = voiceToken else { return }
            if covered { AudioManager.shared.pauseVoice(token: t) } else { AudioManager.shared.resumeVoice(token: t) }
        }
        .mooOnLeave {
            if let t = voiceToken { AudioManager.shared.stopVoice(token: t) }
            AudioManager.shared.audienceEnded()
        }
    }

    @ViewBuilder private var scene: some View {
        if uses3D {
            DiplomacyCharacter3D(raceFolder: "antaran", tone: voice.map { $0.state.lowercased() + "_idle" } ?? "friendly",
                                 onFailure: { failed = true; ready = true }, room: true,
                                 speech: voice.map { CharacterSpeech(id: diplo.id, state: $0.state) },
                                 reduceAnimations: reduced, onReady: { ready = true })
        } else if let image = Self.still("sala") {
            Image(nsImage: image).resizable().scaledToFill()
        }
    }

    private var subtitle: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(diplo.leaderName) says:").font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text)
            Text(diplo.dialogText).font(Moo.body(13)).foregroundStyle(Moo.text)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 42, alignment: .center)
            Text("WAR").font(Moo.title(13)).foregroundStyle(Moo.danger).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, MooStyle.inset)
        .padding(.vertical, 10)
        .frame(width: 368, alignment: .leading)
        .modifier(AudiencePanel(solid: 0.86))
    }

    private var bottomBar: some View {
        HStack(spacing: 14) {
            PostTurnRaceHexBadge(logoPath: "assets/races/ANTARAN/logo_big.png", raceName: diplo.civName, color: Moo.race(colorHex), size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(diplo.civName.uppercased()).font(Moo.title(20)).raceText(Moo.race(colorHex))
                Text("\(diplo.leaderName) · War").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
            }
            .lineLimit(1)
            // Return y Esc también la cierran (PostTurnOverlay.audienceKeys), aunque no haya terminado de hablar
            MooButton("Continue", .primary, size: .large, key: .return) {
                if store.frontAcceptsInput { Task { await store.finishAiDiplomacy(diplo, answered: true) } }
            }
            .padding(.leading, 26)
        }
        .padding(.horizontal, 26)
        .frame(height: 92)
        .fixedSize()
        .modifier(AudiencePanel(solid: nil))
        .frame(width: 1200)
    }

    // MARK: Voz y efectos del cuerpo

    private func speak() async {
        guard let voice, await wait(voice.safeDelay) else { return }
        voiceToken = AudioManager.shared.playVoice(voice.clip)
        fputs("[voz] \(voice.eventKey) → \(voice.clip) (gesto \(voice.state))\n", stderr)
    }

    /// Los PlayAudio del clip de habla una vez y los de su idle en cada vuelta.
    private func playGestures() async {
        guard let voice else { return }
        let all = CharacterGesture.all("antaran"), state = voice.state.lowercased()
        var next = all[state]
        while let g = next {
            var now = 0.0
            for s in g.sounds {
                guard await wait(s.at - now) else { return }
                now = s.at
                if !covered { AudioManager.shared.play(s.key) }
            }
            guard await wait(g.duration - now) else { return }
            next = all[state + "_idle"]
            if next?.sounds.isEmpty ?? true { return }
        }
    }

    private func wait(_ seconds: Double) async -> Bool {
        try? await Task.sleep(for: .seconds(max(0, seconds)))
        return !Task.isCancelled
    }
}
