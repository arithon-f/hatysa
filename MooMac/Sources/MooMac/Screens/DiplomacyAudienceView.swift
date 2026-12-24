import AVFoundation
import SwiftUI

/// Voz de una frase del líder (audience_voice, GameSession.Voces.cs): clip del índice de audio, estado del Animator que la
/// actúa y retardo de la voz en segundos.
struct AudienceVoiceDto: Decodable {
    let clip: String
    let state: String
    let delay: Double
    let eventKey: String
    let typeKey: String

    /// Espera de la voz en segundos, siempre finita y en [0, 10]: la tabla de sincronía trae adelantos (−1 cuadro en
    /// Gnolam 14) y un negativo convertido a UInt64 para Task.sleep cierra la app. Un adelanto cuenta como espera cero.
    var safeDelay: Double {
        // Solo para pruebas: MOO_VOZ_RETARDO=<s> fuerza el retardo de toda voz (p. ej. -0.0333 de Gnolam 14, o nan)
        let d = ProcessInfo.processInfo.environment["MOO_VOZ_RETARDO"].flatMap(Double.init) ?? delay
        return d.isFinite ? min(max(d, 0), 10) : 0
    }

    /// Duración del clip extraído (tools/extraer_personajes.py --voces); 2,5 s si no está.
    static func duration(_ clip: String) -> Double {
        let url = URL(fileURLWithPath: MooPaths.extracted).appendingPathComponent("audio/\(clip).m4a")
        return (try? AVAudioPlayer(contentsOf: url))?.duration ?? 2.5
    }
}

/// Audiencia con el líder de otra raza: conversar, comerciar, advertir, romper tratados o declarar la guerra. También la
/// usan las propuestas de la IA (AiDiplomacyAudienceScreen) y la reacción a un ataque (WarConfirmPopup).
struct DiplomacyAudienceView: View {
    @ObservedObject var store: GameStore
    let targetCivId: Int
    let onClose: () -> Void
    /// Audiencia de reacción: lo que dice el líder, qué pasó y solo GOODBYE.
    var initialDialog: String? = nil
    var notice: String? = nil
    var exitOnly: Bool = false
    /// Abre directo en la mesa de negociación (PROPOSE DEAL de Races).
    var startTrading: Bool = false
    /// Propuesta de la IA al jugador: barra con su trato y DECLINE / COUNTER / ACCEPT; luego solo GOODBYE.
    var aiProposal: AiDiplomacyDto? = nil
    var onAiAnswer: ((Bool) async -> AiDiplomacyAnswerDto?)? = nil
    var onAiCounter: ((TradeDraft) async -> AiDiplomacyAnswerDto?)? = nil

    /// Prisionero con el que llega la mesa (Negotiate de Espionage): `give` si lo tienes tú.
    var startPrisoner: (give: Bool, agentId: Int)? = nil

    private enum Mode: Equatable { case main, trade, warn, breakTreaty }
    private enum Popup: Equatable {
        case war
        case breakTreaty(DiplomacyActiveTreatyDto)
        static func == (a: Popup, b: Popup) -> Bool {
            switch (a, b) {
            case (.war, .war): return true
            case (.breakTreaty(let x), .breakTreaty(let y)): return x.id == y.id
            default: return false
            }
        }
    }

    @State private var audience: DiplomacyAudienceStateDto?
    /// Razones de la disposición del líder (diplomacy_civ_details).
    @State private var civDetails: DiplomacyCivDetailsDto?
    @State private var showReasons = false
    @State private var dialogText: String = ""
    @State private var mode: Mode = .main
    @State private var popup: Popup?
    @State private var showInfoPanel: Bool = true
    @State private var isSending: Bool = false
    @State private var aiAnswered: Bool = false
    /// La IA cerró la audiencia (hangUp): ya se despidió y solo queda salir.
    @State private var hungUp = false
    /// Un modo recién abierto ignora los clics y las teclas un instante: nada se responde con el impulso del clic anterior.
    @State private var armed = false
    /// Error de diplomacy_get_audience: la audiencia muestra reintento y salida en vez de cargar para siempre.
    @State private var loadError: String?
    @State private var loadAttempt = 0
    /// Razas cuyo modelo 3D falló al armarse en esta audiencia: vuelven al retrato 2D.
    @State private var failed3D: Set<String> = []
    /// Frase que actúa el líder (clip de habla del Animator) y contador para distinguir dos frases iguales.
    @State private var speech: CharacterSpeech?
    @State private var speechCount = 0
    /// GOODBYE ya pedido: el líder se despide y la audiencia se cierra al terminar (un segundo clic cierra de inmediato).
    @State private var leaving = false
    /// Solo las audiencias abiertas fuera de `postTurnQueue` (DiplomacyScreen, reacción de combate) ocultan y restauran la barra.
    @State private var managesTopBar = false

    @Environment(\.mooStageSize) private var stage
    @State private var draft = TradeDraft()
    @State private var draftRevision = 0
    @State private var verdict: TradeVerdict?

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Fondo: la sala propia de la raza la dibuja la escena 3D (race_<raza>_audience); el puente genérico queda
            // para el retrato 2D (MOO_DIPLO_3D=0 o modelo dañado)
            if uses3D {
                Color.black.mooStageFill()
            } else {
                bridgeBackdrop
            }

