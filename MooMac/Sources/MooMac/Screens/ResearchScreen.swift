import SwiftUI

/// Research: el árbol arriba y, abajo, el asesor, la tecnología en curso (o la que está bajo el mouse) y el plan.
/// Clic: investiga ahora y el resto del plan queda detrás. Shift+clic: la agrega al plan.
struct ResearchScreen: View {
    @ObservedObject var store: GameStore
    @ObservedObject private var search = GalaxySearchState.shared   // tecnología elegida en la búsqueda (⌘F)

    @State private var overview: ResearchOverviewDto?
    @State private var whole = false
    @State private var highlight = ResearchHighlightFilter.all
    @State private var query = ""
    @State private var hovered: String?
    /// Tecnología del detalle; nil: la buscada o la que está en curso.
    @State private var shown: String?
    @State private var overTree = false
    @State private var overDetail = false
    @State private var focus: String?
    @State private var added: String?
    /// Tecnología buscada: el detalle la muestra hasta pasar el mouse por otra.
    @State private var found: String?
    @State private var sending = false
    @State private var mentatFailed = false
    @State private var keys: Any?

    var body: some View {
        ZStack(alignment: .topLeading) {
            backdrop
            MooHeader(text: "Research").padding(.leading, 24).padding(.top, 58)
            toolbar.padding(.leading, 200).padding(.top, 60)
            if let ov = overview {
                TechTreeView(overview: ov, whole: whole, highlight: highlight, query: query, hovered: $hovered, inside: $overTree, focus: $focus, onClick: click)
                    .id(whole)
                    .offset(x: 24, y: 104)
                bottom(ov).mooEnter(1).offset(x: 24, y: 676)
            }
            MooDoneButton(escape: store.postTurnQueue.isEmpty) { store.closeScreen() }
                .frame(width: Moo.design.width - 24, height: Moo.design.height - 24, alignment: .bottomTrailing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            if !MooStyle.restyling { AudioManager.shared.play("CHOOSE_RESEARCH") }  // SWFEmpireBottomBar: sonido al abrir la pantalla
            // Z cambia de vista, salvo mientras se escribe en la búsqueda
            keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                guard e.charactersIgnoringModifiers?.lowercased() == "z", e.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                      !(e.window?.firstResponder is NSText), store.postTurnQueue.isEmpty, store.menuRoute == nil else { return e }
                whole.toggle()
                return nil
            }
        }
        .onDisappear { keys.map(NSEvent.removeMonitor); keys = nil }
        .onChange(of: search.focusTechKey, initial: true) { _, key in
            guard let key else { return }
            search.focusTechKey = nil
            whole = false
            find(key)
        }
        // El detalle espera un poco: ni las tarjetas que se cruzan camino a él lo cambian, ni vuelve a la actual hasta salir hacia otro lado
        .task(id: "\(hovered ?? ""):\(overTree || overDetail)") {
            if let hovered {
                try? await Task.sleep(for: .milliseconds(150))
                if !Task.isCancelled { shown = hovered; found = nil }
            } else if !overTree && !overDetail {
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled { shown = nil }
            }
        }
        .onChange(of: overview?.currentResearchKey) { _, _ in shown = nil }
        .advisorVoiceLifecycle(store: store)
        .task {
            let greet = !MooStyle.restyling
            await load()
            // StageResearchView.TriggerMentat: el asesor saluda al abrir (según haya o no tecnología en curso)
            if greet, !Task.isCancelled, let ov = overview { AdvisorVoice.shared.speak(.welcome(researching: ov.currentResearchKey != nil), store: store) }
        }
        .onChange(of: store.snapshot?.turn) { _, _ in Task { await load() } }
    }

    // MARK: - Barra de herramientas

    private var toolbar: some View {
        let matches = overview?.matches(highlight, query)
        return HStack(spacing: 14) {
            MooSegments(items: [.init(id: false, label: "Names"), .init(id: true, label: "Whole tree")], selection: $whole).mooTip("Switch view", key: "Z")
            MooCaps("Highlight")
            MooDropdown(title: "Highlight", options: ResearchHighlightFilter.allCases.map { ($0, $0.label) }, selection: $highlight).frame(width: 150)
            MooSearchField(placeholder: "Find a technology", text: $query, width: 220)
            Text(matches.map { $0.isEmpty ? "No technology found" : "\(Moo.plural($0.count, "technology", "technologies")) found" }
                 ?? "Click: research now  ·  Shift-click: add to the plan")
                .font(Moo.body(11)).foregroundStyle(Moo.textDim).padding(.leading, 8)
        }
    }

    // MARK: - Panel inferior

