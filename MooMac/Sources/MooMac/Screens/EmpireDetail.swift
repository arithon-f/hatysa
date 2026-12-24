import SwiftUI

/// Detalle de la colonia elegida en Empire: opciones, colonos, cola y lo que se puede construir.
struct EmpireDetail: View {
    @ObservedObject var store: GameStore
    let emp: EmpireOverviewDto
    let row: EmpireColonyRowDto
    let modal: Bool
    let open: () -> Void
    /// La colonia cambió: la tabla y la barra superior se ponen al día.
    let changed: () -> Void
    let flag: (Bool) -> Void
    let showTemplates: () -> Void

    @State private var view: ColonyViewDto?
    @State private var tab = "buildings"
    @State private var counts: [String: Int] = [:]   // naves por encargo, si no es una

    /// Se vuelve a pedir al elegir otra colonia y cuando la tabla trae datos nuevos de esta.
    private struct Key: Equatable { let row: EmpireColonyRowDto; let turn: Int? }

    private var shown: ColonyViewDto? { view?.id == row.colonyId ? view : nil }

    var body: some View {
        ZStack(alignment: .topLeading) {
            planet
            head.offset(x: 16, y: 16)
            if let v = shown {
                options(v).offset(x: 16, y: 72)
                ForEach(Array(ColonyJob.all.enumerated()), id: \.element.id) { i, job in jobRow(v, job).offset(x: 16, y: 150 + CGFloat(i) * 64) }
                queue(v).offset(x: 16, y: 352)
                canBuild(v).offset(x: 16, y: 446)
            }
        }
        .frame(width: 580, height: 642, alignment: .topLeading)
        .mooSwap(on: row.colonyId)
        .mooPanel()
        .clipped()
        .onChange(of: row.colonyId) { counts = [:] }
        .task(id: Key(row: row, turn: store.snapshot?.turn)) {
            if view != nil { try? await Task.sleep(for: .milliseconds(60)) }   // al recorrer la lista rápido no se pide cada una
            guard !Task.isCancelled, let v = try? await store.colonyGetView(row.colonyId), !Task.isCancelled else { return }
            view = v
        }
    }

    // MARK: Encabezado

    @ViewBuilder private var planet: some View {
        if MooStyle.glass {
            // La superficie del planeta asoma por la esquina y se apaga hacia los datos
            globe.frame(width: 640, height: 640).offset(x: -115, y: 26)
                .frame(width: 400, height: 210, alignment: .topLeading).clipped()
                .mask(EllipticalGradient(stops: [.init(color: .black, location: 0.16), .init(color: .black.opacity(0.45), location: 0.62), .init(color: .clear, location: 0.95)],
                                         center: UnitPoint(x: 0.86, y: 0.16), startRadiusFraction: 0, endRadiusFraction: 0.95))
                .opacity(0.85)
                .offset(x: 180)
                .allowsHitTesting(false)
        } else {
            globe
                .frame(width: 250, height: 250)
                .overlay(LinearGradient(colors: [Moo.panel, Moo.panel.opacity(0.15)], startPoint: .bottomLeading, endPoint: .topTrailing))
                .offset(x: 390, y: -70)
                .allowsHitTesting(false)
        }
    }

