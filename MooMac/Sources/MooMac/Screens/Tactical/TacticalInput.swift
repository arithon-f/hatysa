import AppKit
import SwiftUI

// MARK: - Mouse, trackpad y teclas de la batalla

/// Capa transparente sobre el campo: recibe todo lo que los paneles no se quedan.
struct TacticalInput: NSViewRepresentable {
    let battle: TacticalBattle
    let store: GameStore

    func makeNSView(context: Context) -> TacticalInputView { TacticalInputView(battle, store) }
    func updateNSView(_ view: TacticalInputView, context: Context) {}
    static func dismantleNSView(_ view: TacticalInputView, coordinator: ()) { view.stop() }
}

final class TacticalInputView: NSView {
    private let battle: TacticalBattle
    private weak var store: GameStore?
    private var monitor: Any?
    private var resign: NSObjectProtocol?
    private var pressed: CGPoint?
    private var turning: (last: CGPoint, moved: Bool)?

    init(_ battle: TacticalBattle, _ store: GameStore) {
        self.battle = battle
        self.store = store
        super.init(frame: .zero)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] e in self?.key(e) == true ? nil : e }
        // Al pasar a otra app la batalla no sigue sola (en las pruebas la app nunca está delante)
        if ProcessInfo.processInfo.environment["MOO_BACKGROUND"] == nil {
            resign = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak battle] _ in
                MainActor.assumeIsolated { if battle?.ended == false { battle?.paused = true } }
            }
        }
        ClickHarness.locate = { [weak self] in self?.locate($0) }
    }
    required init?(coder: NSCoder) { fatalError() }

    func stop() {
        monitor.map(NSEvent.removeMonitor)
        resign.map(NotificationCenter.default.removeObserver)
        monitor = nil; resign = nil
        ClickHarness.locate = nil
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func layout() {
        super.layout()
        battle.camera.viewport = SIMD2(Float(bounds.width), Float(bounds.height))
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func at(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
    private var shift: Bool { ClickHarness.shiftDown }
    private var blocked: Bool { battle.closing || store?.menuRoute != nil || store?.loadingOverlay != nil }

    override func mouseMoved(with e: NSEvent) { battle.pointer = at(e) }
    override func mouseEntered(with e: NSEvent) { battle.pointer = at(e) }
    override func mouseExited(with e: NSEvent) { battle.pointer = nil }

    // MARK: Izquierdo: elegir, cuadro o apuntar

    override func mouseDown(with e: NSEvent) {
        if e.modifierFlags.contains(.control) || ClickHarness.controlHeld { return rightMouseDown(with: e) }
        battle.menuOpen = false
        pressed = at(e)
        battle.pointer = pressed
    }
    override func mouseDragged(with e: NSEvent) {
        if turning != nil { return rightMouseDragged(with: e) }
        guard let a = pressed, battle.aim == nil, !blocked else { return }
        let b = at(e)
        battle.pointer = b
        if battle.box != nil || hypot(a.x - b.x, a.y - b.y) > 5 { battle.box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)) }
    }
    override func mouseUp(with e: NSEvent) {
        if turning != nil { return rightMouseUp(with: e) }
        guard pressed != nil else { return }
        pressed = nil
        if let r = battle.box { battle.box = nil; battle.selectBox(r, add: shift); return }
        guard !blocked, !battle.ended else { return }
        let p = at(e)
        switch battle.aim {
        case .move: if let g = ground(p) { battle.move(to: g, queue: shift) }; if !shift { battle.aim = nil }
        case .attack:
            if let id = battle.pick(p), !ours(id) { battle.attack(id, queue: shift); if !shift { battle.aim = nil } } else { battle.say("Click an enemy ship to attack it.") }
        case .special(let key):
            if let a = battle.aiming { battle.fireSpecial(key, at: a.at, ship: a.target) }
        case nil: choose(p, clicks: e.clickCount)
        }
    }

    private func ours(_ id: Int) -> Bool { battle.ship(id).map(battle.field.isOurs) ?? false }
    private func ground(_ p: CGPoint) -> SIMD3<Float>? { battle.camera.ground(SIMD2(Float(p.x), Float(p.y))) }

    private func choose(_ p: CGPoint, clicks: Int) {
        guard let id = battle.pick(p), let q = battle.ship(id)?.info.squadron.flatMap({ s in battle.field.squadrons.first { $0.ships.contains(id) }?.id ?? s }) else {
            if !shift { battle.clear() }
            return
        }
        guard ours(id) else { battle.inspect(q); return }
        if clicks == 2 { battle.selectAlike(q) } else if shift { battle.toggle(q) } else { battle.select([q]) }
    }

    // MARK: Derecho: orden según lo que haya debajo; arrastrando, gira la vista

    override func rightMouseDown(with e: NSEvent) { battle.menuOpen = false; turning = (at(e), false) }
    override func rightMouseDragged(with e: NSEvent) {
        guard let t = turning else { return }
        let p = at(e), dx = Float(p.x - t.last.x), dy = Float(p.y - t.last.y)
        guard t.moved || hypot(dx, dy) >= 5 else { return }
        battle.camera.rotate(dx * 0.006)
        battle.camera.tilt(dy * 0.004)
        turning = (p, true)
    }
    override func rightMouseUp(with e: NSEvent) {
        let moved = turning?.moved ?? false
        turning = nil
        guard !moved, !blocked, !battle.ended else { return }
        if battle.aim != nil { battle.aim = nil; return }
        let p = at(e)
        guard !battle.selection.isEmpty else { return }
        if let id = battle.pick(p), !ours(id) { battle.attack(id, queue: shift) } else if let g = ground(p) { battle.move(to: g, queue: shift) }
    }

    override func otherMouseDragged(with e: NSEvent) { battle.camera.pan(points: SIMD2(Float(e.deltaX), Float(e.deltaY))) }

    // MARK: Cámara

    override func scrollWheel(with e: NSEvent) {
        let p = at(e)
        if !e.hasPreciseScrollingDeltas {   // rueda con muescas
            battle.camera.zoom(pow(1.12, Float(max(-4, min(4, e.scrollingDeltaY)))), anchor: SIMD2(Float(p.x), Float(p.y)))
        } else if e.modifierFlags.contains(.option) {
            battle.camera.tilt(Float(e.scrollingDeltaY) * 0.004)
        } else { battle.camera.pan(points: SIMD2(Float(e.scrollingDeltaX), Float(e.scrollingDeltaY))) }
    }
    override func magnify(with e: NSEvent) {
        let p = at(e)
        battle.camera.zoom(1 + Float(e.magnification), anchor: SIMD2(Float(p.x), Float(p.y)))
    }
    override func rotate(with e: NSEvent) { battle.camera.rotate(-e.rotation * .pi / 180) }
    override func smartMagnify(with e: NSEvent) { battle.center() }

    // MARK: Teclas

    private static let arrows: Set<Int> = [NSUpArrowFunctionKey, NSDownArrowFunctionKey, NSLeftArrowFunctionKey, NSRightArrowFunctionKey]

    /// true = la tecla era de la batalla. Compara el carácter escrito, no la posición (teclados en español).
    private func key(_ e: NSEvent) -> Bool {
        if e.type == .flagsChanged { battle.showAllOrders = e.modifierFlags.contains(.option); return false }
        let ch = e.charactersIgnoringModifiers?.lowercased() ?? "", code = Int(ch.unicodeScalars.first?.value ?? 0)
        if e.type == .keyUp { battle.heldArrows.remove(code); return false }
        guard !blocked, store?.bootError == nil else { battle.heldArrows = []; return false }
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        if battle.over {
            guard mods.isEmpty, ["\r", "\u{3}", " "].contains(ch) else { return mods.isEmpty }
            Task { await store?.closeTactical(auto: false) }
            return true
        }
        if mods == .command {
            if ch == "a" { battle.selectAll(); return true }
            if let n = Int(ch), n > 0 { battle.storeGroup(n); return true }
            return false
        }
        guard mods.isDisjoint(with: [.command, .control]) else { return false }
        if Self.arrows.contains(code) { battle.heldArrows.insert(code); return true }
        if e.isARepeat { return true }
        if e.keyCode == 53 {   // Esc: un paso atrás
            if battle.menuOpen { battle.menuOpen = false } else if battle.aim != nil { battle.aim = nil }
            else if !battle.shown.isEmpty { battle.clear() } else { battle.paused = true; store?.openInGameMenu() }
            return true
        }
        if e.keyCode == 48 { battle.cycle(mods.contains(.shift) ? -1 : 1); return true }
        if let n = Int(ch), n > 0 { battle.recallGroup(n, add: mods.contains(.shift)); return true }
        switch ch {
        case " ": battle.togglePause()
        case ",": battle.shiftSpeed(-1)
        case ".": battle.shiftSpeed(1)
        case "j": battle.setCaptains(!battle.captains)
        case "v": battle.center()
        case "c": battle.camera.toggleTopView()
        case "b": battle.alwaysBars = (battle.alwaysBars + 1) % 3; battle.say(["Bars show on selected and damaged ships.", "Bars show on every ship.", "Bars are hidden."][battle.alwaysBars])
        default:
            guard !battle.selection.isEmpty, !battle.ended else { return false }
            switch ch {
            case "x": battle.aim = battle.aim == .move ? nil : .move
            case "z": battle.aim = battle.aim == .attack ? nil : .attack
            case "h": battle.hold()
            case "n": battle.toggleCeaseFire()
            case "o": battle.retreat()
            default:
                if let i = TacticalKeys.specials.firstIndex(of: ch) {
                    let slots = battle.specialSlots
                    if slots.indices.contains(i) { battle.pressSpecial(slots[i].id) }
                } else if let f = TacticalKeys.formations.first(where: { $0.letter == ch }) { battle.setFormation(f.key) } else { return false }
            }
        }
        return true
    }

    /// Para el arnés: «@own2» y «@enemy1» son la segunda nave propia y la primera enemiga (por escuadrón), en puntos de la ventana desde arriba.
    private func locate(_ name: String) -> CGPoint? {
        let mine = name.hasPrefix("@own"), i = Int(name.drop { !$0.isNumber }) ?? 1
        let qs = battle.field.squadrons.filter { ($0.side == battle.side) == mine && !$0.fighters }.sorted { $0.id < $1.id }
        guard qs.indices.contains(i - 1), let id = qs[i - 1].lead ?? qs[i - 1].ships.first, let p = battle.screen(id) else { return nil }
        return convert(p, to: nil)
    }
}

enum TacticalKeys {
    static let specials = ["q", "w", "e", "r", "t", "y"]
    static let formations: [(letter: String, key: String, name: String)] = [
        ("a", "formation_circle", "Circle"), ("s", "formation_square", "Square"), ("d", "formation_arrow", "Wedge"), ("f", "formation_line", "Line"), ("g", "formation_automatic", "Automatic")]
}
