import AppKit
import SwiftUI

// MARK: - Estilo «Glass» de la interfaz (Options ▸ Display ▸ Interface style; apagado por defecto)
// Suma al estilo «Plates» (íconos, curvas) paneles de vidrio, barra en dos piezas y el mapa desenfocado detrás de las pantallas.
// Medidas y colores: las de la maqueta elegida. Los colores comunes cambian en Theme.swift (`Moo.raised`, `Moo.line`…).

enum Glass {
    // Superficies y líneas (Theme.swift las usa cuando el estilo está puesto)
    static let panel = Color(hex: "#0C1628").opacity(0.72)
    static let raised = Color(hex: "#7BA6DC").opacity(0.11)
    static let well = Color(hex: "#050B16").opacity(0.50)
    static let control = Color(hex: "#2C4263").opacity(0.72)
    static let controlHover = Color(hex: "#3A5680").opacity(0.85)
    static let selected = Color(hex: "#0A565C").opacity(0.80)
    static let line = Color(hex: "#91C8FF").opacity(0.18)
    static let lineRow = Color(hex: "#91C8FF").opacity(0.11)
    static let lineControl = Color(hex: "#91CDF0").opacity(0.32)
    static let textSoft = Color(hex: "#C2CBD9")
    static let textDim = Color(hex: "#A6B1C3")
    static let scrim = Color(hex: "#02050C").opacity(0.52)
    static let dangerWell = Color(hex: "#A02C30").opacity(0.30)
    static let danger = Color(hex: "#FF7F78")
    /// Encabezado que queda fijo sobre filas que se desplazan: tiene que taparlas.
    static let sheet = Color(hex: "#0D182B").opacity(0.95)

    static let mint = Color(hex: "#16F8D8")
    private static let ice = Color(hex: "#DCFAFF"), steel = Color(hex: "#90BCDB"), lilac = Color(hex: "#C7BCFF")

    /// Borde de los paneles: brilla arriba a la izquierda y cierra en lila abajo a la derecha.
    static let rim = LinearGradient(stops: [.init(color: ice.opacity(0.67), location: 0), .init(color: steel.opacity(0.25), location: 0.34),
                                            .init(color: Color(hex: "#96BED3").opacity(0.28), location: 0.64), .init(color: lilac.opacity(0.58), location: 1)],
                                    startPoint: UnitPoint(x: 0, y: 0.1), endPoint: UnitPoint(x: 1, y: 0.9))
    static let dangerRim = LinearGradient(stops: [.init(color: Color(hex: "#FFD9D6").opacity(0.80), location: 0), .init(color: Color(hex: "#FF847C").opacity(0.50), location: 0.26),
                                                  .init(color: Color(hex: "#7398C8").opacity(0.28), location: 0.66), .init(color: Color(hex: "#FF9A92").opacity(0.55), location: 1)],
                                          startPoint: UnitPoint(x: 0, y: 0.1), endPoint: UnitPoint(x: 1, y: 0.9))
    /// Borde de la barra superior, de la esquina de turno y de la pestaña: la luz va en la curva. `curve`: dónde queda, de 0 a 1.
    static func edge(curve: CGFloat, from: UnitPoint = .leading, to: UnitPoint = .trailing) -> LinearGradient {
        LinearGradient(stops: [.init(color: steel.opacity(0.18), location: 0), .init(color: steel.opacity(0.38), location: curve * 0.7),
                               .init(color: ice.opacity(0.90), location: curve), .init(color: lilac.opacity(0.15), location: 1)], startPoint: from, endPoint: to)
    }

    private static func tint(_ a: Double, _ b: Double, _ c: Double) -> LinearGradient {
        LinearGradient(stops: [.init(color: Color(hex: "#12223A").opacity(a), location: 0), .init(color: Color(hex: "#091221").opacity(b), location: 0.48),
                               .init(color: Color(hex: "#060C18").opacity(c), location: 1)], startPoint: UnitPoint(x: 0.4, y: 0), endPoint: UnitPoint(x: 0.6, y: 1))
    }
    /// Sobre el mapa · dentro de una pantalla completa (sin desenfoque propio) · ventanas y ayudas, que tapan texto.
    static let floating = tint(0.60, 0.68, 0.74), inner = tint(0.46, 0.56, 0.62), dialog = tint(0.76, 0.82, 0.86)
    /// Sobre la sala de una audiencia, que se tiene que ver.
    static let sheer = tint(0.26, 0.34, 0.42)
    static let bar = LinearGradient(colors: [Color(hex: "#0E192C").opacity(0.62), Color(hex: "#060C18").opacity(0.56)], startPoint: .top, endPoint: .bottom)

