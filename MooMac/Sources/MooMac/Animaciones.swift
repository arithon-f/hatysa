import AppKit
import SwiftUI

// Sistema común de animaciones (Fase 1).
// Se apagan con MOO_NO_ANIM=1 (arneses de captura) o con la opción «Reducir animaciones» del menú de la app.
// Todas las duraciones, curvas y distancias están en `MooAnim`, en «Ajustes».
// No usar `.transition(.move…)`, `.scale` ni `.offset` de SwiftUI: ver `MooMotion`.

enum MooAnim {
    /// Control desde el entorno: MOO_NO_ANIM=1 desactiva todas las animaciones nuevas,
    /// MOO_NO_ANIM=0 las fuerza activas para pruebas (incluso con «Reducir movimiento»),
    /// y si no está definida se respeta el ajuste del sistema.
    private static let envDisableOverride: Bool? = {
        switch ProcessInfo.processInfo.environment["MOO_NO_ANIM"] {
        case "1": return true
        case "0": return false
        default: return nil
        }
    }()

    /// Opción del menú de la app («Reducir animaciones»): apaga las animaciones y la rotación de los planetas.
    /// El juego no sigue el «Reducir movimiento» del sistema: tiene su propio ajuste.
    static let reducirKey = "MooReducirAnimaciones"

    /// Cierto si las animaciones deben omitirse (por MOO_NO_ANIM=1 o por la opción del menú).
    /// `reduceMotion` se ignora: se mantiene para no tocar las llamadas existentes.
    static func disabled(reduceMotion: Bool = false) -> Bool {
        if let envDisableOverride { return envDisableOverride }
        return UserDefaults.standard.bool(forKey: reducirKey)
    }

    // MARK: Ajustes: duraciones, curvas y distancias de toda la interfaz

    /// Solo pruebas: MOO_ANIM_SLOW=8 estira las animaciones de la interfaz para fotografiarlas cuadro a cuadro.
    static let slow = Double(ProcessInfo.processInfo.environment["MOO_ANIM_SLOW"] ?? "") ?? 1

    static let hoverDuration = 0.12 * slow
    static let pressDuration = 0.06 * slow
    static let releaseFlashDuration = 0.18 * slow
    static let stateDuration = 0.14 * slow
    static let screenDuration = 0.22 * slow
    static let panelDuration = 0.22 * slow
    static let popupDuration = 0.20 * slow
    static let tooltipDuration = 0.10 * slow
    static let noticeDuration = 0.24 * slow
    static let turnBarDuration = 0.26 * slow
    static let processingPulseHalfCycle: Double = 0.72
    static let barDuration = 0.34 * slow
    static let countDuration = 0.45 * slow
    static let tabDuration = 0.20 * slow
    static let queueDuration = 0.22 * slow
    /// Entre un grupo y el siguiente de una pantalla recién abierta (`mooEnter`).
    static let staggerStep = 0.035 * slow

    /// Todo lo que entra o se desliza: parte rápido y frena largo.
    static func decel(_ duration: Double) -> Animation { .timingCurve(0.2, 0.85, 0.25, 1, duration: duration) }
    /// Lo que sale responde al instante.
    static func leave(_ duration: Double) -> Animation { .easeOut(duration: duration) }

    /// Desde dónde llega algo (o hacia dónde se va) y cuánto demora.
    struct Move {
        var x: CGFloat = 0, y: CGFloat = 0, scale: CGFloat = 1
        var anchor = UnitPoint.center
        var enter: Double, exit: Double
    }
    static let fadeMove = Move(enter: screenDuration, exit: 0.14 * slow)
    static let popupMove = Move(y: 14, scale: 0.94, enter: popupDuration, exit: 0.12 * slow)
    static let panelMove = Move(x: 72, enter: panelDuration, exit: 0.14 * slow)
    static let bottomMove = Move(y: 56, enter: panelDuration, exit: 0.14 * slow)
    static let topBarMove = Move(y: -48, enter: panelDuration, exit: 0.14 * slow)
    static let tooltipMove = Move(y: 5, enter: tooltipDuration, exit: 0.08 * slow)
    static let listMove = Move(y: -10, enter: 0.16 * slow, exit: 0.10 * slow)
    static let noticeMove = Move(y: -22, enter: popupDuration, exit: 0.14 * slow)

