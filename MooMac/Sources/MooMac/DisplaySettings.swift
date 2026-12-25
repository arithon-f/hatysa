import AppKit
import ObjectiveC
import SceneKit
import SwiftUI

// Preferencias de pantalla y de juego (Options ▸ DISPLAY / GAMEPLAY), equivalentes útiles de SWFOptions.cs del original,
// y el cambio de modo de ventana (ventana, pantalla completa nativa, pantalla completa sin bordes).
//
// Lectura en tiempo de ejecución: `MooPrefs.x` (no aislado, lee UserDefaults; sirve desde el render de Metal o FleetMotion).
// Edición desde la interfaz: `GamePrefs.shared` (@Published, escribe UserDefaults y avisa con `MooPrefs.changed`).
//
// Enganches (fuera de este archivo):
// - MooMacApp.swift, AppDelegate.applicationDidFinishLaunching:   DisplayManager.shared.applyOnLaunch()
// - MooMacApp.swift, .commands:   «Toggle Full Screen» (⌘⏎) → DisplayManager.shared.toggleNativeFullscreen()
// Esc nunca sale de la pantalla completa: AppKit no asocia Esc a la salida en ventanas normales y el juego lo usa
// para la pausa y el «atrás» (keyboardShortcut(.escape) en las pantallas).

enum DisplayMode: String, CaseIterable, Identifiable {
    case windowed, fullscreen, borderless
    var id: String { rawValue }
    var label: String {
        switch self {
        case .windowed: return "WINDOWED"
        case .fullscreen: return "FULLSCREEN"
        case .borderless: return "BORDERLESS"
        }
    }
}

/// Lectura no aislada de las preferencias (UserDefaults es seguro entre hilos).
enum MooPrefs {
    /// Cambió cualquier preferencia de esta familia (las vistas de Metal y SceneKit reaplican cuadros por segundo y AA).
    static let changed = Notification.Name("MooPrefsChanged")
    /// Cambió la rotación de autosaves o el punto de control: userInfo ["count": Int, "turnStartCheckpoint": Bool].
    /// El coordinador lo traduce a la RPC autosave_config.
    static let autosaveConfigChanged = Notification.Name("MooAutosaveConfigChanged")

    enum Key {
        static let displayMode = "MooDisplayMode"
        static let screenName = "MooDisplayScreen"
        static let antiAliasing = "MooSceneAA"
        static let frameRateCap = "MooFrameCap"
        static let nebulaBrightness = "MooNebulaBrightness"
        static let detail3D = "MooDetail3D"
        static let planetPlates = "MooPlanetPlates"
        static let interfaceStyle = "MooInterfacePlates"   // era un sí o no: lo ya guardado se lee como 0 o 1
        static let disableAdvisor = "MooDisableAdvisor"
        static let skipEnemyFleetAnim = "MooSkipEnemyFleetAnim"
        static let skipPlayerFleetAnim = "MooSkipPlayerFleetAnim"
        static let fleetTravelSpeed = "MooFleetAnimSpeed"
        static let cameraFlySpeed = "MooCameraFlySpeed"
        static let edgePanInFullscreen = "MooEdgePanFullscreen"
        static let keepZoomOnFocus = "MooKeepZoomOnFocus"
        static let autosaveCount = "MooAutosaveCount"
        static let turnStartCheckpoint = "MooTurnStartCheckpoint"
        static let autoResolveBattles = "MooAutoResolveBattles"
        static let checkUpdates = "MooCheckUpdates"
    }

    enum Default {
        static let antiAliasing = 2
        static let frameRateCap = 60
        static let nebulaBrightness = 0.60
        static let fleetTravelSpeed = 1.75
        static let cameraFlySpeed = 1.0
        static let autosaveCount = 3
    }