    private func bottom(_ ov: ResearchOverviewDto) -> some View {
        ZStack(alignment: .topLeading) {
            advisor(ov).frame(width: 230, height: 200).clipped()
            detail(ov).mooSwap(on: shown ?? found, x: 8).frame(width: MooStyle.glass ? 530 : 560, height: 178, alignment: .topLeading)
                .contentShape(Rectangle()).researchHover { overDetail = $0 }
                .offset(x: 254, y: 14)
            ResearchPlanPanel(overview: ov, hovered: $hovered, reveal: $added,
                              onMove: { key, to in send("research_plan_move", ["technologyKey": key, "to": to]) },
                              onRemove: { key in send("research_clear_queue", key.map { ["technologyKey": $0] } ?? [:]) },
                              onFind: { whole = false; find($0) })
                .frame(width: MooStyle.glass ? 350 : 396, height: 180).offset(x: MooStyle.glass ? 808 : 846, y: 10)
        }
        .frame(width: MooStyle.glass ? 1172 : 1258, height: 200, alignment: .topLeading)   // en «Glass» la esquina Done llega hasta el mapa: el panel termina antes
        .mooPanel()
    }

    /// Busto del asesor en 3D (el Mentat de la raza); sin modelo, su retrato.
    private func advisor(_ ov: ResearchOverviewDto) -> some View {
        ZStack {
            if !mentatFailed && ResearchMentat3D.available(store.snapshot?.player.effectiveAdvisorAssetFolder ?? "") {
                ResearchMentat3D(store: store, discover: false, bust: true, onFailure: { mentatFailed = true })
            } else {
                GameAssetImage(AssetCatalog.shared.image(relativePath: ov.advisorPortraitPath), fallback: "person.fill", color: Moo.textDim)
                    .scaledToFill().frame(width: 230, height: 200, alignment: .top)
            }
            LinearGradient(colors: [.clear, Moo.panel], startPoint: .init(x: 0.7, y: 0.5), endPoint: .trailing)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder private func detail(_ ov: ResearchOverviewDto) -> some View {
        if let n = ov.node(shown) ?? ov.node(found) ?? ov.node(ov.currentResearchKey) {
            let unlocks = n.unlocks
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    GameAssetImage(AssetCatalog.shared.image(relativePath: n.icon), fallback: "atom", color: Moo.textDim)
                        .scaledToFill().frame(width: 52, height: 52).clipShape(MooStyle.tile)
                        .overlay(MooStyle.tile.strokeBorder(ov.planned.contains(n.key) ? Moo.research : Moo.line, lineWidth: 1))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(n.name).font(Moo.title(20)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(1)
                            if n.state != "completed" { ForEach(n.advisorPicks, id: \.self, content: ResearchStar.init) }
                        }
                        Text(ov.status(n)).font(Moo.body(13)).foregroundStyle(n.state == "locked" ? Moo.textSoft : Moo.research)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 4) {
                        HStack(spacing: 5) {
                            GameAssetImage(ColonyIcon.image(ColonyIcon.research), fallback: "atom", color: Moo.research).frame(width: 14, height: 14)
                            Text(Moo.num(Int(n.cost))).font(Moo.body(13)).foregroundStyle(Moo.research)
                        }
                        if n.isBranched { Text(branchRule(ov, n)).font(Moo.body(11)).foregroundStyle(Moo.textSoft) }
                    }
                }
                bar(n).padding(.top, 8).padding(.bottom, 6)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 2), spacing: 0) {
                    ForEach(unlocks) { u in unlock(u, tag: u.choice && ov.branchRule != "all" && n.state != "completed", small: unlocks.count > 4) }
                }
            }
        } else {
            Text("Nothing is being researched").font(Moo.title(20)).textCase(.uppercase).foregroundStyle(Moo.text)
        }
    }

    private func branchRule(_ ov: ResearchOverviewDto, _ n: ResearchTechNodeDto) -> String {
        if ov.branchRule == "all" { return "Your race unlocks all of these" }
        if n.state == "completed" { return "Your race unlocked one of these" }
        return ov.branchRule == "random" ? "Unlocks one choice at random" : "Choose one to unlock on completion"
    }

    /// Avance hecho y, más oscuro, el que tendrá con los puntos de este turno.
    private func bar(_ n: ResearchTechNodeDto) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                MooStyle.bar.fill(Moo.track)
                if n.key == overview?.currentResearchKey { MooStyle.bar.fill(Moo.researchNext).frame(width: g.size.width * CGFloat(max(n.progress, n.projectedProgress))) }
                MooStyle.bar.fill(Moo.research).frame(width: g.size.width * CGFloat(n.state == "completed" ? 1 : n.progress))
            }
        }
        .frame(height: 6)
    }

    private func unlock(_ u: ResearchUnlock, tag: Bool, small: Bool) -> some View {
        let icon: CGFloat = small ? 24 : 28
        let name = HStack(spacing: 6) {
            Text(u.app.name).font(Moo.title(small ? 11 : 13)).textCase(.uppercase).foregroundStyle(u.missed ? Moo.textOff : Moo.text).lineLimit(2)
            if u.known { MooBadge(text: "Known") } else if tag { MooBadge(text: "Choice") }
        }
        return HStack(spacing: 10) {
            GameAssetImage(AssetCatalog.shared.image(relativePath: u.app.icon), fallback: "sparkles", color: Moo.textDim)
                .frame(width: icon, height: icon).opacity(u.missed ? 0.3 : u.known ? 0.6 : 1)
            // Un nombre de dos líneas en una fila baja deja los efectos para el tooltip
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 1) { name; effects(u, lines: small ? 1 : 2) }
                name
            }
            Spacer(minLength: 0)
        }
        .frame(height: small ? 35 : 52)
        .overlay(alignment: .bottom) { Rectangle().fill(Moo.lineRow).frame(height: 1) }
        .contentShape(Rectangle())
        .mooTip { u.app.tip }
    }

    /// Efectos reales y mantención; sin efectos en los datos del juego, su descripción.
    private func effects(_ u: ResearchUnlock, lines: Int) -> some View {
        let color = u.missed ? Moo.textOff : Moo.textSoft, effects = u.app.effects
        return HStack(spacing: 10) {
            if effects.isEmpty {
                Text(u.app.plainDescription).font(Moo.body(11)).foregroundStyle(u.missed ? Moo.textOff : Moo.textDim)
            } else {
                PostTurnRichText(runs: effects, fontSize: 11, weight: .regular, defaultColor: color, iconSize: 13)
            }
            if let upkeep = u.app.upkeep {
                PostTurnRichText(runs: upkeep, fontSize: 11, weight: .regular, defaultColor: color, iconSize: 13).fixedSize()
            }
        }
        .lineLimit(lines)
    }

    private var backdrop: some View {
        ZStack {
            Moo.space
            if let bg = AssetCatalog.shared.swf("TechTree", 348) {
                Image(nsImage: bg).resizable().scaledToFill().overlay(Moo.space.opacity(0.55))
            }
        }
        .mooStageFill()
        .allowsHitTesting(false)
    }

    // MARK: - Órdenes

    private func click(_ n: ResearchTechNodeDto) {
        guard n.state != "completed" else { return AudioManager.shared.click() }
        if ClickHarness.shiftDown { send("research_queue_path", ["technologyKey": n.key], chosen: true, adding: n.key) }
        else if n.key != overview?.currentResearchKey { send("research_select", ["technologyKey": n.key], chosen: true) }
    }

    private func find(_ key: String) { found = key; hovered = nil; shown = nil; focus = key }

    private func show(_ ov: ResearchOverviewDto) {
        overview = ov
        store.researchOverview = ov
    }

    /// Abre al momento con la última vista de esta partida y la actualiza por detrás.
    private func load() async {
        let last = overview == nil ? store.researchOverview : nil
        if let last { overview = last }
        let session = store.sessionGeneration
        do {
            let ov: ResearchOverviewDto = try await store.client.call("research_get_overview")
            guard session == store.sessionGeneration else { return }
            show(ov)
            // El árbol se abrió en la tecnología anterior
            if let last, last.currentResearchKey != ov.currentResearchKey, found == nil { focus = ov.currentResearchKey }
        } catch { if session == store.sessionGeneration { store.errorMessage = error.localizedDescription } }
    }

    /// Orden sobre el plan: el servidor devuelve el árbol completo ya actualizado. Con `chosen` suena la elección y habla el asesor.
    private func send(_ method: String, _ params: [String: Any], chosen: Bool = false, adding: String? = nil) {
        guard !sending else { return }
        sending = true
        let session = store.sessionGeneration
        Task {
            defer { sending = false }
            do {
                let ov: ResearchOverviewDto = try await store.client.call(method, params: params)
                guard session == store.sessionGeneration else { return }
                show(ov)
                added = adding
                if chosen {
                    AudioManager.shared.play("RESEARCH_SELECTION")
                    // El RPC puede terminar con la pantalla ya cerrada: entonces no habla
                    if store.screen == .research { AdvisorVoice.shared.speak(.chosen, store: store) }
                }
                await store.refreshGalaxy()
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }
}
