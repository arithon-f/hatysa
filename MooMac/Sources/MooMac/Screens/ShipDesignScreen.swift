import AppKit
import SwiftUI

/// Ship Design: diseños a la izquierda, la nave con su equipo y la mejora de naves en servicio al centro, estadísticas a la derecha.
/// Al editar, el centro pasa a ser el editor y los números salen de la vista previa del motor (GameSession.Disenos.cs).
struct ShipDesignScreen: View {
    @ObservedObject var store: GameStore

    private enum Popup: Equatable { case slot(ShipDesignSlotTarget), rename, obsolete, upgrade, upgradeAll, refitAll, refit(ShipRefitDto, [Int]), discard, changeHull(String) }

    @State private var overview: ShipDesignsOverviewDto?
    @State private var working = false
    @State private var message: String?
    @State private var popup: Popup?
    /// Lo que se hace al descartar los cambios además de cerrar el editor (ir a otra pantalla).
    @State private var afterDiscard: (() -> Void)?
    @State private var hull = "all"
    @State private var keys: Any?

    // Editor (draft nil = solo ver)
    @State private var draft: ShipDesignDraft?
    @State private var original: ShipDesignDraft?
    @State private var options: ShipDesignOptionsDto?
    @State private var preview: ShipDesignPreviewDto?
    /// Borrador al que corresponde `preview`: solo se guarda si es el vigente.
    @State private var previewDraft: ShipDesignDraft?
    @State private var previewTask: Task<Void, Never>?
    /// Cambia al abrir o cerrar el editor: una respuesta de la edición anterior se descarta.
    @State private var session = 0
    /// Última mejora aplicada: la nave destella.
    @State private var upgradedAt: TimeInterval?

    private var list: Binding<MooListState> {
        store.list("shipDesign", default: { var s = MooListState(sort: .init(key: "attack", ascending: false)); s.collapsed = [ShipDesignList.unused]; return s }())
    }
    private var editing: Bool { draft != nil }
    private var changed: Bool { draft != original }
    private var canSave: Bool { preview?.canSave == true && previewDraft == draft && !working && (changed || draft?.mode == .create) }

    private var groups: [ShipDesignList.Group] { overview.map { ShipDesignList.groups($0, hull: hull) } ?? [] }
    private var selected: ShipDesignDto? {
        let all = groups.flatMap(\.designs)
        return all.first { $0.id == list.wrappedValue.current } ?? groups.first { $0.id == "active" }?.designs.first ?? all.first
    }
    private var shown: ShipDesignDto? { editing ? preview?.design : selected }