    /// Cambio de pantalla (barra superior o menús) según el paso que se dio. Sin escala: en una pantalla llena de texto obliga a dibujarlo
    /// todo de nuevo en cada cuadro (con Research, tres cuadros seguidos de 40 ms); el desplazamiento no cuesta nada.
    static func stepMove(_ step: MooNav.Step, leaving: Bool) -> Move {
        var m = Move(enter: screenDuration, exit: 0.14 * slow)
        switch step {
        case .map: m.y = leaving ? 24 : 40
        case .side(let d): m.x = leaving ? -48 * d : 80 * d
        case .deeper: m.x = leaving ? -48 : 80
        case .back: m.x = leaving ? 48 : -80
        }
        return m
    }

    // MARK: Curvas estándar (devuelven nil si está desactivado)

    static func hover(_ reduceMotion: Bool) -> Animation? {
        disabled(reduceMotion: reduceMotion) ? nil : .easeOut(duration: hoverDuration)
    }

    static func press(_ reduceMotion: Bool) -> Animation? {
        disabled(reduceMotion: reduceMotion) ? nil : .easeOut(duration: pressDuration)
    }

    static func releaseFlash(_ reduceMotion: Bool) -> Animation? {
        disabled(reduceMotion: reduceMotion) ? nil : .easeOut(duration: releaseFlashDuration)
    }

    static func state(_ reduceMotion: Bool) -> Animation? {
        disabled(reduceMotion: reduceMotion) ? nil : .easeOut(duration: stateDuration)
    }

    static func screen(_ reduceMotion: Bool) -> Animation? {
        disabled(reduceMotion: reduceMotion) ? nil : decel(screenDuration)
    }

    static func panel(_ reduceMotion: Bool) -> Animation? {
        disabled(reduceMotion: reduceMotion) ? nil : decel(panelDuration)
    }

    static func popup(_ reduceMotion: Bool) -> Animation? {
        disabled(reduceMotion: reduceMotion) ? nil : decel(popupDuration)
    }

    static func tooltip(_ reduceMotion: Bool) -> Animation? {
        disabled(reduceMotion: reduceMotion) ? nil : .easeOut(duration: tooltipDuration)
    }

    static func notice(_ reduceMotion: Bool) -> Animation? {
        disabled(reduceMotion: reduceMotion) ? nil : decel(noticeDuration)
    }

    static func turnBar(_ reduceMotion: Bool) -> Animation? {
        disabled(reduceMotion: reduceMotion) ? nil : .easeInOut(duration: turnBarDuration)
    }

    static func bar(_ reduceMotion: Bool) -> Animation? {
        disabled(reduceMotion: reduceMotion) ? nil : decel(barDuration)
    }

    static func count(_ reduceMotion: Bool) -> Animation? {
        disabled(reduceMotion: reduceMotion) ? nil : decel(countDuration)
    }

    static func tab(_ reduceMotion: Bool) -> Animation? {
        disabled(reduceMotion: reduceMotion) ? nil : decel(tabDuration)
    }

    static func queue(_ reduceMotion: Bool) -> Animation? {
        disabled(reduceMotion: reduceMotion) ? nil : decel(queueDuration)
    }

    // MARK: Transiciones reutilizables
    // Llevan su propia animación: funcionan aunque el estado cambie sin `withAnimation`, al entrar y al salir.

    private static func motion(_ move: Move, _ reduceMotion: Bool = false) -> AnyTransition {
        disabled(reduceMotion: reduceMotion) ? .identity : AnyTransition(MooMotion { _ in move })
    }

