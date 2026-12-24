import AppKit
import SwiftUI

// MARK: - Configurar la partida: rivales a la izquierda, galaxia y reglas a la derecha en el orden de uso

struct MatchSetupView: View {
    @ObservedObject var store: GameStore
    @ObservedObject private var flow: NewGameFlow
    @StateObject private var picker = NewGamePickerCoordinator()
    @State private var galaxyField = CGRect.zero
    @State private var galaxyOpen = false
    @State private var victoryOpen = false
    @State private var startOpen = false
    @State private var askDefaults = false

    init(store: GameStore) {
        self.store = store
        self._flow = ObservedObject(wrappedValue: store.newGameFlow)
    }

    private var covered: Bool { picker.active != nil || galaxyOpen || askDefaults }

    var body: some View {
        ZStack {
            MenuPage(title: "Match setup", accent: Color(hex: flow.effectiveColorHex), keysOff: covered) {
                if let opts = flow.options {
                    empires(opts).offset(x: 28, y: 96)
                    settings(opts).offset(x: 484, y: 96)
                } else {
                    NewGameLoadingOverlay(error: flow.loadError) { Task { await store.loadSetupOptions(force: true) } }
                }
                NewGameNoticeBanner(flow: flow)
            } leading: {
                MooButton("Back", size: .large, key: .escape) {
                    flow.startError = nil
                    flow.saveNow()
                    store.menuRoute = .raceSelection
                }
            } trailing: {
                if let error = flow.startError ?? flow.seedError {
                    Text(error).font(Moo.body(13)).foregroundStyle(Moo.danger).lineLimit(2).multilineTextAlignment(.trailing).padding(.trailing, 12)
                }
                MooButton("Defaults", size: .large) { askDefaults = true }.disabled(flow.options == nil)
                MooButton("Start game", .primary, size: .large, key: .return) { Task { await store.startNewGame() } }
                    .disabled(flow.options == nil || flow.isStartingGame || flow.seedError != nil)
            }

            NewGameDropdownOverlay(picker: picker)
            if galaxyOpen, let opts = flow.options {
                GalaxyMenu(models: opts.galaxy.models, flow: flow, anchor: galaxyField) { galaxyOpen = false }
            }
            if askDefaults {
                MooPopup(title: "Restore default settings?", onCancel: { askDefaults = false }) {
                    Text("Resets galaxy, opponents, and rules. Your race is unchanged.").fixedSize(horizontal: false, vertical: true)
                } buttons: {
                    MooButton("Cancel", key: .escape) { askDefaults = false }
                    MooButton("Use defaults", .confirmDanger) {
                        askDefaults = false
                        if let opts = flow.options { flow.resetToDefaults(opts); flow.freeTakenRaces() }
                    }
                }
            }
        }
        .onDisappear { store.endNewGameFlowIfLeft() }
        .task {
            await store.loadSetupOptions()
            flow.freeTakenRaces()
        }
    }

    // MARK: Izquierda: tú y tus rivales