    var body: some View {
        ZStack(alignment: .topLeading) {
            MooScreenBackdrop()
            MooHeader(text: draft.map { $0.mode == .create ? "New design" : "Edit \(selected?.name ?? "")" } ?? "Ship Design").padding(.leading, 24).padding(.top, 58)
            if let ov = overview {
                if !editing { toolbar(ov).frame(width: 1392, alignment: .trailing).offset(x: 24, y: 58) }
                ShipDesignList(groups: groups, selected: selected?.id, collapsed: list.collapsed) { select($0) }
                    .frame(width: 316, height: 712).overlay { if editing { Moo.space.opacity(0.6) } }.allowsHitTesting(!editing).mooEnter(0)
                    .offset(x: 24, y: 104)
                if let d = shown {
                    Group { if editing { editor(ov, d).mooEnter(0) } else { viewer(ov, d) } }.frame(width: 620, height: 712, alignment: .top).mooEnter(1).offset(x: 356, y: 104)
                    // Un diseño propio se pregunta antes: la mejora lo rehace y la versión vieja no vuelve
                    let refits = editing ? [] : refits(ov, d), panel = refits.isEmpty ? 0 : ShipDesignRefitPanel.height(refits, short: d.suggestedUpgrade != nil)
                    VStack(spacing: 16) {
                        ShipDesignStats(design: d, upgrade: editing ? nil : d.suggestedUpgrade, busy: working, room: refits.isEmpty ? nil : 696 - panel) {
                            if d.useTemplate { run { try await upgrade(d.id) } } else { popup = .upgrade }
                        }
                        if !refits.isEmpty {
                            ShipDesignRefitPanel(refits: refits, overview: ov, short: d.suggestedUpgrade != nil, busy: working) { r, ships in popup = .refit(r, ships) }
                                .frame(height: panel)
                        }
                    }
                    .frame(width: 424).mooEnter(2).offset(x: 992, y: 104)
                }
            }
            bottomBar.frame(width: 1392, height: 40).offset(x: 24, y: 832)
            if let popup { popupView(popup) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { await load() }
        .onAppear {
            // ↑ ↓ recorren la lista
            keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                guard e.keyCode == 125 || e.keyCode == 126, !editing, popup == nil, !(e.window?.firstResponder is NSText),
                      store.postTurnQueue.isEmpty, store.menuRoute == nil else { return e }
                move(e.keyCode == 125 ? 1 : -1)
                return nil
            }
        }
        .onChange(of: popup != nil) { _, open in
            store.modalPopupOpen = open
            AudioManager.shared.play(open ? "SHIP_OPEN_UPGRADE" : "SHIP_CLOSE_UPGRADE")
        }
        // Un clic en la barra superior atenuada cierra el popup
        .onChange(of: store.modalPopupOpen) { _, open in if !open { popup = nil } }
        .onChange(of: changed) { _, changed in
            store.confirmLeave = changed ? { action in afterDiscard = action; popup = .discard } : nil
        }
        .mooOnLeave { store.confirmLeave = nil; store.modalPopupOpen = false }
        .onDisappear { keys.map(NSEvent.removeMonitor); keys = nil }
    }

    // MARK: - Barras

    private func toolbar(_ ov: ShipDesignsOverviewDto) -> some View {
        HStack(spacing: 10) {
            if ov.hulls.count > 2 {
                MooDropdown(title: "Hull", options: [("all", "All hulls")] + ov.hulls.map { ($0.key, $0.name) },
                            selection: $hull, height: 32)
                    .frame(width: 160)
            }
            if ov.upgradeableCount > 0 {
                MooButton("Upgrade \(Moo.plural(ov.upgradeableCount, "design"))", icon: ShipDesignAssets.upgrade) {
                    if ov.upgradeableCustomCount > 0 { popup = .upgradeAll } else { run { try await upgradeAll("all") } }
                }
            }
            let all = ShipRefitPlan(ov)
            if all.ready + all.away > 0 {
                MooButton(all.count > 0 && all.count < all.ready ? "Refit \(Moo.num(all.count)) of \(Moo.plural(all.ready, "ship"))"
                          : all.ready > 0 ? "Refit all \(Moo.plural(all.ready, "ship"))" : "Refit all ships", .buy) { popup = .refitAll }
                    .disabled(all.count == 0)
                    .mooTip("Refit all ships", all.ready == 0 ? "\(Moo.plural(all.away, "ship")) can be refitted once in orbit of one of your colonies or stations."
                        : all.count == 0 ? "You need \(Moo.num(all.cheapest.rounded(.up))) BC to refit one ship."
                        : "Refits all eligible ships in orbit of friendly colonies or stations that you can afford.")
            }
            MooButton("New design", .primary) { run { try await create(hull: selected?.hullKey ?? ov.hulls[0].key) } }.disabled(!ov.canCreateNew)
        }
        .disabled(working)
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            if editing {
                if let warning = preview?.validationMessage { Text(warning).font(Moo.body(13)).foregroundStyle(Moo.warning) }
            } else if let message {
                Text(message).font(Moo.body(13)).foregroundStyle(Moo.positive)
            }
            Spacer()
            if editing {
                MooButton("Cancel", size: .large, key: popup == nil ? .escape : nil) { if changed { afterDiscard = nil; popup = .discard } else { endEditing() } }
                MooButton(draft?.mode == .create ? "Create design" : "Save design", .primary, size: .large, key: popup == nil ? .return : nil) { run { try await save() } }
                    .disabled(!canSave)
            } else {
                MooDoneButton(escape: popup == nil && store.postTurnQueue.isEmpty) { store.closeScreen() }
            }
        }
    }

    // MARK: - Ver

