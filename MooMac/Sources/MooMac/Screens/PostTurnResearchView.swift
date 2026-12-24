import SwiftUI

// MARK: - Investigación terminada (SWFResearchComplete) y elección de rama (SWFResearchSelectBranch)

struct PostTurnResearchView: View {
    @ObservedObject var store: GameStore
    let research: MpResearchCompletedDto
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedAppIndex: Int = 0
    @State private var hoveredAppIndex: Int?
    @State private var hoveredBranchIndex: Int?
    @State private var isSelectingBranch = false

    // Estado de animaciones de descubrimiento (StageResearchView + ResearchComplete.swf)
    @State private var startDate = Date()
    @State private var appSwitchDate: Date?
    @State private var isAutoCycling = true
    /// Mouse sobre la lista o el detalle: no cambia de ítem solo.
    @State private var reading = false
    @State private var failedMentatRaces: Set<String> = []

    /// Hay Mentat 3D extraído (y sano) para la raza propia (si no, el retrato 2D y el proyector dibujado).
    private var mentat3D: Bool {
        let folder = store.snapshot?.player.effectiveAdvisorAssetFolder ?? ""
        return !failedMentatRaces.contains(folder.lowercased()) && ResearchMentat3D.available(folder)
    }

    private var selectedApp: MpResearchAppDto? {
        guard !research.apps.isEmpty else { return nil }
        return research.apps[min(selectedAppIndex, research.apps.count - 1)]
    }