    private static var d: UserDefaults { .standard }
    private static func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) == nil ? def : d.bool(forKey: k) }
    private static func int(_ k: String, _ def: Int, _ allowed: [Int]) -> Int {
        guard d.object(forKey: k) != nil else { return def }
        let v = d.integer(forKey: k)
        return allowed.contains(v) ? v : def
    }
    private static func double(_ k: String, _ def: Double, _ range: ClosedRange<Double>) -> Double {
        guard d.object(forKey: k) != nil else { return def }
        return min(max(d.double(forKey: k), range.lowerBound), range.upperBound)
    }

    static let antiAliasingValues = [0, 2, 4]
    static let frameRateValues = [30, 60, 120]
    static let autosaveValues = [0, 1, 3, 5]
    static let nebulaRange: ClosedRange<Double> = 0.2...1.2
    static let fleetSpeedRange: ClosedRange<Double> = 0.5...3.0
    static let cameraSpeedRange: ClosedRange<Double> = 0.5...2.5

    static var displayMode: DisplayMode { DisplayMode(rawValue: d.string(forKey: Key.displayMode) ?? "") ?? .windowed }
    static var preferredScreenName: String { d.string(forKey: Key.screenName) ?? "" }
    static var antiAliasing: Int { int(Key.antiAliasing, Default.antiAliasing, antiAliasingValues) }
    static var frameRateCap: Int { int(Key.frameRateCap, Default.frameRateCap, frameRateValues) }
    static var nebulaBrightness: Double { double(Key.nebulaBrightness, Default.nebulaBrightness, nebulaRange) }
    static var detail3D: Bool { bool(Key.detail3D, true) }
    /// Nombres de planetas del mapa como placas (GalaxyMapColonyPlate.swift). MOO_PLACAS=1 las prende en las capturas.
    static var planetPlates: Bool { ProcessInfo.processInfo.environment["MOO_PLACAS"].map { $0 != "0" } ?? bool(Key.planetPlates, false) }
    /// Aspecto del resto de la interfaz (PlateStyle.swift, GlassStyle.swift). MOO_ESTILO=0, 1 o 2 lo elige en las capturas.
    static var interfaceStyle: InterfaceStyle {
        InterfaceStyle(rawValue: ProcessInfo.processInfo.environment["MOO_ESTILO"].flatMap(Int.init) ?? int(Key.interfaceStyle, 0, [0, 1, 2])) ?? .original
    }
    static var disableAdvisor: Bool { bool(Key.disableAdvisor, false) }
    static var skipEnemyFleetAnim: Bool { bool(Key.skipEnemyFleetAnim, false) }
    static var skipPlayerFleetAnim: Bool { bool(Key.skipPlayerFleetAnim, false) }
    static var fleetTravelSpeed: Double { double(Key.fleetTravelSpeed, Default.fleetTravelSpeed, fleetSpeedRange) }
    static var cameraFlySpeed: Double { double(Key.cameraFlySpeed, Default.cameraFlySpeed, cameraSpeedRange) }
    static var edgePanInFullscreen: Bool { bool(Key.edgePanInFullscreen, true) }
    static var keepZoomOnFocus: Bool { bool(Key.keepZoomOnFocus, false) }
    static var autosaveCount: Int { int(Key.autosaveCount, Default.autosaveCount, autosaveValues) }
    static var turnStartCheckpoint: Bool { bool(Key.turnStartCheckpoint, false) }
    /// No preguntar antes de una batalla: siempre la resuelven los capitanes.
    static var autoResolveBattles: Bool { bool(Key.autoResolveBattles, false) }
    static var checkUpdates: Bool { bool(Key.checkUpdates, true) }

    /// AA de SceneKit en uso: en pantalla completa (nativa o sin bordes) se limita a 2× (4× costaba ~200 MB de búfer en Retina).
    static var effectiveAntiAliasing: Int {
        displayMode == .windowed ? antiAliasing : min(antiAliasing, 2)
    }

    static var sceneAntialiasingMode: SCNAntialiasingMode {
        switch effectiveAntiAliasing {
        case 0: return .none
        case 4: return .multisampling4X
        default: return .multisampling2X
        }
    }

    /// Sin 3D (MOO_DIPLO_3D=0 / MOO_GNN_3D=0 siguen mandando para los arneses).
    static func detail3DEnabled(envKey: String) -> Bool {
        if let v = ProcessInfo.processInfo.environment[envKey] { return v != "0" }
        return detail3D
    }
}

enum InterfaceStyle: Int { case original, plates, glass }