    /// Fundido puro (fondos atenuados, HUD del mapa).
    static func fadeTransition(reduceMotion: Bool = false) -> AnyTransition { motion(fadeMove, reduceMotion) }

    /// Cambio de pantalla completa: sube desde el mapa, corre de lado entre pantallas de la barra y entra o sale de un planeta.
    static func screenTransition(reduceMotion: Bool = false) -> AnyTransition {
        disabled(reduceMotion: reduceMotion) ? .identity : AnyTransition(MooMotion { stepMove(MooNav.screen, leaving: $0) })
    }

    /// Paneles flotantes del borde derecho (Fleets, Known Planets, novedades).
    static func panelTransition(reduceMotion: Bool = false) -> AnyTransition { motion(panelMove, reduceMotion) }

    /// Panel inferior (FleetControl).
    static func bottomPanelTransition(reduceMotion: Bool = false) -> AnyTransition { motion(bottomMove, reduceMotion) }

    /// Barra superior que se esconde tras una pantalla que la tapa.
    static func topBarTransition() -> AnyTransition { motion(topBarMove) }

    /// Popups con velo: el velo se funde y la tarjeta (`mooCard`) se mueve.
    static func popupTransition() -> AnyTransition { motion(Move(enter: popupMove.enter, exit: popupMove.exit)) }

    /// Popups sin velo: se mueve todo.
    static func popupTransition(reduceMotion: Bool, anchor: UnitPoint = .center) -> AnyTransition {
        var m = popupMove; m.anchor = anchor
        return motion(m, reduceMotion)
    }

    static func tooltipTransition(reduceMotion: Bool = false, anchor: UnitPoint = .bottom) -> AnyTransition {
        var m = tooltipMove; if anchor == .bottom { m.y = -m.y }
        return motion(m, reduceMotion)
    }

    /// Mensajes que bajan desde arriba.
    static func noticeTransition() -> AnyTransition { motion(noticeMove) }

    /// Lista de un selector.
    static func listTransition() -> AnyTransition { motion(listMove) }
}

/// Qué paso se dio entre pantallas. Se lee al empezar la transición: la pantalla que sale ya no recibe datos nuevos de su contenedor.
@MainActor enum MooNav {
    enum Step { case map, side(CGFloat), deeper, back }
    private(set) static var screen = Step.map
    private(set) static var menu = Step.map

    /// Orden de la barra superior; el mapa y las fichas de colonia o planeta no están en ella.
    private static func place(_ s: MooScreen) -> CGFloat? {
        switch s {
        case .empire: 0; case .research: 1; case .diplomacy: 2; case .espionage: 3; case .leaders: 4; case .shipDesign: 5; case .pathToVictory: 6
        case .galaxy, .colony, .planet: nil
        }
    }

    static func go(from a: MooScreen, to b: MooScreen) {
        guard a != b else { return }
        if a == .galaxy || b == .galaxy { screen = .map }
        else if let x = place(a), let y = place(b) { screen = .side(y > x ? 1 : -1) }
        else if place(a) == nil, place(b) == nil { screen = .side(1) }   // de una colonia a otra
        else { screen = place(b) == nil ? .deeper : .back }
    }

    static func go(from a: MenuRoute?, to b: MenuRoute?) {
        guard a != b else { return }
        guard let a, let b, !a.overlaysGame, !b.overlaysGame || a == .main else { menu = .map; return }
        func depth(_ r: MenuRoute) -> CGFloat { switch r { case .main: 0; case .customRace, .matchSetup: 2; default: 1 } }
        menu = .side(depth(b) >= depth(a) ? 1 : -1)
    }
}

/// Desplazamiento y escala al dibujar. Va con `ignoredByLayout()`: la vista ya está en su lugar para los clics y para quien mide su marco.
struct MooShift: GeometryEffect {
    var x: CGFloat, y: CGFloat, scale: CGFloat
    let anchor: UnitPoint

