import AppKit
import SwiftUI

// MARK: - Raza personalizada: aspecto y nombres a la izquierda, rasgos con su costo a la derecha

struct CustomRaceView: View {
    @ObservedObject var store: GameStore
    @ObservedObject private var flow: NewGameFlow

    @State private var validation: CustomRaceValidateDto?
    @State private var validationGeneration = 0
    @State private var isSaving = false
    @State private var statusMessage: String?
    @State private var errorBanner: String?
    @State private var onlyChosen = false
    @State private var search = ""
    /// Raza guardada que se va a borrar, fijada al abrir la confirmación (no cambia aunque se siga editando el borrador).
    @State private var pendingDelete: CustomRaceDto?
    @StateObject private var picker = NewGamePickerCoordinator()

    init(store: GameStore) {
        self.store = store
        self._flow = ObservedObject(wrappedValue: store.newGameFlow)
    }

    private var catalog: PerkCatalogDto {
        flow.options?.perkCatalog ?? PerkCatalogDto(maxScore: 10, categories: [])
    }

    /// Puntaje calculado al vuelo en local mientras llega la respuesta de `custom_race_validate`.
    private var localScore: Int {
        var total = 0
        for cat in catalog.categories {
            for perk in cat.perks {
                let lvl = flow.customDraft.perks[perk.key] ?? 0
                if lvl > 0, let lv = perk.levels.first(where: { $0.level == lvl }) {
                    total += lv.score
                }
            }
        }
        return total
    }

    private var effectiveScore: Int { validation?.score ?? localScore }
    private var effectiveMaxScore: Int { validation?.maxScore ?? catalog.maxScore }
    private var remainingPoints: Int { effectiveMaxScore - effectiveScore }

