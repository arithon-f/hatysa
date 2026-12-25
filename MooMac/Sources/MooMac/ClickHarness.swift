import AppKit
import Combine
import SwiftUI

/// Prueba de clics reales dentro de la app, sin mover el cursor ni tocar otras ventanas.
/// MOO_CLICKS="espera:x,y;espera:s,x,y,líneas;espera:d,x1,y1,x2,y2;espera:r,x,y;espera:h,x,y;espera:t,texto;espera:k,return|esc|delete"
/// en coordenadas del diseño 1440×900 (d = arrastre con botón izquierdo, p,x1,y1,x2,y2,segundos = arrastre a velocidad pareja, r = clic derecho, h = hover, t = escribir texto, k = una tecla: return, esc, delete, tab, space,
/// home, pageup, pagedown, up, down, left, right o el carácter; con m,shift o m,ctrl la tecla y el clic lo llevan;
/// k,cmd-<letra> = atajo del menú de la app, p. ej. k,cmd-o para Load Game…).
/// En la batalla dirigida, «@own1» o «@enemy2» en lugar de x,y es el líder de ese escuadrón; w,x,y = doble clic; m,alt = Option.
/// Cada paso envía el evento a la ventana con NSWindow.sendEvent (pasa por el hit-testing de AppKit y SwiftUI),
/// registra qué vista lo recibe y escribe "[harness] listo N" en stderr tras la espera del paso.
/// Con MOO_CAPTURE_PREFIX captura la ventana por dentro en ese momento (HeadlessCapture) y escribe "[harness] capturado N".
@MainActor
enum ClickHarness {
    /// Shift simulado por el arnés (paso `m,shift` / `m,none`): lo lee `ClickHarness.shiftDown`, junto con el teclado real.
    static var shiftHeld = false
    /// Shift apretado ahora mismo: teclado real o simulado por el arnés.
    static var shiftDown: Bool {
        shiftHeld || (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.shift)
    }

    /// Control, igual que Shift (paso `m,ctrl`).
    static var controlHeld = false
    static var controlDown: Bool {
        controlHeld || (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.control)
    }
    private static var optionHeld = false
    private static var flags: NSEvent.ModifierFlags { controlHeld ? .control : shiftHeld ? .shift : optionHeld ? .option : [] }
    /// Dónde está ahora una nave de la batalla dirigida, en coordenadas de la ventana (TacticalInput.swift).
    static var locate: ((String) -> CGPoint?)?

    // MARK: - Puntero virtual
    // `NSWindow.sendEvent` no pasa por los NSTrackingArea (mouseEntered/mouseExited los genera el sistema desde el mouse real),
    // así que un hover del arnés solo llegaba como mouseMoved a la vista de abajo. Este puntero virtual imita al sistema:
    // en cada sincronización recorre las áreas de seguimiento de la ventana y envía mouseEntered/mouseExited/mouseMoved
    // cuando el punto entra o sale, también cuando es la vista la que se mueve bajo un puntero quieto (cambios de layout).
    private static var pointer: NSPoint?
    /// Punto del paso `h` en coordenadas del escenario: los tooltips (`mooTip`) lo usan porque SwiftUI vuelve a mirar el mouse real
    /// en cada actualización y apaga el hover simulado.
    static let hoverPoint = PassthroughSubject<CGPoint, Never>()
    private static var pointerInside = [ObjectIdentifier: NSTrackingArea]()   // retiene las áreas: una liberada podía reciclar su dirección
    private static var pointerTask: Task<Void, Never>?
    private static var pointerEvents = 0