    /// `on`: en su lugar.
    init(_ m: MooAnim.Move, on: Bool) { x = on ? 0 : m.x; y = on ? 0 : m.y; scale = on ? 1 : m.scale; anchor = m.anchor }

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(x, .init(y, scale)) }
        set { x = newValue.first; y = newValue.second.first; scale = newValue.second.second }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        let ax = size.width * anchor.x, ay = size.height * anchor.y
        return ProjectionTransform(CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: x + ax * (1 - scale), ty: y + ay * (1 - scale)))
    }
}

/// Transición de toda la interfaz: fundido con desplazamiento y escala.
/// - `hasMotion: false`: con «Reducir movimiento» del sistema, SwiftUI cambia por un fundido cualquier transición que se declare con movimiento
///   (también `.move`, `.scale` y `.offset`), y el juego tiene su propio ajuste.
/// - Lo que sale deja pasar los clics desde el primer instante. Hay que ponerle `zIndex` (`mooTransition`): sin él se dibuja detrás de sus vecinos.
struct MooMotion: Transition {
    let move: @MainActor (_ leaving: Bool) -> MooAnim.Move
    static var properties: TransitionProperties { TransitionProperties(hasMotion: false) }

    func body(content: Content, phase: TransitionPhase) -> some View {
        let out = phase == .didDisappear, m = move(out)
        content
            .animation(MooAnim.disabled() ? nil : out ? MooAnim.leave(m.exit) : MooAnim.decel(m.enter)) {
                $0.opacity(phase.isIdentity ? 1 : 0).modifier(MooShift(m, on: phase.isIdentity).ignoredByLayout())
            }
            .allowsHitTesting(!out)
            // Lo de adentro sabe que entra o sale con lo de afuera
            .transformEnvironment(\.mooPhase) { if phase != .identity { $0 = phase } }
            .transformEnvironment(\.mooKeysOff) { if out { $0 = true } }
    }
}

extension EnvironmentValues {
    /// Entrando, en su lugar o saliendo: lo pone la transición que envuelve a la vista.
    @Entry var mooPhase = TransitionPhase.identity
}

/// Tarjeta de un popup o contenido de un menú: se mueve mientras su fondo solo se funde.
private struct MooCardModifier: ViewModifier {
    let move: @MainActor (_ leaving: Bool) -> MooAnim.Move
    @Environment(\.mooPhase) private var phase
    func body(content: Content) -> some View {
        let out = phase == .didDisappear, m = move(out)
        content.animation(MooAnim.disabled() ? nil : out ? MooAnim.leave(m.exit) : MooAnim.decel(m.enter)) {
            $0.modifier(MooShift(m, on: phase.isIdentity).ignoredByLayout())
        }
    }
}

/// Lo que hay que soltar al cerrarse una vista, apenas empieza a salir: `onDisappear` espera a que termine la transición,
/// y para entonces ya puede haber otra pantalla usando lo mismo.
private struct MooOnLeaveModifier: ViewModifier {
    let back: (() -> Void)?
    let action: () -> Void
    @Environment(\.mooPhase) private var phase
    @State private var done = false
    func body(content: Content) -> some View {
        content
            .onChange(of: phase == .didDisappear) { _, out in done = out; if out { action() } else { back?() } }
            .onDisappear { if !done { action() } }
    }
}

/// `onChange` que calla mientras la vista sale: una respuesta tardía del motor no toca lo que ya usa la pantalla siguiente.
private struct MooWhileShownModifier<V: Equatable>: ViewModifier {
    let value: V
    let action: (V) -> Void
    @Environment(\.mooPhase) private var phase
    func body(content: Content) -> some View {
        content.onChange(of: value) { _, now in if phase != .didDisappear { action(now) } }
    }
}

// MARK: - Modificadores reutilizables (Fase 1 y Fase 2)

