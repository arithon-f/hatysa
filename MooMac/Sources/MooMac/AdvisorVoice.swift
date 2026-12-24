import SwiftUI

/// Voz del asesor de investigación (el «Mentat» del juego: el personaje de la raza propia que aparece en Investigación y en
/// Investigación completada). Los clips los extrae tools/extraer_asesor.py a ~/Builds/MOO2016/extracted/audio/advisors/ con su
/// index.json: `clips` por «<raza>/<grupo>/<nombre>» y `events` con cada MentatResearchEvent (gameplaydata/mentatresearchevent.yaml)
/// y su clip.
///
/// Qué dispara el original (StageResearchView, MentatVisual.PlayMentatResearchEvent):
/// - al abrir Investigación: «welcome - researching» si hay tecnología en curso, «welcome - no research» si no;
/// - investigación completada: «new tech added» según el origen (normal, anomalía, Orión, rescate, robo; por comercio no habla);
/// - al elegir tema: una de «possitive 1…3» al azar sin repetir la anterior (un cuarto resultado es un asentimiento sin voz);
/// - selección de rama: «select upgrade»;
/// - mouse un segundo sobre una recomendación del tema: «recomendations - military/economic/scientific/social».
/// El gesto empieza de inmediato y la voz espera el retardo de su clip (<Raza>MentatAudioSync.csv, hasta 1 s), que es cuando mueve la boca.
/// Cada evento corta la voz anterior (StopVoice). El resto de los clips del asesor no los dispara ningún código del juego.
///
/// Va por el canal de voz de AudioManager (una a la vez, con el volumen de efectos): respeta MOO_MUTE=1 y ⌘⇧M y se corta o pausa
/// con `advisorVoiceLifecycle`. En el log: «[asesor] evento → clip».
@MainActor
final class AdvisorVoice {
    static let shared = AdvisorVoice()

    /// Empieza el gesto de `gesture`.
    static let spoke = Notification.Name("MooAdvisorSpoke")
    /// Último gesto: el sonido del evento («05 filler dialogue/42 possitive 1») y cuándo empezó. El saludo empieza antes de que exista la vista.
    private(set) var gesture: (sound: String, at: CFTimeInterval)?

    enum Phrase {
        case welcome(researching: Bool)
        case newTech(origin: String?)
        case selectUpgrade
        case chosen
        case recommendation(String)
        case orionSighted
    }

    private let root = MooPaths.extracted + "/audio"
    private var clips: [String: (duration: Double, delay: Double)] = [:]   // «raza/grupo/nombre» → duración y retardo de la voz (s)
    private var events: [String: String] = [:]     // clave de evento → «grupo/nombre» del clip
    /// Raza del jugador (carpeta en minúsculas); la fija `advisorVoiceLifecycle` desde el store.
    var race: String?

    /// La voz que suena en AudioManager es del asesor hasta `endsAt` (uptime) y mientras no la haya cortado otro.
    private var owned = false
    /// Token de AudioManager de la voz del asesor: solo corta, pausa o reanuda esa, no la de la GNN ni la audiencia.
    private var voiceToken: Int?
    /// Voz que todavía espera su retardo.
    private var waiting: (clip: String, duration: Double)?
    private var waitTask: Task<Void, Never>?
    private var endsAt: TimeInterval = 0
    private var paused: TimeInterval?              // segundos que le quedaban al pausarla
    /// Fin de la última frase de «tema elegido» (más una pausa): dentro de ese plazo no se repite en ráfaga.
    private var chosenQuietUntil: TimeInterval = 0
    private var lastChosenIndex = -1
    private var lastRecommendation: String?
    private var hoverTask: Task<Void, Never>?
    /// Un menú opaco tapa la pantalla (setCovered): no se habla hasta destaparla.
    private var covered = false