    // Botones
    static func button(_ top: String, _ bottom: String, _ a: Double, _ b: Double) -> LinearGradient {
        LinearGradient(colors: [Color(hex: top).opacity(a), Color(hex: bottom).opacity(b)], startPoint: .top, endPoint: .bottom)
    }
    static let primary = button("#16908C", "#0B5656", 0.92, 0.95), primaryHover = button("#1BAAA4", "#0F6C6B", 0.95, 0.97)
    static let secondary = button("#243652", "#142034", 0.68, 0.76), secondaryHover = button("#35507A", "#1E3050", 0.80, 0.86)
    static let buy = button("#7A7019", "#4A450F", 0.80, 0.86), buyHover = button("#948823", "#615A17", 0.88, 0.92)
    static let red = button("#BA3236", "#7E1C20", 0.94, 0.96), redHover = button("#D23F43", "#942529", 0.96, 0.98)
    /// Fila elegida.
    static let row = LinearGradient(colors: [Color(hex: "#074D54").opacity(0.90), Color(hex: "#133944").opacity(0.69)], startPoint: .leading, endPoint: .trailing)

    static let titleMark = LinearGradient(colors: [Color(hex: "#FF8F6B"), Color(hex: "#D9483B")], startPoint: .top, endPoint: .bottom)
    static let navIcon = LinearGradient(colors: [Color(hex: "#F0FFFF"), Color(hex: "#51D5DF")], startPoint: .top, endPoint: .bottom)
    static let menuIcon = LinearGradient(colors: [Color(hex: "#C3D2E4")], startPoint: .top, endPoint: .bottom)

    // Esquinas: chica arriba a la izquierda y abajo a la derecha, grande en las otras dos
    static let window = MooStyle.Box(radius: 16, far: 48), popup = MooStyle.Box(radius: 12, far: 28), tip = MooStyle.Box(radius: 10, far: 24)
}

// MARK: - Desenfoque de lo que hay detrás

/// Fondo de vidrio: Liquid Glass de macOS, tinte y borde.
struct GlassPane<S: InsettableShape>: View {
    let shape: S
    var fill = Glass.floating
    var rim = Glass.rim
    var blur = true
    /// Luz de color en una esquina: lila en las ventanas, roja en las que destruyen algo.
    var glow: RadialGradient? = nil

    var body: some View {
        ZStack {
            if blur { GlassBackdrop(shape: AnyShape(shape)) }
            Rectangle().fill(fill)
            if let glow { Rectangle().fill(glow) }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(rim, lineWidth: 1).allowsHitTesting(false))
    }
}

/// Liquid Glass en su versión más transparente: el color lo pone el tinte de cada pieza.
struct GlassBackdrop: View {
    var shape = AnyShape(Rectangle())
    var body: some View {
        Color.clear.glassEffect(.clear, in: shape).environment(\.colorScheme, .dark).allowsHitTesting(false)
    }
}

/// Detrás de una pantalla completa: un velo más oscuro hacia los bordes. El mapa lo desenfoca `glassCovered`.
struct GlassScreenVeil: View {
    var body: some View {
        EllipticalGradient(colors: [Color(hex: "#050B18").opacity(0.42), Color(hex: "#040812").opacity(0.70)], center: UnitPoint(x: 0.5, y: 0.42), startRadiusFraction: 0, endRadiusFraction: 0.72)
    }
}

extension View {
    /// El mapa bajo una pantalla completa. Se desenfoca y se aclara al ritmo del velo.
    func glassCovered(_ covered: Bool) -> some View {
        animation(MooAnim.disabled() ? nil : covered ? MooAnim.decel(MooAnim.fadeMove.enter) : MooAnim.leave(MooAnim.fadeMove.exit)) {
            $0.blur(radius: covered && MooStyle.glass ? 8 : 0)
        }
    }
}

// MARK: - Formas de la barra, la esquina y la pestaña

/// Pieza de la barra superior: pegada a un lado de la ventana, con la curva de 76 pt hacia el centro. `open`: solo la línea del borde.
struct GlassBarShape: Shape {
    static let curve: CGFloat = 76
    var trailing = false, open = false
    func path(in r: CGRect) -> Path {
        let c = Self.curve
        var p = Path()
        p.move(to: CGPoint(x: 0, y: r.height))
        p.addLine(to: CGPoint(x: r.width - c, y: r.height))
        p.addCurve(to: CGPoint(x: r.width, y: 0), control1: CGPoint(x: r.width - c / 2, y: r.height), control2: CGPoint(x: r.width - c * 0.53, y: 0))
        if !open { p.addLine(to: .zero); p.closeSubpath() }
        return trailing ? p.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: r.width, ty: 0)) : p
    }
}