/// Entrada de lo que aparece cuando llegan sus datos, sin una transición que lo envuelva.
private struct MooSelfEnterModifier: ViewModifier {
    let move: MooAnim.Move
    let delay: Double
    @State private var shown = MooAnim.disabled() || MooStyle.restyling

    func body(content: Content) -> some View {
        content
            .animation(MooAnim.disabled() ? nil : MooAnim.decel(move.enter).delay(delay)) {
                $0.opacity(shown ? 1 : 0.01)   // en cero no recibiría clics
                    .modifier(MooShift(move, on: shown).ignoredByLayout())
            }
            .onAppear { shown = true }
    }
}

/// El contenido de un panel que sigue abierto cambió por otro (otra flota, otra colonia): llega de lado sin volver a crear la vista.
private struct MooSwapModifier<V: Equatable>: ViewModifier {
    let value: V
    let x: CGFloat
    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 1.0, trigger: value) { view, t in
            let k = MooAnim.disabled() ? 1 : t
            view.opacity(k).modifier(MooShift(.init(x: x * (1 - k), enter: 0, exit: 0), on: false).ignoredByLayout())
        } keyframes: { _ in
            MoveKeyframe(0.15)
            CubicKeyframe(1, duration: MooAnim.tabDuration, startVelocity: 2.5 / MooAnim.tabDuration, endVelocity: 0)
        }
    }
}

/// Pulso suave de opacidad mientras `active` es verdadero (p. ej. «PROCESSING TURN»).
private struct MooSoftPulseModifier: ViewModifier {
    let active: Bool
    let minOpacity: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    func body(content: Content) -> some View {
        let canPulse = active && !MooAnim.disabled(reduceMotion: reduceMotion)
        content
            .opacity(canPulse && dim ? minOpacity : 1)
            .onAppear { sync(canPulse) }
            .onChange(of: canPulse) { _, on in sync(on) }
    }

    private func sync(_ on: Bool) {
        if on {
            dim = false
            withAnimation(.easeInOut(duration: MooAnim.processingPulseHalfCycle).repeatForever(autoreverses: true)) {
                dim = true
            }
        } else {
            withAnimation(MooAnim.hover(reduceMotion)) {
                dim = false
            }
        }
    }
}

extension View {

    /// Transición de la interfaz, dibujada por encima de sus vecinos mientras sale.
    func mooTransition(_ t: AnyTransition, z: Double = 1) -> some View { transition(t).zIndex(z) }

    /// Tarjeta de un popup: va dentro de una vista con `MooAnim.popupTransition()`.
    func mooCard() -> some View { modifier(MooCardModifier { _ in MooAnim.popupMove }) }

    /// Contenido de una pantalla de menú; su fondo solo se funde.
    func mooMenuCard() -> some View { modifier(MooCardModifier { MooAnim.stepMove(MooNav.menu, leaving: $0) }) }

    /// Apenas la vista empieza a salir (ver `MooOnLeaveModifier`). `back`: se volvió a abrir antes de terminar de salir.
    func mooWhileShown<V: Equatable>(_ value: V, _ action: @escaping (V) -> Void) -> some View { modifier(MooWhileShownModifier(value: value, action: action)) }
    func mooOnLeave(back: (() -> Void)? = nil, _ action: @escaping () -> Void) -> some View { modifier(MooOnLeaveModifier(back: back, action: action)) }

    /// Grupo `i` (0 a 4) de una pantalla recién abierta: entra poco después del anterior. Para bloques, no para filas.
    func mooEnter(_ i: Int) -> some View {
        modifier(MooSelfEnterModifier(move: .init(y: 14, enter: MooAnim.popupDuration, exit: 0), delay: Double(min(i, 4)) * MooAnim.staggerStep))
    }

    /// Anima el cambio de contenido cuando `value` cambia sin que el panel se cierre. Va antes de `mooPanel`: el fondo no se mueve ni se aclara.
    func mooSwap<V: Equatable>(on value: V, x: CGFloat = 18) -> some View { modifier(MooSwapModifier(value: value, x: x)) }

