import AppKit
import SwiftUI

// MARK: - Teclas del mapa: un solo monitor. Compara el carácter escrito, no la posición (teclados en español).
// Las de pantallas (F1–F6, ⌘1–⌘9) son atajos de la barra superior; las órdenes de flota son del panel de flotas.

@MainActor enum MapKeys {
    private static weak var store: GameStore?
    private static weak var camera: GalaxyCamera?
    private static var monitor: Any?
    /// Última vista cercana, para volver con Tab.
    private static var closeView: (center: SIMD2<Float>, zoom: Float)?

    /// Otra partida: la vista guardada era de la galaxia anterior.
    static func reset() { closeView = nil }

    static func install(store: GameStore, camera: GalaxyCamera) {
        self.store = store; self.camera = camera
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { handle($0) ? nil : $0 }
    }

    /// true = la tecla era del mapa y ya se usó.
    static func handle(_ e: NSEvent) -> Bool {
        guard let store, let camera, store.tactical == nil else { return false }   // la batalla tiene sus teclas (TacticalInput.swift)
        if e.type != .keyDown { if KeyHelpState.shared.visible { KeyHelpState.shared.visible = false }; return false }
        // Escribiendo en un campo, o con otra ventana delante, la tecla no es del mapa
        guard !(e.window?.firstResponder is NSText), store.snapshot != nil else { return false }
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        guard mods.isDisjoint(with: [.command, .control, .option]) || e.characters == "?" else { return false }
        if e.characters == "?" {
            if store.menuRoute == nil && !store.isBooting && store.loadingOverlay == nil { KeyHelpState.shared.visible = true }
            return KeyHelpState.shared.visible
        }
        let shift = mods.contains(.shift)
        if e.charactersIgnoringModifiers == " " && store.autoTurnRunning { store.autoTurnRunning = false; return true }

        // Esc en el mapa: un paso atrás. Va aquí y no en un botón: SwiftUI seguía disparando ese botón después de abrir una pantalla.
        if e.keyCode == 53 {
            guard store.screen == .galaxy, store.menuRoute == nil, store.loadingOverlay == nil, store.endGame == nil, store.colonizacion == nil,
                  !store.isBusy, store.postTurnQueue.isEmpty, !store.modalPopupOpen, store.combat.confirm == nil, store.combat.audience == nil, store.combat.blockedTravel == nil,
                  !GalaxySearchState.shared.isOpen, NewGamePickerCoordinator.shared.active == nil else { return false }
            if camera.inspectedDevelopmentId != nil { camera.inspectedDevelopmentId = nil } else { store.handleMapEscape() }
            return true
        }

        guard !store.turnBlocked, camera.inspectedDevelopmentId == nil else { return false }
        let key = Int(e.charactersIgnoringModifiers?.unicodeScalars.first?.value ?? 0)
        // Con Fleets o Planets abierto siguen a la vista NEXT TURN, el mapa y la flota elegida
        guard store.rightPanel == .none || [0x0D, 0x03, NSHomeFunctionKey, NSUpArrowFunctionKey, NSDownArrowFunctionKey, NSLeftArrowFunctionKey, NSRightArrowFunctionKey].contains(key)
                || ["h", "m", "+", "=", "-"].contains(e.characters?.lowercased()) else { return false }
        switch key {
        case 0x0D, 0x03: if !e.isARepeat && store.pendingMoveFleetId == nil {   // eligiendo destino no se termina el turno
            shift ? store.endTurnNow() : store.nextThing() }
        case 0x09, 0x19: guard !shift else { return false }; toggleGalaxy(store, camera)
        case NSHomeFunctionKey: store.centerOnCapital()
        case NSUpArrowFunctionKey: camera.pan(0, -1)
        case NSDownArrowFunctionKey: camera.pan(0, 1)
        case NSLeftArrowFunctionKey: camera.pan(-1, 0)
        case NSRightArrowFunctionKey: camera.pan(1, 0)
        case NSPageUpFunctionKey: camera.step(1)
        case NSPageDownFunctionKey: camera.step(-1)
        default:
            switch e.characters?.lowercased() {
            case "h": store.centerOnCapital()
            case "+", "=": camera.step(1)
            case "-": camera.step(-1)
            case "n": store.nextAlert()
            case "v": NewsState.shared.toggle(available: NewsStrip.sections(store).map(\.0))
            case "m":
                guard store.fleetControl?.isPlayerOwned == true, let id = store.selectedFleetId else { return false }
                store.pendingMoveFleetId == nil ? store.beginMoveFleet(id) : store.cancelMoveFleet()
            default: return false
            }
        }
        return true
    }

