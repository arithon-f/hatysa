import AppKit
import SwiftUI

/// Pantalla de colonia: cifras y opciones arriba, los colonos por tarea en el centro, la cola y lo construible abajo,
/// y el planeta a la derecha. Construir y desmantelar se hacen en la misma página.
struct ColonyScreen: View {
    @ObservedObject var store: GameStore
    let colonyId: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var view: ColonyViewDto?
    @State private var loadError: String?
    @State private var info: [String: ColonyItemInfoDto] = [:]
    @State private var tips: ColonyTipsDto?
    /// Sube con cada cambio de la colonia: el efecto de los edificios se vuelve a medir.
    @State private var version = 0
    @State private var window: Window?
    @State private var workerDrag: WorkerDrag?
    @State private var preview: ColonyMovePreviewDto?
    @State private var movePending = false   // no se arrastra con la vista vieja mientras el servidor mueve
    @State private var buildDrag: (icon: String, at: CGPoint)?
    /// Un segundo clic dentro del intervalo de doble clic no cancela el elemento que se corrió a ese lugar.
    @State private var lastCancel = Date.distantPast

    private enum Window { case rename, templates, scrap(ColonyStructureDto) }

    @StateObject private var arrivals = ColonyArrivals()

    private struct WorkerDrag {
        let from: Int
        let tile: Int
        let slots: [ColonyWorkerSlotDto]
        let start: CGPoint      // identifica el gesto: si cambia, es un arrastre nuevo
        var at: CGPoint
        var over: Int?
        var bulk: Bool { slots.count > 1 }
    }

    /// Lo que define una vista previa: se pide una vez por fila de destino.
    private struct PreviewKey: Equatable { let from, tile, to: Int; let bulk: Bool }