    private func empires(_ opts: SetupOptionsDto) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            MooLabel("You").padding(.bottom, 10)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    RaceEmblemView(folder: flow.effectiveAssetFolder, size: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(flow.effectiveRaceName.uppercased()).font(Moo.title(16)).raceText(Moo.race(flow.effectiveColorHex)).lineLimit(1)
                        Text(flow.raceKey == "race_random" ? "Chosen when the game starts" : flow.selectedCustomRace.map { "Custom race: \($0.name)" } ?? "Your race")
                            .font(Moo.body(13)).foregroundStyle(Moo.textSoft).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    MooButton("Change", size: .small) { flow.saveNow(); store.menuRoute = .raceSelection }
                }
                HStack(spacing: 10) {
                    Text("Leader").font(Moo.body(13)).foregroundStyle(Moo.textSoft).frame(width: 46, alignment: .leading)
                    MenuTextField(placeholder: "The race's own leader", text: $flow.playerName)
                }
            }
            .padding(14)
            .background(Moo.raised, in: MooStyle.tile)

            HStack(spacing: 12) {
                MooLabel("Opponents")
                Spacer()
                MooButton("All random", size: .small) { flow.opponentRaces = Array(repeating: "race_random", count: flow.opponents) }
                    .disabled(flow.opponentRaces.allSatisfy { $0 == "race_random" })
                MenuStepper(value: Binding(get: { flow.opponents }, set: { flow.setOpponentsCount($0) }), range: 1...flow.maxOpponentsForCurrentSize, width: 40)
            }
            .help(opts.galaxy.tooltips["opponents"] ?? "")
            .padding(.top, 22).padding(.bottom, 8)

            ForEach(0..<flow.opponents, id: \.self) { i in opponentRow(i, opts) }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(width: 440, height: 720, alignment: .topLeading)
        .mooPanel()
    }

    private func opponentRow(_ i: Int, _ opts: SetupOptionsDto) -> some View {
        let key = flow.opponentRaces.indices.contains(i) ? flow.opponentRaces[i] : "race_random"
        let taken = flow.takenRaces(except: i)   // el juego no admite dos imperios de la misma raza
        let race = opts.races.first { $0.key == key }
        return HStack(spacing: 10) {
            Text("\(i + 1)").font(Moo.body(13)).foregroundStyle(Moo.textSoft).frame(width: 14, alignment: .leading)
            RaceEmblemView(folder: race?.assetFolder ?? "Random", size: 28)
            MooDropdown(title: "Opponent \(i + 1)",
                        options: [(id: "race_random", label: "Random")] + opts.races.filter { $0.available && !taken.contains($0.key) }.map { (id: $0.key, label: $0.name) },
                        selection: Binding(get: { key }, set: { flow.syncOpponentsArray(); if flow.opponentRaces.indices.contains(i) { flow.opponentRaces[i] = $0 } }),
                        coordinator: picker)
        }
        .frame(height: 42)
        .overlay(alignment: .bottom) { Rectangle().fill(Moo.lineRow).frame(height: 1) }
    }

    // MARK: Derecha: ajustes

    private func settings(_ opts: SetupOptionsDto) -> some View {
        let g = opts.galaxy
        return VStack(alignment: .leading, spacing: 0) {
            MooLabel("Main settings").padding(.bottom, 14)
            HStack(alignment: .top, spacing: 24) {
                field("Galaxy", g.tooltips["galaxyModel"], width: 430) {
                    Button { galaxyOpen = true } label: {
                        HStack {
                            Text(galaxyName(g)).font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.text).lineLimit(1)
                            Spacer()
                            MooChevron()
                        }
                        .padding(.horizontal, 10).frame(height: 28).mooField(focused: galaxyOpen).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MooKit.stage)) } action: { galaxyField = $0 }
                    Text("Up to \(flow.maxEmpires) empires." + slowGalaxy).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                }
                choice("Difficulty", g.tooltips["difficulty"], g.difficulties, $flow.difficulty, width: 206)
                field("Turn limit", "Highest score wins on this turn. Ignored if Score victory is off.", width: 200) {
                    MenuStepper(value: $flow.victory.maxTurns, range: 50...5000, step: 50, width: 100, editable: true).disabled(!flow.victory.excellence)
                    if !flow.victory.excellence { Text("Score victory is off.").font(Moo.body(13)).foregroundStyle(Moo.textSoft) }
                }
            }

            MooLabel("Pacing").padding(.top, 24).padding(.bottom, 12)
            HStack(alignment: .top, spacing: 24) {
                choice("Research", g.tooltips["researchSpeed"], g.researchSpeeds, $flow.researchSpeed)
                choice("Production", g.tooltips["productionSpeed"], g.productionSpeeds, $flow.productionSpeed)
                choice("Population growth", g.tooltips["populationGrowthSpeed"], g.populationGrowthSpeeds, $flow.populationGrowthSpeed)
            }

            Rectangle().fill(Moo.line).frame(height: 1).padding(.top, 26).padding(.bottom, 20)

            MooLabel("In the galaxy").padding(.bottom, 12)
            HStack(spacing: 28) {
                MooCheckbox("Space pirates", isOn: flow.allowPirates) { flow.allowPirates.toggle() }.help(g.tooltips["allowPirates"] ?? "")
                MooCheckbox("Space monsters", isOn: flow.allowMonsters) { flow.allowMonsters.toggle() }.help(g.tooltips["allowMonsters"] ?? "")
                MooCheckbox("Antarans", isOn: flow.antarans) { flow.antarans.toggle() }.help(g.tooltips["antarans"] ?? "")
                MooCheckbox("Random events", isOn: flow.allowRandomEvents) { flow.allowRandomEvents.toggle() }.help(g.tooltips["allowRandomEvents"] ?? "")
                MooCheckbox("Independent planets", isOn: flow.allowIndependentPlanets) { flow.allowIndependentPlanets.toggle() }.help(g.tooltips["allowIndependentPlanets"] ?? "")
            }
            HStack(spacing: 28) {
                MooCheckbox("Racial traits", isOn: flow.allowPerks) { flow.allowPerks.toggle() }.help(g.tooltips["allowPerks"] ?? "")
                MooCheckbox("Balanced starting conditions", isOn: flow.spawnEarlyGamePlanets) { flow.spawnEarlyGamePlanets.toggle() }.help(g.tooltips["spawnEarlyGamePlanets"] ?? "")
            }
            .padding(.top, 12)
            HStack(alignment: .top, spacing: 24) {
                choice("Planetary density", g.tooltips["planetaryDensity"], g.planetaryDensities, $flow.planetaryDensity)
                field("Background", nil, width: 278) {
                    HStack(spacing: 8) {
                        if flow.galaxyNebula != GalaxyNebulaCatalog.randomKey,
                           let img = AssetCatalog.shared.image(absolutePath: GalaxyNebulaCatalog.imageURL(for: flow.galaxyNebula).path) {
                            Image(nsImage: img).resizable().scaledToFill().frame(width: 48, height: 28).clipped()
                        }
                        MooDropdown(title: "Background", options: GalaxyNebulaCatalog.menuOptions, selection: $flow.galaxyNebula, coordinator: picker)
                    }
                }
                field("Galaxy seed", "The same seed and settings always create the same galaxy.", width: 278) {
                    HStack(spacing: 8) {
                        MenuTextField(placeholder: "Random", text: Binding(get: { flow.seedText }, set: { flow.setManualSeedText($0) }))
                        MooButton("", icon: AssetCatalog.shared.swf("MatchSetup", 176)) { flow.randomizeSeed() }
                            .mooTip("New seed").accessibilityLabel("New seed")
                    }
                }
            }
            .padding(.top, 20)

            VStack(spacing: 8) {
                fold("Victory conditions", summary: victorySummary, open: $victoryOpen) {
                    HStack(spacing: 28) {
                        MooCheckbox("Economic", isOn: flow.victory.economic) { flow.victory.economic.toggle() }.help(g.tooltips["economic"] ?? "")
                        MooCheckbox("Diplomatic", isOn: flow.victory.diplomatic) { flow.victory.diplomatic.toggle() }.help(g.tooltips["diplomatic"] ?? "")
                        MooCheckbox("Technological", isOn: flow.victory.technological) { flow.victory.technological.toggle() }.help(g.tooltips["technological"] ?? "")
                        MooCheckbox("Score", isOn: flow.victory.excellence) { flow.victory.excellence.toggle() }.help(g.tooltips["excellence"] ?? "")
                        Spacer(minLength: 0)
                        Text("Conquest is always on.").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                    }
                }
                fold("Starting point", summary: g.startPoints.first { $0.key == flow.startPoint }?.name ?? "", open: $startOpen) {
                    HStack(spacing: 16) {
                        MooDropdown(title: "Starting point", options: g.startPoints.map { (id: $0.key, label: $0.name) }, selection: $flow.startPoint, coordinator: picker).frame(width: 278)
                        Text(g.tooltips["startPoint"] ?? "").font(Moo.body(13)).foregroundStyle(Moo.textSoft).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.top, 26)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22).padding(.vertical, 18)
        .frame(width: 928, height: 720, alignment: .topLeading)
        .mooPanel()
    }

    private func galaxyName(_ g: GalaxyOptionsDto) -> String {
        guard let model = g.models.first(where: { $0.key == flow.galaxyModel }) else { return "Random" }
        return model.name + " · " + (model.sizes.first { $0.key == flow.galaxySize }?.name ?? "Random size")
    }

    /// Las dos mayores de Circle y Simple Circle tardan entre uno y tres minutos y medio; Strange Huge, cerca de uno.
    private var slowGalaxy: String {
        if flow.galaxyModel == "galaxy_strange", flow.galaxySize == "huge_strange_galaxy" { return " Takes about a minute to create." }
        return ["galaxy_circle", "galaxy_simple_circle"].contains(flow.galaxyModel)
            && ["gargantuan_circle_galaxy", "brobdingnagian_circle_galaxy"].contains(flow.galaxySize) ? " Takes a few minutes to create." : ""
    }

    private var victorySummary: String {
        let v = flow.victory
        let on = [(v.economic, "Economic"), (v.diplomatic, "Diplomatic"), (v.technological, "Technological"), (v.excellence, "Score")].filter(\.0).map(\.1)
        return on.isEmpty ? "Conquest only" : on.joined(separator: ", ")
    }

    private func field<C: View>(_ label: String, _ tip: String?, width: CGFloat, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            MooCaps(label).help(tip ?? "")
            content()
        }
        .frame(width: width, alignment: .leading)
    }

    private func choice(_ label: String, _ tip: String?, _ options: [SetupOptionDto], _ selection: Binding<String>, width: CGFloat = 278) -> some View {
        field(label, tip, width: width) {
            MooDropdown(title: label, options: options.map { (id: $0.key, label: $0.name) }, selection: selection, coordinator: picker)
        }
    }

    private func fold<C: View>(_ title: String, summary: String, open: Binding<Bool>, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { open.wrappedValue.toggle() } label: {
                HStack(spacing: 12) {
                    Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Moo.accent).frame(width: 12)
                    MooLabel(title)
                    Spacer()
                    Text(summary).font(Moo.body(13)).foregroundStyle(Moo.textSoft).lineLimit(1)
                }
                .padding(.horizontal, 16).frame(height: 46).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open.wrappedValue { content().padding(.leading, 40).padding(.trailing, 16).padding(.bottom, 14) }
        }
        .background(Moo.raised, in: MooStyle.tile)
    }
}