    private init() {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: root + "/advisors/index.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            log("sin índice (corre tools/extraer_asesor.py)")
            return
        }
        for (k, v) in (json["clips"] as? [String: [String: Any]]) ?? [:] {
            clips[k] = (v["duration"] as? Double ?? 0, (v["delayFrames"] as? Double ?? 0) / 30)
        }
        for (k, v) in (json["events"] as? [String: [String: Any]]) ?? [:] {
            if let s = v["sound"] as? String, !s.isEmpty { events[k] = s }
        }
    }

    private func log(_ s: String) { fputs("[asesor] \(String(format: "%.2f", now)) \(s)\n", stderr) }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var speaking: Bool { owned && paused == nil && now < endsAt }

    // MARK: - Frases

    /// Igual que speak(_:), tomando la raza del jugador del store (no depende de que `advisorVoiceLifecycle` ya se haya montado).
    func speak(_ phrase: Phrase, store: GameStore) {
        race = store.snapshot?.player.effectiveAdvisorVoiceFolder.lowercased()
        speak(phrase)
    }

    func speak(_ phrase: Phrase) {
        // Options ▸ GAMEPLAY ▸ DISABLE ADVISOR: calla al asesor (el Mentat 3D sigue en pantalla, sin voz)
        if MooPrefs.disableAdvisor { return log("frase omitida (asesor desactivado en Options)") }
        switch phrase {
        case .welcome(let researching):
            play(researching ? "mentat_welcome_researching" : "mentat_choose_no_research")
        case .newTech(let origin):
            // StageResearchView.TriggerMentat: «mentat_new_tech_added_<origen>»; por comercio (DIPLOMACY) no hay frase
            switch origin ?? "normal" {
            case "normal": play("mentat_new_tech_added")
            case "anomaly", "orion", "salvage", "stolen": play("mentat_new_tech_added_\(origin!)")
            default: break
            }
        case .selectUpgrade:
            play("mentat_select_ship_upgrade")
        case .orionSighted:
            // «advice_orion» no está en el índice de eventos: su clip es el corto de «Orion found»
            events["advice_orion"] = "04 event notifications/41 orion found - sighted (s)"
            play("advice_orion")
        case .chosen:
            // Varias tecnologías seguidas (clic o Shift+clic): la frase en curso termina y no se encima otra
            guard now >= chosenQuietUntil else { return log("tema elegido → omitida (ráfaga, \(String(format: "%.1f", chosenQuietUntil - now)) s de margen)") }
            // OnTechStartToInvestigate: índice al azar de 0…3 distinto del anterior; el 4.º (SilentNod) solo asiente
            var i = lastChosenIndex
            while i == lastChosenIndex { i = Int.random(in: 0..<4) }
            lastChosenIndex = i
            guard i < 3 else {
                if !speaking { act("05 filler dialogue/55 silent nod") }
                return log("tema elegido → asentimiento (sin voz)")
            }
            play("mentat_start_research_possitive_\(i + 1)", chosen: true)
        case .recommendation(let kind):
            let event = ["military": "mentat_recomendation_military", "production": "mentat_recomendation_economic",
                         "economic": "mentat_recomendation_economic", "scientific": "mentat_recomendation_scientific",
                         "social": "mentat_recomendation_social"][kind]
            // Misma recomendación mientras aún habla: no se repite (RecomendationAdvisorFSM)
            guard let event, !(speaking && lastRecommendation == event) else { return }
            lastRecommendation = event
            play(event)
        }
    }

    /// Mouse sobre una recomendación: habla si se queda un segundo encima (delayToPlayRecomendation).
    func recommendationHover(_ kind: String, inside: Bool) {
        hoverTask?.cancel()
        guard inside else { return }
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, self?.covered == false else { return }
            self?.speak(.recommendation(kind))
        }
    }

    private func play(_ event: String, chosen: Bool = false) {
        guard let race, let sound = events[event] else { return }
        let key = "\(race)/\(sound)"
        guard let (duration, delay) = clips[key] else { return log("\(event): sin clip para \(race)") }
        // Cada evento corta la anterior (StopVoice); la de una pantalla ya cerrada no llega aquí (stop() en onDisappear)
        stop()
        log("\(event) → \(key) (\(String(format: "%.1f", duration)) s, retardo \(String(format: "%.2f", delay)) s)")
        act(sound)
        startVoice("advisors/\(key)", duration, after: delay)
        owned = true
        endsAt = now + delay + duration
        if chosen { chosenQuietUntil = endsAt + 1 }
    }

    /// El Mentat 3D (ResearchMentat3D) actúa el clip del mismo número que el sonido («42 possitive 1» → 42_Possitive_1).
    private func act(_ sound: String) {
        gesture = (sound, CACurrentMediaTime())
        NotificationCenter.default.post(name: Self.spoke, object: nil)
    }

    private func startVoice(_ clip: String, _ duration: Double, after delay: Double) {
        waiting = (clip, duration)
        waitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            waiting = nil
            voiceToken = AudioManager.shared.playVoice(clip)
        }
    }

    // MARK: - Ciclo de vida

    /// Corta la voz si es del asesor (cierre de pantalla o cambio de partida).
    func stop() {
        hoverTask?.cancel()
        waitTask?.cancel()
        if speaking || paused != nil {
            log("voz cortada")
            if let voiceToken { AudioManager.shared.stopVoice(token: voiceToken) }
        }
        owned = false
        voiceToken = nil
        waiting = nil
        gesture = nil
        paused = nil
    }

    /// Un menú opaco tapa la pantalla: la voz queda en pausa y sigue donde iba al destaparla.
    func setCovered(_ covered: Bool) {
        self.covered = covered
        if covered {
            hoverTask?.cancel()   // la recomendación que iba a hablar tras 1 s no suena sobre el menú
            guard speaking else { return }
            paused = max(0, endsAt - now)
            waitTask?.cancel()
            if let voiceToken { AudioManager.shared.pauseVoice(token: voiceToken) }
            log("menú encima: voz en pausa")
        } else if let remaining = paused {
            paused = nil
            endsAt = now + remaining
            if let waiting { startVoice(waiting.clip, waiting.duration, after: remaining - waiting.duration) }
            else if let voiceToken { AudioManager.shared.resumeVoice(token: voiceToken) }
            log("menú fuera: voz reanudada")
        }
    }
}

extension View {
    /// Fija la raza del asesor, corta su voz al cerrarse la pantalla y la pausa bajo un menú opaco (como GnnScreen y la audiencia).
    func advisorVoiceLifecycle(store: GameStore) -> some View {
        modifier(AdvisorVoiceLifecycle(store: store))
    }
}

private struct AdvisorVoiceLifecycle: ViewModifier {
    @ObservedObject var store: GameStore

    func body(content: Content) -> some View {
        content
            .onAppear {
                AdvisorVoice.shared.race = store.snapshot?.player.effectiveAdvisorVoiceFolder.lowercased()
                AdvisorVoice.shared.setCovered(store.mapaTapado)
            }
            .onChange(of: store.snapshot?.player.effectiveAdvisorVoiceFolder) { _, f in AdvisorVoice.shared.race = f?.lowercased() }
            .onChange(of: store.mapaTapado) { _, covered in AdvisorVoice.shared.setCovered(covered) }
            .onChange(of: store.sessionGeneration) { _, _ in AdvisorVoice.shared.stop() }
            .mooOnLeave { AdvisorVoice.shared.stop() }
    }
}
