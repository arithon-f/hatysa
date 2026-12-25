import AppKit
import SwiftUI

// MARK: - Opciones (menú principal, pausa o ⌘,). Sobre una partida deja ver el mapa detrás.

struct OptionsView: View {
    enum Tab: String, CaseIterable { case display = "Display", audio = "Sound", gameplay = "Gameplay", events = "Events", keys = "Shortcuts" }

    @ObservedObject var store: GameStore
    @ObservedObject private var audio = AudioManager.shared
    @ObservedObject private var prefs = GamePrefs.shared
    @StateObject private var picker = NewGamePickerCoordinator()

    @State private var activeTab: Tab = .display
    @AppStorage(MooAnim.reducirKey) private var reduceAnimations = false
    @AppStorage("MOO_ORBIT") private var keepOrbitsAnimated = false
    @AppStorage("MOO_SPIN") private var keepPlanetSpin = false

    var body: some View {
        ZStack {
            if store.snapshot == nil {
                MenuSpaceBackdrop(camera: .loadGame, dimmed: true).mooStageFill()
            } else {
                Moo.scrim.mooStageScrim { store.closeOptions() }
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center) {
                    MooHeader(text: "Options")
                    Spacer()
                    MooTabs(items: Tab.allCases.map { (id: $0, label: $0.rawValue) }, selection: $activeTab)
                }
                .padding(.horizontal, 24).frame(height: 72).mooHeaderBand()

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        switch activeTab {
                        case .display: displayTab
                        case .audio: audioTab
                        case .gameplay: gameplayTab
                        case .events: EventOptionsTab().padding(.vertical, 14)
                        case .keys: keysTab
                        }
                    }
                    .padding(.horizontal, 24).padding(.vertical, 8)
                }
                .id(activeTab)
                .frame(height: 600)
                .mooSwap(on: activeTab)