    private static func toggleGalaxy(_ store: GameStore, _ camera: GalaxyCamera) {
        guard let stars = store.snapshot?.stars else { return }
        if camera.settledZoom > camera.fitZoom * 1.15 {
            closeView = (camera.settledCenter, camera.settledZoom)
            let all = camera.fittedClear(stars: stars, in: camera.viewportSize)
            camera.fly(to: all.center, zoom: all.zoom, focus: false)
        } else if let v = closeView {
            camera.fly(to: v.center, zoom: v.zoom, focus: false)
        } else { store.centerOnCapital() }
    }
}

// MARK: - Todas las teclas, mientras se mantiene ?

@MainActor final class KeyHelpState: ObservableObject {
    static let shared = KeyHelpState()
    @Published var visible = false
}

struct KeyHelpLayer: View {
    let store: GameStore
    let camera: GalaxyCamera
    @ObservedObject private var state = KeyHelpState.shared

    static let groups: [(String, [(String, String)])] = [
        ("Turn", [("⏎", "Next action"), ("⇧⏎", "End turn with idle fleets"), ("space", "Stop auto-turn"), ("N", "Next alert"), ("V", "Show or hide the news")]),
        ("Map", [("tab", "Toggle galaxy view"), ("H", "Capital"), ("←↑↓→", "Move the map"), ("+ −", "Zoom"), ("M", "Move the fleet with a left click"), ("⌘F", "Search"), ("⌃click", "Set your rally point on a colony"), ("esc", "Back")]),
        ("Screens", zip(["Empire", "Research", "Races", "Espionage", "Leaders", "Design", "Planets", "Fleets", "Victory"], 1...).map { ("⌘\($1)", $0) }),
        ("In a colony", [("⌃P", "Focus on production"), ("⌃F", "Focus on food"), ("⌃R", "Focus on research"), ("⌃B", "Balanced focus"), ("⌃C", "Clean focus"), ("⌃G", "Focus on growth"),
                         ("⌃0–9", "Template"), ("⌃A", "Autobuild"), ("⌃U", "Cleanup"), ("⌃T", "Add Trade Goods"), ("⌃I", "Remove Trade Goods")]),
    ]

    var body: some View {
        ZStack {
            if state.visible {
                Moo.scrim.mooStageScrim().mooTransition(MooAnim.popupTransition())
                HStack(alignment: .top, spacing: 32) {
                    ForEach(Self.groups, id: \.0) { title, keys in
                        VStack(alignment: .leading, spacing: 8) {
                            MooLabel(title)
                            ForEach(keys, id: \.0) { key, text in
                                HStack(spacing: 10) {
                                    MooKeycap(key).frame(width: 52, alignment: .leading)
                                    Text(text).font(Moo.body(13)).foregroundStyle(Moo.textSoft).fixedSize()
                                }
                            }
                        }
                    }
                }
                .padding(24)
                .mooPanel(floating: true)
                .mooTransition(MooAnim.popupTransition(reduceMotion: false), z: 2)
            }
        }
        .allowsHitTesting(false)
        .onAppear { MapKeys.install(store: store, camera: camera) }
    }
}
