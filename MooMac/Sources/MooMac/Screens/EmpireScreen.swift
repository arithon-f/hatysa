import AppKit
import SwiftUI

/// Empire: todas las colonias en filas de 36 agrupadas por sistema, con búsqueda, filtros y orden que se recuerdan,
/// y a la derecha el detalle de la elegida (EmpireDetail.swift).
struct EmpireScreen: View {
    @ObservedObject var store: GameStore

    @State private var overview: EmpireOverviewDto?
    /// Filas a la vista, en su orden. Se recalcula al ordenar, filtrar, buscar o cambiar de turno, no con cada orden:
    /// así la fila que se acaba de cambiar no se mueve de lugar.
    @State private var lines: [Line] = []
    @State private var top: Int?
    @State private var anchor: Int?      // ⇧-clic selecciona desde aquí
    @State private var busy = false
    @State private var buyPlan: BuyPlan?
    @State private var showStockExchange = false
    @State private var templatesOpen = false
    @State private var troopPlan: TroopPlanDto?

    /// Un renglón: encabezado de grupo (id negativo) o colonia (su id).
    struct Line: Identifiable, Equatable {
        let id: Int
        var group: String? = nil
        var members: [Int] = []
    }

    private struct BuyPlan {
        let ids: [Int]       // de la más barata a la más cara
        let total: Int
        let credits: Int
        let skipped: Int
    }

    private var list: Binding<MooListState> { store.list("empire", default: MooListState(sort: MooSort(key: "name", ascending: true))) }
    private var modal: Bool { buyPlan != nil || showStockExchange || templatesOpen || troopPlan != nil }