    private var globe: some View {
        GameAssetImage(AssetCatalog.shared.planetGlobe(biomeKey: PlanetSpin.skin(row.biomeKey, row.planetId)) ?? AssetCatalog.shared.image(relativePath: row.biomeIcon), fallback: "globe")
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Text(row.name).font(Moo.title(20)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(1)
                MooButton("Open colony", size: .small, key: modal ? nil : .return, action: open).fixedSize()
            }
            .frame(height: 24)
            HStack(spacing: 6) {
                Text(row.shortDescription + " ·").font(Moo.body(13)).foregroundStyle(Moo.textSoft).lineLimit(1)
                ColonyResourceIcon(ColonyIcon.population)
                Text("\(row.population) / \(row.maxPopulation)").font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text).fixedSize()
            }
        }
        .frame(width: 548, alignment: .leading)
    }

    private func options(_ v: ColonyViewDto) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                MooCaps("Focus")
                MooDropdown(title: "Colony focus", options: v.focusOptions.map { ($0.id, $0.label) },
                            selection: pick(v.focus) { f in act { try await store.colonySetFocus(colonyId: v.id, focus: f) } }).frame(width: 130)
                MooCaps("Template").padding(.leading, 6)
                MooDropdown(title: "Autobuild template", options: v.autobuildTemplates.map { ($0.id, $0.label) },
                            selection: pick(v.autobuildTemplateIndex) { t in act { try await store.colonySetBuildTemplate(colonyId: v.id, buildKey: t) } }).frame(width: 150)
                MooButton("View", size: .small) { showTemplates() }.help("See what each template builds")
            }
            HStack(spacing: 18) {
                MooCheckbox("Autobuild", isOn: v.useAutobuild) { act { try await store.colonySetAutobuild(colonyId: v.id, enabled: !v.useAutobuild) } }
                MooCheckbox("Cleanup", isOn: v.autoCleanup) { act { try await store.colonySetAutoCleanup(colonyId: v.id, enabled: !v.autoCleanup) } }
                MooCheckbox("Flag", isOn: row.isFlagged) { flag(!row.isFlagged) }.help("Flag this colony for quick filtering.")
                Spacer(minLength: 0)
                small(ColonyIcon.marines, "\(v.marinesCount)/\(v.marinesCapacity)", "Marines")
                small(ColonyIcon.security, "Level \(v.securityLevel)", "Security")
                small(ColonyIcon.morale, "\(v.moralePercent)%", "Morale", warn: v.moralePercent < 0 || v.strikers > 0)
                small(ColonyIcon.pollution, "\(row.pollutionPercent)%", "Pollution", warn: (row.pollutionDowngradeEta ?? 0) > 0)
            }
            .frame(width: 548)
        }
    }

    private func small(_ icon: Int, _ value: String, _ tip: String, warn: Bool = false) -> some View {
        HStack(spacing: 4) {
            ColonyResourceIcon(icon)
            Text(value).font(Moo.body(13)).foregroundStyle(warn ? Moo.warning : Moo.textSoft)
        }
        .fixedSize().help(tip)
    }

    // MARK: Colonos

    private func jobRow(_ v: ColonyViewDto, _ job: ColonyJob) -> some View {
        let slots = job.slots(v), filled = slots.filter(\.hasWorker)
        let step = min(34, 380 / CGFloat(max(1, slots.count)))
        let total = job.total(v)
        let line = job.id == 2 ? "\(filled.count) of \(slots.filter(\.available).count) slots"
            : (job.id == 1 ? ColonyText.growth(turns: v.foodGrowthTurns, full: v.population >= v.maxPopulation)
                : ColonyText.production(v, turns: v.currentProductionTurns))
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    ColonyResourceIcon(job.icon, size: 20)
                    Text(Moo.signed(total)).font(Moo.body(16, weight: .bold)).foregroundStyle(total < 0 ? Moo.danger : job.color)
                    MooCaps(job.name, color: Moo.text)
                }
                Text(line).font(Moo.body(11)).foregroundStyle(job.id == 1 && v.foodGrowthTurns < 0 || job.id == 0 && v.queue.isEmpty ? Moo.warning : Moo.textSoft)
                    .lineLimit(2)
            }
            .frame(width: 158, alignment: .leading)
            HStack(spacing: 0) {
                ForEach(slots) { s in
                    ColonyPost(color: job.color, available: s.available, filled: s.hasWorker, width: step * 0.85, height: 9)
                        .frame(width: step, height: 50, alignment: .bottom)
                        .overlay(alignment: .bottom) {
                            if s.hasWorker {
                                GameAssetImage(AssetCatalog.shared.image(relativePath: s.workerSpritePath), fallback: "person.fill", color: job.color)
                                    .frame(width: 32, height: 44).padding(.bottom, 3)
                            }
                        }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(width: 548, height: 64)
        .overlay(alignment: .bottom) { Rectangle().fill(Moo.lineRow).frame(height: 1) }
    }

    // MARK: Cola

    private func queue(_ v: ColonyViewDto) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                MooLabel("Queue")
                ForEach(v.queue.dropFirst()) { q in
                    GameAssetImage(AssetCatalog.shared.image(relativePath: q.icon), fallback: "cube.fill", color: Moo.textDim).frame(width: 28, height: 22).help(q.title)
                }
                if v.queue.count == 1, let why = v.autobuildReason {
                    Text(why).font(Moo.body(12)).foregroundStyle(Moo.textDim).lineLimit(1).truncationMode(.tail).padding(.leading, 6).help(why)
                }
                Spacer()
                Text("\(v.queue.count) of 10").font(Moo.body(13)).foregroundStyle(Moo.textDim)
            }
            .frame(height: 22)
            HStack(spacing: 14) {
                if let cur = v.queue.first {
                    GameAssetImage(AssetCatalog.shared.image(relativePath: cur.icon), fallback: "hammer.fill", color: Moo.production).frame(width: 38, height: 36)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(cur.title).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(row.needsProject ? Moo.warning : Moo.text).lineLimit(1)
                            Spacer()
                            Text(cur.buyoutCost > 0 || cur.itemType == "ship" ? ColonyText.turns(cur.turnsLeft) : (v.useAutobuild ? "auto" : "choose one")).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                        }
                        if cur.buyoutCost > 0 || cur.itemType == "ship" { ColonyBar(value: cur.progress, next: cur.projectedProgress, color: Moo.production) }
                    }
                    if cur.isBought { MooBadge(text: "Bought", color: Moo.buyText) } else if cur.buyoutCost > 0 && cur.itemType != "project" {
                        MooButton("Buy \(Moo.num(cur.buyoutCost)) BC", .buy, size: .small) { act("PRODUCTION_SELECT") { try await store.colonyBuyCurrent(colonyId: v.id) } }
                            .disabled(!cur.canBuy).fixedSize()
                    }
                } else {
                    Text("Nothing in production").font(Moo.body(13)).foregroundStyle(Moo.warning)
                    Spacer()
                }
            }
            .padding(.horizontal, 12)
            .frame(width: 548, height: 50)
            .background(Moo.raised)
        }
        .frame(width: 548)
    }

    // MARK: Construir

    private func canBuild(_ v: ColonyViewDto) -> some View {
        let items = (tab == "ships" ? v.availableShips : v.availableStructures + v.availableProjects)
            .filter { i in i.itemType == "ship" || !(i.alreadyQueued || v.queue.contains { $0.itemType == i.itemType && $0.key == i.key }) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                MooLabel("Can build")
                Spacer()
                MooSegments(items: [.init(id: "buildings", label: "Buildings"), .init(id: "ships", label: "Ships")], selection: $tab)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        HStack(spacing: 10) {
                            GameAssetImage(AssetCatalog.shared.image(relativePath: item.icon), fallback: "cube.fill", color: Moo.textDim).frame(width: 44, height: 28)
                            Text(item.title).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(1)
                            if let p = item.progress, p > 0 { MooBadge(text: "\(max(1, Int(p * 100)))% built", fill: Moo.selected, color: Moo.production).fixedSize() }
                            Spacer()
                            let n = item.batch(counts[item.id] ?? 1)
                            Text(item.cost > 0 ? ColonyText.turns(item.turns(n, in: v)) : "").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                            if item.itemType == "ship" {
                                Group { if !item.isGroup, (item.maxBulkCount ?? 1) > 1 { ShipCountStepper(count: n, max: item.maxBulkCount!) { counts[item.id] = $0 } } }
                                    .frame(width: 74, alignment: .trailing)
                                MooButton("Add", size: .small) { add(v, item, n) }.fixedSize().disabled(!item.fits)
                            } else {
                                ColonyRowButton(symbol: "plus") { add(v, item, 1) }
                            }
                        }
                        .mooRow(height: 36)
                    }
                }
            }
            .id("\(v.id)\(tab)")
            .overlay { if items.isEmpty { MooEmptyState(title: tab == "ships" ? "Nothing here" : "Everything is built") } }
        }
        .frame(width: 548, height: 190, alignment: .top)
    }

    // MARK: Órdenes

    private func add(_ v: ColonyViewDto, _ item: ColonyBuildableDto, _ n: Int) {
        counts[item.id] = nil
        act("PRODUCTION_SELECT") { try await store.colonyQueueAdd(colonyId: v.id, item: item, quantity: n) }
    }

    private func pick(_ current: Int, _ set: @escaping (Int) -> Void) -> Binding<Int> {
        Binding(get: { current }, set: { if $0 != current { set($0) } })
    }

    private func act(_ sound: String = "BUTTON_SELECTION", _ work: @escaping () async throws -> ColonyViewDto) {
        Task {
            do {
                let updated = try await work()
                if view?.id == updated.id { view = updated }   // mientras tanto pudo elegirse otra colonia
                AudioManager.shared.play(sound)
                changed()
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }
}