    /// Naves en servicio que se pueden pasar a este diseño, o las de este si es antiguo.
    private func refits(_ ov: ShipDesignsOverviewDto, _ d: ShipDesignDto) -> [ShipRefitDto] {
        let own = ov.refits.filter { $0.blueprintId == d.id }
        return own.isEmpty ? ov.refits.filter { $0.targetId == d.id }.sorted { $0.readyCount > $1.readyCount } : own
    }

    private func viewer(_ ov: ShipDesignsOverviewDto, _ d: ShipDesignDto) -> some View {
        let equipment = ShipDesignEquipment.height(d)
        let ship = min(340, max(176, 696 - equipment)), room = 696 - ship
        return VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                glow
                shipImage(d).modifier(ShipUpgradeFlash(at: upgradedAt)).padding(.top, 10).padding(.bottom, 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.name).font(Moo.title(20)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(1)
                        .padding(.trailing, d.isObsolete ? 18 : 250)   // hasta los botones
                    Text([d.isObsolete ? "Old" : "Active", d.inService.prefix(1).lowercased() + d.inService.dropFirst(), d.profile == 0 ? nil : d.profileName, d.useTemplate ? nil : "Custom"]
                        .compactMap { $0 }.joined(separator: "  ·  ")).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                }
                .padding(.leading, 18).padding(.top, 14)
                if !d.isObsolete {
                    HStack(spacing: 6) {
                        MooButton("Edit", size: .small) { run { try await edit(d) } }
                        MooButton("Rename", size: .small) { popup = .rename }
                        MooButton("Mark obsolete", .danger, size: .small) { popup = .obsolete }.disabled(!d.canScrap)
                    }
                    .disabled(working)
                    .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 14).padding(.top, 14)
                }
                spaceAndCost(d)
            }
            .frame(height: ship)
            .mooSwap(on: d.id)
            .mooPanel()
            equipmentScroll(more: equipment > room) { ShipDesignEquipment(design: d) }.frame(height: room).padding(.top, 16)
        }
    }

    private func shipImage(_ d: ShipDesignDto) -> some View {
        GameAssetImage(AssetCatalog.shared.image(relativePath: d.icon), fallback: "airplane", color: Moo.textDim)
            .frame(maxWidth: 330, maxHeight: .infinity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
    }

    private var glow: some View {
        RadialGradient(colors: [Moo.researchNext.opacity(0.35), .clear], center: .center, startRadius: 10, endRadius: 260).allowsHitTesting(false)
    }

    private func spaceAndCost(_ d: ShipDesignDto) -> some View {
        HStack(alignment: .bottom, spacing: 22) {
            ShipDesignSpaceBar(design: d).frame(width: 370)
            Spacer(minLength: 0)
            price(76, "Production cost", d.productionCost)
            price(406, "Command points", d.supportCost)
        }
        .padding(.horizontal, 18).padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private func price(_ icon: Int, _ name: String, _ value: Double) -> some View {
        HStack(spacing: 6) {
            if let img = ShipDesignAssets.swf(icon) { Image(nsImage: img).resizable().interpolation(.high).scaledToFit().frame(width: 20, height: 20) }
            Text(Moo.num(value)).font(Moo.body(16, weight: .bold)).foregroundStyle(Moo.text)
        }
        .mooTip(name)
    }

    // MARK: - Editar

    private func editor(_ ov: ShipDesignsOverviewDto, _ d: ShipDesignDto) -> some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    TextField("", text: Binding(get: { draft?.name ?? "" }, set: { change(wait: true, \.name, $0) }), prompt: Text("Name").foregroundStyle(Moo.textDim))
                        .textFieldStyle(.plain).font(Moo.body(13)).foregroundStyle(Moo.text)
                        .onSubmit { if canSave { run { try await save() } } }   // con el foco aquí, Return no llega al botón
                        .padding(.horizontal, 10).frame(height: 28).mooField()
                        .onChange(of: draft?.name) { old, new in
                            // Un diseño antiguo puede traer un nombre más largo: no se recorta solo por abrirlo
                            guard let old, let new else { return }
                            let limit = max(ShipDesignDraft.nameLimit, old.count)
                            if new.count > limit { change(wait: true, \.name, String(new.prefix(limit))) }
                        }
                    if draft?.mode == .create {
                        MooDropdown(title: "Hull", options: ov.hulls.map { ($0.key, $0.name) },
                                    selection: Binding(get: { d.hullKey }, set: { if $0 != d.hullKey { changeHull($0) } }))
                            .frame(width: 170)
                    }
                    MooButton("Auto-design") { run { try await autoDesign() } }.disabled(working).mooTip("Auto-design", "Fills this hull with your latest technology.")
                }
                HStack(spacing: 12) {
                    MooCaps("Profile")
                    MooSegments(items: ov.profiles.map { .init(id: $0.index, label: $0.name) }, selection: Binding(get: { draft?.profile ?? 0 }, set: { change(\.profile, $0) }))
                    Spacer(minLength: 0)
                    if let models = ov.hulls.first(where: { $0.key == d.hullKey })?.models, models.count > 1 {
                        MooCaps("Model")
                        MooDropdown(title: "Model", options: models.map { ($0.index, $0.name) }, selection: Binding(get: { draft?.modelIdx ?? 0 }, set: { change(\.modelIdx, $0) }))
                            .frame(width: 170)
                    }
                }
                shipImage(d)
                Color.clear.frame(height: 40)
            }
            .padding(14)
            .overlay { spaceAndCost(d) }
            .background { glow }
            .frame(height: 270)
            .mooPanel()
            equipmentScroll(more: d.weaponSlotsMax > 2) {
                ShipDesignEquipment(design: d, editing: .init(
                    pick: { popup = .slot($0) },
                    clear: { slot in draft?.set(nil, at: slot); AudioManager.shared.play("SCRAP_STRUCTURE"); updatePreview() },
                    setCount: { i, n in draft?.weapons[i].count = n; updatePreview() }))
            }
            .frame(height: 426)
        }
    }

    /// Si no cabe entero, el borde de abajo se desvanece para que se note que sigue.
    private func equipmentScroll<C: View>(more: Bool, @ViewBuilder _ content: () -> C) -> some View {
        ScrollView { content().padding(.bottom, more ? 28 : 0) }
            .scrollIndicators(.never)
            .overlay(alignment: .bottom) {
                if more { LinearGradient(colors: [.clear, Moo.space], startPoint: .top, endPoint: .bottom).frame(height: 32).allowsHitTesting(false) }
            }
    }

    // MARK: - Popups

    @ViewBuilder private func popupView(_ p: Popup) -> some View {
        let close = { popup = nil }
        switch p {
        case .slot(let slot):
            if let options, let draft, let overview {
                ShipDesignModulePickerPopup(slot: slot, options: options, draft: draft, facingFactors: overview.facingFactors,
                                            preview: { try? await store.shipDesignPreview($0) }, onApply: { d in
                    popup = nil
                    self.draft = d
                    AudioManager.shared.play("PRODUCTION_SELECT")
                    updatePreview()
                }, onCancel: close)
            }
        case .rename:
            if let d = selected {
                ShipDesignRenamePopup(design: d, onConfirm: { name in popup = nil; run { try await rename(d.id, name) } }, onCancel: close)
            }
        case .obsolete:
            if let d = selected {
                MooPopup(title: "Mark \(d.name.uppercased()) obsolete?", onCancel: close) {
                    Text("It will be removed from build lists and queues and cannot be restored." + (d.fleetCount > 0 ? " Its \(Moo.plural(d.fleetCount, "ship")) stay in service." : ""))
                } buttons: {
                    MooButton("Cancel", key: .escape, action: close)
                    MooButton("Mark obsolete", .confirmDanger) { popup = nil; run { try await markObsolete(d.id) } }
                }
            }
        case .upgrade:
            if let d = selected, let texts = overview?.upgradeTexts {
                upgradePopup(texts.singleTitle, texts.single, yours: [d.name]) {
                    MooButton("Upgrade", .primary, key: .return) { popup = nil; run { try await upgrade(d.id) } }
                }
            }
        case .upgradeAll:
            if let ov = overview {
                let both = ov.upgradeableTemplateCount > 0
                upgradePopup(both ? ov.upgradeTexts.bothTitle : ov.upgradeTexts.customTitle, both ? ov.upgradeTexts.both : ov.upgradeTexts.custom,
                             yours: ov.blueprints.filter { $0.hasUpgrade && !$0.useTemplate }.map(\.name)) {
                    if both {
                        MooButton("Upgrade basic") { popup = nil; run { try await upgradeAll("template") } }
                        MooButton("Upgrade all", .primary, key: .return) { popup = nil; run { try await upgradeAll("all") } }
                    } else {
                        MooButton("Upgrade custom", .primary, key: .return) { popup = nil; run { try await upgradeAll("all") } }
                    }
                }
            }
        case .refitAll:
            if let ov = overview {
                ShipRefitAllPopup(plan: ShipRefitPlan(ov), credits: ov.credits, onCancel: close) { ships in popup = nil; run { try await refitAll(ships) } }
            }
        case .refit(let r, let ships):
            if let ov = overview {
                let cost = Double(ships.count) * r.costEach
                let newer = ov.blueprints.first { $0.id == r.targetId && $0.hasUpgrade }?.upgradedName
                MooPopup(title: "Refit \(Moo.plural(ships.count, "ship")) to \(r.targetName.uppercased())?", onCancel: close) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Cost: \(Moo.num(cost.rounded(.up))) BC. Credits: \(Moo.num(ov.credits.rounded(.down))) → \(Moo.num((ov.credits - cost).rounded(.down))) BC.")
                        if let newer { Text("\(newer.uppercased()) is available. Upgrade the design first to avoid refitting twice.").foregroundStyle(Moo.warning) }
                    }
                } buttons: {
                    MooButton("Cancel", key: .escape, action: close)
                    MooButton("Refit", .buy, key: .return) { popup = nil; run { try await refit(r, ships) } }
                }
            }
        case .discard:
            discardPopup("This design hasn't been saved.") {
                let next = afterDiscard
                endEditing()
                store.confirmLeave = nil
                next?()
            }
        case .changeHull(let key):
            discardPopup("Changing hulls resets the design to default equipment.") { run { try await create(hull: key) } }
        }
    }

    /// El texto es el del juego; debajo, qué diseños propios están en juego.
    private func upgradePopup<B: View>(_ title: String, _ text: String, yours: [String], @ViewBuilder buttons: () -> B) -> some View {
        let confirm = buttons()
        return MooPopup(title: title.prefix(1) + title.dropFirst().lowercased(), width: 640, onCancel: { popup = nil }) {
            VStack(alignment: .leading, spacing: 12) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                Text("Your \(yours.count == 1 ? "design" : "designs"): \(yours.map { $0.uppercased() }.joined(separator: ", ")).")
                    .foregroundStyle(Moo.text).fixedSize(horizontal: false, vertical: true)
                Text("Colonies building an old version switch to the new one unless already bought.")
            }
        } buttons: {
            MooButton("Cancel", key: .escape) { popup = nil }
            confirm
        }
    }

    private func discardPopup(_ text: String, _ discard: @escaping () -> Void) -> some View {
        MooPopup(title: "Discard your changes?", onCancel: { popup = nil }) {
            Text(text)
        } buttons: {
            MooButton("Keep editing", key: .escape) { popup = nil }
            MooButton("Discard", .confirmDanger) { popup = nil; discard() }
        }
    }

    // MARK: - Selección

    private func select(_ id: Int) {
        list.wrappedValue.current = id
        message = nil
    }

    private func move(_ step: Int) {
        let ids = groups.filter { !list.wrappedValue.collapsed.contains($0.id) }.flatMap(\.designs).map(\.id)
        guard !ids.isEmpty else { return }
        let i = selected.flatMap { ids.firstIndex(of: $0.id) }.map { min(ids.count - 1, max(0, $0 + step)) } ?? 0
        select(ids[i])
    }

    // MARK: - Órdenes

    private func run(_ work: @escaping () async throws -> Void) {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            do { try await work() } catch { store.errorMessage = error.localizedDescription }
        }
    }

    private func load() async {
        do {
            overview = try await store.shipDesignsOverview()
            // Abre en un diseño que se pueda actualizar (viene de una investigación terminada); si no, en el último elegido
            if let d = groups.first(where: { $0.id == "active" })?.designs.first(where: \.hasUpgrade) { list.wrappedValue.current = d.id }
        } catch { store.errorMessage = error.localizedDescription }
    }

    private func show(_ ov: ShipDesignsOverviewDto, select id: Int?, _ text: String?, sound: String) {
        AudioManager.shared.play(sound)
        if sound == "SHIP_UPGRADED" { upgradedAt = ProcessInfo.processInfo.systemUptime }
        overview = ov
        list.wrappedValue.current = id
        // El diseño nuevo debe verse aunque el filtro sea de otro casco
        if let d = ov.blueprints.first(where: { $0.id == id }), hull != "all", d.hullKey != hull { hull = "all" }
        message = text
    }

    private func upgrade(_ id: Int) async throws {
        let r = try await store.shipDesignUpgrade(blueprintId: id)
        show(r.overview, select: r.blueprintId ?? id, r.message, sound: "SHIP_UPGRADED")
    }

    private func upgradeAll(_ scope: String) async throws {
        // Queda a la vista uno de los propios para revisarlo, como pide el texto; si no, el mismo diseño (el actualizado ocupa su lugar)
        let custom = scope == "template" ? [] : (overview?.blueprints ?? []).filter { $0.hasUpgrade && !$0.useTemplate }
        let review = custom.first { $0.id == selected?.id } ?? custom.first ?? selected
        let r = try await store.shipDesignUpdateAll(scope: scope)
        let next = r.overview.blueprints.first { $0.id == review?.id } ?? r.overview.blueprints.first { $0.baseName == review?.baseName && $0.hullKey == review?.hullKey }
        show(r.overview, select: next?.id, r.message, sound: "SHIP_UPGRADED")
    }

    private func rename(_ id: Int, _ name: String) async throws {
        let r = try await store.shipDesignRename(blueprintId: id, name: name)
        show(r.overview, select: r.blueprintId, r.message, sound: "BUTTON_SELECTION")
    }

    private func markObsolete(_ id: Int) async throws {
        let r = try await store.shipDesignDelete(blueprintId: id)
        show(r.overview, select: nil, r.message, sound: "SHIP_SCRAPPED")
    }

    private func refit(_ r: ShipRefitDto, _ ships: [Int]) async throws {
        let ov = try await store.shipRefit(blueprintId: r.blueprintId, shipIds: ships)
        // Si no quedan naves del antiguo, pasa al nuevo
        let left = ov.refits.contains { $0.blueprintId == r.blueprintId }
        show(ov, select: left ? selected?.id : r.targetId, "\(Moo.plural(ships.count, "ship")) refitted to \(r.targetName.uppercased()).", sound: "SHIP_UPGRADED")
    }

    private func refitAll(_ ships: [Int]) async throws {
        let before = selected
        let ov = try await store.shipRefit(blueprintId: nil, shipIds: ships)
        // El antiguo que estaba a la vista puede haberse quedado sin naves: pasa al nuevo
        let left = before.map { d in !d.isObsolete || ov.refits.contains { $0.blueprintId == d.id } } ?? true
        show(ov, select: left ? before?.id : overview?.refits.first { $0.blueprintId == before?.id }?.targetId ?? before?.id,
             "\(Moo.plural(ships.count, "ship")) refitted.", sound: "SHIP_UPGRADED")
    }

    // MARK: - Editor

    private func begin(_ d: ShipDesignDraft, _ opts: ShipDesignOptionsDto, _ p: ShipDesignPreviewDto) {
        previewTask?.cancel()
        (draft, original, options, preview, previewDraft, message) = (d, d, opts, p, d, nil)
    }

    /// Al cambiar el casco de un diseño nuevo se conserva el nombre escrito por el jugador.
    private func create(hull key: String) async throws {
        session += 1
        let mine = session
        let typed = draft?.name == original?.name ? nil : draft?.name
        let opts = try await store.shipDesignOptions(hullKey: key)
        let start = ShipDesignDraft.from(opts.defaultDraft, mode: .create, defaultName: freeName(opts.hullName))
        var d = start
        if let typed { d.name = typed }
        let p = try await store.shipDesignPreview(d)
        if mine == session { begin(d, opts, p); original = start }
    }

    /// Otro casco parte de cero: pregunta si hay algo más que el nombre por perder.
    private func changeHull(_ key: String) {
        guard var rest = draft, let original else { return }
        rest.name = original.name
        if rest == original { run { try await create(hull: key) } } else { popup = .changeHull(key) }
    }

    private func edit(_ design: ShipDesignDto) async throws {
        session += 1
        let mine = session
        let opts = try await store.shipDesignOptions(blueprintId: design.id)
        let d = ShipDesignDraft.from(design, mode: .edit)
        let p = try await store.shipDesignPreview(d)
        if mine == session { begin(d, opts, p) }
    }

    private func endEditing() {
        session += 1
        previewTask?.cancel()
        (draft, original, options, preview, previewDraft) = (nil, nil, nil, nil, nil)
    }

    private func change<T: Equatable>(wait: Bool = false, _ field: WritableKeyPath<ShipDesignDraft, T>, _ value: T) {
        guard draft != nil, draft?[keyPath: field] != value else { return }
        draft?[keyPath: field] = value
        updatePreview(wait: wait)
    }

    /// Recalcula el borrador en el motor; con `wait`, al dejar de escribir.
    private func updatePreview(wait: Bool = false) {
        previewTask?.cancel()
        guard let current = draft else { return }
        previewTask = Task {
            if wait { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            do {
                let p = try await store.shipDesignPreview(current)
                if !Task.isCancelled { (preview, previewDraft) = (p, current) }
            } catch { if !Task.isCancelled { store.errorMessage = error.localizedDescription } }
        }
    }

    private func autoDesign() async throws {
        guard let current = draft else { return }
        let mine = session
        let p = try await store.shipDesignAuto(hullKey: current.hullKey, blueprintId: current.blueprintId, name: current.name, mode: current.mode)
        guard mine == session else { return }
        var d = ShipDesignDraft.from(p.design, mode: current.mode, defaultName: current.name)
        (d.blueprintId, d.modelIdx, d.decalIdx, d.profile) = (current.blueprintId, current.modelIdx, current.decalIdx, current.profile)
        draft = d
        AudioManager.shared.play("PRODUCTION_SELECT")
        updatePreview()
    }

    private func save() async throws {
        guard let current = draft else { return }
        let r = try await store.shipDesignSave(current)
        endEditing()
        show(r.overview, select: r.blueprintId, r.message, sound: "SHIP_UPGRADED")
    }

    private func freeName(_ base: String) -> String {
        let used = Set(((overview?.blueprints ?? []) + (overview?.obsoleteBlueprints ?? [])).map { $0.baseName.lowercased() })   // los antiguos en servicio también ocupan su nombre
        return (["Custom", "Vanguard", "Mk.A", "Mk.B", "Mk.C"] + (2...99).map(String.init)).map { "\(base) \($0)" }.first { !used.contains($0.lowercased()) } ?? base
    }
}