/// Esquina inferior derecha (Next Turn y Done): sube con una curva desde el borde de abajo.
struct GlassCornerShape: Shape {
    let curve: CGFloat
    var open = false
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: r.height))
        p.addCurve(to: CGPoint(x: curve, y: 0), control1: CGPoint(x: curve * 0.5, y: r.height), control2: CGPoint(x: curve * 0.44, y: 0))
        p.addLine(to: CGPoint(x: r.width, y: 0))
        if !open { p.addLine(to: CGPoint(x: r.width, y: r.height)); p.closeSubpath() }
        return p
    }
}

/// Pestaña pegada al borde derecho (novedades).
struct GlassTabShape: Shape {
    static let curve: CGFloat = 32
    var open = false
    func path(in r: CGRect) -> Path {
        let c = Self.curve, w = r.width, h = r.height
        var p = Path()
        p.move(to: CGPoint(x: w, y: 0))
        p.addCurve(to: CGPoint(x: 0, y: c), control1: CGPoint(x: w, y: c * 0.56), control2: CGPoint(x: 0, y: c * 0.25))
        p.addLine(to: CGPoint(x: 0, y: h - c))
        p.addCurve(to: CGPoint(x: w, y: h), control1: CGPoint(x: 0, y: h - c * 0.25), control2: CGPoint(x: w, y: h - c * 0.56))
        if !open { p.closeSubpath() }
        return p
    }
}

/// Vidrio con una de esas formas: el borde se dibuja solo por donde toca la imagen, no contra la ventana.
struct GlassPiece<S: Shape>: View {
    let shape: S, line: S
    let edge: LinearGradient
    var fill = Glass.bar
    var blur = true
    var body: some View {
        ZStack {
            if blur { GlassBackdrop(shape: AnyShape(shape)) }
            Rectangle().fill(fill)
        }
        .clipShape(shape)
        .overlay(line.stroke(edge, lineWidth: 1.25).allowsHitTesting(false))
    }
}

// MARK: - Next Turn

/// Ícono de Next Turn: el reloj del juego hecho dial, con su cuarto y la flecha.
struct GlassTurnDial: View {
    var body: some View {
        Canvas { c, _ in
            let dial = Path(ellipseIn: CGRect(x: 3, y: 3, width: 36, height: 36))
            c.fill(dial, with: .color(Color(hex: "#072E34").opacity(0.70)))
            c.stroke(dial, with: .color(Color(hex: "#AAFFF3").opacity(0.80)), lineWidth: 2)
            var quarter = Path()
            quarter.move(to: CGPoint(x: 21, y: 21)); quarter.addLine(to: CGPoint(x: 21, y: 6.5))
            quarter.addArc(center: CGPoint(x: 21, y: 21), radius: 14.5, startAngle: .degrees(-90), endAngle: .degrees(180), clockwise: true)
            quarter.closeSubpath()
            c.fill(quarter, with: .color(Color(hex: "#9FFFF0")))
            var arrow = Path()
            arrow.move(to: CGPoint(x: 40.5, y: 11)); arrow.addLine(to: CGPoint(x: 48.5, y: 21)); arrow.addLine(to: CGPoint(x: 40.5, y: 31))
            arrow.addArc(center: CGPoint(x: 21, y: 21), radius: 22, startAngle: .degrees(27), endAngle: .degrees(-27), clockwise: true)
            arrow.closeSubpath()
            c.fill(arrow, with: .color(Color(hex: "#EAFFFB")))
        }
        .frame(width: 50, height: 42)
        .shadow(color: Glass.mint.opacity(0.45), radius: 6)
    }
}

// MARK: - Piezas que solo cambian con el estilo

extension View {
    /// Banda del título de un panel: gris en los demás estilos; en «Glass», solo una línea que se apaga hacia la derecha.
    @ViewBuilder func mooHeaderBand(_ fill: Color = Moo.raised) -> some View {
        if MooStyle.glass {
            background(fill == Moo.raised ? .clear : fill)
                .overlay(alignment: .bottom) { LinearGradient(colors: [Glass.mint.opacity(0.42), Glass.mint.opacity(0.10)], startPoint: .leading, endPoint: .trailing).frame(height: 1).padding(.horizontal, MooStyle.inset) }
        } else { background(fill) }
    }

    /// Tarjeta de ayuda sobre el mapa o una pantalla. `locked`: borde de la que quedó fija.
    @ViewBuilder func mooTipCard(locked: Bool = false) -> some View {
        if MooStyle.glass {
            background { GlassPane(shape: Glass.tip, fill: Glass.dialog) }
                .overlay { if locked { Glass.tip.strokeBorder(Moo.accent, lineWidth: 1).allowsHitTesting(false) } }
        } else {
            background(RoundedRectangle(cornerRadius: MooStyle.card).fill(Moo.raised).shadow(color: .black.opacity(0.5), radius: 10, y: 4))
                .overlay(RoundedRectangle(cornerRadius: MooStyle.card).strokeBorder(locked ? Moo.accent : Moo.lineControl, lineWidth: 1))
        }
    }