// MARK: - Preferencias editables (interfaz)

@MainActor
final class GamePrefs: ObservableObject {
    static let shared = GamePrefs()

    private let d = UserDefaults.standard
    private func save(_ value: Any, _ key: String) {
        d.set(value, forKey: key)
        NotificationCenter.default.post(name: MooPrefs.changed, object: key)
    }

    // Display
    @Published var displayMode: DisplayMode { didSet { save(displayMode.rawValue, MooPrefs.Key.displayMode) } }
    @Published var preferredScreenName: String { didSet { save(preferredScreenName, MooPrefs.Key.screenName) } }
    @Published var antiAliasing: Int { didSet { save(antiAliasing, MooPrefs.Key.antiAliasing) } }
    @Published var frameRateCap: Int { didSet { save(frameRateCap, MooPrefs.Key.frameRateCap) } }
    @Published var nebulaBrightness: Double { didSet { save(nebulaBrightness, MooPrefs.Key.nebulaBrightness) } }
    @Published var detail3D: Bool { didSet { save(detail3D, MooPrefs.Key.detail3D) } }
    @Published var planetPlates: Bool { didSet { save(planetPlates, MooPrefs.Key.planetPlates) } }
    @Published var interfaceStyle: InterfaceStyle { didSet { MooStyle.set(interfaceStyle); save(interfaceStyle.rawValue, MooPrefs.Key.interfaceStyle) } }

    // Gameplay
    /// Presentación de cada evento del turno (EventOptions.swift).
    @Published var events: [EventKind: EventStyle] {
        didSet { for (k, v) in events where oldValue[k] != v { save(v.rawValue, MooPrefs.eventKey(k)) } }
    }
    @Published var disableAdvisor: Bool { didSet { save(disableAdvisor, MooPrefs.Key.disableAdvisor) } }
    @Published var skipEnemyFleetAnim: Bool { didSet { save(skipEnemyFleetAnim, MooPrefs.Key.skipEnemyFleetAnim) } }
    @Published var skipPlayerFleetAnim: Bool { didSet { save(skipPlayerFleetAnim, MooPrefs.Key.skipPlayerFleetAnim) } }
    @Published var fleetTravelSpeed: Double { didSet { save(fleetTravelSpeed, MooPrefs.Key.fleetTravelSpeed) } }
    @Published var cameraFlySpeed: Double { didSet { save(cameraFlySpeed, MooPrefs.Key.cameraFlySpeed) } }
    @Published var edgePanInFullscreen: Bool { didSet { save(edgePanInFullscreen, MooPrefs.Key.edgePanInFullscreen) } }
    @Published var keepZoomOnFocus: Bool { didSet { save(keepZoomOnFocus, MooPrefs.Key.keepZoomOnFocus) } }
    @Published var autosaveCount: Int {
        didSet { save(autosaveCount, MooPrefs.Key.autosaveCount); postAutosave() }
    }
    @Published var turnStartCheckpoint: Bool {
        didSet { save(turnStartCheckpoint, MooPrefs.Key.turnStartCheckpoint); postAutosave() }
    }
    @Published var autoResolveBattles: Bool { didSet { save(autoResolveBattles, MooPrefs.Key.autoResolveBattles) } }
    @Published var checkUpdates: Bool { didSet { save(checkUpdates, MooPrefs.Key.checkUpdates) } }

    private init() {
        displayMode = MooPrefs.displayMode
        preferredScreenName = MooPrefs.preferredScreenName
        antiAliasing = MooPrefs.antiAliasing
        frameRateCap = MooPrefs.frameRateCap
        nebulaBrightness = MooPrefs.nebulaBrightness
        detail3D = MooPrefs.detail3D
        planetPlates = MooPrefs.planetPlates
        interfaceStyle = MooPrefs.interfaceStyle
        events = Dictionary(uniqueKeysWithValues: EventKind.allCases.map { ($0, MooPrefs.event($0)) })
        disableAdvisor = MooPrefs.disableAdvisor
        skipEnemyFleetAnim = MooPrefs.skipEnemyFleetAnim
        skipPlayerFleetAnim = MooPrefs.skipPlayerFleetAnim
        fleetTravelSpeed = MooPrefs.fleetTravelSpeed
        cameraFlySpeed = MooPrefs.cameraFlySpeed
        edgePanInFullscreen = MooPrefs.edgePanInFullscreen
        keepZoomOnFocus = MooPrefs.keepZoomOnFocus
        autosaveCount = MooPrefs.autosaveCount
        turnStartCheckpoint = MooPrefs.turnStartCheckpoint
        autoResolveBattles = MooPrefs.autoResolveBattles
        checkUpdates = MooPrefs.checkUpdates
    }