                HStack {
                    if activeTab != .keys { MooButton("Defaults", size: .large, action: resetTab).help("Resets this tab only.") }
                    Spacer()
                    MooButton("Done", size: .large, key: .escape) { store.closeOptions() }
                }
                .padding(.horizontal, 24).frame(height: 72)
                .overlay(alignment: .top) { Rectangle().fill(Moo.line).frame(height: 1) }
            }
            .frame(width: 860)
            .mooPanel(floating: true)
            .contentShape(Rectangle())
            .onTapGesture { }
            .menuKey(.leftArrow) { step(-1) }
            .menuKey(.rightArrow) { step(1) }
            .mooCard()
            .mooKeys(off: picker.active != nil)

            NewGameDropdownOverlay(picker: picker)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func step(_ n: Int) {
        let all = Tab.allCases, i = (all.firstIndex(of: activeTab) ?? 0) + n
        if all.indices.contains(i) { activeTab = all[i] }
    }

    // MARK: Pantalla

    @ViewBuilder private var displayTab: some View {
        let harness = DisplayManager.isHarnessSession, windowed = prefs.displayMode == .windowed
        choice("Display mode", harness ? "Locked while screenshots are being taken." : "Fullscreen opens its own Space. Borderless covers the current one. ⌘⏎ switches.",
               DisplayMode.allCases.map { ($0, $0.label) }, Binding(get: { prefs.displayMode }, set: { DisplayManager.shared.setMode($0) }))
            .disabled(harness)
        OptionRow("Monitor", windowed ? "Used by the fullscreen and borderless modes." : "") {
            MooDropdown(title: "Monitor", options: DisplayManager.screenOptions(),
                        selection: Binding(get: { prefs.preferredScreenName }, set: { prefs.preferredScreenName = $0; if prefs.displayMode != .windowed { DisplayManager.shared.applyDisplayMode() } }),
                        coordinator: picker).frame(width: 280)
        }
        .disabled(windowed || harness)
        choice("Anti-aliasing", windowed ? "Smooths the edges of 3D objects. 4× uses about 200 MB more video memory." : "Smooths the edges of 3D objects. Limited to 2× outside a window.",
               MooPrefs.antiAliasingValues.map { ($0, $0 == 0 ? "Off" : "\($0)×") }, $prefs.antiAliasing)
        choice("Frame rate limit", "For the map and the 3D planets. 120 needs a ProMotion display.", MooPrefs.frameRateValues.map { ($0, "\($0)") }, $prefs.frameRateCap)
        slider("Map background brightness", "", $prefs.nebulaBrightness, MooPrefs.nebulaRange) { "\(Int(($0 * 100).rounded()))%" }
        choice("Planet labels", "Names, population and production on the map.", [(false, "Original"), (true, "Plates")], $prefs.planetPlates)
        choice("Interface style", store.styleLocked ? "Close the open design, audience or report to change it." : "Icons, colors and shapes of every other screen.", [(InterfaceStyle.original, "Original"), (.plates, "Plates"), (.glass, "Glass")], $prefs.interfaceStyle)
            .disabled(store.styleLocked)
        toggle("3D characters and GNN studio", "Disable for better performance. Takes effect on restart.", $prefs.detail3D)
    }

    // MARK: Sonido

    @ViewBuilder private var audioTab: some View {
        toggle("Sound", "Toggle with ⌘⇧M.", Binding(get: { !audio.muted }, set: { audio.muted = !$0; if $0 { audio.click() } }))
        Group {
            volume("Overall volume", "", Binding(get: { Double(audio.master) }, set: { audio.master = Float($0) }))
            volume("Music", "", Binding(get: { Double(audio.music) }, set: { audio.music = Float($0) }))
            OptionRow("Effects", "") {
                MooButton("Test", size: .small) { audio.play("NOTIFICATION_RESEARCH_COMPLETE") }
                sliderControl(Binding(get: { Double(audio.sfx) }, set: { audio.sfx = Float($0) }), 0...1, 0.01) { "\(Int(($0 * 100).rounded()))%" }
            }
            volume("Voices", "Your advisor and the GNN anchors.", Binding(get: { Double(audio.voice) }, set: { audio.voice = Float($0) }))
        }
        .disabled(audio.muted)
    }

    // MARK: Juego

    @ViewBuilder private var gameplayTab: some View {
        section("Turns and saves")
        toggle("Auto-turn", "Ends turns for you until something needs your attention.", $store.autoTurnOn)
        choice("Autosaves to keep", "Saved at the end of each turn.", MooPrefs.autosaveValues.map { ($0, $0 == 0 ? "Off" : "\($0)") }, $prefs.autosaveCount)
        toggle("Save at the start of the turn", "Also autosaves before your first order.", $prefs.turnStartCheckpoint)

        if TacticalAssets.available {
            section("Battles")
            choice("Space battles", "Command your ships yourself, or always let your captains fight and see the result.", [(false, "Ask each time"), (true, "Auto-resolve")], $prefs.autoResolveBattles)
                .onChange(of: prefs.autoResolveBattles) { Task { await store.syncTacticalConfig() } }
        }

        section("News and advisor")
        toggle("Advisor voice", "", Binding(get: { !prefs.disableAdvisor }, set: { prefs.disableAdvisor = !$0 }))

        section("Animations")
        toggle("Animate your fleets", "", Binding(get: { !prefs.skipPlayerFleetAnim }, set: { prefs.skipPlayerFleetAnim = !$0 }))
        toggle("Animate other empires' fleets", "", Binding(get: { !prefs.skipEnemyFleetAnim }, set: { prefs.skipEnemyFleetAnim = !$0 }))
        slider("Fleet travel speed", "", $prefs.fleetTravelSpeed, MooPrefs.fleetSpeedRange) { "\(Moo.num($0, decimals: 2))×" }
        toggle("Reduce animations", "Turns off transitions, planet spin and turn animations.", $reduceAnimations)
        Group {
            toggle("Keep planets orbiting", "Even with reduced animations. Restart the game to apply.", $keepOrbitsAnimated)
            toggle("Keep planets spinning", "Even with reduced animations. Restart the game to apply.", $keepPlanetSpin)
        }
        .disabled(!reduceAnimations)

        section("Camera")
        slider("Camera speed", "When the map moves to a system, fleet or notice.", $prefs.cameraFlySpeed, MooPrefs.cameraSpeedRange) { "\(Moo.num($0, decimals: 2))×" }
        toggle("Move the map from the screen edges", "In fullscreen and borderless modes.", $prefs.edgePanInFullscreen)
        toggle("Keep the zoom level", "When the map moves to a system, fleet or notice.", $prefs.keepZoomOnFocus)

        section("Updates")
        toggle("Check for new versions", "Asks GitHub when Hatysa opens, and shows a button in the main menu if there is one.", $prefs.checkUpdates)
    }

    // MARK: Atajos

    private var keysTab: some View {
        let game = ("Game", [("⌘O", "Load game"), ("⌘S", "Save game"), ("⌘T", "Research"), ("⌘,", "Options"), ("⌘⇧M", "Sound on or off"), ("⌘⏎", "Full screen"), ("?", "Hold for this list")])
        let fKeys = ("Function keys", [("F1", "Empire"), ("F2", "Fleets"), ("F3", "Research"), ("F4", "Races"), ("F5", "Planets"), ("F6", "Victory")])
        return HStack(alignment: .top, spacing: 0) {
            ForEach([[game, KeyHelpLayer.groups[0], fKeys], Array(KeyHelpLayer.groups[1...])], id: \.first!.0) { column in
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(column, id: \.0) { title, keys in
                        VStack(alignment: .leading, spacing: 8) {
                            MooLabel(title)
                            ForEach(keys, id: \.0) { key, text in
                                HStack(spacing: 10) {
                                    MooKeycap(key).frame(width: 56, alignment: .leading)
                                    Text(text).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 12)
    }

    // MARK: Filas

    private func section(_ title: String) -> some View { MooLabel(title).padding(.top, 18).padding(.bottom, 4) }

    private func toggle(_ title: String, _ text: String, _ value: Binding<Bool>) -> some View {
        Button { value.wrappedValue.toggle() } label: {
            OptionRow(title, text) { MooCheckbox(isOn: value.wrappedValue) {}.allowsHitTesting(false) }
        }
        .buttonStyle(.plain)
    }

    private func choice<ID: Hashable>(_ title: String, _ text: String, _ options: [(ID, String)], _ value: Binding<ID>) -> some View {
        OptionRow(title, text) { MooSegments(items: options.map { .init(id: $0.0, label: $0.1) }, selection: value) }
    }

    private func slider(_ title: String, _ text: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ label: @escaping (Double) -> String) -> some View {
        OptionRow(title, text) { sliderControl(value, range, 0.05, label) }
    }

    private func volume(_ title: String, _ text: String, _ value: Binding<Double>) -> some View {
        OptionRow(title, text) { sliderControl(value, 0...1, 0.01) { "\(Int(($0 * 100).rounded()))%" } }
    }

    @ViewBuilder private func sliderControl(_ value: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double, _ label: (Double) -> String) -> some View {
        MenuSlider(value: value, range: range, step: step).frame(width: 220)
        Text(label(value.wrappedValue)).font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text).monospacedDigit().frame(width: 52, alignment: .trailing)
    }

    private func resetTab() {
        switch activeTab {
        case .display:
            prefs.resetDisplayDefaults()
            if !store.styleLocked { prefs.interfaceStyle = .original }
        case .audio: audio.resetDefaults()
        case .gameplay:
            store.autoTurnOn = false
            reduceAnimations = false
            keepOrbitsAnimated = false
            keepPlanetSpin = false
            prefs.resetGameplayDefaults()
        case .events: prefs.setPace(.fast)
        case .keys: break
        }
    }
}

/// Una opción: nombre y explicación a la izquierda, control a la derecha.
struct OptionRow<Control: View>: View {
    let title: String
    let text: String
    let control: Control
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, _ text: String, @ViewBuilder control: () -> Control) { self.title = title; self.text = text; self.control = control() }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Moo.body(13, weight: .medium)).foregroundStyle(isEnabled ? Moo.text : Moo.textDim)
                if !text.isEmpty { Text(text).font(Moo.body(13)).foregroundStyle(isEnabled ? Moo.textSoft : Moo.textDim).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 16)
            control
        }
        .padding(.vertical, 10)
        .frame(minHeight: 58)
        .overlay(alignment: .bottom) { Rectangle().fill(Moo.lineRow).frame(height: 1) }
        .contentShape(Rectangle())
    }
}

struct MenuSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width - 14, span = range.upperBound - range.lowerBound
            let x = w * max(0, min(1, (value - range.lowerBound) / span))
            ZStack(alignment: .leading) {
                MooStyle.bar.fill(Moo.track).frame(height: 4)
                MooStyle.bar.fill(isEnabled ? Moo.accent : Moo.textOff).frame(width: x + 7, height: 4)
                MooStyle.Box(radius: MooStyle.control).fill(isEnabled ? Moo.text : Moo.textDim).frame(width: 14, height: MooStyle.on ? 14 : 18).offset(x: x)
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let raw = range.lowerBound + max(0, min(1, (g.location.x - 7) / w)) * span
                let snapped = min(range.upperBound, max(range.lowerBound, (raw / step).rounded() * step))
                if abs(snapped - value) > step / 4 { value = snapped }
            })
        }
        .frame(height: 24)
    }
}