    private var isValidToConfirm: Bool {
        let trimmedName = flow.customDraft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return false }
        if let v = validation { return v.valid }
        return localScore <= catalog.maxScore
    }

    /// Mapa perkKey -> nombre del rasgo activo que lo excluye.
    private var activeExclusions: [String: String] {
        var activeKeys = Set<String>()
        var namesByKey: [String: String] = [:]
        for cat in catalog.categories {
            for perk in cat.perks {
                namesByKey[perk.key] = perk.name
                if (flow.customDraft.perks[perk.key] ?? 0) > 0 {
                    activeKeys.insert(perk.key)
                }
            }
        }
        var excludedBy: [String: String] = [:]
        for cat in catalog.categories {
            for perk in cat.perks {
                if activeKeys.contains(perk.key) {
                    for ex in perk.exclusions where ex != perk.key {
                        excludedBy[ex] = perk.name
                    }
                } else {
                    for ex in perk.exclusions where activeKeys.contains(ex) {
                        excludedBy[perk.key] = namesByKey[ex] ?? ex
                    }
                }
            }
        }
        return excludedBy
    }

    /// Raza guardada ligada al borrador, solo si se puede borrar.
    private var deletableCurrent: CustomRaceDto? {
        guard let key = flow.editablePresetKey(flow.customDraft.savedKey) else { return nil }
        return flow.customRaces.first(where: { $0.key == key })
    }

    private var categories: [PerkCategoryDto] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return catalog.categories.compactMap { cat in
            let perks = cat.perks.filter { p in
                if onlyChosen, (flow.customDraft.perks[p.key] ?? 0) == 0 { return false }
                return q.isEmpty || cat.name.lowercased().contains(q) || p.name.lowercased().contains(q) || p.levels.contains { $0.name.lowercased().contains(q) }
            }
            return perks.isEmpty ? nil : PerkCategoryDto(key: cat.key, name: cat.name, perks: perks)
        }
    }

    var body: some View {
        ZStack {
            MenuPage(title: "Custom race", accent: nil, keysOff: picker.active != nil || pendingDelete != nil) {
                if let opts = flow.options {
                    identity(opts).offset(x: 28, y: 96)
                    traits.offset(x: 400, y: 96)
                } else {
                    NewGameLoadingOverlay(error: flow.loadError) { Task { await store.loadSetupOptions(force: true) } }
                }
                NewGameNoticeBanner(flow: flow, includeRaces: true)
            } leading: {
                MooButton("Back", size: .large, key: .escape) { store.menuRoute = .raceSelection }
            } trailing: {
                if let text = errorBanner ?? statusMessage {
                    Text(text).font(Moo.body(13)).foregroundStyle(errorBanner == nil ? Moo.textSoft : Moo.danger).lineLimit(2).padding(.trailing, 12)
                }
                if let race = deletableCurrent { MooButton("Delete", .danger, size: .large) { pendingDelete = race }.disabled(isSaving) }
                MooButton("Save", size: .large) { Task { await performSave() } }.disabled(!isValidToConfirm || isSaving || flow.options == nil)
                MooButton("Use this race", .primary, size: .large, key: .return, action: applyAndReturn).disabled(!isValidToConfirm || isSaving || flow.options == nil)
            }
            .menuKey(.upArrow) { if let o = flow.options { cycleStereotype(-1, in: o.stereotypes) } }
            .menuKey(.downArrow) { if let o = flow.options { cycleStereotype(1, in: o.stereotypes) } }
            .mooKeys(off: picker.active != nil || pendingDelete != nil)

            NewGameDropdownOverlay(picker: picker)

            if let race = pendingDelete {
                MooPopup(title: "Delete \(race.name.uppercased())?", onCancel: { pendingDelete = nil }) {
                    Text("The race will be deleted. Existing games are not affected.").fixedSize(horizontal: false, vertical: true)
                } buttons: {
                    MooButton("Cancel", key: .escape) { pendingDelete = nil }
                    MooButton("Delete", .confirmDanger) { pendingDelete = nil; Task { await performDelete(race) } }
                }
            }
        }
        .onDisappear { store.endNewGameFlowIfLeft() }
        .task {
            await store.loadSetupOptions()
            if flow.options != nil {
                ensureValidStereotype()
                await runValidation()
            }
        }
        .onChange(of: flow.customDraft.stereotypeKey) { _, _ in Task { await runValidation() } }
    }

    // MARK: Izquierda: aspecto, nombres y razas guardadas

    private func identity(_ opts: SetupOptionsDto) -> some View {
        let key = flow.customDraft.stereotypeKey
        return VStack(alignment: .leading, spacing: 0) {
            NewGameLeaderView(assetFolder: flow.assetFolder(forStereotypeKey: key), fallbackThumbnailPath: opts.races.first { $0.key == key }?.thumbnail,
                              raceColor: Color(hex: flow.colorHex(forStereotypeKey: key)), offsetY: 112, scale3D: 0.56)
                .frame(width: 356, height: 270)
                .background(RadialGradient(colors: [Color(hex: flow.colorHex(forStereotypeKey: key)).opacity(0.28), Moo.well], center: .center, startRadius: 15, endRadius: 200))
                .clipped()
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 10) {
                labeled("Looks like") {
                    MooDropdown(title: "Appearance", options: opts.stereotypes.map { (id: $0.key, label: $0.name) },
                                selection: Binding(get: { flow.customDraft.stereotypeKey }, set: { setStereotype($0, in: opts) }), coordinator: picker)
                }
                labeled("Save as") { MenuTextField(placeholder: "Name in your saved races", text: $flow.customDraft.name) }
                labeled("Leader") { MenuTextField(placeholder: "Name of the leader", text: $flow.customDraft.emperorName) }
            }
            .padding(14)
            HStack {
                MooLabel("Saved races")
                Spacer()
                MooButton("New race", size: .small) { startFreshCustomRace(opts) }
            }
            .padding(.horizontal, 14).frame(height: 40).mooHeaderBand()
            if !flow.customRaces.isEmpty {
                ScrollView { LazyVStack(spacing: 0) { ForEach(flow.customRaces) { savedRow($0) } } }
            }
            Spacer(minLength: 0)
        }
        .frame(width: 356, height: 720, alignment: .topLeading)
        .mooPanel()
    }

    private func labeled<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 10) {
            Text(label).font(Moo.body(13)).foregroundStyle(Moo.textSoft).frame(width: 76, alignment: .leading)
            content()
        }
    }

    private func savedRow(_ race: CustomRaceDto) -> some View {
        Button { loadSavedRace(race) } label: {
            HStack(spacing: 10) {
                RaceEmblemView(folder: flow.assetFolder(forStereotypeKey: race.stereotypeKey), size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(race.name).font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.text).lineLimit(1)
                    Text("\(race.emperorName) · \(Moo.plural(race.score, "point"))").font(Moo.body(11)).foregroundStyle(Moo.textSoft).lineLimit(1)
                }
                Spacer(minLength: 4)
                if race.readOnly { MooBadge(text: "Built-in") }
            }
            .padding(.horizontal, 14)
            .mooRow(selected: flow.customDraft.savedKey == race.key, height: 44)
        }
        .buttonStyle(.plain)
    }

    // MARK: Derecha: rasgos

    private var traits: some View {
        let over = remainingPoints < 0
        let shown = categories
        let excluded = activeExclusions
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("\(effectiveScore) / \(effectiveMaxScore)").font(Moo.title(20)).foregroundStyle(over ? Moo.danger : Moo.text).monospacedDigit()
                Text(over ? "\(Moo.plural(-remainingPoints, "point")) over the limit" : "\(Moo.plural(remainingPoints, "point")) left").font(Moo.body(13)).foregroundStyle(over ? Moo.danger : Moo.textSoft)
                Spacer()
                MooSegments(items: [.init(id: false, label: "All"), .init(id: true, label: "Chosen", count: flow.customDraft.perks.values.filter { $0 > 0 }.count)], selection: $onlyChosen)
                MooSearchField(placeholder: "Search traits", text: $search, width: 200)
                MooButton("Clear all", size: .small) { flow.customDraft.perks = [:]; Task { await runValidation() } }.disabled(flow.customDraft.perks.isEmpty)
            }
            .padding(.horizontal, 16).frame(height: 52).mooHeaderBand()
            ForEach(validation?.errors ?? [], id: \.self) {
                Text($0).font(Moo.body(13)).foregroundStyle(Moo.danger).padding(.horizontal, 16).padding(.vertical, 6)
            }
            if shown.isEmpty {
                MooEmptyState(title: onlyChosen && search.isEmpty ? "No traits chosen yet" : "No traits match", button: "Show all") { onlyChosen = false; search = "" }
            } else {
                ScrollView {
                    HStack(alignment: .top, spacing: 24) {
                        ForEach(Array(columns(shown).enumerated()), id: \.offset) { _, column in
                            VStack(alignment: .leading, spacing: 16) {
                                ForEach(column) { cat in
                                    VStack(alignment: .leading, spacing: 0) {
                                        if cat.perks.first?.name != cat.name { MooCaps(cat.name).padding(.bottom, 4) }   // el primer rasgo ya lleva el nombre
                                        ForEach(cat.perks) { perkRow($0, excludedBy: excluded[$0.key]) }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(width: 1012, height: 720, alignment: .topLeading)
        .mooPanel()
    }

    /// Reparte las categorías en dos columnas de alto parecido, sin cambiar su orden.
    private func columns(_ cats: [PerkCategoryDto]) -> [[PerkCategoryDto]] {
        func height(_ c: PerkCategoryDto) -> Int { 34 + c.perks.reduce(0) { $0 + ($1.levels.count > 1 ? 74 : 38) } }
        let half = cats.reduce(0) { $0 + height($1) } / 2
        var sum = 0, left: [PerkCategoryDto] = [], right: [PerkCategoryDto] = []
        for c in cats { if sum < half { left.append(c); sum += height(c) } else { right.append(c) } }
        return [left, right]
    }

    @ViewBuilder private func perkRow(_ perk: PerkDefDto, excludedBy: String?) -> some View {
        let chosen = flow.customDraft.perks[perk.key] ?? 0
        let levels = perk.levels.filter { $0.level > 0 }
        let blocked = excludedBy != nil && chosen == 0
        let icon = levels.first { $0.level == chosen }?.icon ?? perk.icon ?? levels.first?.icon
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                GameAssetImage(AssetCatalog.shared.image(relativePath: icon), fallback: "sparkles").frame(width: 26, height: 26).saturation(blocked ? 0 : 1)
                if levels.count == 1, let lv = levels.first {
                    MooCheckbox(Moo.minus(perk.name), isOn: chosen > 0) { setPerk(perk.key, level: chosen > 0 ? 0 : lv.level) }.disabled(blocked)
                } else {
                    Text(perk.name).font(Moo.body(13, weight: .medium)).foregroundStyle(blocked ? Moo.textDim : Moo.text).lineLimit(1)
                }
                Spacer(minLength: 8)
                if blocked, let excludedBy {
                    Text("Not with \(excludedBy)").font(Moo.body(11)).foregroundStyle(Moo.textDim).lineLimit(1)
                } else if levels.count == 1, let lv = levels.first {
                    cost(lv.score)
                } else if levels.count > 4 {
                    MooDropdown(title: perk.name, options: [(id: 0, label: "None")] + levels.map { (id: $0.level, label: "\(Moo.minus($0.name))  \(Moo.signed($0.score))") },
                                selection: Binding(get: { chosen }, set: { setPerk(perk.key, level: $0) }), coordinator: picker).frame(width: 220)
                }
            }
            if (2...4).contains(levels.count) {
                HStack(spacing: 6) {
                    ForEach(levels) { lv in
                        let on = chosen == lv.level
                        Button { setPerk(perk.key, level: on ? 0 : lv.level) } label: {
                            HStack(spacing: 6) {
                                Text(Moo.minus(lv.name)).font(Moo.body(13)).foregroundStyle(blocked ? Moo.textDim : (on ? Moo.text : Moo.textSoft)).lineLimit(1).minimumScaleFactor(0.85)
                                Spacer(minLength: 2)
                                cost(lv.score)
                            }
                            .padding(.horizontal, 8).frame(height: 26)
                            .background(on ? Moo.selected : Moo.well, in: MooStyle.tile(99))
                            .overlay(MooStyle.tile(99).strokeBorder(on ? Moo.accent : Moo.lineControl, lineWidth: 1))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(blocked)
                        .mooTip("\(perk.name): \(Moo.minus(lv.name))", NewGameTooltipParser.parse(lv.description).body)
                    }
                }
            }
        }
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(Moo.lineRow).frame(height: 1) }
        .modifier(PerkTip(perk: perk, level: levels.count == 1 ? levels.first : levels.first { $0.level == chosen && levels.count > 4 }))
    }

    /// Un rasgo cuesta puntos; una desventaja los devuelve.
    private func cost(_ score: Int) -> some View {
        Text(Moo.signed(score)).font(Moo.body(13, weight: .bold)).foregroundStyle(score < 0 ? Moo.positive : Moo.textSoft).monospacedDigit()
    }

    // MARK: - Acciones y llamadas RPC

    private func ensureValidStereotype() {
        guard let opts = flow.options, !opts.stereotypes.isEmpty else { return }
        if !opts.stereotypes.contains(where: { $0.key == flow.customDraft.stereotypeKey }) {
            flow.customDraft.stereotypeKey = opts.stereotypes[0].key
        }
        if flow.customDraft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let base = opts.stereotypes.first(where: { $0.key == flow.customDraft.stereotypeKey })?.name ?? "Custom"
            flow.customDraft.name = "\(base) Custom"
        }
        if flow.customDraft.emperorName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let emp = opts.races.first(where: { $0.key == flow.customDraft.stereotypeKey })?.emperorName ?? "Emperor"
            flow.customDraft.emperorName = emp
        }
    }

    private func setStereotype(_ key: String, in opts: SetupOptionsDto) {
        let oldEmp = opts.races.first(where: { $0.key == flow.customDraft.stereotypeKey })?.emperorName
        flow.customDraft.stereotypeKey = key
        if flow.customDraft.emperorName.isEmpty || flow.customDraft.emperorName == oldEmp {
            if let newEmp = opts.races.first(where: { $0.key == key })?.emperorName, !newEmp.isEmpty {
                flow.customDraft.emperorName = newEmp
            }
        }
    }

    private func cycleStereotype(_ delta: Int, in list: [SetupStereotypeDto]) {
        guard !list.isEmpty, let opts = flow.options else { return }
        let idx = list.firstIndex(where: { $0.key == flow.customDraft.stereotypeKey }) ?? 0
        let next = (idx + delta + list.count) % list.count
        setStereotype(list[next].key, in: opts)
    }

    private func setPerk(_ key: String, level: Int) {
        if level <= 0 {
            flow.customDraft.perks.removeValue(forKey: key)
        } else {
            flow.customDraft.perks[key] = level
        }
        statusMessage = nil
        errorBanner = nil
        Task { await runValidation() }
    }

    private func startFreshCustomRace(_ opts: SetupOptionsDto) {
        let stereo = flow.customDraft.stereotypeKey.isEmpty
            ? (opts.stereotypes.first?.key ?? "race_humans")
            : flow.customDraft.stereotypeKey
        let baseRace = opts.races.first(where: { $0.key == stereo })
        flow.replaceCustomDraft(CustomRaceDraft(
            savedKey: nil,
            name: "\(baseRace?.name ?? "Custom") Custom",
            emperorName: baseRace?.emperorName ?? "Emperor",
            stereotypeKey: stereo,
            perks: [:]
        ))
        statusMessage = nil
        errorBanner = nil
        Task { await runValidation() }
    }

    private func loadSavedRace(_ saved: CustomRaceDto) {
        flow.replaceCustomDraft(CustomRaceDraft(
            savedKey: saved.readOnly ? nil : saved.key,
            name: saved.name,
            emperorName: saved.emperorName,
            stereotypeKey: saved.stereotypeKey,
            perks: saved.perks
        ))
        statusMessage = saved.readOnly ? "Default race. Saving creates an editable copy." : nil
        errorBanner = nil
        Task { await runValidation() }
    }

    private func runValidation() async {
        validationGeneration += 1
        let gen = validationGeneration
        do {
            let res = try await store.validateCustomRace(
                stereotypeKey: flow.customDraft.stereotypeKey,
                perks: flow.customDraft.perks
            )
            guard gen == validationGeneration else { return }
            validation = res
        } catch {
            guard gen == validationGeneration else { return }
            errorBanner = error.localizedDescription
        }
    }

    private func performSave() async {
        let sent = flow.customDraft
        let trimmedName = sent.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorBanner = "Enter a name before saving."
            return
        }
        let generation = flow.customDraftGeneration
        // Solo se pide actualizar un preset que existe y es editable; si no, se crea uno nuevo.
        let updateKey = flow.editablePresetKey(sent.savedKey)
        isSaving = true
        errorBanner = nil
        statusMessage = nil
        do {
            let saved = try await store.saveCustomRace(
                key: updateKey,
                name: trimmedName,
                emperorName: sent.emperorName.trimmingCharacters(in: .whitespacesAndNewlines),
                stereotypeKey: sent.stereotypeKey,
                perks: sent.perks
            )
            // El catálogo ya se actualizó; el editor solo se toca si sigue siendo el mismo borrador.
            if generation == flow.customDraftGeneration {
                flow.customDraft.savedKey = saved.key
                if flow.customDraft.name == sent.name { flow.customDraft.name = saved.name }
                if flow.customDraft.emperorName == sent.emperorName { flow.customDraft.emperorName = saved.emperorName }
                statusMessage = "Saved “\(saved.name)”."
            }
        } catch {
            if generation == flow.customDraftGeneration { errorBanner = error.localizedDescription }
        }
        isSaving = false
    }

    private func performDelete(_ target: CustomRaceDto) async {
        let generation = flow.customDraftGeneration
        isSaving = true
        errorBanner = nil
        statusMessage = nil
        do {
            try await store.deleteCustomRace(key: target.key)
            if generation == flow.customDraftGeneration { statusMessage = "Deleted “\(target.name)”." }
        } catch {
            if generation == flow.customDraftGeneration { errorBanner = error.localizedDescription }
        }
        isSaving = false
    }

    private func applyAndReturn() {
        let trimmedName = flow.customDraft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEmp = flow.customDraft.emperorName.trimmingCharacters(in: .whitespacesAndNewlines)
        let stereo = flow.customDraft.stereotypeKey
        // `key` es la clave de juego del original (`<aspecto>_custom`); el preset ligado va aparte, en `presetKey`.
        let chosen = CustomRaceDto(
            key: "\(stereo)_custom",
            name: trimmedName.isEmpty ? "Custom Empire" : trimmedName,
            emperorName: trimmedEmp.isEmpty ? (flow.options?.races.first(where: { $0.key == stereo })?.emperorName ?? "Emperor") : trimmedEmp,
            stereotypeKey: stereo,
            colorHex: flow.colorHex(forStereotypeKey: stereo),
            perks: flow.customDraft.perks.filter { $0.value > 0 },
            score: effectiveScore,
            readOnly: false
        )
        flow.applyCustomDraft(chosen, presetKey: flow.editablePresetKey(flow.customDraft.savedKey))
        flow.saveNow()
        store.menuRoute = .raceSelection
    }
}

private struct PerkTip: ViewModifier {
    let perk: PerkDefDto
    let level: PerkLevelDto?
    @ViewBuilder func body(content: Content) -> some View {
        if let level { content.contentShape(Rectangle()).mooTip(perk.name, NewGameTooltipParser.parse(level.description).body) } else { content }
    }
}