    private func postAutosave() {
        NotificationCenter.default.post(name: MooPrefs.autosaveConfigChanged, object: nil,
                                        userInfo: ["count": autosaveCount, "turnStartCheckpoint": turnStartCheckpoint])
    }

    func resetDisplayDefaults() {
        if displayMode != .windowed { DisplayManager.shared.setMode(.windowed) }
        preferredScreenName = ""
        antiAliasing = MooPrefs.Default.antiAliasing
        frameRateCap = MooPrefs.Default.frameRateCap
        nebulaBrightness = MooPrefs.Default.nebulaBrightness
        detail3D = true
        planetPlates = false
    }

    func setPace(_ pace: EventPace) { events = Dictionary(uniqueKeysWithValues: EventKind.allCases.map { ($0, pace.style($0)) }) }

    func resetGameplayDefaults() {
        disableAdvisor = false
        skipEnemyFleetAnim = false
        skipPlayerFleetAnim = false
        fleetTravelSpeed = MooPrefs.Default.fleetTravelSpeed
        cameraFlySpeed = MooPrefs.Default.cameraFlySpeed
        edgePanInFullscreen = true
        keepZoomOnFocus = false
        autosaveCount = MooPrefs.Default.autosaveCount
        turnStartCheckpoint = false
        autoResolveBattles = false
        checkUpdates = true
    }
}

// MARK: - Modo de ventana y monitor

@MainActor
final class DisplayManager: ObservableObject {
    static let shared = DisplayManager()

    /// Arneses y capturas (MOO_SCREEN, MOO_MENU, MOO_WINDOW_SIZE, MOO_HEADLESS): la ventana no cambia de modo nunca.
    nonisolated static var isHarnessSession: Bool {
        let env = ProcessInfo.processInfo.environment
        return ["MOO_SCREEN", "MOO_MENU", "MOO_WINDOW_SIZE", "MOO_HEADLESS"].contains { env[$0] != nil }
    }

    /// Cuánto baja el juego en la ventana sin bordes: la mitad de la barra de menús del Mac, que aparece solo al tocar el borde de
    /// arriba. Así se llega a los íconos sin abrirla, y la muesca cae en el centro de la barra superior, que está vacío.
    /// Lo aplica ContentView (MOO_TOP_INSET en capturas).
    @Published private(set) var menuBarInset = ProcessInfo.processInfo.environment["MOO_TOP_INSET"].flatMap(Double.init).map { CGFloat($0) } ?? 0

    /// Ventanas en modo sin bordes (pueden ser key aunque no tengan barra de título).
    nonisolated(unsafe) fileprivate static var borderlessWindows = Set<ObjectIdentifier>()
    private var windowedFrame: NSRect?
    private var windowedStyle: NSWindow.StyleMask?
    private var observers: [NSObjectProtocol] = []
    /// El cambio de modo en curso sale de la pantalla completa nativa a propósito: no se registra como «WINDOWED».
    private var pendingAfterExit: DisplayMode?

    private init() {}

    /// La ventana del juego (la principal, o la primera visible con contenido).
    var gameWindow: NSWindow? {
        if let w = NSApp.mainWindow, !(w is NSPanel) { return w }
        return NSApp.windows.first { $0.isVisible && !($0 is NSPanel) && $0.contentView != nil && $0.canBecomeMain }
            ?? NSApp.windows.first { $0.isVisible && !($0 is NSPanel) && $0.contentView != nil }
    }

    /// Pantalla completa nativa o sin bordes (activa el paneo por bordes y el tope de AA).
    static func isImmersive(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return window.styleMask.contains(.fullScreen) || borderlessWindows.contains(ObjectIdentifier(window))
    }