            if let aud = audience {
                if uses3D {
                    DiplomacyCharacter3D(raceFolder: aud.targetRaceFolder,
                                         tone: DiplomacyCharacter3D.tone(label: aud.dispositionToneLabel, atWar: aud.isAtWar),
                                         onFailure: { failed3D.insert(aud.targetRaceFolder) },
                                         room: true, speech: speech)
                        // La sala está pintada para 16:10: en una ventana más ancha crece desde arriba y lo que sobra queda bajo la franja oscura
                        .frame(width: stage.width, height: max(stage.height, stage.width / 1.6))
                        .frame(width: stage.width, height: stage.height, alignment: .top)
                        .clipped()
                        .mooStageFill()
                        .allowsHitTesting(false)
                } else {
                    leaderCenterpiece(aud)
                }

                LinearGradient(stops: mode == .trade || !MooStyle.glass ? [.init(color: Moo.space, location: 0), .init(color: Moo.space, location: 0.26), .init(color: .clear, location: 0.42)]
                               : [.init(color: Moo.space.opacity(0.9), location: 0), .init(color: Moo.space.opacity(0.35), location: 0.2), .init(color: .clear, location: 0.36)],
                               startPoint: .bottom, endPoint: .top)
                    .mooStageFill()
                    .allowsHitTesting(false)

                topRightInfo(aud)
                    .frame(width: 1426, alignment: .trailing)
                    .padding(.top, 12 + DisplayManager.shared.menuBarInset)   // sin bordes, bajo la barra de menús del Mac

                if mode == .trade {
                    DiplomacyTradeTable(audience: aud, draft: $draft, verdict: verdict, busy: isSending, countering: aiPending, revision: draftRevision,
                                        onBack: { tap { mode = .main } },
                                        onAsk: { tap { send { await askFeedback() } } },
                                        onPropose: { tap { send { await propose() } } })
                } else {
                    bottomBar(aud).offset(x: 120, y: 706)
                }

                // Encima de la mesa: las razones se despliegan bajo el diálogo
                topLeftDialog(aud)
                    .padding(.leading, 14)
                    .padding(.top, 27 + DisplayManager.shared.menuBarInset)

                switch popup {
                case .war:
                    DiplomacyWarPopup(raceName: aud.targetName, treaties: aud.activeTreaties) { yes in
                        popup = nil
                        if yes { order("diplomacy_declare_war") }
                    }
                case .breakTreaty(let t):
                    MooPopup(title: "\(t.breakLabel)?", headerFill: Moo.dangerWell, onCancel: { popup = nil }) {
                        // FE_CONFIRM_BROKEDEALITEM del original
                        Text("This will worsen their disposition toward you.")
                    } buttons: {
                        MooButton("Cancel", key: .escape) { popup = nil }
                        MooButton(t.breakLabel, .confirmDanger) {
                            popup = nil
                            order("diplomacy_break_treaty", ["dealId": t.dealId, "typeKey": t.typeKey])
                        }
                    }
                case nil: EmptyView()
                }
            } else if let loadError {
                loadFailedPanel(loadError)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            appearSession = store.sessionGeneration
            if store.postTurnQueue.isEmpty {
                managesTopBar = true
                store.hideTopBar = true
            } else {
                managesTopBar = false
            }
            if startTrading || ProcessInfo.processInfo.environment["MOO_DIPLO_NEGOTIATIONS"] == "1" {
                draft = TradeDrafts.load(targetCivId, store)
                mode = .trade
            }
        }
        // Cierre por cualquier camino (también el cambio de pantalla): la frase y la despedida en espera no arrancan después
        .mooOnLeave {
            gone = true
            if popup != nil { store.modalPopupOpen = false }
            if managesTopBar {
                managesTopBar = false
                if store.postTurnQueue.isEmpty {
                    store.hideTopBar = false
                }
            }
            invalidateVoices()   // corta la voz propia (por su token), no la del asesor de la pantalla siguiente
            AudioManager.shared.audienceEnded()
        }
        .onChange(of: mode == .trade && audience != nil) { _, open in if open { seedDraft() } }
        .mooWhileShown(popup != nil) { store.modalPopupOpen = $0 }
        .onChange(of: store.modalPopupOpen) { _, open in if !open { popup = nil } }
        .onChange(of: dialogText) { _, text in speak(text) }
        // Bajo un menú opaco (Cargar, menú principal) la voz y los temporizadores se pausan; se reanudan solo si la
        // audiencia sigue siendo la misma (como GnnScreen)
        .onChange(of: coveredByMenu) { _, covered in
            fputs("[voz] menú \(covered ? "encima: voz y esperas en pausa" : "fuera: se reanudan")\n", stderr)
            if covered {
                if let t = voiceToken { AudioManager.shared.pauseVoice(token: t) }
            } else if let t = voiceToken, audience != nil, !closed, appearSession == store.sessionGeneration {
                AudioManager.shared.resumeVoice(token: t)
            }
        }
        .task(id: loadAttempt) {
            await loadAudience()
            // Si la vista se cerró durante la carga, no se reabre la mesa ni vuelve la música de la audiencia
            guard !Task.isCancelled, !gone, let a = audience else { return }
            // Música de la raza según el tono y su ambiente (AudioManager.swift): antes de esperar otra RPC, o al cerrar la vista en ese lapso quedaría sonando
            AudioManager.shared.audienceStarted(raceFolder: a.targetRaceFolder, tone: a.dispositionToneLabel)
            await loadCivDetails()
        }
        .task(id: "\(mode)|\(audience == nil)|\(aiAnswered)") {
            armed = false
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { armed = true }
        }
        // Opinión de la IA sobre el trato mientras se arma (la misma consulta del botón; no cambia nada en la partida)
        .task(id: VerdictKey(draft: draft, trading: mode == .trade, loaded: audience != nil)) {
            if !aiPending { TradeDrafts.save(draft, targetCivId, store) }
            verdict = nil
            guard mode == .trade, audience != nil, !draft.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let r = try? await feedback(), !Task.isCancelled else { return }
            verdict = TradeVerdict(r, draft: draft, symmetric: symmetricKeys)
        }
    }

    /// La mesa llega con lo que ya debe estar: en guerra, la paz (como el original, pero se puede quitar) y el prisionero pedido.
    private func seedDraft() {
        guard let aud = audience, !aiPending else { return }
        var d = draft
        // Lo que se dejó a medias puede ya no ofrecerse (guerra, créditos gastados, prisionero liberado)
        func still(_ picks: [TradePick], give: Bool) -> [TradePick] {
            let rows = TradeRow.rows(aud, give: give).filter { !$0.off }
            return picks.compactMap { p in
                guard let r = rows.first(where: { $0.matches(p) }) else { return nil }
                return r.max > 0 ? TradePick(typeKey: p.typeKey, param: min(p.param ?? 1, r.max)) : p
            }
        }
        d.give = still(d.give, give: true)
        d.get = still(d.get, give: false)
        if d.isEmpty, aud.isAtWar, aud.demandOptions.contains(where: { $0.typeKey == "cease_fire" && $0.available }) {
            d.get = [TradePick(typeKey: "cease_fire")]
        }
        if let p = startPrisoner, (p.give ? aud.offerOptions : aud.demandOptions)
            .contains(where: { $0.typeKey == "prisoner_exchange" && $0.available && $0.choices.contains { $0.id == p.agentId } }) {
            let pick = TradePick(typeKey: "prisoner_exchange", param: p.agentId)
            var side = p.give ? d.give : d.get
            side.removeAll { $0.typeKey == pick.typeKey }
            side.append(pick)
            if p.give { d.give = side } else { d.get = side }
        }
        guard d != draft else { return }
        draft = d
        draftRevision += 1   // las listas se rehacen con lo elegido arriba
    }

    private struct VerdictKey: Equatable { let draft: TradeDraft; let trading: Bool; let loaded: Bool }

    /// La propuesta de la IA sigue esperando respuesta.
    private var aiPending: Bool { aiProposal?.needsResponse == true && !aiAnswered }
    private var onlyGoodbye: Bool { exitOnly || hungUp || (aiProposal != nil && !aiPending) }

    private func tap(_ op: () -> Void) { if armed { op() } }

    // MARK: - Carga fallida

    /// Sin estado de audiencia no hay controles: se ofrece RETRY y la salida que corresponde. Una propuesta de la IA
    /// que exige respuesta no se descarta al salir: queda pendiente y solo se responde a propósito.
    private func loadFailedPanel(_ message: String) -> some View {
        MooPopup(title: "The audience could not be opened", onCancel: {}) {
            VStack(alignment: .leading, spacing: 10) {
                Text(message).foregroundStyle(Moo.danger).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                if let p = aiProposal, aiPending {
                    Text(p.sentences(nil).joined(separator: " ")).foregroundStyle(Moo.text).fixedSize(horizontal: false, vertical: true)
                    Text("Their proposal awaits your reply.")
                }
            }
        } buttons: {
            if aiPending {
                MooButton("Decline") { send { await answerAi(false) } }
                MooButton("Accept") { send { await answerAi(true) } }
            } else {
                MooButton("Goodbye", key: .escape) { closeNow() }
            }
            MooButton("Retry", .primary) {
                loadError = nil
                loadAttempt += 1
            }
        }
    }

    // MARK: - Fondo del puente espacial 

    private var bridgeBackdrop: some View {
        let raceColor = audience.map { Color(hex: $0.targetColorHex) } ?? Moo.cyan
        return ZStack {
            // Espacio exterior con nebulosa azul fría
            LinearGradient(
                colors: [Color(hex: "#091322"), Color(hex: "#14273E"), Color(hex: "#070C14")],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            // Estrellas tenues en el cielo exterior
            Canvas { ctx, size in
                let stars: [(CGFloat, CGFloat, CGFloat)] = [
                    (0.08, 0.25, 1.4), (0.14, 0.32, 1.1), (0.39, 0.28, 1.6), (0.44, 0.36, 1.2),
                    (0.55, 0.30, 1.5), (0.61, 0.42, 1.1), (0.76, 0.31, 1.4), (0.83, 0.26, 1.8),
                    (0.91, 0.38, 1.2), (0.68, 0.50, 1.3), (0.88, 0.48, 1.0), (0.48, 0.54, 1.2)
                ]
                for (rx, ry, r) in stars {
                    let rect = CGRect(x: size.width * rx, y: size.height * ry, width: r * 2, height: r * 2)
                    ctx.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.45)))
                }
            }
            .ignoresSafeArea()

            // Planeta gigante detrás del ventanal izquierdo con halo atmosférico brillante
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color(hex: "#78DCFF").opacity(0.48), Color(hex: "#1E85C8").opacity(0.18), Color.clear],
                            center: .center,
                            startRadius: 210,
                            endRadius: 310
                        )
                    )
                    .frame(width: 620, height: 620)
                if let globe = AssetCatalog.shared.planetGlobe(biomeKey: "biome_terran") {
                    Image(nsImage: globe)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 500, height: 500)
                        .opacity(0.75)
                }
            }
            .position(x: 195, y: 470)

            // Arquitectura metálica del puente espacial y pantallas holográficas (fiel a 11)
            Canvas { ctx, size in
                let w = size.width
                let h = size.height

                // Columna central entre ventanales con luz vertical azul (integrada de techo a piso)
                let pillar = CGRect(x: 912, y: 150, width: 118, height: 530)
                ctx.fill(Path(pillar), with: .linearGradient(
                    Gradient(colors: [Color(hex: "#121A24"), Color(hex: "#27384A"), Color(hex: "#101822")]),
                    startPoint: CGPoint(x: pillar.minX, y: pillar.minY),
                    endPoint: CGPoint(x: pillar.maxX, y: pillar.minY)
                ))
                let lightStrip = RoundedRectangle(cornerRadius: 8).path(in: CGRect(x: 965, y: 265, width: 12, height: 225))
                ctx.fill(lightStrip, with: .color(Color(hex: "#78D8FF").opacity(0.42)))

                // Mamparo superior metálico con arco suave (dibujado encima de la columna)
                var ceiling = Path()
                ceiling.move(to: .zero)
                ceiling.addLine(to: CGPoint(x: w, y: 0))
                ceiling.addLine(to: CGPoint(x: w, y: h * 0.23))
                ceiling.addQuadCurve(to: CGPoint(x: 0, y: h * 0.22), control: CGPoint(x: w * 0.5, y: h * 0.14))
                ceiling.closeSubpath()
                ctx.fill(ceiling, with: .linearGradient(
                    Gradient(colors: [Color(hex: "#0D131C"), Color(hex: "#232F3D").opacity(0.95)]),
                    startPoint: .zero, endPoint: CGPoint(x: 0, y: h * 0.24)
                ))
                ctx.stroke(ceiling, with: .color(Color(hex: "#587288").opacity(0.45)), lineWidth: 2)

                // Marcos biselados de ventanales
                let w1 = RoundedRectangle(cornerRadius: 56).path(in: CGRect(x: -40, y: 205, width: 935, height: 430))
                ctx.stroke(w1, with: .color(Color(hex: "#1F2E3E")), lineWidth: 16)
                ctx.stroke(w1, with: .color(Color(hex: "#76BCD8").opacity(0.32)), lineWidth: 2)

                let w2 = RoundedRectangle(cornerRadius: 56).path(in: CGRect(x: 1042, y: 198, width: 430, height: 435))
                ctx.stroke(w2, with: .color(Color(hex: "#1F2E3E")), lineWidth: 16)
                ctx.stroke(w2, with: .color(Color(hex: "#76BCD8").opacity(0.32)), lineWidth: 2)

                // Holograma de esfera de navegación en el ventanal derecho (como en 11_diplomacy_audience.png)
                let holoCenter = CGPoint(x: 1225, y: 472)
                for r in [44.0, 74.0] {
                    let circ = Path(ellipseIn: CGRect(x: holoCenter.x - r, y: holoCenter.y - r, width: r * 2, height: r * 2))
                    ctx.stroke(circ, with: .color(Color(hex: "#45B8E6").opacity(0.18)), lineWidth: 1)
                }
                let merid = Path(ellipseIn: CGRect(x: holoCenter.x - 32, y: holoCenter.y - 74, width: 64, height: 148))
                ctx.stroke(merid, with: .color(Color(hex: "#45B8E6").opacity(0.16)), lineWidth: 1)

                // Piso metálico oscuro del puente
                var floor = Path()
                floor.move(to: CGPoint(x: 0, y: h * 0.72))
                floor.addLine(to: CGPoint(x: w, y: h * 0.67))
                floor.addLine(to: CGPoint(x: w, y: h))
                floor.addLine(to: CGPoint(x: 0, y: h))
                floor.closeSubpath()
                ctx.fill(floor, with: .linearGradient(
                    Gradient(colors: [Color(hex: "#101824").opacity(0.95), Color(hex: "#06090F")]),
                    startPoint: CGPoint(x: 0, y: h * 0.67), endPoint: CGPoint(x: 0, y: h)
                ))

                // Consola derecha con pantalla holográfica inclinada
                var console = Path()
                console.move(to: CGPoint(x: w * 0.67, y: h * 0.69))
                console.addLine(to: CGPoint(x: w, y: h * 0.65))
                console.addLine(to: CGPoint(x: w, y: h * 0.81))
                console.addLine(to: CGPoint(x: w * 0.66, y: h * 0.75))
                console.closeSubpath()
                ctx.fill(console, with: .linearGradient(
                    Gradient(colors: [Color(hex: "#182738").opacity(0.92), Color(hex: "#0C141E").opacity(0.96)]),
                    startPoint: CGPoint(x: w * 0.67, y: h * 0.66),
                    endPoint: CGPoint(x: w, y: h * 0.80)
                ))
                ctx.stroke(console, with: .color(raceColor.opacity(0.45)), lineWidth: 1.5)
            }
            .ignoresSafeArea()

            // Resplandor suave en el color de la raza detrás del líder
            RadialGradient(
                colors: [raceColor.opacity(0.22), Color.clear],
                center: UnitPoint(x: 0.40, y: 0.56),
                startRadius: 20,
                endRadius: 340
            )
            .ignoresSafeArea()
        }
        .mooStageFill()
    }

    // MARK: - Líder al centro (600×1000 recortado transparente)

    private func leaderCenterpiece(_ aud: DiplomacyAudienceStateDto) -> some View {
        GameAssetImage(
            AssetCatalog.shared.image(relativePath: aud.targetBigPortraitPath)
                ?? AssetCatalog.shared.racePortrait(folder: aud.targetRaceFolder),
            fallback: "person.fill",
            color: Color(hex: aud.targetColorHex)
        )
        .frame(width: 530, height: 800)
        .shadow(color: Color.black.opacity(0.75), radius: 28, y: 12)
        .position(x: 548, y: 518)
    }

    // MARK: - Arriba izquierda: disposición y lo que dice el líder

    private func topLeftDialog(_ aud: DiplomacyAudienceStateDto) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                showReasons.toggle()
                if showReasons { Task { await loadCivDetails() } }
            } label: {
                HStack(spacing: 10) {
                    MooLabel("Disposition")
                    Image(systemName: "info.circle").font(.system(size: 11)).foregroundStyle(Moo.accent)
                    DiplomacyMoodBar(disposition: aud.disposition, width: 148)
                    Text(aud.dispositionToneLabel).font(Moo.body(13, weight: .bold)).foregroundStyle(DiplomacyMoodBar.tone(aud.disposition))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 8) {
                Text("\(aud.leaderName) says:").font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text)
                Text(dialogText.isEmpty ? aud.greetingText : dialogText)
                    .font(Moo.body(13)).foregroundStyle(Moo.text)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 42, alignment: .center)
                Text(aud.diplomaticStatusLabel.uppercased()).font(Moo.title(13))
                    .foregroundStyle(Self.statusColor(aud.diplomaticStatus))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, MooStyle.inset)
            .padding(.vertical, 10)
            .frame(width: 368, alignment: .leading)
            .modifier(AudiencePanel(solid: 0.86))

            if showReasons {
                VStack(alignment: .leading, spacing: 0) {
                    MooLabel("Disposition").padding(.bottom, 6)
                    if let r = civDetails?.dispositionReasons {
                        if r.isEmpty { Text("No diplomatic modifiers yet.").font(Moo.body(13)).foregroundStyle(Moo.textSoft) }
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(Array(r.sorted { abs($0.value) > abs($1.value) }.enumerated()), id: \.offset) { DiplomacyReasonRow(reason: $1, weighted: true) }
                            }
                        }
                        .scrollIndicators(.never)
                        .frame(height: min(320, CGFloat(r.count) * 34))
                    }
                }
                .padding(.horizontal, MooStyle.inset).padding(.vertical, 12)
                .frame(width: 368, alignment: .leading)
                .mooPanel(floating: true)
            }
        }
    }

    static func statusColor(_ status: String) -> Color {
        switch status.uppercased() {
        case "ATWAR": return Moo.danger
        case "ALLIED", "PEACE", "TRUCE": return Moo.positive
        default: return Moo.textSoft
        }
    }

    // MARK: - Arriba derecha: Show Info y lo que se sabe de ellos

    private func topRightInfo(_ aud: DiplomacyAudienceStateDto) -> some View {
        let gone = aud.diplomaticStatusLabel == "Eliminated"   // la despedida: ya no hay imperio que espiar
        return VStack(alignment: .trailing, spacing: 6) {
            if !gone { MooCheckbox("Show info", isOn: showInfoPanel) { showInfoPanel.toggle() } }
            if showInfoPanel, !gone {
                VStack(alignment: .leading, spacing: 0) {
                    infoRow("Capital", aud.capitalName.uppercased())
                    infoRow("Known colonies", Moo.num(aud.knownColoniesCount))
                    infoRow("Known fleets", Moo.num(aud.knownFleetsCount))
                    let treaties = DiplomacyActiveTreatyDto.summary(aud.activeTreaties)
                    infoRow("Treaties", treaties.isEmpty ? "None" : treaties.joined(separator: ", "))
                    if aud.hasClassifiedInfo {
                        infoRow("Population", Moo.num(aud.totalPopulation))
                        infoRow("Marines", Moo.num(aud.totalMarines))
                        infoRow("Credits", "\(Moo.num(aud.targetCredits)) BC")
                    } else {
                        Text("Open an embassy or send a spy to learn their population, marines and credits.")
                            .font(Moo.body(11)).foregroundStyle(Moo.textSoft)
                            .fixedSize(horizontal: false, vertical: true).padding(.vertical, 8)
                    }
                }
                .padding(.horizontal, MooStyle.inset)
                .padding(.vertical, 6)
                .frame(width: 364, alignment: .leading)
                .modifier(AudiencePanel(solid: 0.86))
            }
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).font(Moo.body(13)).foregroundStyle(Moo.textSoft).fixedSize()
            Spacer(minLength: 0)
            Text(value).font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text)
                .multilineTextAlignment(.trailing).lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 5)
        .overlay(alignment: .bottom) { Rectangle().fill(Moo.line).frame(height: 1) }
    }

    // MARK: - Barra bajo el líder

    /// Mide lo que mide su contenido: una propuesta o una lista de opciones la ensanchan; con botones o un aviso, se achica alrededor de ellos.
    private func bottomBar(_ aud: DiplomacyAudienceStateDto) -> some View {
        let wide = aiPending || (!onlyGoodbye && mode != .main)
        return HStack(spacing: 26) {
            HStack(spacing: 14) {
                GameAssetImage(AssetCatalog.shared.image(relativePath: aud.targetLogoPath) ?? AssetCatalog.shared.raceLogo(folder: aud.targetRaceFolder), fallback: "hexagon")
                    .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(aud.targetName.uppercased()).font(Moo.title(20)).raceText(Moo.race(aud.targetColorHex))
                    Text("\(aud.leaderName) · \(aud.diplomaticStatusLabel)").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                }
                .lineLimit(1)
            }
            // Junto a un texto mide lo de siempre; sola, lo que pida el nombre
            .frame(minWidth: 210, maxWidth: wide ? 210 : nil, alignment: .leading)
            .fixedSize(horizontal: !wide, vertical: true)
            barContent(aud)
        }
        .padding(.horizontal, 26).padding(.vertical, 20)
        .frame(width: wide ? 1200 : nil)
        .fixedSize(horizontal: !wide, vertical: true)
        .modifier(AudiencePanel(solid: nil))
        .frame(width: 1200, height: 150, alignment: .bottom)
    }

    @ViewBuilder private func barContent(_ aud: DiplomacyAudienceStateDto) -> some View {
        if let p = aiProposal, aiPending {
            barText(p.sentences(aud).joined(separator: " "), p.meaning(aud), warning: p.description)
            HStack(spacing: 8) {
                // Sin teclas: una propuesta nunca se responde con el Return o el Esc de la pantalla anterior
                MooButton("Decline", size: .large) { tap { send { await answerAi(false) } } }
                if p.canCounter == true, onAiCounter != nil {
                    MooButton("Counter", size: .large) { tap { openCounter(p) } }
                }
                MooButton("Accept", .primary, size: .large) { tap { send { await answerAi(true) } } }
            }
            .disabled(isSending)
        } else if onlyGoodbye {
            if let notice, !notice.isEmpty {
                Text(notice).font(Moo.title(20)).foregroundStyle(Moo.text).lineLimit(3).frame(width: notice.count > 48 ? 560 : nil, alignment: .leading)
            }
            MooButton("Goodbye", size: .large, key: .escape) { tap { closeNow() } }
        } else {
            switch mode {
            case .warn:
                choices("Choose a warning", aud.declarations, label: \.label) { d in
                    order("diplomacy_send_declaration", ["declarationKey": d.key])
                } off: { $0.available ? nil : $0.unavailableReason } help: { $0.description }
            case .breakTreaty:
                choices("Choose a treaty to end", aud.breakableTreaties, label: \.breakLabel) { popup = .breakTreaty($0) }
                    off: { _ in nil } help: { $0.description }
            default:
                HStack(spacing: 8) {
                    if aud.canDeclareWar { MooButton("Declare war", .danger, size: .large) { tap { popup = .war } } }
                    if !aud.breakableTreaties.isEmpty { MooButton("End treaty", size: .large) { tap { mode = .breakTreaty } } }
                    if !aud.isAtWar, !aud.declarations.isEmpty { MooButton("Warn them", size: .large) { tap { mode = .warn } } }
                    MooButton("Propose deal", .primary, size: .large) {
                        tap {
                            draft = TradeDrafts.load(targetCivId, store)
                            mode = .trade
                        }
                    }
                }
                .disabled(isSending || leaving)
                Button { tap { sayGoodbye() } } label: { HStack(spacing: 10) { Text("Goodbye"); MooKeycap("esc") } }
                    .buttonStyle(.moo(.secondary, .large))
                    .keyboardShortcut(popup == nil ? KeyboardShortcut(.escape, modifiers: []) : nil)
            }
        }
    }

    private func barText(_ title: String, _ text: String, warning: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(Moo.title(20)).foregroundStyle(Moo.text).lineLimit(2).minimumScaleFactor(0.8)
            if !text.isEmpty { Text(text).font(Moo.body(13)).foregroundStyle(Moo.textSoft).lineLimit(3) }
            if !warning.isEmpty { Text(warning).font(Moo.body(13)).foregroundStyle(Moo.danger).lineLimit(2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(text)
    }

    private func choices<T: Identifiable>(_ title: String, _ list: [T], label: KeyPath<T, String>, _ pick: @escaping (T) -> Void,
                                          off: @escaping (T) -> String?, help: @escaping (T) -> String) -> some View {
        HStack(spacing: 26) {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(Moo.title(16)).foregroundStyle(Moo.text)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(list) { item in
                        let reason = off(item)
                        Button { tap { pick(item) } } label: { Text(item[keyPath: label]) }
                            .buttonStyle(.moo(.secondary, expand: true)).disabled(reason != nil || isSending)
                            .help(reason ?? help(item))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { tap { mode = .main } } label: { HStack(spacing: 10) { Text("Back"); MooKeycap("esc") } }
                .buttonStyle(.moo(.secondary, .large))
                .keyboardShortcut(popup == nil ? KeyboardShortcut(.escape, modifiers: []) : nil)
        }
    }

    // MARK: - Órdenes

    private var symmetricKeys: Set<String> { Set((audience?.demandOptions ?? []).filter(\.isSymmetric).map(\.typeKey)) }

    /// Guerra, advertencia o fin de un tratado: el líder reacciona y la audiencia vuelve al comienzo.
    private func order(_ method: String, _ extra: [String: Any] = [:]) {
        send {
            do {
                let res: DiplomacyAudienceActionResultDto = try await store.client.call(method, params: extra.merging(["targetCivId": targetCivId]) { $1 })
                show(res)
                mode = .main
                await store.refreshGalaxy()
                await loadCivDetails()
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    private func show(_ res: DiplomacyAudienceActionResultDto) {
        audience = res.audience
        dialogText = res.responseText
        if res.hangUp == true { hungUp = true; mode = .main }
    }

    private func feedback() async throws -> MpFeedbackResult {
        try await store.requestDealFeedback(targetCivId: targetCivId, offers: TradeDraft.payload(draft.give), demands: TradeDraft.payload(draft.get))
    }

    /// WHAT WOULD THEY WANT?: el líder contesta y, si cambió el trato, su versión queda en la mesa.
    private func askFeedback() async {
        do {
            let r = try await feedback()
            guard r.responded else { return }   // sin respuesta no hay rechazo: se conservan el trato y el diálogo
            audience = r.audience
            if !r.responseText.isEmpty { dialogText = r.responseText }
            guard r.dealUpdated else { return }
            let sym = symmetricKeys
            func picks(_ items: [MpDealItemDto]) -> [TradePick] {
                var out: [TradePick] = []
                for i in items {
                    let p = TradePick(typeKey: i.typeKey, param: i.param > 0 || (i.param == 0 && hasChoices(i.typeKey)) ? i.param : nil)
                    if !out.contains(p) { out.append(p) }
                }
                return out
            }
            let give = picks(r.offers), get = picks(r.demands)
            draft = TradeDraft(give: give.filter { !sym.contains($0.typeKey) },
                               get: get + give.filter { sym.contains($0.typeKey) && !get.contains($0) })
            draftRevision += 1
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func hasChoices(_ key: String) -> Bool {
        ((audience?.offerOptions ?? []) + (audience?.demandOptions ?? [])).contains { $0.typeKey == key && !$0.choices.isEmpty }
    }

    private func propose() async {
        if aiPending {
            guard let res = await onAiCounter?(draft) else { return }
            finishAi(res)
            return
        }
        do {
            let res: DiplomacyAudienceActionResultDto = try await store.client.call("diplomacy_propose_deal", params: [
                "targetCivId": targetCivId, "offers": TradeDraft.payload(draft.give), "demands": TradeDraft.payload(draft.get)
            ])
            show(res)
            if res.accepted {
                draft = TradeDraft()
                TradeDrafts.save(draft, targetCivId, store)
                mode = .main
            }
            await store.refreshGalaxy()
            await loadCivDetails()
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    // MARK: - Propuesta de la IA (AiDiplomacyAudienceScreen)

    private func openCounter(_ p: AiDiplomacyDto) {
        func pick(_ i: AiDiplomacyItemDto) -> TradePick {
            let numeric = ["credits_payment", "long_term_payment", "gmf_shares_exchange"].contains(i.typeKey) || i.typeKey.hasPrefix("resource:")
            return TradePick(typeKey: i.typeKey, param: numeric || hasChoices(i.typeKey) ? i.param : nil)
        }
        draft = TradeDraft(give: p.demand.filter { $0.symmetric != true }.map(pick),
                           get: p.offer.map(pick) + p.demand.filter { $0.symmetric == true }.map(pick))
        mode = .trade
    }

    private func answerAi(_ accept: Bool) async {
        guard let res = await onAiAnswer?(accept) else { return }
        finishAi(res)
    }

    /// Respondida la propuesta, el líder reacciona y la audiencia queda solo con GOODBYE.
    private func finishAi(_ res: AiDiplomacyAnswerDto) {
        if let a = res.audience { audience = a }
        dialogText = res.reactionText
        aiAnswered = true
        loadError = nil
        mode = .main
    }

    /// Un solo envío a la vez: el bloqueo se toma antes de crear la Task (dos clics seguidos no alcanzan a pasar
    /// el guard ambos) y se libera al terminar.
    private func send(_ op: @escaping () async -> Void) {
        guard !isSending else { return }
        isSending = true
        Task {
            defer { isSending = false }
            await op()
        }
    }

    // MARK: - Voz y gesto del líder

    /// Líder 3D (con su sala) o retrato 2D sobre el puente genérico. Antes de cargar la audiencia ya se sabe si hay 3D.
    private var uses3D: Bool {
        guard DiplomacyCharacter3D.enabled else { return false }
        guard let aud = audience else { return true }
        return !failed3D.contains(aud.targetRaceFolder) && DiplomacyCharacter3D.available(aud.targetRaceFolder)
    }

    /// Cada frase del líder trae su voz y su gesto (AudienceEvent: soundFile y animatorState, registrados por el servidor
    /// al elegir el texto, GameSession.Voces.cs). El gesto empieza ya y la voz después de su retardo
    /// (<Raza>AudienceAudioSync.csv), como AudienceCharacterController.
    private func speak(_ raw: String) {
        cancelPhrase()   // la frase anterior (su espera y su voz) deja de valer en cuanto cambia el texto
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let stamp = phraseStamp, session = store.sessionGeneration
        let live = { phraseLive(stamp, session) }
        phraseTask = Task {
            var voice = voiceCache[text]
            if voice == nil {
                voice = try? await store.client.call("audience_voice", params: ["text": text], as: AudienceVoiceDto.self)
            }
            // Si mientras tanto cambió la frase, se cerró la audiencia o cambió la sesión, esta no se actúa
            guard live(), dialogText.trimmingCharacters(in: .whitespacesAndNewlines) == text else { return }
            guard let voice else {
                fputs("[voz] sin voz para «\(text.prefix(60))»\n", stderr)
                return
            }
            speechCount += 1
            let id = speechCount
            speech = CharacterSpeech(id: id, state: voice.state)
            gestureTask = Task { await playGesture(voice.state, isLive: live) }
            fputs("[voz] \(voice.eventKey)/\(voice.typeKey) → \(voice.clip) (gesto \(voice.state), retardo \(String(format: "%.2f", voice.safeDelay)) s)\n", stderr)
            guard await waitVisible(voice.safeDelay, isLive: live), id == speechCount else { return }
            voiceToken = AudioManager.shared.playVoice(voice.clip)
        }
    }

    /// Pasos, alas, armadura… del gesto, en su instante (los PlayAudio del clip). Sin líder 3D o sin animaciones no hay gesto que sonorizar.
    private func playGesture(_ state: String, isLive: @escaping () -> Bool) async {
        guard uses3D, !MooAnim.disabled(), let race = audience?.targetRaceFolder else { return }
        var now = 0.0
        for s in CharacterGesture.all(race)[state.lowercased()]?.sounds ?? [] {
            guard await waitVisible(s.at - now, isLive: isLive) else { return }
            now = s.at
            AudioManager.shared.play(s.key, params: [race])
        }
    }

    /// Voces ya conocidas por texto (la despedida llega con la suya).
    @State private var voiceCache: [String: AudienceVoiceDto] = [:]
    @State private var closed = false
    @State private var gone = false
    /// Una tarea cancelable para la frase y otra para la despedida; cada una con su marca de identidad, que sube al
    /// invalidarlas (texto nuevo, cierre, cambio de pantalla).
    @State private var phraseTask: Task<Void, Never>?
    @State private var gestureTask: Task<Void, Never>?
    @State private var goodbyeTask: Task<Void, Never>?
    @State private var phraseStamp = 0
    @State private var goodbyeStamp = 0
    /// La voz que suena en AudioManager es de esta audiencia (solo entonces se pausa, se reanuda o se corta).
    @State private var voiceToken: Int?
    /// sessionGeneration al aparecer: otra sesión (Cargar, partida nueva) invalida todo lo pendiente.
    @State private var appearSession = 0

    /// Cualquier menú o carga por encima (también el menú de pausa y su LEAVE GAME): la voz y las esperas se detienen.
    private var coveredByMenu: Bool {
        store.menuRoute != nil || store.loadingOverlay != nil
    }

    private func phraseLive(_ stamp: Int, _ session: Int) -> Bool {
        !Task.isCancelled && stamp == phraseStamp && session == store.sessionGeneration && audience != nil && !closed
    }

    private func goodbyeLive(_ stamp: Int, _ session: Int) -> Bool {
        !Task.isCancelled && stamp == goodbyeStamp && session == store.sessionGeneration && audience != nil && !closed
    }

    /// Espera `seconds` de audiencia visible: bajo un menú opaco el tiempo no corre. false si la espera se canceló o
    /// dejó de valer (se comprueba cancelación, identidad y visibilidad al terminar).
    private func waitVisible(_ seconds: Double, isLive: @escaping () -> Bool) async -> Bool {
        var remaining = seconds.isFinite ? max(0, seconds) : 0
        while remaining > 0 || coveredByMenu {
            guard isLive() else { return false }
            let step = remaining > 0 ? min(0.05, remaining) : 0.05
            try? await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
            if !coveredByMenu { remaining -= step }
        }
        return isLive()
    }

    private func cancelPhrase() {
        phraseStamp += 1
        phraseTask?.cancel()
        phraseTask = nil
        gestureTask?.cancel()
        if let t = voiceToken { AudioManager.shared.stopVoice(token: t); voiceToken = nil }
    }

    /// Invalida la frase y la despedida pendientes (y corta la voz propia).
    private func invalidateVoices() {
        cancelPhrase()
        goodbyeStamp += 1
        goodbyeTask?.cancel()
        goodbyeTask = nil
    }

    private func closeOnce() {
        guard !closed else { return }
        closed = true
        fputs("[voz] audiencia cerrada\n", stderr)
        invalidateVoices()
        onClose()
    }

    /// Cierre directo (GOODBYE de las reacciones y de la IA, que no tienen despedida): sin dejar voces en espera.
    private func closeNow() {
        fputs("[voz] audiencia cerrada (directo)\n", stderr)
        invalidateVoices()
        onClose()
    }

    /// GOODBYE: el líder se despide (AUDIENCE_END_SESSION) y la audiencia se cierra al terminar la frase, como el original
    /// con la IA. Sin frase de despedida, o con el segundo clic, se cierra de inmediato.
    private func sayGoodbye() {
        guard !leaving, audience != nil else { closeOnce(); return }
        leaving = true
        goodbyeStamp += 1
        let stamp = goodbyeStamp, session = store.sessionGeneration
        let live = { goodbyeLive(stamp, session) }
        goodbyeTask = Task {
            struct Goodbye: Decodable { let text: String; let voice: AudienceVoiceDto? }
            let g = try? await store.client.call("audience_goodbye", params: ["targetCivId": targetCivId], as: Goodbye.self)
            guard live() else { return }   // cerrada o cambiada de sesión mientras llegaba: no se cierra otra audiencia
            guard let g, !g.text.isEmpty, let v = g.voice else { closeOnce(); return }
            voiceCache[g.text.trimmingCharacters(in: .whitespacesAndNewlines)] = v
            dialogText = g.text   // onChange → speak
            let wait = min(6, v.safeDelay + AudienceVoiceDto.duration(v.clip) + 0.4)
            fputs("[voz] despedida: cierre en \(String(format: "%.1f", wait)) s\n", stderr)
            guard await waitVisible(wait, isLive: live) else { return }
            closeOnce()
        }
    }

    private func loadAudience() async {
        do {
            // Solo para pruebas: MOO_DIPLO_FAIL_LOAD=1 hace fallar la primera carga (estado de error con RETRY)
            if loadAttempt == 0, ProcessInfo.processInfo.environment["MOO_DIPLO_FAIL_LOAD"] == "1" {
                throw NSError(domain: "MooMac", code: 1, userInfo: [NSLocalizedDescriptionKey: "Simulated load failure (MOO_DIPLO_FAIL_LOAD)."])
            }
            let res: DiplomacyAudienceStateDto = try await store.client.call("diplomacy_get_audience", params: [
                "targetCivId": targetCivId
            ])
            guard !Task.isCancelled else { return }
            audience = res
            dialogText = initialDialog ?? res.greetingText
            loadError = nil
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }

    private func loadCivDetails() async {
        guard let det = try? await store.fetchDiplomacyCivDetails(civId: targetCivId), !Task.isCancelled else { return }
        civDetails = det
    }
}

/// Panel de la audiencia: en «Glass», casi transparente para que se vea la sala; en los otros estilos, `solid` o el panel de siempre.
struct AudiencePanel: ViewModifier {
    let solid: Double?
    func body(content: Content) -> some View {
        let shape = MooStyle.tile(MooStyle.panel)
        if MooStyle.glass { content.clipShape(shape).background { GlassPane(shape: shape, fill: Glass.sheer) } }
        else if let solid { content.background(Moo.space.opacity(solid), in: shape) }
        else { content.mooPanel(floating: true) }
    }
}