    private static func setPointer(_ p: NSPoint?, in w: NSWindow) {
        pointer = p
        syncPointer(w)
        if pointerTask == nil {
            pointerTask = Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(33))
                    if let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) { syncPointer(w) }
                }
            }
        }
    }

    private static func syncPointer(_ w: NSWindow) {
        guard let cv = w.contentView else { return }
        var now = [ObjectIdentifier: NSTrackingArea]()
        func walk(_ v: NSView) {
            for ta in v.trackingAreas {
                guard let owner = ta.owner as? NSResponder else { continue }
                let r = ta.options.contains(.inVisibleRect) ? v.visibleRect : ta.rect
                let inside = pointer.map { v.convert(r, to: nil).contains($0) } ?? false
                let id = ObjectIdentifier(ta)
                if inside { now[id] = ta }
                let was = pointerInside[id] != nil
                func ev(_ t: NSEvent.EventType) -> NSEvent? {
                    NSEvent.enterExitEvent(with: t, location: pointer ?? .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: w.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)
                }
                if inside && !was, ta.options.contains(.mouseEnteredAndExited), let e = ev(.mouseEntered) {
                    pointerEvents += 1; logPointer("entra", owner, v); owner.mouseEntered(with: e)
                } else if !inside && was, ta.options.contains(.mouseEnteredAndExited), let e = ev(.mouseExited) {
                    pointerEvents += 1; logPointer("sale", owner, v); owner.mouseExited(with: e)
                }
            }
            for sv in v.subviews { walk(sv) }
        }
        walk(cv)
        pointerInside = now
    }

    private static func logPointer(_ what: String, _ owner: NSResponder, _ v: NSView) {
        guard ProcessInfo.processInfo.environment["MOO_HOVER_LOG"] != nil, pointerEvents <= 120 else { return }
        let f = v.convert(v.bounds, to: nil)
        log("hover \(what) \(type(of: owner)) marco=\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height)) n=\(pointerEvents)")
    }

    /// Cuántos mouseEntered/mouseExited ha generado el puntero virtual (un hover estable no los repite).
    static var pointerEnterExitCount: Int { pointerEvents }

    /// `store` es nil en la ventana de configuración inicial (Setup.swift).
    static func run(store given: GameStore?) async {
        HeadlessCapture.installSignal()   // MOO_CAPTURE_PREFIX: captura interna también por SIGUSR1 (tools/capturar.sh)
        guard let spec = ProcessInfo.processInfo.environment["MOO_CLICKS"] else { return }
        let store = given ?? GameStore()
        while given != nil && (store.isBooting || (store.snapshot == nil && store.menuRoute == nil)) { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: .seconds(2))
        if let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) { log("ventana \(w.windowNumber)") }   // para screencapture -l
        // MOO_CLICK_FAST=1: sin pausas propias, solo la espera de cada paso (clics seguidos dentro de una animación)
        let fast = ProcessInfo.processInfo.environment["MOO_CLICK_FAST"] == "1"
        for (i, step) in spec.split(separator: ";").enumerated() {
            let parts = step.split(separator: ":")
            let wait = Double(parts[0]) ?? 1
            var args = parts[1].split(separator: ",").map(String.init)
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }), let cv = w.contentView else { continue }
            w.makeKey()
            let area = w.contentLayoutRect          // sin la barra de título
            func loc(_ x: String, _ y: String) -> NSPoint {
                // Coordenadas del diseño 1440×900 con la misma escala uniforme y el mismo origen (arriba a la izquierda) que MooStage
                let k = min(area.width / Moo.design.width, area.height / Moo.design.height)
                // MOO_CLICK_CENTER=1: x e y son del diseño centrado (pantallas de diseño que MooStage centra si la ventana no es 16:10)
                let center = ProcessInfo.processInfo.environment["MOO_CLICK_CENTER"] == "1"
                let cx = center ? (area.width / k - Moo.design.width) / 2 : 0
                let cy = center ? (area.height / k - Moo.design.height) / 2 : 0
                return NSPoint(x: area.minX + (Double(x)! + cx) * k, y: area.maxY - (Double(y)! + cy) * k)
            }
            args = args.flatMap { a -> [String] in
                guard a.hasPrefix("@") else { return [a] }
                guard let p = locate?(a) else { log("paso \(i + 1): \(a) no está"); return ["0", "0"] }
                let zero = loc("0", "0"), k = min(area.width / Moo.design.width, area.height / Moo.design.height)
                return ["\((p.x - zero.x) / k)", "\((zero.y - p.y) / k)"]
            }
            if args[0] == "m" {
                // m,shift = simula Shift apretado hasta el próximo m,none (lo lee ClickHarness.shiftDown)
                shiftHeld = args.count > 1 && args[1] == "shift"
                controlHeld = args.count > 1 && args[1] == "ctrl"
                let option = args.count > 1 && args[1] == "alt"
                if option != optionHeld, let ev = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: option ? .option : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                   windowNumber: w.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58) { NSApp.postEvent(ev, atStart: false) }
                optionHeld = option
                log("paso \(i + 1): modificador \(shiftHeld ? "shift" : controlHeld ? "ctrl" : "ninguno")")
            } else if args[0] == "s" {
                let p = loc(args[1], args[2])
                let screen = w.convertPoint(toScreen: p)
                let primaryH = NSScreen.screens.first?.frame.height ?? 0
                let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(args[3])!, wheel2: 0, wheel3: 0)!
                cg.location = CGPoint(x: screen.x, y: primaryH - screen.y)
                if let ev = NSEvent(cgEvent: cg) {
                    let target = cv.hitTest(p)
                    target?.scrollWheel(with: ev)
                    log("paso \(i + 1): rueda \(args[3]) en \(p) → \(target.map { String(describing: type(of: $0)) } ?? "nil")")
                }
            } else if args[0] == "d" {
                let a = loc(args[1], args[2]), b = loc(args[3], args[4])
                let hit = cv.hitTest(a).map { String(describing: type(of: $0)) } ?? "nil"
                func send(_ type: NSEvent.EventType, _ p: NSPoint) {
                    if let ev = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        w.sendEvent(ev)
                    }
                }
                send(.leftMouseDown, a)
                try? await Task.sleep(for: .milliseconds(80))
                for k in 1...12 {
                    let f = Double(k) / 12
                    send(.leftMouseDragged, NSPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f))
                    try? await Task.sleep(for: .milliseconds(30))
                }
                if args.count > 5 {   // pausa con el botón apretado para capturar a mitad del arrastre
                    log("arrastrando \(i + 1)")
                    HeadlessCapture.captureStep("\(i + 1)a")
                    try? await Task.sleep(for: .seconds(Double(args[5]) ?? 0))
                }
                send(.leftMouseUp, b)
                log("paso \(i + 1): arrastre \(args[1]),\(args[2]) → \(args[3]),\(args[4]) desde \(hit)")
            } else if args[0] == "p" {
                // p,x1,y1,x2,y2,segundos = arrastre a velocidad pareja, un evento cada 8 ms (para grabar cómo se mueve el mapa)
                let a = loc(args[1], args[2]), b = loc(args[3], args[4]), secs = Double(args[5]) ?? 1
                func send(_ type: NSEvent.EventType, _ p: NSPoint) {
                    if let ev = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { w.sendEvent(ev) }
                }
                log("arrastrando \(i + 1)")
                send(.leftMouseDown, a)
                let start = CACurrentMediaTime()
                while true {
                    let f = min(1, (CACurrentMediaTime() - start) / secs)
                    send(.leftMouseDragged, NSPoint(x: (a.x + (b.x - a.x) * f).rounded(), y: (a.y + (b.y - a.y) * f).rounded()))
                    if f >= 1 { break }
                    try? await Task.sleep(for: .milliseconds(8))
                }
                send(.leftMouseUp, b)
                log("paso \(i + 1): arrastre parejo")
            } else if args[0] == "r" || args[0] == "h" {
                // r = clic derecho; h = mover el mouse (hover) sobre la vista que esté en ese punto
                let p = loc(args[1], args[2])
                let target = cv.hitTest(p)
                let hit = target.map { String(describing: type(of: $0)) } ?? "nil"
                if args[0] == "h" { setPointer(p, in: w); hoverPoint.send(CGPoint(x: Double(args[1])!, y: Double(args[2])!)) }
                let types: [NSEvent.EventType] = args[0] == "r" ? [.rightMouseDown, .rightMouseUp] : [.mouseMoved]
                for type in types {
                    if let ev = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        if type == .mouseMoved { target?.mouseMoved(with: ev) } else { w.sendEvent(ev) }
                    }
                    try? await Task.sleep(for: .milliseconds(60))
                }
                log("paso \(i + 1): \(args[0] == "r" ? "clic derecho" : "hover") \(args[1]),\(args[2]) → \(hit)")
            } else if args[0] == "k", args.count > 1, args[1].hasPrefix("cmd-"), let ch = args[1] == "cmd-" ? "," : args[1].last.map(String.init) {   // «k,cmd-,»: la coma separa argumentos
                // Atajo del menú de la app (k,cmd-o = Load Game…): busca el ítem en NSApp.mainMenu y lo ejecuta, sin eventos globales
                func find(_ m: NSMenu?) -> (NSMenu, Int)? {
                    for (j, it) in (m?.items ?? []).enumerated() {
                        if it.keyEquivalent == ch && it.keyEquivalentModifierMask == [.command], let m { return (m, j) }
                        if let r = find(it.submenu) { return r }
                    }
                    return nil
                }
                let canLoad = store.canOpenLoadGame
                if let (m, j) = find(NSApp.mainMenu) {
                    m.update()
                    let it = m.items[j]
                    // En la captura sin pantalla SwiftUI no refresca el estado de los comandos (el ítem queda desactivado):
                    // para ⌘O, ⌘F y ⌘, se llama la misma acción, con la comprobación del menú
                    if it.isEnabled { m.performActionForItem(at: j) } else if ch == "o" { store.openLoadGame() }
                    else if ch == "f", store.canOpenTechTree { GalaxySearchState.shared.toggle() }
                    else if ch == ",", store.canOpenOptions { store.openOptions() }
                    log("paso \(i + 1): atajo \(args[1]) → «\(it.title)»\(it.isEnabled ? "" : " (desactivado en el menú)") canOpenLoadGame=\(canLoad)")
                } else {
                    // Atajo ⌘ de un botón de la interfaz (⌘1 a ⌘9), por la cola de la app como el teclado real
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let ev = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: w.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch,
                                                     isARepeat: false, keyCode: ch.first?.wholeNumberValue.map { [29, 18, 19, 20, 21, 23, 22, 26, 28, 25][$0] } ?? 0) {
                            NSApp.postEvent(ev, atStart: false)
                        }
                    }
                    log("paso \(i + 1): atajo \(args[1]) → sin ítem en el menú, a la interfaz")
                }
            } else if args[0] == "t" || args[0] == "k" {
                let keys: [String: (UInt16, String)] = ["return": (36, "\r"), "esc": (53, "\u{1b}"), "delete": (51, "\u{7f}"), "down": (125, "\u{F701}"), "up": (126, "\u{F700}"),
                                                        "left": (123, "\u{F702}"), "right": (124, "\u{F703}"), "tab": (48, "\t"), "space": (49, " "), "home": (115, "\u{F729}"),
                                                        "pageup": (116, "\u{F72C}"), "pagedown": (121, "\u{F72D}")]
                let seq: [(UInt16, String)] = args[0] == "t"
                    ? args.dropFirst().joined(separator: ",").map { (0, String($0)) }
                    : [keys[args[1]] ?? (0, args[1])]
                let kw = w.attachedSheet ?? w       // con una hoja abierta (informe de combate) el teclado va a ella
                for (code, ch) in seq {
                    for type in ch == "?" ? [NSEvent.EventType.keyDown] : [.keyDown, .keyUp] {   // «?» queda apretada: su lista se ve mientras dura
                        if let ev = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: kw.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch,
                                                     isARepeat: false, keyCode: code) {
                            NSApp.postEvent(ev, atStart: false)   // por la cola de la app: así pasa por los monitores de teclas, como el teclado real
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(40))
                }
                log("paso \(i + 1): teclado \(args.joined(separator: ",")) → \(w.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")")
            } else {
                let double = args[0] == "w"
                if double { args.removeFirst() }
                let p = loc(args[0], args[1])
                let hit = cv.hitTest(p).map { String(describing: type(of: $0)) } ?? "nil"
                setPointer(p, in: w)
                if !fast { try? await Task.sleep(for: .milliseconds(250)) }   // como una persona: el mouse llega, el hover se asienta y recién ahí se aprieta
                for (type, count) in (double ? [1, 2] : [1]).flatMap({ [(NSEvent.EventType.leftMouseDown, $0), (.leftMouseUp, $0)] }) {
                    if let ev = NSEvent.mouseEvent(with: type, location: p, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1) {
                        w.sendEvent(ev)
                    }
                    try? await Task.sleep(for: .milliseconds(60))
                }
                log("paso \(i + 1): clic \(args[0]),\(args[1]) → \(hit)")
            }
            try? await Task.sleep(for: .seconds(wait))
            if pointer != nil { log("puntero virtual: \(pointerEvents) mouseEntered/Exited hasta ahora") }
            log("listo \(i + 1) screen=\(store.screen) estrella=\(store.selectedStarId ?? -1) flota=\(store.selectedFleetId ?? -1) mover=\(store.pendingMoveFleetId ?? -1) partida=\(store.snapshot.map { "t\($0.turn)" } ?? "nil") menu=\(store.menuRoute.map { "\($0)" } ?? "nil")")
            HeadlessCapture.captureStep("\(i + 1)")   // con MOO_CAPTURE_PREFIX: <prefijo>_<N>.png sin el WindowServer
            if !fast { try? await Task.sleep(for: .seconds(1.5)) }   // margen para capturar antes del paso siguiente
        }
    }

    private static func log(_ s: String) { fputs("[harness] \(s)\n", stderr) }
}