    // MARK: Monitores

    /// Opciones del selector de monitor: "" = el actual; el resto por localizedName con píxeles y puntos.
    static func screenOptions() -> [(id: String, label: String)] {
        var list: [(id: String, label: String)] = [("", "Current display")]
        for s in NSScreen.screens {
            let pt = s.frame.size, k = s.backingScaleFactor
            let px = "\(Int(pt.width * k))×\(Int(pt.height * k))"
            let label = k > 1 ? "\(s.localizedName) — \(px) (\(Int(pt.width))×\(Int(pt.height)) pt)" : "\(s.localizedName) — \(px)"
            list.append((s.localizedName, label))
        }
        return list
    }

    private func targetScreen(for window: NSWindow) -> NSScreen? {
        let name = MooPrefs.preferredScreenName
        if !name.isEmpty, let s = NSScreen.screens.first(where: { $0.localizedName == name }) { return s }
        return window.screen ?? NSScreen.main
    }

    // MARK: Cambio de modo

    /// Guarda el modo y lo aplica (lo usa Options ▸ DISPLAY).
    func setMode(_ mode: DisplayMode) {
        if GamePrefs.shared.displayMode != mode { GamePrefs.shared.displayMode = mode }
        applyDisplayMode()
    }

    /// Al arrancar: observa la pantalla completa nativa y aplica el modo guardado cuando la ventana ya existe.
    func applyOnLaunch() {
        guard !Self.isHarnessSession else { return }
        installObservers()
        guard MooPrefs.displayMode != .windowed else { return }
        waitForWindow(tries: 20)
    }