// MARK: - Forma y tamaño en un solo menú

/// Formas a la izquierda y, a la derecha, los tamaños de la forma marcada. Un clic en un tamaño elige y cierra.
private struct GalaxyMenu: View {
    let models: [GalaxyModelOptionDto]
    @ObservedObject var flow: NewGameFlow
    let anchor: CGRect
    let close: () -> Void
    @Environment(\.mooStageSize) private var stage
    @State private var shape = 0
    @State private var size = 0
    @State private var inSizes = true

    private var shapes: [(key: String, name: String)] { [(NewGameFlow.random, "Random")] + models.map { ($0.key, $0.name) } }

    private func sizes(_ i: Int) -> [(key: String, name: String)] {
        [(NewGameFlow.random, i == 0 ? "Random" : "Random size")] + (models.indices.contains(i - 1) ? models[i - 1].sizes.map { ($0.key, $0.name) } : [])
    }

    private func choose() {
        flow.setGalaxy(model: shapes[shape].key, size: sizes(shape)[size].key)
        close()
    }

    private func highlight(_ i: Int) {
        guard shape != i else { return }
        shape = i
        size = sizes(i).firstIndex { shapes[i].key == flow.galaxyModel && $0.key == flow.galaxySize } ?? 0
    }

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .named(MooKit.stage)).origin
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.001).contentShape(Rectangle()).frame(width: stage.width, height: stage.height).onTapGesture(perform: close)
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        ForEach(Array(shapes.enumerated()), id: \.offset) { i, s in
                            row(s.name, on: shape == i, current: s.key == flow.galaxyModel, arrow: true) { highlight(i); inSizes = true }
                                .onHover { if $0 { highlight(i); inSizes = false } }
                        }
                    }
                    .frame(width: 200)
                    .padding(.vertical, 6)
                    .overlay(alignment: .trailing) { Rectangle().fill(Moo.line).frame(width: 1) }
                    VStack(spacing: 0) {
                        ForEach(Array(sizes(shape).enumerated()), id: \.offset) { i, s in
                            row(s.name, on: inSizes && size == i, current: shapes[shape].key == flow.galaxyModel && s.key == flow.galaxySize, arrow: false) { size = i; choose() }
                                .onHover { if $0 { size = i; inSizes = true } }
                        }
                    }
                    .frame(width: 320)
                    .padding(.vertical, 6)
                }
                .fixedSize()
                .mooMenuList()
                .compositingGroup()   // sin esto cada fila proyecta su propia sombra
                .shadow(color: .black.opacity(0.55), radius: 14, y: 8)
                .offset(x: anchor.minX, y: anchor.maxY + 2)
            }
            .offset(x: -origin.x, y: -origin.y)
        }
        .menuKey(.upArrow) { if inSizes { size = max(0, size - 1) } else { highlight(max(0, shape - 1)) } }
        .menuKey(.downArrow) { if inSizes { size = min(sizes(shape).count - 1, size + 1) } else { highlight(min(shapes.count - 1, shape + 1)) } }
        .menuKey(.leftArrow) { inSizes = false }
        .menuKey(.rightArrow) { inSizes = true }
        .menuKey(.return) { choose() }
        .menuKey(.escape, close)
        .onAppear {
            MooKit.endEditing()
            shape = shapes.firstIndex { $0.key == flow.galaxyModel } ?? 0
            size = sizes(shape).firstIndex { $0.key == flow.galaxySize } ?? 0
        }
    }

    private func row(_ name: String, on: Bool, current: Bool, arrow: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(name).font(Moo.body(13, weight: current ? .medium : .regular)).foregroundStyle(current ? Moo.accent : (on ? Moo.text : Moo.textSoft)).lineLimit(1)
                Spacer(minLength: 8)
                if arrow { Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(on ? Moo.accent : Moo.textDim) }
                else if current { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Moo.accent) }
            }
            .padding(.horizontal, 14).frame(height: 30).background(on ? Moo.selected : .clear).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Campos de los menús