    /// Animación de entrada autónoma (fundido + escala breve) cuando el contenedor padre no envuelve con `.transition`.
    func mooSelfEnter(scale: CGFloat = 0.95, anchor: UnitPoint = .center, duration: Double = MooAnim.popupDuration) -> some View {
        modifier(MooSelfEnterModifier(move: .init(scale: scale, anchor: anchor, enter: duration, exit: 0), delay: 0))
    }

    /// Pulso suave continuo mientras `active` está encendido; se desactiva con MOO_NO_ANIM=1 o «Reducir movimiento».
    func mooSoftPulse(active: Bool, minOpacity: Double = 0.78) -> some View {
        modifier(MooSoftPulseModifier(active: active, minOpacity: minOpacity))
    }

    /// Las barras se dibujan en su valor al abrir (antes crecían desde 0) (horizontal desde la izquierda o vertical desde abajo).
    /// Con MOO_NO_ANIM=1 se dibuja directamente en su valor final.
    func mooBarGrow(axis: Axis = .horizontal, delay: Double = 0) -> some View {
        modifier(MooBarGrowOnAppearModifier(axis: axis, delay: delay))
    }

}

// MARK: - Piezas de fase 2 (barras, contadores y hover de filas/tarjetas)

private struct MooBarGrowOnAppearModifier: ViewModifier {
    let axis: Axis
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var grown: Bool

    init(axis: Axis, delay: Double) {
        self.axis = axis
        self.delay = delay
        _grown = State(initialValue: true)
    }

    func body(content: Content) -> some View {
        let full = grown || MooAnim.disabled(reduceMotion: reduceMotion)
        content
            .scaleEffect(
                x: axis == .horizontal ? (full ? 1 : 0.001) : 1,
                y: axis == .vertical ? (full ? 1 : 0.001) : 1,
                anchor: axis == .horizontal ? .leading : .bottom
            )
            .onAppear {
                guard !MooAnim.disabled(reduceMotion: reduceMotion) else {
                    grown = true
                    return
                }
                withAnimation(.easeOut(duration: MooAnim.barDuration).delay(delay)) {
                    grown = true
                }
            }
    }
}

private struct MooAnimatableNumberText: View, Animatable {
    var value: Double
    let format: (Double) -> String

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text(verbatim: format(value))
    }
}

/// Número que se interpola al cambiar. Al abrir muestra el valor real; solo cuenta desde 0 si se pide (votos del Consejo).
/// Con MOO_NO_ANIM=1 muestra el valor final sin animación.
struct MooGrowingNumber: View {
    let value: Double
    let startFromZero: Bool
    let format: (Double) -> String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Double

    init(_ value: Double, startFromZero: Bool = false, format: @escaping (Double) -> String) {
        self.value = value
        self.startFromZero = startFromZero
        self.format = format
        _shown = State(initialValue: (MooAnim.disabled() || !startFromZero) ? value : 0)
    }

    init(_ value: Int, startFromZero: Bool = false, format: @escaping (Int) -> String = { "\($0)" }) {
        self.init(Double(value), startFromZero: startFromZero, format: { format(Int($0.rounded())) })
    }

    var body: some View {
        let display = MooAnim.disabled(reduceMotion: reduceMotion) ? value : shown
        MooAnimatableNumberText(value: display, format: format)
            .onAppear {
                guard !MooAnim.disabled(reduceMotion: reduceMotion) else {
                    shown = value
                    return
                }
                withAnimation(MooAnim.count(reduceMotion)) {
                    shown = value
                }
            }
            .onChange(of: value) { _, newValue in
                if let anim = MooAnim.count(reduceMotion) {
                    withAnimation(anim) { shown = newValue }
                } else {
                    shown = newValue
                }
            }
    }
}