    /// Pestaña, búsqueda y orden de la lista de construcción: siguen al pasar de colonia con las flechas y se olvidan al salir.
    private var list: Binding<MooListState> { Binding(get: { store.lists["colony"] ?? MooListState(sort: MooSort(key: "", ascending: true)) }, set: { store.lists["colony"] = $0 }) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if !MooStyle.glass { colonySpaceBackdrop }   // en «Glass» se ve el mapa desenfocado de ContentView
            if let v = view {
                giantPlanet(PlanetSpin.skin(v.biomeKey, v.planetId))
                if MooStyle.glass {   // apaga el borde brillante del planeta detrás de las cifras de los puestos
                    LinearGradient(stops: [.init(color: Color(hex: "#040A16").opacity(0.80), location: 0.40), .init(color: .clear, location: 0.80)], startPoint: .leading, endPoint: .trailing)
                        .mask(LinearGradient(stops: [.init(color: .black, location: 0.42), .init(color: .clear, location: 0.66)], startPoint: .top, endPoint: .bottom))
                        .mooStageFill().allowsHitTesting(false)
                }
                ColonyTraffic(people: v.population, room: v.maxPopulation, seed: v.planetId, paused: store.menuRoute != nil || !store.postTurnQueue.isEmpty)
                content(v)
                windowLayer(v)
            } else if let loadError {
                MooEmptyState(title: "This colony could not be opened", text: loadError, button: "Back") { store.closeColony() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: "\(colonyId)-\(store.snapshot?.turn ?? 0)") { await reload() }
        .task(id: version) {
            guard version > 0 else { return }
            if version > 1 { try? await Task.sleep(for: .milliseconds(250)) }   // varias órdenes seguidas: una sola medición
            if !Task.isCancelled, let i = try? await store.colonyItemsInfo(colonyId) { info = i }
        }
        .task(id: previewKey) {
            preview = nil
            guard let k = previewKey else { return }
            let p = try? await store.colonyMovePreview(colonyId, from: k.from, tile: k.tile, to: k.to, bulk: k.bulk)
            if !Task.isCancelled { preview = p }
        }
        .onAppear {
            // NEXT TURN en «CHOOSE PRODUCTION»: la lista ya está en la página, abierta en lo construible
            if store.consumeColonyBuildRequest(colonyId) { store.lists["colony"] = nil }
        }
        .mooWhileShown(window != nil) { store.modalPopupOpen = $0 }
        .onChange(of: store.modalPopupOpen) { _, open in if !open { window = nil } }
        .mooOnLeave { store.modalPopupOpen = false }
    }

    // MARK: - Fondo Espacial y Planeta Gigante

    // Sin private: PlanetInfoScreen reutiliza el fondo y el planeta (no usan estado de la pantalla)
    var colonySpaceBackdrop: some View {
        GeometryReader { geo in
            ZStack {
                Color(hex: "#02060E")

                if let sky = ColonySwfAssets.shared.skyboxImage() {
                    Image(nsImage: sky)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .opacity(0.88)
                }

                // Lavado nebular azulado suave diagonal (fiel a 05_colony_view.png)
                RadialGradient(
                    colors: [Color(hex: "#0E3C66").opacity(0.42), Color(hex: "#061A36").opacity(0.28), Color.clear],
                    center: UnitPoint(x: 0.34, y: 0.44),
                    startRadius: 40,
                    endRadius: 680
                )

                // Campo de estrellas nítido con halo radial suave
                Canvas { ctx, size in
                    var seed: UInt64 = 0x5EED_C010_4123
                    func nextRand() -> Double {
                        seed = seed &* 6364136223846793005 &+ 1442695040888963407
                        return Double((seed >> 33) & 0xFFFF) / 65535.0
                    }
                    for _ in 0..<240 {
                        let x = nextRand() * size.width
                        let y = nextRand() * size.height
                        let bright = nextRand()
                        let r: CGFloat = bright > 0.96 ? 1.5 : (bright > 0.80 ? 1.0 : 0.65)
                        let alpha = 0.16 + bright * 0.62
                        let tint: Color = bright > 0.88 ? Color(hex: "#A8E0FF") : .white
                        ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r * 2, height: r * 2)), with: .color(tint.opacity(alpha)))
                    }
                    // Estrellas brillantes con halo radial real (sin discos planos)
                    let brightStars: [(CGFloat, CGFloat, CGFloat)] = [
                        (662, 667, 16), (1040, 295, 9), (425, 212, 8), (710, 418, 7)
                    ]
                    for (bx, by, radius) in brightStars {
                        let center = CGPoint(x: bx, y: by)
                        let grad = Gradient(colors: [
                            Color.white.opacity(0.95),
                            Color(hex: "#8CE0FF").opacity(0.45),
                            Color(hex: "#2B7FCC").opacity(0.10),
                            Color.clear
                        ])
                        let rect = CGRect(x: bx - radius, y: by - radius, width: radius * 2, height: radius * 2)
                        ctx.fill(
                            Path(ellipseIn: rect),
                            with: .radialGradient(grad, center: center, startRadius: 0, endRadius: radius)
                        )
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .allowsHitTesting(false)
        }
        .mooStageFill()
    }

    static var disc: CGFloat { MooStyle.glass ? 1240 : 800 }
    static var discCenter: CGPoint { MooStyle.glass ? CGPoint(x: 1240, y: 795) : CGPoint(x: 1230, y: 690) }
    func giantPlanet(_ biomeKey: String, disc: CGFloat = Self.disc, center: CGPoint = Self.discCenter) -> some View {
        // Esfera que rota sobre su eje como en el original (PlanetSpin.swift); el disco ocupa el 90 % del cuadro
        SpinningGiantPlanet(biomeKey: biomeKey)
            .frame(width: disc / 0.9, height: disc / 0.9)
            .position(center)
            .mooStageAnchor(.bottomTrailing)
            .allowsHitTesting(false)
    }

    // MARK: - Contenido

    private func content(_ v: ColonyViewDto) -> some View {
        ZStack(alignment: .topLeading) {
            header(v).offset(x: 24, y: 58)
            arrows(v).offset(x: 440, y: 62)
            if v.isPlayerOwned { ColonyLeaderView(store: store, colonyId: v.id).id(v.id).offset(x: 1116, y: 58) }
            metrics(v).offset(x: 24, y: 104)
            options(v).offset(x: 24, y: 162)
            ForEach(Array(ColonyJob.all.enumerated()), id: \.element.id) { i, job in
                jobRow(v, job).mooEnter(0).offset(x: Self.jobX, y: Self.jobY(i))
            }
            ColonyPlanetPanel(size: (v.sizeName, v.sizeRating), biome: (v.biomeName, v.biomeRating), minerals: (v.mineralName, v.mineralRating),
                              gravity: v.gravity, gravityBad: v.gravityBad, specials: v.specials)
                .offset(x: 1140, y: 104)
            ColonyQueuePanel(
                colony: v,
                dropping: buildDrag.map { ColonyQueuePanel.frame.contains($0.at) } ?? false,
                onBuy: { act("PRODUCTION_SELECT") { try await store.colonyBuyCurrent(colonyId: v.id) } },
                onCancel: { cancel(v, $0) },
                onMove: { item, to in act("STRUCTURE_SELECTION") { try await store.colonyQueueMove(colonyId: v.id, item: item, toIndex: to) } },
                onQuantity: { item, from, to in
                    await act("STRUCTURE_SELECTION") { try await store.colonyQueueSetQuantity(colonyId: v.id, item: item, from: from, to: to) }.value
                },
                onRepeat: { item, on in act { try await store.colonyRepeat(v.id, item: item, on: on) } }
            )
            .offset(x: ColonyQueuePanel.frame.minX, y: ColonyQueuePanel.frame.minY)
            ColonyBuildPanel(
                colony: v, info: info, list: list,
                onQueue: { item, n in add(v, item, n) },
                onScrap: { window = .scrap($0) },
                onDrag: { item, _, at in buildDrag = (item.icon, at) },
                onDrop: { item, n, at in
                    buildDrag = nil
                    if ColonyQueuePanel.frame.contains(at) { add(v, item, n) }
                }
            )
            .offset(x: ColonyBuildPanel.frame.minX, y: ColonyBuildPanel.frame.minY)
            MooDoneButton(escape: false) { store.closeColony() }
                .background { if window == nil { escapeKey; if v.isPlayerOwned { shortcuts(v) } } }
                .frame(width: 1392, height: 40, alignment: .trailing).offset(x: 24, y: 826)
            if !arrivals.buildings.isEmpty { ColonyNewBuildings(items: arrivals.buildings).id("\(v.id):\(arrivals.buildings.map(\.key))") }
            if let d = workerDrag { draggedWorkers(d) }
            if let b = buildDrag {
                GameAssetImage(AssetCatalog.shared.image(relativePath: b.icon), fallback: "cube.fill").frame(width: 52, height: 44)
                    .position(b.at).allowsHitTesting(false)
            }
        }
        .frame(width: Moo.design.width, height: Moo.design.height, alignment: .topLeading)
    }

    /// Esc paso a paso: primero vacía la búsqueda, después cierra la pantalla.
    private var escapeKey: some View {
        Button("") { if list.wrappedValue.search.isEmpty { store.closeColony() } else { list.wrappedValue.search = "" } }
            .keyboardShortcut(.escape, modifiers: []).opacity(0).allowsHitTesting(false)
    }

    private func shortcuts(_ v: ColonyViewDto) -> some View {
        ColonyKeys(colony: v,
                   onFocus: { f in act { try await store.colonySetFocus(colonyId: v.id, focus: f) } },
                   onTemplate: { useTemplate(v, $0) },
                   onAutobuild: { act { try await store.colonySetAutobuild(colonyId: v.id, enabled: !v.useAutobuild) } },
                   onCleanup: { act { try await store.colonySetAutoCleanup(colonyId: v.id, enabled: !v.autoCleanup) } },
                   onAdd: { add(v, $0, 1) }, onRemove: { cancel(v, $0) })
    }

    private func header(_ v: ColonyViewDto) -> some View {
        HStack(spacing: 10) {
            MooHeader(text: v.name)
            if v.canRenameSystem, let pencil = ColonySwfAssets.shared.swf("PlanetBasis", 45) {
                Button { window = .rename } label: {
                    Image(nsImage: pencil).resizable().scaledToFit().frame(width: 20, height: 20).frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Rename the \(v.starName) system")
            }
            if v.isPlayerOwned, let pin = AssetCatalog.shared.image(relativePath: "assets/icons/icon_rally.png", styled: false) {
                let marked = store.isRallyPoint(v.planetId)
                Button { Task { await store.toggleRallyPoint(v.planetId) } } label: {
                    Image(nsImage: pin).resizable().scaledToFit().frame(width: 20, height: 20).frame(width: 28, height: 28)
                        .background(MooStyle.Box(radius: MooStyle.control).fill(marked ? Moo.selected : .clear))
                        .overlay(MooStyle.Box(radius: MooStyle.control).strokeBorder(marked ? Moo.accent : .clear, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(marked ? "This is your rally point. Click to remove it" : "Make this your rally point: ⌃Y sends the selected fleet here")
            }
        }
        .frame(width: 400, height: 32, alignment: .leading)
    }

    /// Las flechas siguen la lista desde la que se abrió la colonia (Empire con su orden y filtro); si no, todas las colonias.
    @ViewBuilder private func arrows(_ v: ColonyViewDto) -> some View {
        let trail = store.colonyTrail
        let at = trail?.ids.firstIndex(of: v.id)
        let ids = trail?.ids ?? []
        let count = at == nil ? v.totalPlayerColonies : ids.count
        let prev = at.map { ids[($0 + ids.count - 1) % ids.count] } ?? v.prevColonyId
        let next = at.map { ids[($0 + 1) % ids.count] } ?? v.nextColonyId
        let label = trail?.label ?? ""
        if v.isPlayerOwned, count > 1 {
            HStack(spacing: 10) {
                Button { go(prev) } label: { Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.moo(.secondary, .small)).help("Previous colony")
                Text("\((at ?? v.colonyIndex) + 1) of \(count)" + (at != nil && !label.isEmpty ? " · \(label)" : ""))
                    .font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                Button { go(next) } label: { Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.moo(.secondary, .small)).help("Next colony")
            }
        }
    }

    private func go(_ id: Int?) {
        if let id { store.screen = .colony(id) }
    }

    // MARK: Cifras

    private func metrics(_ v: ColonyViewDto) -> some View {
        let credits = preview?.netCredits ?? v.netCredits
        return HStack(spacing: 26) {
            metric(ColonyIcon.population, "\(v.population) / \(v.maxPopulation)", v.strikers > 0 ? "\(v.strikers) on strike" : v.population >= v.maxPopulation ? "full" : "population",
                   captionColor: v.strikers > 0 ? Moo.warning : Moo.textDim, tip: "Population", \.population)
                .modifier(ColonyGrowthGlow(active: arrivals.grew))
            metric(ColonyIcon.credits, Moo.signed(credits), "credits", color: credits < 0 ? Moo.danger : Moo.text, tip: "Credits", \.credits)
            metric(ColonyIcon.marines, "\(v.marinesCount) / \(v.marinesCapacity)", "marines", tip: "Marines", \.marines)
            metric(ColonyIcon.security, "Level \(v.securityLevel)", "security", tip: "Security", \.security)
            metric(ColonyIcon.morale, "\(v.moralePercent)%", "morale", color: v.moralePercent < 0 ? Moo.danger : v.strikers > 0 ? Moo.warning : Moo.text, tip: "Morale", \.morale)
            metric(ColonyIcon.pollution, "\(Moo.num(v.pollution)) / \(Moo.num(v.pollutionCapacity))",
                   ColonyText.pollution(net: v.pollutionNetPerTurn, cleaned: v.pollutionCleaned),
                   captionColor: v.pollutionNetPerTurn > 0 ? Moo.warning : Moo.textDim, tip: "Pollution", \.pollution)
            ForEach(v.events) { ColonyEventBadge(event: $0) }
        }
        .frame(height: 38)
    }

    private func metric(_ icon: Int, _ value: String, _ caption: String, color: Color = Moo.text, captionColor: Color = Moo.textDim,
                        tip: String, _ lines: KeyPath<ColonyTipsDto, [BarraLineaDto]>) -> some View {
        ColonyMetric(icon: ColonyIcon.image(icon), value: value, caption: caption, color: color, captionColor: captionColor)
            .mooTip(load: loadTips) { MooTipData(title: tip, lines: tips?[keyPath: lines] ?? [], width: 320) }
    }

    private func loadTips() async {
        if tips == nil { tips = try? await store.colonyTooltips(colonyId) }
    }

    // MARK: Opciones

    private func options(_ v: ColonyViewDto) -> some View {
        HStack(spacing: 12) {
            MooCaps("Focus")
            MooDropdown(title: "Colony focus", options: v.focusOptions.map { ($0.id, $0.label) },
                        selection: pick(v.focus) { f in act { try await store.colonySetFocus(colonyId: v.id, focus: f) } })
                .frame(width: 150).help(ColonyKeys.focusHelp(v.focusOptions))
            MooCaps("Template").padding(.leading, 10)
            MooDropdown(title: "Autobuild template", options: v.autobuildTemplates.map { ($0.id, $0.label) },
                        selection: pick(v.autobuildTemplateIndex) { t in useTemplate(v, t) })
                .frame(width: 150).help(ColonyKeys.templateHelp(v.autobuildTemplates))
            MooButton("View", size: .small) { window = .templates }.help("See what each template builds")
            MooCheckbox("Autobuild", isOn: v.useAutobuild) { act { try await store.colonySetAutobuild(colonyId: v.id, enabled: !v.useAutobuild) } }
                .padding(.leading, 12)
                .help("When the queue is empty, builds the next item of the template (⌃A)")
            MooCheckbox("Cleanup", isOn: v.autoCleanup) { act { try await store.colonySetAutoCleanup(colonyId: v.id, enabled: !v.autoCleanup) } }
                .help("Automatically cleans up pollution (⌃U)")
            MooCheckbox("Queue", isOn: v.showQueue) { act { try await store.colonySetVisibleQueue(colonyId: v.id, enabled: !v.showQueue) } }
                .help("If off, new items replace the current one")
        }
        .frame(height: 28)
        .disabled(!v.isPlayerOwned)
    }

    private func pick(_ current: Int, _ set: @escaping (Int) -> Void) -> Binding<Int> {
        Binding(get: { current }, set: { if $0 != current { set($0) } })
    }

    private func useTemplate(_ v: ColonyViewDto, _ t: Int) { act { try await store.colonySetBuildTemplate(colonyId: v.id, buildKey: t) } }

    // MARK: - Colonos

    private static let jobX: CGFloat = 16, jobWidth: CGFloat = 1104, slotsX: CGFloat = 238
    private static func jobY(_ i: Int) -> CGFloat { 214 + CGFloat(i) * 98 }

    private var previewKey: PreviewKey? {
        guard let d = workerDrag, let to = d.over, to != d.from else { return nil }
        return PreviewKey(from: d.from, tile: d.tile, to: to, bulk: d.bulk)
    }

    private func jobRow(_ v: ColonyViewDto, _ job: ColonyJob) -> some View {
        let slots = job.slots(v)
        let open = slots.filter(\.available)
        let target = workerDrag.map { $0.from != job.id && !open.isEmpty } ?? false
        let over = target && workerDrag?.over == job.id
        let step = min(46, (Self.jobWidth - Self.slotsX - 10) / CGFloat(max(1, slots.count)))
        return ZStack(alignment: .topLeading) {
            jobLabel(v, job, posts: "\(slots.filter(\.hasWorker).count) of \(open.count) slots").offset(x: 8, y: 12)
            HStack(spacing: 0) {
                ForEach(slots) { slot in
                    worker(slot, job, min(36, step * 0.86)).frame(width: step, height: 84)
                        .overlay { workerDragArea(v, slot, slots) }
                }
            }
            .offset(x: Self.slotsX - 8, y: 5)
        }
        .frame(width: Self.jobWidth, height: 94, alignment: .topLeading)
        .background(over ? Moo.selected : .clear, in: MooStyle.tile)
        .overlay(MooStyle.tile.strokeBorder(over ? job.color : (target ? Moo.line : .clear), lineWidth: 1).allowsHitTesting(false))
    }

    private func jobLabel(_ v: ColonyViewDto, _ job: ColonyJob, posts: String) -> some View {
        let base = job.total(v), now = preview.map { job.total($0) } ?? base
        let growth = preview?.foodGrowthTurns ?? v.foodGrowthTurns, build = preview?.currentProductionTurns ?? v.currentProductionTurns
        let line = job.id == 2 ? posts : (job.id == 1 ? ColonyText.growth(turns: growth, full: v.population >= v.maxPopulation) : ColonyText.production(v, turns: build))
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                ColonyResourceIcon(job.icon, size: 24)
                Text(Moo.signed(now)).font(Moo.body(20, weight: .bold)).foregroundStyle(now < 0 ? Moo.danger : job.color)
                // Mientras se sostiene un colono sobre otra fila, cuánto cambia el total
                if now != base {
                    Text(Moo.signed(now - base)).font(Moo.body(16, weight: .bold)).foregroundStyle(now > base ? Moo.positive : Moo.danger)
                } else {
                    MooLabel(job.name)
                }
            }
            .frame(height: 24)
            Text(line).font(Moo.body(13)).foregroundStyle(job.id == 1 && growth < 0 || job.id == 0 && v.queue.isEmpty ? Moo.warning : Moo.textSoft)
                .lineLimit(1).minimumScaleFactor(0.85)
            if job.id == 1 { ColonyBar(value: v.foodGrowthProgress, next: v.foodGrowthProjectedProgress, color: job.color) }
            if job.id == 0, (v.queue.first?.buyoutCost ?? 0) > 0 {
                ColonyBar(value: v.currentProductionProgress, next: v.currentProductionProjectedProgress, color: job.color)
            }
        }
        .frame(width: 206, alignment: .leading)
        .contentShape(Rectangle())
        .mooTip(load: loadTips) {
            MooTipData(title: job.name, lines: tips.map { job.id == 2 ? $0.research : (job.id == 1 ? $0.food : $0.production) } ?? [], width: 320)
        }
    }

    private func worker(_ slot: ColonyWorkerSlotDto, _ job: ColonyJob, _ post: CGFloat) -> some View {
        let held = workerDrag.map { d in d.from == slot.workType && d.slots.contains { $0.tileIndex == slot.tileIndex } } ?? false
        let filled = slot.hasWorker && !held
        return ZStack(alignment: .top) {
            if slot.available || filled {
                Text(filled && !slot.isActive ? "" : Moo.num(Double(filled ? slot.output : Float(slot.rawOutput)), decimals: 1))
                    .font(Moo.body(11, weight: .bold)).foregroundStyle(filled ? job.color : Moo.textOff).fixedSize()
            }
            ColonyPost(color: job.color, available: slot.available, filled: filled, width: post).offset(y: 64)
            if filled {
                GameAssetImage(AssetCatalog.shared.image(relativePath: slot.workerSpritePath), fallback: "person.fill", color: job.color)
                    .frame(width: 44, height: 60).modifier(ColonyNewWorker(active: arrivals.slots.contains(slot.id), color: job.color)).offset(y: 13)
            }
        }
        .frame(width: 44, height: 84, alignment: .top)
    }

    private func workerDragArea(_ v: ColonyViewDto, _ slot: ColonyWorkerSlotDto, _ row: [ColonyWorkerSlotDto]) -> some View {
        ColonyDragArea(enabled: v.isPlayerOwned && slot.hasWorker && !movePending, onDrag: { start, at in
            if workerDrag?.start != start {
                // Regla del juego: el último trabajador se mueve solo; uno anterior toma el grupo hasta el final
                let busy = row.filter(\.hasWorker)
                guard let rank = busy.firstIndex(where: { $0.tileIndex == slot.tileIndex }) else { return }
                AudioManager.shared.play("COLONY_PICK")
                workerDrag = WorkerDrag(from: slot.workType, tile: slot.tileIndex, slots: Array(busy[rank...]), start: start, at: at)
            }
            workerDrag?.at = at
            workerDrag?.over = jobAt(at)
        }, onDrop: { at in
            guard let d = workerDrag else { return }
            workerDrag = nil
            // Soltar sobre la misma fila o fuera de toda fila no manda nada al servidor
            guard let to = jobAt(at), to != d.from else { return }
            movePending = true
            act("COLONY_ASSIGN") {
                defer { movePending = false }
                return try await store.colonyMoveWorker(colonyId: v.id, fromWorkType: d.from, tileIndex: d.tile, toWorkType: to, moveInBulk: d.bulk)
            }
        })
    }

    private func jobAt(_ p: CGPoint) -> Int? {
        guard p.x > Self.jobX, p.x < Self.jobX + Self.jobWidth else { return nil }
        return ColonyJob.all.indices.first { p.y >= Self.jobY($0) - 2 && p.y < Self.jobY($0) + 96 }.map { ColonyJob.all[$0].id }
    }

    private func draggedWorkers(_ d: WorkerDrag) -> some View {
        let step: CGFloat = min(36, 330 / CGFloat(d.slots.count))
        return HStack(spacing: 0) {
            ForEach(d.slots) { s in
                GameAssetImage(AssetCatalog.shared.image(relativePath: s.workerSpritePath), fallback: "person.fill").frame(width: 44, height: 60).frame(width: step)
            }
        }
        .shadow(color: .black.opacity(0.6), radius: 6, y: 3)
        .position(x: d.at.x + step * CGFloat(d.slots.count - 1) / 2, y: d.at.y - 8)
        .allowsHitTesting(false)
    }

    // MARK: - Ventanas

    @ViewBuilder private func windowLayer(_ v: ColonyViewDto) -> some View {
        switch window {
        case .rename:
            ColonyRenamePopup(store: store, colony: v, onRenamed: { view = $0 }, onClose: { window = nil })
        case .templates:
            ColonyTemplatesPopup(store: store, colonyId: v.id, colonyName: v.name, current: v.autobuildTemplateIndex,
                                 onUse: { useTemplate(v, $0); window = nil }, onUseEverywhere: { t in
                                     window = nil
                                     act { try await store.colonySetTemplateEverywhere(colonyId: v.id, buildKey: t) }
                                 }, onCancel: { window = nil })
        case .scrap(let s):
            ColonyScrapPopup(structure: s, info: info[s.key], onScrap: {
                window = nil
                act("SCRAP_STRUCTURE") { try await store.colonyScrapStructure(colonyId: v.id, structureKey: s.key) }
            }, onCancel: { window = nil })
        case nil:
            EmptyView()
        }
    }

    // MARK: - Carga y órdenes

    private func reload() async {
        loadError = nil
        workerDrag = nil
        do {
            let v = try await store.colonyGetView(colonyId)
            view = v
            arrivals.opened(v, store: store)
            tips = nil
            version += 1
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func add(_ v: ColonyViewDto, _ item: ColonyBuildableDto, _ n: Int) {
        act("PRODUCTION_SELECT") { try await store.colonyQueueAdd(colonyId: v.id, item: item, quantity: n) }
    }

    private func cancel(_ v: ColonyViewDto, _ item: ColonyQueueItemDto) {
        let now = Date()
        guard now.timeIntervalSince(lastCancel) > NSEvent.doubleClickInterval else { return }
        lastCancel = now
        act("SCRAP_STRUCTURE") { try await store.colonyQueueRemove(colonyId: v.id, item: item) }
    }

    /// Una orden a la colonia: muestra la vista nueva y pone al día la barra superior; el mapa se refresca al volver a él.
    @discardableResult
    private func act(_ sound: String? = nil, _ work: @escaping () async throws -> ColonyViewDto) -> Task<Void, Never> {
        Task {
            do {
                let updated = try await work()
                if let sound { AudioManager.shared.play(sound) }
                withAnimation(MooAnim.queue(reduceMotion)) { view = updated }
                arrivals.note(updated)
                tips = nil
                version += 1
                await store.coloniesChanged()
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Paralelogramo de plataforma de trabajador

struct ColonyParallelogramShape: Shape {
    var skew: CGFloat = 9

    func path(in rect: CGRect) -> Path {
        if MooStyle.on { return Path(roundedRect: rect.insetBy(dx: skew / 2, dy: rect.height * 0.12), cornerRadius: rect.height) }
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + skew, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - skew, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}