struct MenuTextField: View {
    let placeholder: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Moo.textDim))
            .textFieldStyle(.plain).font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.text)
            .focused($focused)
            .onSubmit { focused = false }
            .onExitCommand { focused = false }
            .padding(.horizontal, 10).frame(height: 28).mooField(focused: focused)
    }
}

/// − valor +. `editable`: el número también se escribe.
struct MenuStepper: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step = 1
    var width: CGFloat = 60
    var editable = false
    @State private var draft = ""
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 0) {
            side("minus", enabled: value > range.lowerBound) { value = max(range.lowerBound, value - step) }
            if editable {
                TextField("", text: $draft).textFieldStyle(.plain).multilineTextAlignment(.center).focused($focused)
                    .onSubmit { focused = false }
                    .onExitCommand { draft = "\(value)"; focused = false }
                    .onChange(of: focused) { if !focused { value = min(range.upperBound, max(range.lowerBound, Int(draft) ?? value)); draft = "\(value)" } }
                    .onChange(of: value, initial: true) { draft = "\(value)" }
                    .onChange(of: draft) { if focused, let v = Int(draft), range.contains(v) { value = v } }   // un clic en START no quita el foco
                    .frame(width: width)
            } else {
                Text("\(value)").frame(width: width)
            }
            side("plus", enabled: value < range.upperBound) { value = min(range.upperBound, value + step) }
        }
        .font(Moo.body(13, weight: .bold)).monospacedDigit().foregroundStyle(isEnabled ? Moo.text : Moo.textDim)
        .frame(height: 30)
        .mooField(focused: focused)
    }

    private func side(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button { focused = false; action() } label: {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(enabled && isEnabled ? Moo.accent : Moo.textOff)
                .frame(width: 32, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}
