import AppKit
import SwiftUI

// MARK: - Elegir raza: líder 3D al centro y la fila de retratos abajo

struct RaceSelectionView: View {
    @ObservedObject var store: GameStore
    @ObservedObject private var flow: NewGameFlow
    @State private var reading = false
    @StateObject private var picker = NewGamePickerCoordinator()
    /// Voz del narrador que puso esta pantalla.
    @State private var narrator: Int?

    init(store: GameStore) {
        self.store = store
        self._flow = ObservedObject(wrappedValue: store.newGameFlow)
    }

    private var races: [SetupRaceDto] { flow.options?.races ?? [] }

    /// La elegida o, con una personalizada, la raza de la que toma la apariencia: desde ahí siguen las flechas.
    private var shownKey: String? { flow.selectedCustomRace?.stereotypeKey ?? flow.raceKey }

    /// Lista de razas personalizadas; "" es ninguna.
    private var customPick: Binding<String> {
        Binding(get: { flow.selectedCustomRace == nil ? "" : flow.selectedCustomPresetKey ?? "" }, set: { key in
            if let r = flow.customRaces.first(where: { $0.key == key }) { flow.selectCustomRace(r) }
            else if flow.selectedCustomPresetKey != nil, let r = races.first(where: { $0.key == shownKey }) ?? races.first { flow.selectStandardRace(r) }
        })
    }

    private var isRandom: Bool { flow.selectedCustomRace == nil && flow.raceKey == "race_random" }
    private var covered: Bool { reading || picker.active != nil }

    private var canProceed: Bool { flow.selectedCustomRace != nil || isRandom || flow.selectedStandardRace?.available == true }

