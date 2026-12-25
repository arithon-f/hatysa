import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var store: GameStore?
    private let closeGuard = CloseGuard()

    /// MOO_BACKGROUND=1 (pruebas): sin ícono en el Dock, sin tomar el foco, sin oír el mouse real y con la ventana debajo de todas las demás.
    static let background = ProcessInfo.processInfo.environment["MOO_BACKGROUND"] == "1"
    private var activity: NSObjectProtocol?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false   // el «+» de las pestañas abriría otra ventana sobre la misma partida
        guard Self.background else { return }
        NSApp.setActivationPolicy(.accessory)
        // Tapada, macOS la frenaría (App Nap) y las pruebas tardarían más
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "pruebas")
        NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.sendBack() }
        }
        // Una ventana que se abre bajo el mouse real igual recibe su entrada: se descarta. El del arnés no pasa por esta cola
        NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .mouseEntered, .mouseExited, .cursorUpdate]) { _ in nil }
        // Y SwiftUI pregunta dónde está el mouse real cada vez que redibuja: siempre lejos
        let far: @convention(block) (NSWindow) -> NSPoint = { _ in NSPoint(x: -99_999, y: -99_999) }
        if let m = class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.mouseLocationOutsideOfEventStream)) {
            method_setImplementation(m, imp_implementationWithBlock(far))
        }
        Self.sendBack()
    }

    private static func sendBack() {
        let under = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        for w in NSApp.windows where w.level != under || !w.ignoresMouseEvents {
            w.level = under
            w.ignoresMouseEvents = true   // el mouse real no se mezcla con el del arnés, que entra por sendEvent
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        if Self.background { Self.sendBack() } else {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        DisplayManager.shared.applyOnLaunch()
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { [closeGuard] note in
            MainActor.assumeIsolated { closeGuard.attach(to: note.object as? NSWindow) }
        }
        // Capturas automáticas (tools/capturar.sh): ventana de contenido exacto 1440×900 (o MOO_WINDOW_SIZE=WxH)
        let env = ProcessInfo.processInfo.environment
        if env["MOO_SCREEN"] != nil || env["MOO_MENU"] != nil || env["MOO_WINDOW_SIZE"] != nil {
            for delay in [0.3, 1.0, 2.0, 4.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { Self.fitCaptureWindow() }
            }
        }
    }

    /// Tamaño de contenido pedido con MOO_WINDOW_SIZE=<ancho>x<alto> (p. ej. 1660x967), en puntos; nil si no hay o es inválido.
    static var requestedWindowSize: NSSize? {
        guard let v = ProcessInfo.processInfo.environment["MOO_WINDOW_SIZE"] else { return nil }
        let p = v.lowercased().split(separator: "x").compactMap { Double($0) }
        guard p.count == 2, p[0] >= 320, p[1] >= 240 else { return nil }
        return NSSize(width: p[0], height: p[1])
    }

    private static func fitCaptureWindow() {
        for w in NSApp.windows where w.isVisible {
            let visible = (w.screen ?? NSScreen.main)?.visibleFrame ?? .zero
            let chrome = w.frame.height - w.contentLayoutRect.height   // barra de título
            let size = requestedWindowSize
                ?? (visible.height >= 900 + chrome + 8 ? NSSize(width: 1440, height: 900) : NSSize(width: 1280, height: 800))
            guard w.contentLayoutRect.size != size else { continue }
            w.setFrame(NSRect(x: visible.minX + 20, y: visible.minY + 4, width: size.width, height: size.height + chrome), display: true)
            fputs("[MooMac] ventana de captura: \(w.contentLayoutRect.size)\n", stderr)
        }
    }

    /// ⌘Q, cerrar la ventana y el Dock pasan por aquí: con una partida abierta primero se pregunta (GameStore+Menu.swift).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store, store.mustAskToQuit, !DisplayManager.isHarnessSession else { return .terminateNow }
        store.askQuit()
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

/// Cerrar la ventana (⌘W o el botón rojo) es salir. SwiftUI es el delegate de la ventana: este se pone delante y le pasa todo lo demás.
@MainActor
private final class CloseGuard: NSObject, NSWindowDelegate {
    nonisolated(unsafe) private weak var original: NSWindowDelegate?

    func attach(to window: NSWindow?) {
        guard let window, !(window is NSPanel), window.delegate !== self else { return }
        original = window.delegate
        window.delegate = self
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original?.responds(to: selector) == true
    }

    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? { original }
}

@main
struct MooMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = GameStore()
    @StateObject private var setup = SetupModel()

    init() {
        CharacterPortrait.renderIfRequested()
        PlanetSheet.renderIfRequested()
        VictoriaEscena.renderIfRequested()
        FontBook.registerGameFonts()
    }

    var body: some Scene {
        WindowGroup("Hatysa") {
            Group {
                if setup.needed {
                    SetupView(model: setup)
                } else {
                    ContentView(store: store)
                        .task {
                            delegate.store = store
                            if await setup.outdated() { setup.needed = true; return }
                            AudioManager.shared.attach(store)   // música por contexto y efectos (AudioManager.swift)
                            await store.boot()
                        }
                }
            }
            .frame(minWidth: AppDelegate.requestedWindowSize.map { min(1100, $0.width) } ?? 1100,
                   minHeight: AppDelegate.requestedWindowSize.map { min(688, $0.height) } ?? 688)
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Task { await UpdateCheck.shared.checkFromMenu() } }
            }
            CommandGroup(replacing: .newItem) {
                Button("Load Game…") {
                    store.openLoadGame()
                }
                .keyboardShortcut("o", modifiers: [.command])
                .disabled(!store.canOpenLoadGame)

                Button("Save Game…") {
                    store.openSaveGame()
                }
                .keyboardShortcut("s", modifiers: [.command])
                .disabled(!store.canShowSaveGame)

                Button("Return to Main Menu") {
                    store.requestReturnToMainMenu()
                }
                .disabled(!store.canReturnToMainMenu)

                Button("Research") {
                    Task { await store.openTechTree() }
                }
                .keyboardShortcut("t", modifiers: [.command])
                .disabled(!store.canOpenTechTree)

                Button("Search Galaxy…") {
                    GalaxySearchState.shared.toggle()
                }
                .keyboardShortcut("f", modifiers: [.command])
                .disabled(!store.canOpenTechTree)

                Button("Options…") {
                    store.openOptions()
                }
                .keyboardShortcut(",", modifiers: [.command])
                .disabled(!store.canOpenOptions)

                Button("Mute or Unmute Sound") {
                    AudioManager.shared.muted.toggle()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])

                Toggle("Reduce Animations", isOn: Binding(
                    get: { UserDefaults.standard.bool(forKey: MooAnim.reducirKey) },
                    set: { UserDefaults.standard.set($0, forKey: MooAnim.reducirKey) }))
            }
            CommandGroup(after: .toolbar) {
                Button("Toggle Full Screen") {
                    DisplayManager.shared.toggleNativeFullscreen()
                }
                .keyboardShortcut(.return, modifiers: [.command])
            }
        }
    }
}