// MARK: - Estadísticas

/// Las mismas filas del juego (SWFShipBlueprintManagement.FillShipRows y FillCombatRows). Con una actualización disponible, cuánto cambia cada una.
private struct ShipDesignStats: View {
    let design: ShipDesignDto
    let upgrade: ShipDesignUpgradePreviewDto?
    let busy: Bool
    /// Alto disponible cuando debajo va la mejora de naves en servicio.
    let room: CGFloat?
    let onUpgrade: () -> Void

    private var rowHeight: CGFloat {
        guard let room else { return 30 }
        let rows: CGFloat = design.maintenanceCost > 0 ? 16 : 15
        return min(30, ((room - 104 - (upgrade == nil ? 0 : 58)) / rows).rounded(.down))
    }

    var body: some View {
        let d = design, u = upgrade
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                rating("Attack", d.attackRating, u?.attackRating, Moo.attack)
                rating("Defense", d.defenseRating, u?.defenseRating, Moo.defense)
            }
            .padding(.bottom, 8)
            row("Total hull", d.totalHull, u?.totalHull)
            row("Armor resilience", d.armorResilience, u?.armorResilience, 1)
            row("Shield strength", d.shieldStrength, u?.shieldStrength)
            row("Shield absorption", d.shieldAbsorption, u?.shieldAbsorption, 1)
            row("Average weapon damage", d.averageWeaponDamage, u?.averageWeaponDamage, 1)
            row("Weapon range", d.maxWeaponRange, u?.maxWeaponRange)
            row("Beam attack", d.beamAttack, u?.beamAttack)
            row("Beam defense", d.beamDefense, u?.beamDefense)
            row("Missile defense", d.missileDefense, u?.missileDefense)
            row("Point defense", d.pointDefenseEffectiveness, u?.pointDefenseEffectiveness, 1)
            row("Bomb payload", d.payloadValue, u?.payloadValue)
            row("Combat speed", d.combatSpeed, u?.combatSpeed, 2)
            row("Travel speed", d.travelSpeed, u?.travelSpeed, 1)
            row("Production cost", d.productionCost, u?.productionCost, lessIsBetter: true)
            if d.maintenanceCost > 0 { row("Upkeep per turn", d.maintenanceCost, u?.maintenanceCost, lessIsBetter: true) }
            row("Command points", d.supportCost, nil)
            if let u {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        MooLabel("New technology")
                        Text("Upgrade the design to \(u.upgradedName.uppercased()).").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                    }
                    Spacer(minLength: 0)
                    MooButton("Upgrade", .primary, icon: ShipDesignAssets.upgrade, action: onUpgrade).disabled(busy)
                }
                .padding(.top, 16)
            }
        }
        .padding(18)
        .mooPanel()
    }

    private func delta(_ v: Double, _ new: Double?, _ decimals: Int, lessIsBetter: Bool = false) -> Text? {
        guard let new, Moo.num(new, decimals: decimals) != Moo.num(v, decimals: decimals) else { return nil }
        return Text(Moo.signed(new - v, decimals: decimals)).foregroundStyle((new > v) != lessIsBetter ? Moo.positive : Moo.danger)
    }

    private func rating(_ name: String, _ v: Double, _ new: Double?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(Moo.body(11)).foregroundStyle(Moo.textDim)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Moo.num(v)).font(Moo.body(20, weight: .bold)).foregroundStyle(color)
                delta(v, new, 0)?.font(Moo.body(13, weight: .medium))
            }
        }
        .padding(.horizontal, 14).frame(maxWidth: .infinity, alignment: .leading).frame(height: 60).background(Moo.raised, in: MooStyle.tile)
    }

    private func row(_ name: String, _ v: Double, _ new: Double?, _ decimals: Int = 0, lessIsBetter: Bool = false) -> some View {
        HStack(spacing: 10) {
            Text(name).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
            Spacer(minLength: 8)
            delta(v, new, decimals, lessIsBetter: lessIsBetter)?.font(Moo.body(13, weight: .medium))
            Text(Moo.num(v, decimals: decimals)).font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text)
        }
        .mooRow(height: rowHeight, hoverable: false)
    }
}

/// ShipUpgradeFX del original: la nave se enciende en 1/12 de segundo y se apaga en medio.
private struct ShipUpgradeFlash: ViewModifier {
    let at: TimeInterval?
    @State private var active = false
    /// MOO_DEMO_MEJORA=S: el destello detenido en ese segundo (capturas).
    private static let demo = ProcessInfo.processInfo.environment["MOO_DEMO_MEJORA"].flatMap(Double.init)

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !active)) { _ in
            let t = Self.demo ?? (active ? ProcessInfo.processInfo.systemUptime - (at ?? 0) : 9), up = 1.0 / 12
            let f = max(0, t < up ? t / up : 1 - (t - up) * 2)
            content
                .brightness(f * 0.7)
                .shadow(color: Moo.research.opacity(f), radius: 26 * f)
                .shadow(color: .white.opacity(f * 0.8), radius: 6 * f)
        }
        .onChange(of: at) { _, new in
            guard new != nil, !MooAnim.disabled() else { return }
            active = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { if at == new { active = false } }
        }
    }
}