    var body: some View {
        ZStack {
            MenuPage(title: "Select your race", accent: Color(hex: flow.effectiveColorHex), keysOff: covered) {
                if flow.options != nil {
                    leader
                    summary.offset(x: 60, y: 140)
                    lore.offset(x: 1040, y: 156)
                    portraits.offset(y: 662)
                } else {
                    NewGameLoadingOverlay(error: flow.loadError) { Task { await store.loadSetupOptions(force: true) } }
                }
                NewGameNoticeBanner(flow: flow, includeRaces: true)
            } leading: {
                MooButton("Back", size: .large, key: .escape) { flow.saveNow(); store.menuRoute = .main }
            } trailing: {
                Group {
                    if !flow.customRaces.isEmpty {
                        let none = flow.selectedCustomRace == nil ? "Custom races" : flow.selectedCustomPresetKey == nil ? "Unsaved custom race" : "None"
                        MooDropdown(title: "Custom races", options: [("", none)] + flow.customRaces.map { ($0.key, $0.name + ($0.readOnly ? " (built in)" : "")) }, selection: customPick, height: 40, coordinator: picker)
                            .frame(width: 210)
                    }
                    MooButton("Customize", size: .large) {
                        flow.beginCustomizingCurrentRace()
                        store.menuRoute = .customRace
                    }
                    MooButton("Random", size: .large) { flow.selectRandomRace(); next() }
                    MooButton("Next", .primary, size: .large, key: .return, action: next).disabled(!canProceed)
                }
                .disabled(flow.options == nil)
            }
            .menuKey(.leftArrow) { move(-1) }
            .menuKey(.rightArrow) { move(1) }
            .mooKeys(off: covered)

            NewGameDropdownOverlay(picker: picker)
            if reading, let race = loreRace {
                MooPopup(title: race.name.uppercased(), width: 640, icon: AssetCatalog.shared.raceLogo(folder: race.assetFolder), onCancel: { reading = false }) {
                    VStack(alignment: .leading, spacing: 12) {
                        if !race.shortDescription.isEmpty { Text(race.shortDescription).foregroundStyle(Moo.text) }
                        Text(race.description.trimmingCharacters(in: .whitespacesAndNewlines)).font(Moo.body(16)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    }
                } buttons: {
                    MooButton("Close", key: .escape) { reading = false }
                }
            }
        }
        .onDisappear {
            stopNarrator()
            store.endNewGameFlowIfLeft()
        }
        .task { await store.loadSetupOptions() }
        // MainMenuController.PlayRaceAudio: el narrador presenta la raza un momento después de elegirla
        .task(id: flow.selectedStandardRace?.key) {
            stopNarrator()
            guard let race = flow.selectedStandardRace else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            narrator = AudioManager.shared.playVoice("razas/\(race.assetFolder.lowercased())")
        }
    }

    private func stopNarrator() {
        if let narrator { AudioManager.shared.stopVoice(token: narrator) }
        narrator = nil
    }

    private func next() {
        guard canProceed else { return }
        flow.saveNow()
        store.menuRoute = .matchSetup
    }

    private func move(_ step: Int) {
        var i = (races.firstIndex { $0.key == shownKey } ?? (step > 0 ? -1 : races.count)) + step
        while races.indices.contains(i), !races[i].available { i += step }
        if races.indices.contains(i) { flow.selectStandardRace(races[i]) }
    }

    // MARK: Líder

    /// Recortado bajo el título (los cristales de los silicoides lo cruzaban) y desvanecido hacia la fila de retratos.
    /// Escala y altura de los líderes que con el encuadre común quedan chicos, bajos o encima de los textos.
    private static let framing: [String: (scale: CGFloat, offsetY: CGFloat)] = [
        "mrrshan": (1.6, 14), "sakkra": (1.0, -96), "terran": (1.15, 40),
        "silicoid": (0.75, -42), "trilarian": (0.74, 6), "elerian": (0.86, 10),
    ]

    @ViewBuilder private var leader: some View {
        if !isRandom {
            let folder = flow.effectiveAssetFolder
            let (scale, offsetY) = Self.framing[folder.lowercased()] ?? AssetCatalog.modFraming("personajes/" + folder.lowercased()).map { (scale: $0.0, offsetY: $0.1) } ?? (0.96, 14)
            NewGameLeaderView(assetFolder: folder, fallbackThumbnailPath: flow.selectedStandardRace?.thumbnail, raceColor: Color(hex: flow.effectiveColorHex),
                              offsetY: offsetY, scale3D: scale)
                .frame(width: Moo.design.width, height: Moo.design.height)
                .mask(alignment: .top) {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.05), .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 600).padding(.top, 76)
                }
                .allowsHitTesting(false)
        }
    }

    // MARK: Nombre y rasgos

    private var summary: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                RaceEmblemView(folder: isRandom ? "Random" : flow.effectiveAssetFolder, size: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text(flow.effectiveDisplayName.uppercased()).font(Moo.title(40)).foregroundStyle(Moo.text).lineLimit(1).minimumScaleFactor(0.6)
                    Text(isRandom ? "Any race, chosen when the game starts." : flow.effectiveEmperorName).font(Moo.body(13)).foregroundStyle(Moo.textSoft).lineLimit(1)
                }
            }
            VStack(spacing: 0) {
                if let custom = flow.selectedCustomRace, let catalog = flow.options?.perkCatalog {
                    ForEach(catalog.perks(of: custom), id: \.key) { p in
                        perkRow(icon: p.icon, text: p.title, score: p.score).mooTip(p.title, p.desc)
                    }
                } else if let race = flow.selectedStandardRace {
                    ForEach(race.perks) { p in
                        let tip = NewGameTooltipParser.parse(p.tooltip)
                        perkRow(icon: p.icon, text: p.text, score: nil).mooTip(p.text, tip.body)
                    }
                }
            }
            .padding(.top, 18)
        }
        .frame(width: 380, alignment: .leading)
    }

    private func perkRow(icon: String?, text: String, score: Int?) -> some View {
        HStack(spacing: 12) {
            GameAssetImage(AssetCatalog.shared.image(relativePath: icon), fallback: "sparkles").frame(width: 30, height: 30)
            Text(text).font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let score { Text(Moo.signed(score)).font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.textSoft) }
        }
        .frame(height: flow.selectedCustomRace == nil ? 48 : 40)   // una personalizada puede llevar más de nueve rasgos
        .overlay(alignment: .bottom) { Rectangle().fill(Moo.lineRow).frame(height: 1) }
        .contentShape(Rectangle())
    }

    // MARK: Historia

    private var loreRace: SetupRaceDto? {
        flow.selectedStandardRace ?? flow.options?.races.first { $0.key == flow.selectedCustomRace?.stereotypeKey }
    }

    private var lore: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let custom = flow.selectedCustomRace, let max = flow.options?.perkCatalog.maxScore {
                MooBadge(text: "Custom race", fill: Moo.primary, color: .white)
                Text("\(custom.score) of \(max) trait points. Appearance: \(loreRace?.name ?? "").")
                    .font(Moo.body(13)).foregroundStyle(Moo.text).fixedSize(horizontal: false, vertical: true)
            }
            if let race = loreRace {
                Text(race.description.components(separatedBy: "\n\n")[0].trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(Moo.body(13)).lineSpacing(5).foregroundStyle(Moo.textSoft).fixedSize(horizontal: false, vertical: true)
                Button { reading = true } label: { Text("Read more").font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.accent).padding(.vertical, 4).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
            }
        }
        .frame(width: 350, alignment: .leading)
    }

    // MARK: Fila de retratos

    /// Todas caben sin deslizar hasta 18; con más razas de mods la fila se desliza y sigue a las flechas.
    private var portraits: some View {
        let all = races, gap: CGFloat = 6
        let width = max(68, min(84, (1384 - 34 - gap * CGFloat(max(0, all.count - 1))) / CGFloat(max(1, all.count))))
        let row = HStack(alignment: .bottom, spacing: gap) { ForEach(all) { tile($0, width: width) } }.padding(2)
        return Group {
            if CGFloat(all.count) * (width + gap) + 34 > 1390 {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) { row }
                        .onChange(of: shownKey, initial: true) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
                }
                .frame(width: 1388)
            } else {
                row
            }
        }
        .frame(width: Moo.design.width, height: 156)
    }

    private func tile(_ r: SetupRaceDto, width: CGFloat) -> some View {
        let on = flow.selectedCustomRace == nil && r.key == flow.raceKey, available = r.available
        let w = on ? width + 34 : width
        return Button { flow.selectStandardRace(r) } label: {
            ZStack(alignment: .bottom) {
                if let img = AssetCatalog.shared.racePortrait(folder: r.assetFolder) {
                    Image(nsImage: img).resizable().interpolation(.high).scaledToFill().frame(width: w, height: 190).offset(y: 6)
                        .frame(width: w, height: 150, alignment: .top).clipped()
                        .brightness(on ? 0 : -0.12).saturation(available ? 1 : 0)
                }
                VStack(spacing: 3) {
                    Text(r.name.uppercased()).font(Moo.title(11)).foregroundStyle(available ? Moo.text : Moo.textDim).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.85)
                    HStack(spacing: 2) { ForEach(Array(r.perks.prefix(3).map(\.icon).enumerated()), id: \.offset) { GameAssetImage(AssetCatalog.shared.image(relativePath: $0.element)).frame(width: 18, height: 18) } }
                        .frame(height: 18)
                }
                .padding(.horizontal, 3).padding(.top, 16).padding(.bottom, 8)
                .frame(width: w)
                .background(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: Moo.space, location: 0.55)], startPoint: .top, endPoint: .bottom))
            }
            .frame(width: w, height: 150)
            .background(Moo.panel)
            .overlay(alignment: .top) {
                if r.dlc { MooBadge(text: "DLC", fill: Moo.primary, color: .white).padding(.top, 5) }
            }
            .overlay(alignment: .bottom) { Rectangle().fill(Color(hex: r.colorHex)).frame(height: 3) }
            .mooClip()
            .overlay { if on { MooStyle.tile.strokeBorder(Moo.accent, lineWidth: 2) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .help(available ? r.shortDescription : "This race is not installed.")
        .id(r.key)
    }
}

extension PerkCatalogDto {
    /// Rasgos elegidos de una raza personalizada, en el orden del catálogo.
    func perks(of custom: CustomRaceDto) -> [(key: String, title: String, desc: String, icon: String?, score: Int)] {
        categories.flatMap(\.perks).compactMap { perk in
            guard let n = custom.perks[perk.key], n > 0, let lv = perk.levels.first(where: { $0.level == n }) else { return nil }
            let title = lv.name.isEmpty || lv.name.caseInsensitiveCompare(perk.name) == .orderedSame ? perk.name : "\(perk.name): \(lv.name)"
            return (perk.key, title, NewGameTooltipParser.parse(lv.description).body, lv.icon ?? perk.icon, lv.score)
        }
    }
}