    private func waitForWindow(tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [self] in
            MainActor.assumeIsolated {
                if let w = gameWindow { applyDisplayMode(to: w) }
                else if tries > 0 { waitForWindow(tries: tries - 1) }
            }
        }
    }

    func applyDisplayMode(to window: NSWindow? = nil) {
        guard !Self.isHarnessSession, let window = window ?? gameWindow else { return }
        installObservers()
        let mode = MooPrefs.displayMode
        let nativeFull = window.styleMask.contains(.fullScreen)
        let borderless = Self.borderlessWindows.contains(ObjectIdentifier(window))
        switch mode {
        case .windowed:
            if borderless { leaveBorderless(window) }
            if nativeFull { window.toggleFullScreen(nil) }
        case .fullscreen:
            if borderless { leaveBorderless(window) }
            if let screen = targetScreen(for: window), nativeFull, window.screen != screen {
                // Pantalla completa en otro monitor: sale, se mueve y vuelve a entrar
                pendingAfterExit = .fullscreen
                window.toggleFullScreen(nil)
            } else if !nativeFull {
                moveToTargetScreen(window)
                DispatchQueue.main.async { if !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) } }
            }
        case .borderless:
            if nativeFull {
                pendingAfterExit = .borderless
                window.toggleFullScreen(nil)   // didExitFullScreen sigue con enterBorderless
            } else {
                enterBorderless(window)
            }
        }
        NotificationCenter.default.post(name: MooPrefs.changed, object: MooPrefs.Key.displayMode)
    }

    /// ⌘⏎: alterna entre ventana y pantalla completa (nativa; si estaba sin bordes, vuelve a ventana).
    func toggleNativeFullscreen() {
        guard !Self.isHarnessSession, let window = gameWindow else { return }
        let immersive = Self.isImmersive(window)
        setMode(immersive ? .windowed : .fullscreen)
    }

    private func moveToTargetScreen(_ window: NSWindow) {
        guard let screen = targetScreen(for: window), window.screen != screen else { return }
        let vf = screen.visibleFrame
        var f = window.frame
        f.size.width = min(f.width, vf.width)
        f.size.height = min(f.height, vf.height)
        f.origin = NSPoint(x: vf.midX - f.width / 2, y: vf.midY - f.height / 2)
        window.setFrame(f, display: true)
    }

    private func enterBorderless(_ window: NSWindow) {
        guard let screen = targetScreen(for: window) else { return }
        let id = ObjectIdentifier(window)
        if !Self.borderlessWindows.contains(id) {
            windowedFrame = window.frame
            windowedStyle = window.styleMask
        }
        Self.borderlessWindows.insert(id)
        Self.allowKeyWhenBorderless(window)
        window.styleMask = [.borderless]
        window.isMovable = false
        measureMenuBar(screen)   // antes de esconderla: después ya no ocupa lugar en visibleFrame
        NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]
        window.setFrame(screen.frame, display: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(window.contentView)
    }

    private func measureMenuBar(_ screen: NSScreen) {
        let shown = screen.frame.maxY - screen.visibleFrame.maxY
        let bar = shown > 0 ? shown : max(screen.safeAreaInsets.top, NSApp.mainMenu?.menuBarHeight ?? 24)
        menuBarInset = max(16, (bar / 2).rounded())
    }

    private func leaveBorderless(_ window: NSWindow) {
        Self.borderlessWindows.remove(ObjectIdentifier(window))
        menuBarInset = 0
        NSApp.presentationOptions = []
        window.styleMask = windowedStyle ?? [.titled, .closable, .miniaturizable, .resizable]
        window.isMovable = true
        if let f = windowedFrame {
            window.setFrame(f, display: true)
        } else if let vf = (window.screen ?? NSScreen.main)?.visibleFrame {
            let w = min(1440, vf.width), h = min(900, vf.height)
            window.setFrame(NSRect(x: vf.midX - w / 2, y: vf.midY - h / 2, width: w, height: h), display: true)
        }
        window.makeKeyAndOrderFront(nil)
    }

    private func installObservers() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSWindow.didExitFullScreenNotification, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                guard let self, let w = n.object as? NSWindow else { return }
                if let next = self.pendingAfterExit {
                    self.pendingAfterExit = nil
                    if next == .borderless { self.enterBorderless(w) }
                    else { self.moveToTargetScreen(w); DispatchQueue.main.async { w.toggleFullScreen(nil) } }
                } else if GamePrefs.shared.displayMode == .fullscreen {
                    GamePrefs.shared.displayMode = .windowed   // botón verde o menú del sistema
                }
            }
        })
        observers.append(nc.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if GamePrefs.shared.displayMode == .windowed { GamePrefs.shared.displayMode = .fullscreen }
            }
        })
        // Cambio de resolución o de monitores: la ventana sin bordes vuelve a cubrir su pantalla
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let w = self.gameWindow, Self.borderlessWindows.contains(ObjectIdentifier(w)),
                      let s = self.targetScreen(for: w) else { return }
                self.measureMenuBar(s)
                w.setFrame(s.frame, display: true)
            }
        })
        // Al volver a la app, la barra de menús y el Dock siguen ocultos en modo sin bordes
        observers.append(nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let w = self?.gameWindow, Self.borderlessWindows.contains(ObjectIdentifier(w)) else { return }
                NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]
            }
        })
    }

    /// NSWindow sin barra de título no puede ser key (sin teclado). La clase de ventana de SwiftUI se ajusta una vez:
    /// canBecomeKey/Main devuelven true para las ventanas registradas como sin bordes y lo de siempre para el resto.
    private static var patchedClasses = Set<ObjectIdentifier>()
    private static func allowKeyWhenBorderless(_ window: NSWindow) {
        let cls: AnyClass = window.classForCoder
        guard !patchedClasses.contains(ObjectIdentifier(cls)) else { return }
        patchedClasses.insert(ObjectIdentifier(cls))
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        for sel in [#selector(getter: NSWindow.canBecomeKey), #selector(getter: NSWindow.canBecomeMain)] {
            guard let m = class_getInstanceMethod(cls, sel) else { continue }
            let original = unsafeBitCast(method_getImplementation(m), to: Getter.self)
            let block: @convention(block) (AnyObject) -> Bool = { obj in
                if borderlessWindows.contains(ObjectIdentifier(obj)) { return true }
                return original(obj, sel)
            }
            let imp = imp_implementationWithBlock(block)
            if !class_addMethod(cls, sel, imp, method_getTypeEncoding(m)) { method_setImplementation(m, imp) }
        }
    }
}