    var body: some View {
        let disabled = MooAnim.disabled(reduceMotion: reduceMotion)
        let frozen = ResearchAnimCurve.debugFrozenTime
        // Un menú opaco (Cargar, menú principal) tapa la pantalla sin desmontarla: los relojes se detienen
        let covered = store.mapaTapado

        TimelineView(.animation(paused: disabled || frozen != nil || covered)) { timeline in
            let elapsed: Double? = {
                if disabled { return nil }
                if let frozen { return frozen }
                return max(0, timeline.date.timeIntervalSince(startDate))
            }()
            let appElapsed: Double? = {
                guard let elapsed else { return nil }
                guard let sw = appSwitchDate, frozen == nil else { return elapsed }
                return max(0, timeline.date.timeIntervalSince(sw))
            }()

            ZStack(alignment: .topLeading) {
                // El holograma es translúcido: sin fondo propio se veía NEXT TURN a través del asesor
                Color(hex: "#010810").mooStageFill()
                // Asesor 3D (Mentat) con el escenario del juego: fondo, proyector y cámara de level19 (DiscoverPos)
                if mentat3D {
                    let raceKey = (store.snapshot?.player.effectiveAdvisorAssetFolder ?? "").lowercased()
                    ResearchMentat3D(store: store, discover: true, onFailure: {
                        failedMentatRaces.insert(raceKey)
                    })
                    .mooStageFill()
                } else {
                    researchLabBackdrop(elapsed: elapsed)
                }

                if research.needsBranchSelection && !research.branchChoices.isEmpty {
                    branchSelectionBody(elapsed: elapsed)
                } else {
                    researchCompleteBody(elapsed: elapsed, appElapsed: appElapsed)
                }

                // Velo BlackFade de entrada (StageResearchView.OnStageEnabled -> blackFade.Reset)
                if let elapsed {
                    let fadeP = ResearchAnimCurve.easeOutCubic(ResearchAnimCurve.progress(elapsed, delay: 0.0, duration: 0.42))
                    let veil = (1.0 - fadeP) * 0.94
                    if veil > 0.002 {
                        Color(hex: "#010810")
                            .opacity(veil)
                            .mooStageFill()
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(width: Moo.design.width, height: Moo.design.height)
            .contentShape(Rectangle())
        }
        .onAppear {
            startDate = Date()
            appSwitchDate = nil
            isAutoCycling = true
            // Sonido de tecnología descubierta (deduplicado en 0,1 s con el aviso del turno)
            AudioManager.shared.play("NOTIFICATION_RESEARCH_COMPLETE")
            // El asesor de la raza propia habla (StageResearchView.TriggerMentat): rama por elegir o tecnología nueva según su origen
            AdvisorVoice.shared.speak(research.needsBranchSelection ? .selectUpgrade : .newTech(origin: research.origin), store: store)
        }
        // Elegida la rama (misma pantalla, otro estado): ahora sí el aviso de tecnología nueva
        .onChange(of: research.needsBranchSelection) { was, needs in
            if was && !needs { AdvisorVoice.shared.speak(.newTech(origin: research.origin), store: store) }
        }
        .advisorVoiceLifecycle(store: store)
        // ResearchComplete.swf::OnEnterFrame — rota automáticamente entre desbloqueos cada 6 s hasta que el jugador haga clic
        .task(id: "\(research.id):\(isAutoCycling):\(research.needsBranchSelection):\(covered):\(reading)") {
            guard !covered, !reading,
                  !research.needsBranchSelection,
                  research.apps.count > 1,
                  isAutoCycling,
                  !MooAnim.disabled(reduceMotion: reduceMotion),
                  ResearchAnimCurve.debugFrozenTime == nil else { return }
            while !Task.isCancelled && isAutoCycling {
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled, isAutoCycling, research.apps.count > 1 else { break }
                selectedAppIndex = (selectedAppIndex + 1) % research.apps.count
                appSwitchDate = Date()
            }
        }
    }

    // MARK: - Fondo del laboratorio científico

    private func researchLabBackdrop(elapsed: Double?) -> some View {
        let glowP = ResearchAnimCurve.easeOutCubic(ResearchAnimCurve.progress(elapsed, delay: 0.06, duration: 0.52))
        let pulse = elapsed.map { 0.92 + 0.08 * sin($0 * 2.2) } ?? 1.0

        return ZStack {
            LinearGradient(
                colors: [Color(hex: "#020B13"), Color(hex: "#041B29"), Color(hex: "#020E18")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Brillo ambiental azul-cyan superior derecho
            RadialGradient(
                colors: [Color(hex: "#166282").opacity(0.28 * glowP), Color.clear],
                center: UnitPoint(x: 0.82, y: 0.14),
                startRadius: 20,
                endRadius: 420
            )

            // Resplandor cyan del proyector holográfico en la parte inferior central
            RadialGradient(
                colors: [
                    Color(hex: "#00D8FF").opacity(0.34 * glowP * pulse),
                    Color(hex: "#007BA8").opacity(0.15 * glowP),
                    Color.clear
                ],
                center: UnitPoint(x: 0.50, y: 0.84),
                startRadius: 15,
                endRadius: 360
            )

            // Bokeh hexagonal tenue flotando en el laboratorio
            ResearchLabBokehCanvas(elapsed: elapsed, variant: .complete)
        }
        .mooStageFill()
        .allowsHitTesting(false)
    }

    // MARK: - Pantalla Research Complete (36_research_complete.png / 37_research_complete_item2.png)

    private func researchCompleteBody(elapsed: Double?, appElapsed: Double?) -> some View {
        let headerP = ResearchAnimCurve.easeOutQuint(ResearchAnimCurve.progress(elapsed, delay: 0.18, duration: 0.48))
        let titleSweepRaw = ResearchAnimCurve.progress(elapsed, delay: 0.28, duration: 0.52)
        let titleSweepAlpha = elapsed == nil ? 0.0 : ResearchAnimCurve.bell(titleSweepRaw) * 0.65
        let detailBaseP = ResearchAnimCurve.easeOutCubic(ResearchAnimCurve.progress(elapsed, delay: 0.42, duration: 0.44))
        let detailSwitchP: Double = {
            guard let appElapsed, let elapsed, appElapsed < elapsed else { return 1.0 }
            return ResearchAnimCurve.easeOutCubic(ResearchAnimCurve.progress(appElapsed, delay: 0.0, duration: 0.28))
        }()
        let detailP = detailBaseP * detailSwitchP
        let bottomP = ResearchAnimCurve.easeOutCubic(ResearchAnimCurve.progress(elapsed, delay: 0.46, duration: 0.40))

        return ZStack(alignment: .topLeading) {
            // Proyector holográfico central animado (anillos rotando, plasma cyan, estelas y materialización)
            if let app = selectedApp {
                ResearchHologramStage(app: app, elapsed: elapsed, appElapsed: appElapsed, projector3D: mentat3D)
                    .allowsHitTesting(false)
            }

            // Consejero científico a la derecha (retrato de la raza del jugador)
            if !mentat3D {
                advisorPortrait
                    .researchAdvisorMotion(side: .right, elapsed: elapsed)
                    .position(x: 1155, y: 448)
                    .allowsHitTesting(false)
            }

            // Columna izquierda: título, lista de aplicaciones y detalle de la elegida
            VStack(alignment: .leading, spacing: 0) {
                // Cabecera: ⁝ RESEARCH COMPLETE! + subtítulo + TECH NAME
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        PostTurnDoubleMarker(size: 22)
                        Text(research.title.uppercased())
                            .font(Moo.title(26))
                            .foregroundStyle(.white)
                            .overlay {
                                if titleSweepAlpha > 0.002 {
                                    GeometryReader { geo in
                                        let x = -60 + (geo.size.width + 120) * CGFloat(titleSweepRaw)
                                        LinearGradient(
                                            colors: [.clear, Color(hex: "#9BFCFF").opacity(titleSweepAlpha), .clear],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                        .frame(width: 68)
                                        .offset(x: x)
                                    }
                                    .mask(
                                        Text(research.title.uppercased())
                                            .font(Moo.title(26))
                                    )
                                    .allowsHitTesting(false)
                                }
                            }
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(research.subtitle)
                            .font(Moo.body(11))
                            .foregroundStyle(Color(hex: "#C5D0D5"))
                        Text(research.techName.uppercased())
                            .font(Moo.body(11))
                            .foregroundStyle(Color(hex: "#D2DCE0"))
                    }
                    .padding(.leading, 13)
                }
                .opacity(headerP)
                .offset(x: CGFloat(1 - headerP) * -24)

                VStack(alignment: .leading, spacing: 0) {
                    // Lista de desbloqueos (apps) con entrada escalonada
                    appsList(elapsed: elapsed)

                    // Detalle del ítem seleccionado: BONUS, COSTS, DESCRIPTION
                    if let app = selectedApp {
                        appDetailPanel(app)
                            .padding(.top, 22)
                            .opacity(detailP)
                            .offset(y: CGFloat(1 - detailP) * 14)
                    }
                }
                .contentShape(Rectangle())
                .researchHover { reading = $0 }
                .padding(.top, 24)

                Spacer(minLength: 0)
            }
            .frame(width: 290, height: 772, alignment: .topLeading)
            .position(x: 24 + 145, y: 58 + 386)

            // Botones abajo a la derecha, como en las demás pantallas
            HStack(spacing: 8) {
                if research.shipUpgradesAvailable {
                    MooButton("Update your blueprints", size: .large) {
                        guard store.frontAcceptsInput else { return }
                        AudioManager.shared.play("RESEARCH_UPGRADE")
                        Task {
                            await store.dismissPostTurn(PostTurnItem.research(research).id)
                            store.open(.shipDesign)
                        }
                    }
                }
                MooButton("Continue", .primary, size: .large, key: .return, action: close)
                    .background { Button("", action: close).keyboardShortcut(.escape, modifiers: []).opacity(0) }
            }
            .frame(width: 1416, height: 872, alignment: .bottomTrailing)
            .opacity(bottomP)
            .offset(y: CGFloat(1 - bottomP) * 14)
        }
    }

    private func close() {
        guard store.frontAcceptsInput else { return }
        Task { await store.dismissPostTurn(PostTurnItem.research(research).id) }
    }

    private func appsList(elapsed: Double?) -> some View {
        let selectAnim = MooAnim.disabled(reduceMotion: reduceMotion)
            ? nil
            : Animation.easeOut(duration: 0.35)

        let content = VStack(spacing: 1) {
            ForEach(Array(research.apps.enumerated()), id: \.element.id) { idx, app in
                let isSelected = idx == selectedAppIndex
                let isHovered = hoveredAppIndex == idx
                let rowP = ResearchAnimCurve.easeOutCubic(
                    ResearchAnimCurve.progress(elapsed, delay: 0.28 + Double(idx) * 0.065, duration: 0.38)
                )

                Button {
                    isAutoCycling = false
                    if selectedAppIndex != idx {
                        selectedAppIndex = idx
                        appSwitchDate = Date()
                    }
                    // CompleteResearchButton (ResearchComplete.swf): clickSoundKey = "RESEARCH_SELECTION"
                    AudioManager.shared.play("RESEARCH_SELECTION")
                } label: {
                    ZStack(alignment: .bottom) {
                        if isSelected {
                            LinearGradient(
                                colors: [Color(hex: "#074345"), Color(hex: "#0A5859")],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        } else {
                            Color(hex: isHovered ? "#08343B" : "#052229")
                        }

                        if !MooStyle.on {
                            Rectangle()
                                .fill(isSelected ? Moo.tealText : Color(hex: "#14575B"))
                                .frame(height: isSelected ? 2 : 1)
                        }

                        HStack(spacing: 12) {
                            GameAssetImage(
                                AssetCatalog.shared.image(relativePath: app.icon),
                                fallback: "atom",
                                color: Moo.tealText
                            )
                            .frame(width: 28, height: 28)

                            Text(app.name.uppercased())
                                .font(Moo.title(13))
                                .foregroundStyle(isSelected ? .white : Color(hex: "#DCE4E8"))
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)

                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(width: 290, height: 53)
                    .mooClip()
                    .overlay { if MooStyle.on { MooStyle.tile.strokeBorder(isSelected ? Moo.tealText : Color(hex: "#14575B"), lineWidth: 1) } }
                    .contentShape(Rectangle())
                    .animation(selectAnim, value: isSelected)
                    .animation(MooAnim.hover(reduceMotion), value: isHovered)
                }
                .buttonStyle(.plain)
                .opacity(rowP)
                .offset(x: CGFloat(1 - rowP) * -20)
                .onHover { hovering in
                    hoveredAppIndex = hovering ? idx : (hoveredAppIndex == idx ? nil : hoveredAppIndex)
                }
            }
        }

        return Group {
            if research.apps.count > 5 {
                ScrollView(.vertical, showsIndicators: false) { content }
                    .frame(height: 274)
            } else {
                content
            }
        }
    }

    private func appDetailPanel(_ app: MpResearchAppDto) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(app.name.uppercased())
                .font(Moo.title(16))
                .foregroundStyle(.white)
                .padding(.bottom, 10)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    if !app.positiveRuns.isEmpty {
                        detailSectionHeader("BONUS")
                        ForEach(Array(app.positiveRuns.enumerated()), id: \.offset) { idx, runs in
                            statLine(runs: runs, showDivider: idx < app.positiveRuns.count - 1)
                        }
                    }

                    if !app.negativeRuns.isEmpty {
                        detailSectionHeader("COSTS")
                            .padding(.top, app.positiveRuns.isEmpty ? 0 : 12)
                        ForEach(Array(app.negativeRuns.enumerated()), id: \.offset) { idx, runs in
                            statLine(runs: runs, showDivider: idx < app.negativeRuns.count - 1)
                        }
                    }

                    if !app.descriptionRuns.isEmpty || !app.description.isEmpty {
                        detailSectionHeader("DESCRIPTION")
                            .padding(.top, (!app.positiveRuns.isEmpty || !app.negativeRuns.isEmpty) ? 12 : 0)
                        PostTurnRichText(
                            runs: app.descriptionRuns,
                            fallbackText: app.description,
                            fontSize: 11,
                            weight: .regular,
                            defaultColor: Color(hex: "#A8B4BA")
                        )
                        .lineSpacing(2.5)
                        .padding(.top, 7)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func detailSectionHeader(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            PostTurnSectionLabel(text: title, fontSize: 13)
            Rectangle()
                .fill(Color(hex: "#166267"))
                .frame(height: 1)
        }
    }

    private func statLine(runs: [MpRunDto], showDivider: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PostTurnRichText(
                runs: runs.asUpkeep,
                fontSize: 11.5,
                weight: .semibold,
                defaultColor: Color(white: 0.92),
                iconSize: 14
            )
            .padding(.vertical, 4.5)
            if showDivider {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 1)
            }
        }
    }

    // MARK: - Consejero

    private var advisorPortrait: some View {
        let folder = store.snapshot?.player.raceAssetFolder ?? "MEKLAR"
        let img = AssetCatalog.shared.image(relativePath: "assets/advisor/\(folder)/advisor_portrait/PORTRAIT.png")
        return Group {
            if let img {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 520, height: 540)
                    .shadow(color: Color.black.opacity(0.70), radius: 24, y: 10)
            }
        }
    }

    // MARK: - Selección de rama (SWFResearchSelectBranch)

    private func branchSelectionBody(elapsed: Double?) -> some View {
        let heading = research.branchTitle.isEmpty
            ? "\(research.techName) research completed!"
            : research.branchTitle
        let headerP = ResearchAnimCurve.easeOutQuint(ResearchAnimCurve.progress(elapsed, delay: 0.14, duration: 0.44))

        return VStack(spacing: 0) {
            // Cabecera centrada debajo de la barra superior
            VStack(spacing: 6) {
                HStack(spacing: 9) {
                    PostTurnDoubleMarker(size: 24)
                    Text(heading.uppercased())
                        .font(Moo.title(25))
                        .foregroundStyle(.white)
                }
                Text("Choose one of the following technologies to unlock.")
                    .font(Moo.body(13))
                    .foregroundStyle(Color(hex: "#B8C8CE"))
            }
            .padding(.top, 76)
            .opacity(headerP)
            .offset(y: CGFloat(1 - headerP) * -14)

            Spacer(minLength: 24)

            // Una tarjeta por cada rama disponible con entrada escalonada
            HStack(alignment: .top, spacing: 26) {
                ForEach(Array(research.branchChoices.enumerated()), id: \.element.id) { idx, choice in
                    branchChoiceCard(choice, index: idx, elapsed: elapsed)
                }
            }
            .padding(.horizontal, 40)

            Spacer(minLength: 30)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func branchChoiceCard(_ choice: MpResearchBranchDto, index: Int, elapsed: Double?) -> some View {
        let app = choice.app
        let isHovered = hoveredBranchIndex == choice.branchIndex
        let detailImg = AssetCatalog.shared.image(relativePath: app.detailIcon)
            ?? AssetCatalog.shared.image(relativePath: app.icon)
        let cardP = ResearchAnimCurve.easeOutQuint(
            ResearchAnimCurve.progress(elapsed, delay: 0.22 + Double(index) * 0.09, duration: 0.48)
        )

        return VStack(alignment: .leading, spacing: 0) {
            // Barra superior cyan al pasar el mouse
            Rectangle()
                .fill(isHovered ? Moo.tealText : Color(hex: "#165C63"))
                .frame(height: isHovered ? 2 : 1)

            // Imagen + anillo holográfico + nombre del desbloqueo de esta rama
            VStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [Color(hex: "#00D8FF").opacity(isHovered ? 0.34 : 0.24), Color.clear],
                                center: .center,
                                startRadius: 8,
                                endRadius: 72
                            )
                        )
                        .frame(width: 140, height: 140)
                    ResearchBranchHoloRing(elapsed: elapsed, isHovered: isHovered)
                        .frame(width: 136, height: 136)
                    GameAssetImage(detailImg, fallback: "atom", color: Moo.tealText)
                        .frame(width: 112, height: 112)
                        .shadow(color: Color(hex: "#00D8FF").opacity(isHovered ? 0.65 : 0.45), radius: 14)
                }
                .padding(.top, 14)

                HStack(spacing: 9) {
                    GameAssetImage(
                        AssetCatalog.shared.image(relativePath: app.icon),
                        fallback: "atom",
                        color: Moo.tealText
                    )
                    .frame(width: 24, height: 24)
                    Text(app.name.uppercased())
                        .font(Moo.title(16))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
            }
            .padding(.bottom, 12)

            // Detalles de bonus, costos y descripción
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    if !app.positiveRuns.isEmpty {
                        detailSectionHeader("BONUS")
                        ForEach(Array(app.positiveRuns.enumerated()), id: \.offset) { idx, runs in
                            statLine(runs: runs, showDivider: idx < app.positiveRuns.count - 1)
                        }
                    }
                    if !app.negativeRuns.isEmpty {
                        detailSectionHeader("COSTS")
                            .padding(.top, app.positiveRuns.isEmpty ? 0 : 10)
                        ForEach(Array(app.negativeRuns.enumerated()), id: \.offset) { idx, runs in
                            statLine(runs: runs, showDivider: idx < app.negativeRuns.count - 1)
                        }
                    }
                    if !app.descriptionRuns.isEmpty || !app.description.isEmpty {
                        detailSectionHeader("DESCRIPTION")
                            .padding(.top, (!app.positiveRuns.isEmpty || !app.negativeRuns.isEmpty) ? 10 : 0)
                        PostTurnRichText(
                            runs: app.descriptionRuns,
                            fallbackText: app.description,
                            fontSize: 11,
                            weight: .regular,
                            defaultColor: Color(hex: "#A8B4BA")
                        )
                        .lineSpacing(2.5)
                        .padding(.top, 6)
                    }
                }
                .padding(.horizontal, 18)
            }
            .frame(maxHeight: 280)

            Spacer(minLength: 12)

            // Botón SELECT para elegir esta rama
            HStack {
                Spacer()
                MooButton("Select", .primary) {
                    AudioManager.shared.play("RESEARCH_SELECTION")
                    isSelectingBranch = true
                    Task {
                        await store.selectResearchBranch(
                            techKey: research.techKey,
                            branch: choice.branchIndex,
                            notificationId: research.notificationId
                        )
                        isSelectingBranch = false
                    }
                }
                .disabled(isSelectingBranch)
                Spacer()
            }
            .padding(.bottom, 18)
        }
        .frame(width: 340, height: 550)
        .background(Color(hex: isHovered ? "#072832" : "#051C24").opacity(0.94))
        .mooClip(MooStyle.tile(MooStyle.panel))
        .overlay(MooStyle.tile(MooStyle.panel).stroke(isHovered ? Moo.tealText.opacity(0.85) : Color(hex: "#155961"), lineWidth: 1))
        .scaleEffect(0.95 + 0.05 * cardP)
        .opacity(cardP)
        .offset(y: CGFloat(1 - cardP) * 24)
        .animation(MooAnim.hover(reduceMotion), value: isHovered)
        .onHover { hovering in
            hoveredBranchIndex = hovering ? choice.branchIndex : (hoveredBranchIndex == choice.branchIndex ? nil : hoveredBranchIndex)
        }
    }
}