    /// Lista de opciones que se abre sobre lo demás.
    @ViewBuilder func mooMenuList() -> some View {
        if MooStyle.glass {
            clipShape(MooStyle.tile).background { GlassPane(shape: MooStyle.tile, fill: Glass.dialog) }
        } else {
            background(Moo.raised).mooClip().overlay(MooStyle.tile.strokeBorder(Moo.lineControl, lineWidth: 1).allowsHitTesting(false))
        }
    }

    /// Ventana sobre un velo. `danger`: destruye algo. Sin el estilo es el panel de siempre.
    @ViewBuilder func mooWindow(_ shape: MooStyle.Box = Glass.window, danger: Bool = false) -> some View {
        if MooStyle.glass {
            clipShape(shape).background {
                GlassPane(shape: shape, fill: Glass.dialog, rim: danger ? Glass.dangerRim : Glass.rim,
                          glow: danger ? RadialGradient(colors: [Color(hex: "#D43838").opacity(0.34), Color(hex: "#8E2A2A").opacity(0.12), .clear], center: UnitPoint(x: 0.1, y: 0), startRadius: 0, endRadius: 420)
                              : RadialGradient(colors: [Color(hex: "#3F7FC0").opacity(0.36), .clear], center: UnitPoint(x: 0.95, y: -0.1), startRadius: 0, endRadius: 380))
            }
        } else { mooPanel(floating: true) }
    }
}

// MARK: - Ventanas y su objeto

/// Punto del mapa del que habla la ventana, en el escenario. Lo pone CombatOverlay para las órdenes de una flota.
private struct MooPopupTargetKey: EnvironmentKey { static let defaultValue: CGPoint? = nil }
extension EnvironmentValues {
    var mooPopupTarget: CGPoint? {
        get { self[MooPopupTargetKey.self] }
        set { self[MooPopupTargetKey.self] = newValue }
    }
}

/// Une una ventana chica con su objeto: aro alrededor de él y línea hasta el borde de la ventana.
struct GlassTether {
    static let ring: CGFloat = 44, gap: CGFloat = 60
    let target: CGPoint, size: CGSize, stage: CGSize

    private var right: Bool { target.x + Self.ring + Self.gap + size.width <= stage.width - 24 }
    private var centerY: CGFloat { min(max(target.y, Moo.topBarHeight + 16 + size.height / 2), stage.height - 16 - size.height / 2) }
    /// Desde el centro del escenario, donde la ventana queda sola.
    var offset: CGSize {
        let x = right ? target.x + Self.ring + Self.gap + size.width / 2 : target.x - Self.ring - Self.gap - size.width / 2
        return CGSize(width: x - stage.width / 2, height: centerY - stage.height / 2)
    }

    func mark(danger: Bool) -> some View {
        let color = danger ? Moo.danger : Glass.mint, way: CGFloat = right ? 1 : -1
        return ZStack {
            Circle().fill(RadialGradient(colors: [color.opacity(0.04), color.opacity(0.22)], center: .center, startRadius: 0, endRadius: Self.ring))
                .overlay(Circle().strokeBorder(color.opacity(0.85), lineWidth: 1.5))
                .frame(width: Self.ring * 2, height: Self.ring * 2).position(target)
            Path { p in
                p.move(to: CGPoint(x: target.x + way * Self.ring, y: target.y))
                p.addLine(to: CGPoint(x: target.x + way * (Self.ring + Self.gap), y: target.y))
            }
            .stroke(color.opacity(0.75), lineWidth: 1.5)
        }
        .frame(width: stage.width, height: stage.height)
        .allowsHitTesting(false)
    }
}

/// Tarjeta al lado de una ventana grande, a la altura de la fila elegida.
struct MooSideCard { let row: Anchor<CGRect>, view: AnyView }
struct MooSideCardKey: PreferenceKey {
    static var defaultValue: MooSideCard? { nil }
    static func reduce(value: inout MooSideCard?, nextValue: () -> MooSideCard?) { value = value ?? nextValue() }
}

extension View {
    func mooSideCard<V: View>(_ on: Bool, @ViewBuilder _ card: () -> V) -> some View {
        let view = AnyView(card().mooTipCard())
        return anchorPreference(key: MooSideCardKey.self, value: .bounds) { on ? MooSideCard(row: $0, view: view) : nil }
    }
}