    /// Agrupación elegida; sin elegir, por sistema desde 20 colonias.
    private func grouping(_ emp: EmpireOverviewDto) -> String {
        list.wrappedValue.group.isEmpty ? (emp.colonies.count >= 20 ? "system" : "none") : list.wrappedValue.group
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            MooScreenBackdrop()
            if let emp = overview {
                content(emp)
                if let plan = buyPlan { confirmBuy(plan) }
                if let plan = troopPlan {
                    EmpireTransportsPopup(plan: plan, onCancel: { troopPlan = nil }) { ship, trading in
                        troopPlan = nil
                        order("empire_build_transports", ["blueprintId": ship, "tradingOnly": trading], sound: "PRODUCTION_SELECT")
                    }
                }
                if templatesOpen, let c = emp.colonies.first(where: { $0.colonyId == currentId(emp) }) {
                    ColonyTemplatesPopup(store: store, colonyId: c.colonyId, colonyName: c.name, current: c.buildKey, onUse: { t in
                        templatesOpen = false
                        order("empire_set_colony_build_template", ["colonyId": c.colonyId, "buildKey": t])
                    }, onUseEverywhere: { t in
                        templatesOpen = false
                        order("empire_set_all_build_templates", ["buildKey": t])
                    }, onCancel: { templatesOpen = false })
                }
            }
            if showStockExchange {
                StockExchangePopup(store: store) {
                    showStockExchange = false
                    changed()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: store.snapshot?.turn) { await load() }
        .onAppear { top = list.wrappedValue.top }
        .mooOnLeave {
            store.modalPopupOpen = false
            if store.snapshot != nil { list.wrappedValue.top = top }
        }
        .mooWhileShown(modal) { store.modalPopupOpen = $0 }
        // Clic en la barra superior: cierra el popup
        .onChange(of: store.modalPopupOpen) { _, open in
            guard !open else { return }
            if showStockExchange { changed() }
            buyPlan = nil; showStockExchange = false; templatesOpen = false; troopPlan = nil
        }
    }

    private func content(_ emp: EmpireOverviewDto) -> some View {
        ZStack(alignment: .topLeading) {
            MooHeader(text: "Empire").offset(x: 24, y: 58)
            HStack(spacing: 8) {
                MooButton("Troop transports") { Task { await planTroops() } }.disabled(busy)
                if emp.isStockExchangeActive == true { MooButton("Stock Exchange") { showStockExchange = true } }
                MooButton("GNN rankings") { Task { await store.openGnnRankings() } }
            }
            .frame(width: 1392, alignment: .trailing).offset(x: 24, y: 58)
            summary(emp).mooEnter(0).offset(x: 24, y: 104)
            filters(emp).mooEnter(1).offset(x: 24, y: 174)
            table(emp).mooEnter(1).offset(x: 24, y: 212)
            if let id = currentId(emp), let row = emp.colonies.first(where: { $0.colonyId == id }) {
                EmpireDetail(store: store, emp: emp, row: row, modal: modal,
                             // SwiftUI guarda la acción de la tecla Return: la elegida se lee al apretar
                             open: { if let id = currentId(emp) { open(id, emp) } }, changed: changed,
                             flag: { flagged in order("empire_toggle_colony_flag", ["colonyId": id, "flagged": flagged]) },
                             showTemplates: { templatesOpen = true })
                    .mooEnter(2)
                    .offset(x: 836, y: 174)
            } else {
                Color.clear.frame(width: 580, height: 642).mooPanel().offset(x: 836, y: 174)
            }
            if !list.wrappedValue.selection.isDisjoint(with: visibleIds) { batchBar(emp).offset(x: 24, y: 828) }
            MooDoneButton(escape: false) { store.closeScreen() }
                .background { if store.postTurnQueue.isEmpty && !modal { escapeKey } }
                .frame(width: 1392, height: 40, alignment: .trailing).offset(x: 24, y: 832)
        }
        .frame(width: Moo.design.width, height: Moo.design.height, alignment: .topLeading)
    }

    /// Esc paso a paso: selección, búsqueda y recién entonces la pantalla.
    private var escapeKey: some View {
        Button("") {
            if !list.wrappedValue.selection.isEmpty { list.wrappedValue.selection = [] }
            else if !list.wrappedValue.search.isEmpty { list.wrappedValue.search = "" }
            else { store.closeScreen() }
        }
        .keyboardShortcut(.escape, modifiers: []).opacity(0).allowsHitTesting(false)
    }

    // MARK: - Resumen del imperio

    private func summary(_ emp: EmpireOverviewDto) -> some View {
        let idle = emp.colonies.filter(\.hasNoBuild)
        let manual = idle.filter { !$0.autobuild }.count
        return HStack(spacing: 22) {
            GameAssetImage(AssetCatalog.shared.image(relativePath: emp.raceLogoPath) ?? AssetCatalog.shared.raceLogo(folder: emp.raceAssetFolder)).frame(width: 40, height: 40)
            HStack(spacing: 8) {
                MooCaps("Focus")
                MooDropdown(title: "Empire focus", options: emp.focusOptions.map { ($0.id, $0.label) },
                            selection: pick(emp.empireFocusId) { order("empire_set_empire_focus", ["focus": $0]) }).frame(width: 150)
            }
            HStack(spacing: 8) {
                MooCaps("Tax")
                MooDropdown(title: "Tax rate", options: emp.taxOptions.map { ($0.id, $0.label.replacingOccurrences(of: "pop. unit", with: "pop.")) },
                            selection: pick(emp.taxLevelIndex) { order("empire_set_tax", ["taxLevel": $0]) }).frame(width: 150)
            }
            divider
            figure(ColonyIcon.population, Moo.num(emp.population), Moo.text, "Colonists in the empire")
            // Los mismos valores y redondeo de la barra superior
            let income = store.snapshot.map { Double($0.player.topBarNetCredits) } ?? 0
            let research = store.snapshot.map { Double($0.player.researchOutput) } ?? Double(emp.researchOutput)
            figure(ColonyIcon.credits, Moo.signed(income), income < 0 ? Moo.danger : Moo.credits, "Credits per turn")
            figure(ColonyIcon.research, Moo.signed(research), Moo.research, "Research per turn")
            divider
            HStack(spacing: 14) {
                count(emp.coloniesCount - idle.count, "building", Moo.text)
                if idle.count > manual { count(idle.count - manual, "on autobuild", Moo.text) }
                if manual > 0 { count(manual, "with no project", Moo.warning) }
                if emp.strikers > 0 { count(emp.strikers, emp.strikers == 1 ? "colonist on strike" : "colonists on strike", Moo.warning) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(width: 1392, height: 56)
        .background(alignment: .trailing) {
            GameAssetImage(AssetCatalog.shared.image(relativePath: "assets/races/\(emp.raceAssetFolder)/logo_big.png"), color: .clear)
                .frame(width: 190, height: 190).opacity(0.08).padding(.trailing, 20).frame(height: 56).clipped()
                .allowsHitTesting(false)   // clipped() no recorta los clics: el logo de 190 tapaba Stock Exchange y GNN rankings
        }
        .mooPanel()
    }

    private var divider: some View { Rectangle().fill(Moo.line).frame(width: 1, height: 28) }

    private func figure(_ icon: Int, _ value: String, _ color: Color, _ tip: String) -> some View {
        HStack(spacing: 7) {
            ColonyResourceIcon(icon, size: 20)
            Text(value).font(Moo.body(16, weight: .bold)).foregroundStyle(color)
        }
        .fixedSize().help(tip)
    }

    private func count(_ n: Int, _ label: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Text(Moo.num(n)).font(Moo.body(13, weight: .bold)).foregroundStyle(color)
            Text(label).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
        }
        .fixedSize()
    }

    // MARK: - Filtros

    private func filters(_ emp: EmpireOverviewDto) -> some View {
        HStack(spacing: 12) {
            MooSegments(items: [
                .init(id: "all", label: "All", count: emp.colonies.count),
                .init(id: "problems", label: "Problems", count: emp.colonies.filter { !$0.problems.isEmpty }.count),
                .init(id: "none", label: "No project", count: emp.colonies.filter(\.needsProject).count),
                .init(id: "flagged", label: "Flagged", count: emp.colonies.filter(\.isFlagged).count),
            ], selection: list.filter)
            MooCaps("Group")
            MooDropdown(title: "Group colonies by", options: [("system", "System"), ("problem", "Problem"), ("autobuild", "Autobuild"), ("build", "Building"), ("focus", "Focus"), ("none", "No groups")],
                        selection: Binding(get: { grouping(emp) }, set: { list.wrappedValue.group = $0 }))
                .frame(width: 116)
            Spacer(minLength: 0)
            MooSearchField(placeholder: "Find a colony", text: list.search, width: 170)
        }
        .frame(width: 796, height: 28)
    }

    private static let filterNames = ["problems": "Problems", "none": "No project", "flagged": "Flagged"]

    private func matches(_ c: EmpireColonyRowDto) -> Bool {
        switch list.wrappedValue.filter {
        case "problems": !c.problems.isEmpty
        case "none": c.needsProject
        case "flagged": c.isFlagged
        default: true
        }
    }

    // MARK: - Orden y grupos

    private func number(_ c: EmpireColonyRowDto) -> Int {
        switch list.wrappedValue.sort.key {
        case "population": c.population
        case "research": c.researchOutput
        case "production": c.productionOutput
        case "credits": c.netCredits
        case "buy": c.canBuy ? c.buyoutCost : 0
        default: 0
        }
    }

    private func groupName(_ c: EmpireColonyRowDto, by g: String, systems: [Int: String]) -> String {
        switch g {
        case "system": systems[c.starId] ?? c.name
        case "problem": c.problems.first?.name ?? "No problems"
        case "autobuild": c.autobuild ? "Autobuild on" : "Autobuild off"
        case "build": c.currentBuildName.isEmpty ? "Nothing" : c.currentBuildName
        default: c.focusLabel
        }
    }

    private func rebuild() {
        guard let emp = overview else { return }
        let state = list.wrappedValue, up = state.sort.ascending
        let text = state.search.trimmingCharacters(in: .whitespaces)
        let systems = Dictionary((store.snapshot?.stars ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let found = emp.colonies.filter { c in
            matches(c) && (text.isEmpty || [c.name, systems[c.starId] ?? "", c.currentBuildName].contains { $0.localizedCaseInsensitiveContains(text) })
        }
        func byName(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }
        let rows = found.sorted { a, b in
            switch state.sort.key {
            case "name": return a.name == b.name ? a.colonyId < b.colonyId : byName(a.name, b.name) == up
            case "build" where a.currentBuildName != b.currentBuildName: return byName(a.currentBuildName, b.currentBuildName) == up
            default: return number(a) == number(b) ? byName(a.name, b.name) : (number(a) < number(b)) == up
            }
        }
        let g = grouping(emp)
        guard g != "none" else { lines = rows.map { Line(id: $0.colonyId) }; return }
        var order: [String] = [], members: [String: [EmpireColonyRowDto]] = [:]
        for r in rows {
            let k = groupName(r, by: g, systems: systems)
            if members[k] == nil { order.append(k) }
            members[k, default: []].append(r)
        }
        let numeric = !["name", "build"].contains(state.sort.key)
        let totals = members.mapValues { $0.reduce(0) { $0 + number($1) } }
        if numeric { order.sort { totals[$0] == totals[$1] ? byName($0, $1) : (totals[$0]! < totals[$1]!) == up } }
        else if state.sort.key == "name" { order.sort { byName($0, $1) == up } }
        // Por nombre, el sistema de la capital abre la lista
        if g == "system", state.sort.key == "name", up, let home = rows.first(where: \.isCapital).map({ groupName($0, by: g, systems: systems) }) {
            order.removeAll { $0 == home }
            order.insert(home, at: 0)
        }
        if g == "problem", let i = order.firstIndex(of: "No problems") { order.append(order.remove(at: i)) }
        lines = order.enumerated().flatMap { i, k in
            let m = members[k]!.map(\.colonyId)
            return [Line(id: -1 - i, group: k, members: m)] + (state.collapsed.contains(k) ? [] : m.map { Line(id: $0) })
        }
    }

    /// Lo que obliga a rehacer el orden.
    private struct OrderKey: Equatable { let sort: MooSort, filter: String, group: String, search: String, collapsed: Set<String>, turn: Int?, colonies: Int }
    private var orderKey: OrderKey {
        let s = list.wrappedValue
        return OrderKey(sort: s.sort, filter: s.filter, group: s.group, search: s.search, collapsed: s.collapsed, turn: store.snapshot?.turn, colonies: overview?.colonies.count ?? 0)
    }

    /// Colonias en el orden de la tabla, también las de los grupos cerrados.
    private var visibleIds: [Int] {
        lines.contains { $0.group != nil } ? lines.flatMap(\.members) : lines.map(\.id)
    }

    // MARK: - Tabla

    /// La tabla mide 796; el resto queda para la barra de desplazamiento.
    private static let rowsWidth: CGFloat = 778
    static let columns: (pop: CGFloat, number: CGFloat, buy: CGFloat, name: CGFloat) = (54, 56, 58, 208)

    private func table(_ emp: EmpireOverviewDto) -> some View {
        let rows = Dictionary(emp.colonies.map { ($0.colonyId, $0) }, uniquingKeysWith: { a, _ in a })
        let state = list.wrappedValue, current = currentId(emp)
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(lines) { line in
                    if let g = line.group {
                        groupRow(emp, g, line.members.compactMap { rows[$0] }, collapsed: state.collapsed.contains(g))
                    } else if let c = rows[line.id] {
                        EmpireRow(colony: c, strikeIcon: emp.workerIconPath, words: state.filter == "problems", current: c.colonyId == current, selected: state.selection.contains(c.colonyId),
                                  click: { click(c.colonyId, emp) }, toggle: { toggle(c.colonyId) },
                                  buy: { order("empire_buy_production", ["colonyId": c.colonyId], sound: "PRODUCTION_SELECT") })
                            .equatable()
                    }
                }
            }
            .scrollTargetLayout()
            .frame(width: Self.rowsWidth).frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollPosition(id: $top, anchor: .top)
        // Fuera del contenido, para no tapar la primera fila
        .safeAreaInset(edge: .top, spacing: 0) { tableHeader.frame(width: Self.rowsWidth).frame(maxWidth: .infinity, alignment: .leading).background(Moo.sheet) }
        .overlay {
            if lines.isEmpty {
                MooEmptyState(title: state.search.isEmpty ? "No colonies here" : "No match for “\(state.search)”",
                              button: "Show all colonies") { list.wrappedValue.search = ""; list.wrappedValue.filter = "all" }
            }
        }
        .frame(width: 796, height: 604)
        .mooPanel()
        .onChange(of: orderKey, initial: true) { old, new in
            rebuild()
            if old != new { top = lines.first?.id }
        }
    }

    private var tableHeader: some View {
        let ids = Set(visibleIds), on = list.wrappedValue.selection
        return HStack(spacing: 0) {
            MooCheckbox(isOn: !ids.isEmpty && ids.isSubset(of: on), mixed: !ids.isDisjoint(with: on)) {
                if ids.isSubset(of: on) { list.wrappedValue.selection.subtract(ids) } else { list.wrappedValue.selection.formUnion(ids) }
            }
            .frame(width: 30)
            MooColumnHeader(key: "name", text: overview.map(grouping) == "system" ? "System / colony" : "Colony", sort: list.sort).frame(width: Self.columns.name)
            MooColumnHeader(key: "population", icon: ColonyIcon.image(ColonyIcon.population), numeric: true, tip: "Colonists", sort: list.sort).frame(width: Self.columns.pop)
            MooColumnHeader(key: "research", icon: ColonyIcon.image(ColonyIcon.research), numeric: true, tip: "Research per turn", sort: list.sort).frame(width: Self.columns.number)
            MooColumnHeader(key: "production", icon: ColonyIcon.image(ColonyIcon.production), numeric: true, tip: "Production per turn", sort: list.sort).frame(width: Self.columns.number)
            MooColumnHeader(key: "credits", icon: ColonyIcon.image(ColonyIcon.credits), numeric: true, tip: "Credits per turn", sort: list.sort).frame(width: Self.columns.number)
            MooColumnHeader(key: "build", text: "Building", sort: list.sort).padding(.leading, 12)
            MooColumnHeader(key: "buy", text: "Buy", numeric: true, sort: list.sort).frame(width: Self.columns.buy)
        }
        .padding(.trailing, 8)
        .frame(height: 28)
        .background(MooStyle.glass ? .clear : Moo.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Moo.line).frame(height: 1) }
    }

    private func groupRow(_ emp: EmpireOverviewDto, _ name: String, _ rows: [EmpireColonyRowDto], collapsed: Bool) -> some View {
        let ids = Set(rows.map(\.colonyId)), on = list.wrappedValue.selection
        let credits = rows.reduce(0) { $0 + $1.netCredits }
        return HStack(spacing: 0) {
            MooCheckbox(isOn: ids.isSubset(of: on), mixed: !ids.isDisjoint(with: on)) {
                if ids.isSubset(of: on) { list.wrappedValue.selection.subtract(ids) } else { list.wrappedValue.selection.formUnion(ids) }
            }
            .frame(width: 30)
            Button {
                if collapsed { list.wrappedValue.collapsed.remove(name) } else { list.wrappedValue.collapsed.insert(name) }
            } label: {
                HStack(spacing: 0) {
                    HStack(spacing: 8) {
                        MooChevron().rotationEffect(.degrees(collapsed ? -90 : 0))
                        MooLabel(name, color: Moo.race(emp.colorHex))
                        Text(Moo.plural(rows.count, "colony", "colonies")).font(Moo.body(11)).foregroundStyle(Moo.textDim).fixedSize()
                    }
                    .frame(width: Self.columns.name, alignment: .leading)
                    total(Moo.num(rows.reduce(0) { $0 + $1.population })).frame(width: Self.columns.pop, alignment: .trailing)
                    total(Moo.signed(rows.reduce(0) { $0 + $1.researchOutput })).frame(width: Self.columns.number, alignment: .trailing)
                    // La producción no se suma: cada colonia construye lo suyo
                    total(Moo.signed(credits), credits < 0 ? Moo.danger : Moo.textSoft).frame(width: Self.columns.number * 2, alignment: .trailing)
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(height: 28)
        .background(Moo.raised)
    }

    private func total(_ s: String, _ color: Color = Moo.textSoft) -> some View { Text(s).font(Moo.body(13)).foregroundStyle(color) }

    // MARK: - Elegir y abrir

    /// Elegida: la última que se tocó; si no está a la vista, la primera de la tabla.
    private func currentId(_ emp: EmpireOverviewDto) -> Int? {
        let ids = visibleIds
        if let c = list.wrappedValue.current, ids.contains(c) { return c }
        return ids.first
    }

    private func click(_ id: Int, _ emp: EmpireOverviewDto) {
        AudioManager.shared.click()
        let event = NSApp.currentEvent
        if ClickHarness.shiftDown {
            let ids = visibleIds
            if let a = anchor.flatMap({ ids.firstIndex(of: $0) }), let b = ids.firstIndex(of: id) {
                list.wrappedValue.selection.formUnion(ids[min(a, b)...max(a, b)])
            } else { toggle(id) }
        } else if event?.modifierFlags.contains(.command) == true {
            toggle(id)
        } else if let event, event.type == .leftMouseUp || event.type == .leftMouseDown, event.clickCount >= 2 {   // clickCount falla en eventos que no son del ratón
            open(id, emp)
        } else {
            list.wrappedValue.current = id
        }
    }

    private func toggle(_ id: Int) {
        if ClickHarness.shiftDown, let anchor, anchor != id, let a = visibleIds.firstIndex(of: anchor), let b = visibleIds.firstIndex(of: id) {
            list.wrappedValue.selection.formUnion(visibleIds[min(a, b)...max(a, b)])
        } else if list.wrappedValue.selection.remove(id) == nil {
            list.wrappedValue.selection.insert(id)
        }
        anchor = id
    }

    private func open(_ id: Int, _ emp: EmpireOverviewDto) {
        let s = list.wrappedValue
        list.wrappedValue.current = id
        store.openColony(id, from: ColonyTrail(ids: visibleIds, label: s.search.isEmpty ? Self.filterNames[s.filter] ?? "" : "“\(s.search)”"))
    }

    // MARK: - Varias colonias a la vez

    private func batchBar(_ emp: EmpireOverviewDto) -> some View {
        let ids = list.wrappedValue.selection.intersection(visibleIds)   // las que el filtro esconde no reciben órdenes
        let rows = emp.colonies.filter { ids.contains($0.colonyId) }
        // En revuelta el juego no acepta foco ni autobuild; si solo quedan esas, la orden sale y se ve el motivo
        let calm = rows.filter { $0.isInRevolt != true }, able = calm.isEmpty ? rows : calm
        let plan = makePlan(emp, rows)
        return HStack(spacing: 10) {
            Text("\(Moo.plural(rows.count, "colony", "colonies")) selected").font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.text).fixedSize()
            MooButton("Clear", size: .small) { list.wrappedValue.selection = [] }
            divider.frame(height: 20)
            MooDropdown(title: "Focus for the selected colonies", options: [(Int.min, "Set focus")] + emp.focusOptions.map { ($0.id, $0.label) },
                        selection: pick(Int.min) { f in batch(able.filter { $0.focusId != f }, "empire_set_colony_focus") { ["focus": f] } }).frame(width: 128)
            MooDropdown(title: "Template for the selected colonies", options: [(Int.min, "Set template")] + emp.autobuildTemplates.map { ($0.id, $0.label) },
                        selection: pick(Int.min) { t in batch(rows.filter { $0.buildKey != t }, "empire_set_colony_build_template") { ["buildKey": t] } }).frame(width: 150)
            batchCheck("Autobuild", able, { $0.autobuild }) { on in batch(able.filter { $0.autobuild != on }, "empire_set_colony_autobuild") { ["enabled": on] } }
            batchCheck("Cleanup", rows, { $0.autoCleanupActive ?? false }) { on in
                batch(rows.filter { ($0.autoCleanupActive ?? false) != on }, "empire_set_colony_auto_cleanup") { ["enabled": on] }
            }
            batchCheck("Flag", rows, \.isFlagged) { on in batch(rows.filter { $0.isFlagged != on }, "empire_toggle_colony_flag") { ["flagged": on] } }
            Spacer(minLength: 0)
            MooButton(plan.ids.isEmpty ? "Buy" : "Buy \(plan.ids.count) for \(Moo.num(plan.total)) BC", .buy) {
                if plan.ids.count > 1 { buyPlan = plan } else { Task { await buyAll(plan.ids) } }
            }
            .disabled(plan.ids.isEmpty)
            .help(plan.ids.isEmpty ? "None of these can be bought now" : "Buys out current projects, cheapest first")
        }
        .padding(.horizontal, 14)
        .frame(width: 1250, height: 48)
        .mooPanel(floating: true)
        .disabled(busy)
    }

    private func batchCheck(_ label: String, _ rows: [EmpireColonyRowDto], _ value: (EmpireColonyRowDto) -> Bool, _ set: @escaping (Bool) -> Void) -> some View {
        let on = rows.filter(value).count
        return MooCheckbox(label, isOn: on == rows.count, mixed: on > 0) { set(on < rows.count) }.fixedSize()
    }

    private func makePlan(_ emp: EmpireOverviewDto, _ rows: [EmpireColonyRowDto]) -> BuyPlan {
        var left = emp.credits, ids: [Int] = []
        for c in rows.filter(\.canBuy).sorted(by: { ($0.buyoutCost, $0.colonyId) < ($1.buyoutCost, $1.colonyId) }) where c.buyoutCost <= left {
            ids.append(c.colonyId)
            left -= c.buyoutCost
        }
        return BuyPlan(ids: ids, total: emp.credits - left, credits: emp.credits, skipped: rows.count - ids.count)
    }

    private func confirmBuy(_ plan: BuyPlan) -> some View {
        MooPopup(title: "Buy in \(Moo.plural(plan.ids.count, "colony", "colonies"))?", onCancel: { buyPlan = nil }) {
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text("Total cost"); Spacer(); Text("\(Moo.num(plan.total)) BC").font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.credits) }
                HStack { Text("Balance"); Spacer(); Text("\(Moo.num(plan.credits - plan.total)) BC").foregroundStyle(Moo.text) }
                if plan.skipped > 0 {
                    Text("\(Moo.plural(plan.skipped, "selected colony is", "selected colonies are")) skipped: nothing to buy, or not enough credits.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } buttons: {
            MooButton("Cancel", key: .escape) { buyPlan = nil }
            MooButton("Buy for \(Moo.num(plan.total)) BC", .buy, key: .return) {
                buyPlan = nil
                Task { await buyAll(plan.ids) }
            }
        }
    }

    // MARK: - Órdenes

    private func pick(_ current: Int, _ set: @escaping (Int) -> Void) -> Binding<Int> {
        Binding(get: { current }, set: { if $0 != current { set($0) } })
    }

    private func show(_ emp: EmpireOverviewDto) {
        overview = emp
        store.empireOverview = emp
    }

    /// Abre al momento con la última vista de esta partida y la actualiza por detrás.
    private func load() async {
        let opening = overview == nil
        if opening, let last = store.empireOverview { overview = last }
        let session = store.sessionGeneration
        do {
            let emp = try await store.empireCall("empire_get_overview")
            guard session == store.sessionGeneration else { return }
            show(emp)
            if opening { rebuild() }   // la vista guardada puede ser de otro turno; tras una orden las filas no se mueven
            let ids = Set(emp.colonies.map(\.colonyId)), selection = list.wrappedValue.selection
            if !selection.isSubset(of: ids) { list.wrappedValue.selection = selection.intersection(ids) }
        } catch {
            if session == store.sessionGeneration { store.errorMessage = error.localizedDescription }
        }
    }

    /// El detalle cambió una colonia: se pone al día la tabla y la barra superior.
    private func changed() {
        Task {
            await load()
            await store.coloniesChanged()
        }
    }

    private func planTroops() async {
        let session = store.sessionGeneration
        guard !busy else { return }
        busy = true   // ninguna otra orden mientras se abre: la del popup se perdería
        defer { busy = false }
        do {
            let plan: TroopPlanDto = try await store.client.call("empire_troop_plan", params: [:])
            if session == store.sessionGeneration { troopPlan = plan }
        } catch {
            if session == store.sessionGeneration { store.errorMessage = error.localizedDescription }
        }
    }

    /// Una orden del imperio o de una fila.
    private func order(_ method: String, _ params: [String: Any], sound: String = "BUTTON_SELECTION") {
        Task { await run([params], method, sound: sound) }
    }

    /// La misma orden en cada colonia elegida.
    private func batch(_ rows: [EmpireColonyRowDto], _ method: String, _ params: () -> [String: Any]) {
        let extra = params()
        let all = rows.map { r in extra.merging(["colonyId": r.colonyId]) { a, _ in a } }
        Task { await run(all, method, sound: "BUTTON_SELECTION") }
    }

    private func run(_ orders: [[String: Any]], _ method: String, sound: String) async {
        let session = store.sessionGeneration
        guard !orders.isEmpty, !busy, store.snapshot != nil else { return }
        busy = true
        defer { busy = false }
        var latest: EmpireOverviewDto?
        for params in orders {
            guard session == store.sessionGeneration else { return }
            do { latest = try await store.empireCall(method, params) } catch {
                if session == store.sessionGeneration { store.errorMessage = error.localizedDescription }
                break
            }
        }
        guard session == store.sessionGeneration, let latest else { return }
        show(latest)
        AudioManager.shared.play(sound)
        await store.coloniesChanged()
    }

    /// Compra en orden; antes de cada una comprueba en la vista más reciente que siga pudiendo y que alcance.
    private func buyAll(_ ids: [Int]) async {
        let session = store.sessionGeneration
        guard !ids.isEmpty, !busy, store.snapshot != nil else { return }
        busy = true
        defer { busy = false }
        var bought = false
        for id in ids {
            guard session == store.sessionGeneration, let emp = overview else { return }
            guard let c = emp.colonies.first(where: { $0.colonyId == id }), c.canBuy, c.buyoutCost <= emp.credits else { continue }
            do {
                let res = try await store.empireCall("empire_buy_production", ["colonyId": id])
                guard session == store.sessionGeneration else { return }
                show(res)
                bought = true
            } catch {
                if session == store.sessionGeneration { store.errorMessage = error.localizedDescription }
                break
            }
        }
        guard bought else { return }
        AudioManager.shared.play("PRODUCTION_SELECT")
        await store.coloniesChanged()
    }
}

// MARK: - Fila de una colonia

/// `Equatable` por sus datos: elegir o marcar una fila no redibuja las demás.
struct EmpireRow: View, Equatable {
    let colony: EmpireColonyRowDto
    let strikeIcon: String
    /// Con el filtro de problemas, cada fila los dice con palabras.
    let words: Bool
    let current: Bool
    let selected: Bool
    let click: () -> Void
    let toggle: () -> Void
    let buy: () -> Void

    static func == (a: Self, b: Self) -> Bool { a.current == b.current && a.selected == b.selected && a.words == b.words && a.colony == b.colony }

    var body: some View {
        let c = colony
        HStack(spacing: 0) {
            MooCheckbox(isOn: selected, toggle: toggle).frame(width: 30)
            Button(action: click) { data(c) }.buttonStyle(.plain)
            Group {
                if c.isCurrentBought { Text("Bought").font(Moo.body(11)).foregroundStyle(Moo.buyText) }
                else if !c.isCurrentProject && !c.hasNoBuild && c.buyoutCost > 0 {
                    MooButton(Moo.num(c.buyoutCost), .buy, size: .small, action: buy).disabled(!c.canBuy).fixedSize().help("Buy \(c.currentBuildName) for \(Moo.num(c.buyoutCost)) BC")
                }
            }
            .frame(width: EmpireScreen.columns.buy, alignment: .trailing)
        }
        .font(Moo.body(13))
        .padding(.trailing, 8)
        .mooRow(selected: current, height: 36)
    }

    private func data(_ c: EmpireColonyRowDto) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                GameAssetImage(AssetCatalog.shared.planetGlobe(biomeKey: PlanetSpin.skin(c.biomeKey, c.planetId)) ?? AssetCatalog.shared.image(relativePath: c.biomeIcon), fallback: "globe").frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 0) {
                    Text(c.name).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(1).minimumScaleFactor(0.85)
                    if words { Text(c.problems.map(\.name).joined(separator: ", ")).font(Moo.body(11)).foregroundStyle(Moo.warning).lineLimit(1) }
                }
                if c.isCapital { GameAssetImage(AssetCatalog.shared.image(relativePath: "assets/icons/capitol.png"), fallback: "star.fill").frame(width: 15, height: 15).help("Capital") }
                if c.isFlagged { Image(systemName: "flag.fill").font(.system(size: 12)).foregroundStyle(Moo.accent).help("Flagged") }
                ForEach(c.problems, id: \.self) { p in
                    GameAssetImage(p.icon.map { ColonyIcon.image($0) } ?? (MooStyle.on ? AssetCatalog.shared.image(relativePath: "assets/icons/strike.png") : AssetCatalog.shared.image(relativePath: strikeIcon))).frame(width: 16, height: p.icon == nil && !MooStyle.on ? 24 : 16).help(p.text)
                }
                ForEach(c.warnings.filter { !["Blockaded", "Revolt"].contains($0.tooltip) }.prefix(3)) { w in   // esos dos ya están en los problemas
                    GameAssetImage(AssetCatalog.shared.image(relativePath: w.icon), fallback: "exclamationmark.triangle.fill", color: Moo.warning).frame(width: 14, height: 14).help(w.tooltip)
                }
            }
            .frame(width: EmpireScreen.columns.name, alignment: .leading)
            HStack(spacing: 0) {
                Text("\(c.population)").foregroundStyle(Moo.text)
                Text("/\(c.maxPopulation)").foregroundStyle(Moo.textDim)
            }
            .frame(width: EmpireScreen.columns.pop, alignment: .trailing)
            value(c.researchOutput)
            value(c.productionOutput)
            value(c.netCredits)
            HStack(spacing: 8) {
                GameAssetImage(AssetCatalog.shared.image(relativePath: c.currentBuildIcon), fallback: "hammer.fill", color: Moo.textDim)
                    .frame(width: 26, height: 26).opacity(c.hasNoBuild && c.autobuild ? 0.45 : 1)
                Text(c.currentBuildName.isEmpty ? "Nothing" : c.currentBuildName).font(Moo.title(13)).textCase(.uppercase).lineLimit(2).minimumScaleFactor(0.85)
                    .foregroundStyle(c.needsProject ? Moo.warning : (c.hasNoBuild ? Moo.textDim : Moo.text))
                Spacer(minLength: 0)
                Text(c.needsProject ? "choose one" : (c.hasNoBuild ? "auto" : ColonyText.turns(c.currentProdEta ?? 0))).font(Moo.body(11)).foregroundStyle(Moo.textSoft).fixedSize()
            }
            .padding(.leading, 12)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    private func value(_ v: Int) -> some View {
        Text(Moo.signed(v)).foregroundStyle(v < 0 ? Moo.danger : Moo.text).frame(width: EmpireScreen.columns.number, alignment: .trailing)
    }
}
