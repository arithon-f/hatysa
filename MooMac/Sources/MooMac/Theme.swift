import AppKit
import CoreText
import os
import SwiftUI

// Tema visual compartido, muestreado de las capturas 1440×900 del juego original
// (~/Builds/MOO2016/ui-reference/1440/). Todas las pantallas deben usar estas piezas
// en vez de controles estándar de macOS.

enum Moo {
    /// Espacio de diseño: las posiciones se leen directo de las capturas de referencia.
    static let design = CGSize(width: 1440, height: 900)
    static var topBarHeight: CGFloat { MooStyle.glass ? 42 : 46 }

    // MARK: Paleta
    // Un color, un significado: el teal relleno da una orden, el teal claro se puede pulsar, el oro es dinero,
    // el ámbar pide atención y el rojo es un problema. Un valor normal va en `text`. Nunca `.opacity()` sobre un color de texto.
    // Superficies
    static let space = Color(hex: "#05080F")           // fondo de pantalla completa
    private static let _well = Color(hex: "#080C16")
    static var well: Color { MooStyle.glass ? Glass.well : _well }            // campos, selectores, pistas de barras
    private static let _panel = Color(hex: "#0E1524")
    static var panel: Color { MooStyle.glass ? Glass.panel : _panel }           // paneles y popups
    private static let _raised = Color(hex: "#182136")
    static var raised: Color { MooStyle.glass ? Glass.raised : _raised }          // encabezados, tarjetas, fila bajo el mouse, tooltips
    private static let _control = Color(hex: "#25314A")
    static var control: Color { MooStyle.glass ? Glass.control : _control }         // botón secundario, insignia neutra
    private static let _controlHover = Color(hex: "#30405F")
    static var controlHover: Color { MooStyle.glass ? Glass.controlHover : _controlHover }
    private static let _selected = Color(hex: "#0E323B")
    static var selected: Color { MooStyle.glass ? Glass.selected : _selected }        // fila, tarjeta o mosaico elegido
    /// Encabezado de tabla que queda fijo sobre las filas que se desplazan.
    static var sheet: Color { MooStyle.glass ? Glass.sheet : _panel }
    // Líneas
    private static let _line = Color(hex: "#2B3A52")
    static var line: Color { MooStyle.glass ? Glass.line : _line }            // separadores y borde de paneles flotantes
    private static let _lineRow = Color(hex: "#1B2638")
    static var lineRow: Color { MooStyle.glass ? Glass.lineRow : _lineRow }         // separador entre filas
    private static let _lineControl = Color(hex: "#4F6A88")
    static var lineControl: Color { MooStyle.glass ? Glass.lineControl : _lineControl }     // borde de lo que se opera
    // Texto e interacción
    static let text = Color(hex: "#EEF1F6")
    private static let _textSoft = Color(hex: "#B9C1CF")
    static var textSoft: Color { MooStyle.glass ? Glass.textSoft : _textSoft }
    private static let _textDim = Color(hex: "#949DAF")
    static var textDim: Color { MooStyle.glass ? Glass.textDim : _textDim }
    static let textOff = Color(hex: "#5E687A")         // solo filtros en cero u opciones bloqueadas
    static let accentHex = "#16F8D8"                   // para tramos de texto (MpRunDto)
    static let accent = Color(hex: accentHex)
    static let primary = Color(hex: "#0F6866")
    static let primaryHover = Color(hex: "#13807D")
    static let primaryDown = Color(hex: "#0B4F4E")
    static let buyFill = Color(hex: "#5D5713")
    static let buyHover = Color(hex: "#75701C")
    static let buyText = Color(hex: "#FFF0A0")
    private static let _dangerWell = Color(hex: "#2A1419")
    static var dangerWell: Color { MooStyle.glass ? Glass.dangerWell : _dangerWell }
    static let dangerLine = Color(hex: "#7A2F33")
    static let dangerFill = Color(hex: "#8E2A2A")
    static let dangerHover = Color(hex: "#A83434")
    // Significado
    static let credits = Color(hex: "#E9D312")
    static let research = Color(hex: "#3FBEF5")
    static let researchNext = Color(hex: "#22678A")    // parte proyectada de la barra
    static let food = Color(hex: "#A8E94B")
    static let amber = Color(hex: "#E09A3C")
    static var production: Color { MooStyle.on ? MooStyle.coral : amber }
    static let command = Color(hex: "#C29BFF")         // puntos de mando, seguridad
    static var attack: Color { MooStyle.on ? Color(hex: "#FF5F70") : Color(hex: "#FF7D5C") }   // lejos del coral de producción
    static let defense = Color(hex: "#97A6FF")
    static let positive = Color(hex: "#66DD93")
    static let warning = Color(hex: "#FFB340")
    private static let _danger = Color(hex: "#FF6B63")
    static var danger: Color { MooStyle.glass ? Glass.danger : _danger }
    /// Color de un tramo de texto del juego; su rojo puro pasa al de la interfaz y, con el estilo «Plates», el de producción al coral.
    static func run(_ hex: String) -> Color {
        switch hex.uppercased() {
        case "#FF0000": danger
        case "#C68832" where MooStyle.on: production
        default: Color(hex: hex)
        }
    }
    static let track = Color(hex: "#24304A")           // pista de las barras
    static let marker = Color(hex: "#C34636")          // marcador ⁝ de los títulos de pantalla
    static var scrim: Color { MooStyle.glass ? Glass.scrim : Color.black.opacity(0.65) }   // velo único detrás de los popups

    // Nombres anteriores, con los valores nuevos
    static let teal = primary
    static let tealText = accent
    static let tealIcon = Color(hex: "#14D5BC")
    static let cyan = research
    static let gold = credits
    static let purple = command
    static var red: Color { danger }

    /// Color de una raza como texto: se aclara hasta que se lee (contraste 4,5 sobre `raised`).
    /// En emblemas, territorio, barras y bordes va el color original.
    static func race(_ hex: String?) -> Color {
        guard let hex, !hex.isEmpty else { return text }
        if let hit = raceCache.withLock({ $0[hex] }) { return hit }
        let c = hexToRGBA(hex)
        func lum(_ v: SIMD3<Double>) -> Double {
            func f(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 0.2126 * f(v.x) + 0.7152 * f(v.y) + 0.0722 * f(v.z)
        }
        let raw = SIMD3<Double>(Double(c.x), Double(c.y), Double(c.z))
        let fondo = lum(SIMD3<Double>(24, 33, 54) / 255) + 0.05
        var k = 0.0, v = raw
        while (lum(v) + 0.05) / fondo < 4.5 && k < 1 { k += 0.01; v = raw + (SIMD3<Double>(repeating: 1) - raw) * k }
        let color = Color(red: v.x, green: v.y, blue: v.z)
        raceCache.withLock { $0[hex] = color }
        return color
    }
    private static let raceCache = OSAllocatedUnfairLock<[String: Color]>(initialState: [:])

    // MARK: Tipografía
    // El juego usa BoldSupermolot (títulos), Supermolot (títulos finos) y Roboto (texto y números).
    // Si existen TTF extraídos en ~/Builds/MOO2016/extracted/fonts se registran al arrancar;
    // si no, se usa DIN Alternate como sustituto cercano.
    // Todo tamaño pedido cae en uno de los pasos 11, 13, 16, 20, 26 y desde 30 el entero: 11 es el mínimo de la interfaz.
    static func title(_ size: CGFloat) -> Font { .custom(FontBook.titleName, size: step(size, body: false)) }
    static func titleLight(_ size: CGFloat) -> Font { .custom(FontBook.titleLightName, size: step(size, body: false)) }
    static func body(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom(FontBook.bodyName(weight), size: step(size, body: true))
    }
    /// Sin pasos: solo para textos que cambian de tamaño con el zoom del mapa.
    static func titleExact(_ size: CGFloat) -> Font { .custom(FontBook.titleName, size: size) }
    static func titleLightExact(_ size: CGFloat) -> Font { .custom(FontBook.titleLightName, size: size) }
    static func bodyExact(_ size: CGFloat, weight: Font.Weight = .regular) -> Font { .custom(FontBook.bodyName(weight), size: size) }

    static func step(_ s: CGFloat, body: Bool) -> CGFloat {
        switch s {
        case ..<11.5: return 11
        case ..<12: return body ? 13 : 11
        case ..<14.6: return 13
        case ..<18: return 16
        case ..<22: return 20
        case ..<30: return 26
        default: return s.rounded()
        }
    }

    // MARK: Números (siempre en Roboto: sus dígitos miden lo mismo)
    /// 12,345 · con decimales solo bajo 100 si se piden. El menos es el tipográfico.
    static func num(_ v: Double, decimals: Int = 0) -> String {
        let d = abs(v) >= 100 ? 0 : decimals
        let s = abs(v).formatted(.number.precision(.fractionLength(0...d)).locale(Locale(identifier: "en_US")))
        return v < 0 && s != "0" ? "−" + s : s
    }
    static func num(_ v: Int) -> String { num(Double(v)) }
    /// +12,345 · −340 · 0
    static func signed(_ v: Double, decimals: Int = 0) -> String {
        let s = num(v, decimals: decimals)
        return v > 0 && s != "0" ? "+" + s : s
    }
    static func signed(_ v: Int) -> String { signed(Double(v)) }
    /// Texto que viene del juego: el guion que abre un número pasa a menos tipográfico («Race Security -10%»).
    static func minus(_ text: String) -> String {
        text.contains("-") ? text.replacingOccurrences(of: "(?<!\\w)-(?=\\d)", with: "−", options: .regularExpression) : text
    }
    static func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String { "\(num(n)) \(n == 1 ? one : (many ?? one + "s"))" }
}

enum FontBook {
    static let fontsDir = MooPaths.extracted + "/fonts"
    nonisolated(unsafe) static var titleName = "DINAlternate-Bold"
    nonisolated(unsafe) static var titleLightName = "DINAlternate-Bold"

    static func bodyName(_ weight: Font.Weight) -> String {
        switch weight {
        case .bold, .heavy, .black, .semibold: return "Roboto-Bold"
        case .medium: return "Roboto-Medium"
        case .light, .thin, .ultraLight: return "Roboto-Light"
        default: return "Roboto-Regular"
        }
    }

    /// Registra fuentes extraídas del juego, si existen. Llamar una vez al arrancar.
    static func registerGameFonts() {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: fontsDir) else { return }
        for f in files where f.hasSuffix(".ttf") || f.hasSuffix(".otf") {
            let url = URL(fileURLWithPath: fontsDir + "/" + f) as CFURL
            CTFontManagerRegisterFontsForURL(url, .process, nil)
            guard let descs = CTFontManagerCreateFontDescriptorsFromURL(url) as? [CTFontDescriptor] else { continue }
            for d in descs {
                guard let name = CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute) as? String else { continue }
                let low = name.lowercased()
                if low.contains("boldsupermolot") || (low.contains("supermolot") && low.contains("bold")) {
                    titleName = name
                } else if low.contains("supermolot") {
                    titleLightName = name
                }
            }
        }
    }
}

// MARK: - Escenario escalado 1440×900

/// Tamaño lógico del escenario actual (≥ 1440×900: una de las dos medidas es la del diseño y la otra crece con la relación de aspecto).
private struct MooStageSizeKey: EnvironmentKey { static let defaultValue = Moo.design }
extension EnvironmentValues {
    var mooStageSize: CGSize {
        get { self[MooStageSizeKey.self] }
        set { self[MooStageSizeKey.self] = newValue }
    }
}

/// Coloca el contenido en un espacio lógico que mide 1440×900 cuando la ventana es 16:10
/// y lo escala de forma uniforme; los bordes siguen pegados a los bordes de la ventana.
/// Con otra relación de aspecto el espacio lógico crece en un eje (`mooStageSize`): las pantallas de diseño 1440×900
/// se centran con `mooDesignScreen()` y sus fondos cubren todo con `mooStageFill()`.
struct MooStage<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width / Moo.design.width, geo.size.height / Moo.design.height)
            let w = geo.size.width / s
            let h = geo.size.height / s
            MooTipStage { content() }
                .environment(\.mooStageSize, CGSize(width: w, height: h))
                .frame(width: w, height: h)
                .coordinateSpace(.named(MooKit.stage))
                .scaleEffect(s, anchor: .topLeading)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }
}

extension View {
    /// Pantalla diseñada a 1440×900: la deja en ese tamaño y centrada en el escenario (ocupa todo el escenario, sin tocar su contenido).
    func mooDesignScreen() -> some View {
        frame(width: Moo.design.width, height: Moo.design.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Para fondos de una pantalla `mooDesignScreen()`: lo estira a todo el escenario, centrado sobre los 1440×900 del diseño.
    func mooStageFill() -> some View {
        modifier(MooStageFillModifier())
    }

    /// Velo a todo el escenario que recibe el clic (por defecto lo traga). El gesto va antes de `mooStageFill()`:
    /// si va después, queda acotado al marco de 1440×900 y las franjas de los lados no responden.
    /// El marco flexible final es necesario: sin él el ZStack que lo contiene mide 1440×900 y recorta el clic en las franjas.
    func mooStageScrim(onTap: @escaping () -> Void = {}) -> some View {
        contentShape(Rectangle()).onTapGesture(perform: onTap).mooStageFill().frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// Para capas de una pantalla `mooDesignScreen()` que en el original van pegadas a un borde o esquina de la ventana
    /// (p. ej. el planeta de la colonia abajo a la derecha): las corre hasta ese borde del escenario.
    func mooStageAnchor(_ alignment: Alignment) -> some View {
        modifier(MooStageAnchorModifier(alignment: alignment))
    }
}

private struct MooStageAnchorModifier: ViewModifier {
    let alignment: Alignment
    @Environment(\.mooStageSize) private var stage
    func body(content: Content) -> some View {
        let fx: CGFloat = alignment.horizontal == .leading ? -1 : (alignment.horizontal == .trailing ? 1 : 0)
        let fy: CGFloat = alignment.vertical == .top ? -1 : (alignment.vertical == .bottom ? 1 : 0)
        content.offset(x: fx * (stage.width - Moo.design.width) / 2, y: fy * (stage.height - Moo.design.height) / 2)
    }
}

private struct MooStageFillModifier: ViewModifier {
    @Environment(\.mooStageSize) private var stage
    func body(content: Content) -> some View {
        content
            .frame(width: stage.width, height: stage.height)
            .frame(width: Moo.design.width, height: Moo.design.height)
    }
}

// MARK: - Piezas reutilizables

/// Título de pantalla o sección con el marcador ⁝ rojo-anaranjado ("EMPIRE MANAGEMENT", "PLANET INFO").
struct MooHeader: View {
    let text: String
    var size: CGFloat = 26
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: size * 0.35) {
                if MooStyle.glass {
                    VStack(spacing: size * 0.12) { mark; mark }.shadow(color: Color(hex: "#FF6B50").opacity(0.7), radius: 5)
                } else {
                    VStack(spacing: size * 0.12) {
                        Rectangle().fill(Moo.marker).frame(width: size * 0.18, height: size * 0.22)
                        Rectangle().fill(Moo.marker).frame(width: size * 0.18, height: size * 0.22)
                    }
                }
                Text(text.uppercased())
                    .font(Moo.title(size))
                    .tracking(MooStyle.glass ? size * 0.06 : 0)
                    .foregroundStyle(Moo.text)
            }
            if let subtitle {
                Text(subtitle)
                    .font(Moo.body(size * 0.5))
                    .foregroundStyle(Moo.textSoft)
                    .padding(.leading, size * 0.53)
            }
        }
    }

    private var mark: some View { RoundedRectangle(cornerRadius: 1.5).fill(Glass.titleMark).frame(width: size * 0.175, height: size * 0.25) }
}

/// Estilo de botón de toda la interfaz. `primary` (teal relleno) da una orden, `secondary` navega, abre o cierra,
/// `buy` gasta créditos (el precio va en el texto), `danger` destruye y `confirmDanger` es su confirmación.
struct MooButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, buy, danger, confirmDanger, plain }
    enum Size { case small, medium, large }
    var kind: Kind = .primary
    var size: Size = .medium
    /// Ancho completo del contenedor.
    var expand = false

    func makeBody(configuration: Configuration) -> some View {
        MooButtonBody(configuration: configuration, style: self)
    }
}

private struct MooButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let style: MooButtonStyle

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let hover = isEnabled && isHovered
        let press = isEnabled && configuration.isPressed
        let (height, font, pad): (CGFloat, CGFloat, CGFloat) = switch style.size {
        case .small: (24, 11, 9)
        case .medium: (32, 13, 14)
        case .large: (40, 16, 20)
        }
        configuration.label
            .font(Moo.title(font))
            .tracking(style.size == .large ? 0 : 0.4)
            .textCase(.uppercase)
            .lineLimit(1)
            .foregroundStyle(foreground(hover))
            .padding(.horizontal, pad)
            .frame(minWidth: height)
            .frame(maxWidth: style.expand ? .infinity : nil)
            .frame(height: height)
            .background(MooStyle.Box(radius: MooStyle.control).fill(MooStyle.glass ? glassFill(hover) : AnyShapeStyle(fill(hover, press))))
            .overlay {
                if MooStyle.glass, isEnabled {   // filo de luz arriba
                    MooStyle.Box(radius: MooStyle.control).strokeBorder(LinearGradient(colors: [Color(hex: "#D7F0FF").opacity(style.kind == .plain ? 0 : 0.30), .clear], startPoint: .top, endPoint: .center), lineWidth: 1)
                }
            }
            .overlay(MooStyle.Box(radius: MooStyle.control).strokeBorder(edge(hover), lineWidth: 1))
            .brightness(MooStyle.glass && press ? -0.06 : 0)
            .offset(y: press ? 1 : 0)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .animation(MooAnim.hover(reduceMotion), value: hover)
            .animation(MooAnim.press(reduceMotion), value: press)
            .onChange(of: configuration.isPressed) { _, pressed in if pressed { AudioManager.shared.click() } }
            .preference(key: MooDestroysKey.self, value: style.kind == .confirmDanger)
    }

    private func fill(_ hover: Bool, _ press: Bool) -> Color {
        guard isEnabled else { return Moo.panel }
        switch style.kind {
        case .primary: return press ? Moo.primaryDown : (hover ? Moo.primaryHover : Moo.primary)
        case .secondary: return press ? Moo.raised : (hover ? Moo.controlHover : Moo.control)
        case .buy: return press ? Color(hex: "#474310") : (hover ? Moo.buyHover : Moo.buyFill)
        case .danger: return hover ? Moo.dangerFill : Moo.dangerWell
        case .confirmDanger: return hover ? Moo.dangerHover : Moo.dangerFill
        case .plain: return hover ? Moo.raised : .clear
        }
    }

    private func glassFill(_ hover: Bool) -> AnyShapeStyle {
        guard isEnabled else { return AnyShapeStyle(Moo.well) }
        switch style.kind {
        case .primary: return AnyShapeStyle(hover ? Glass.primaryHover : Glass.primary)
        case .secondary: return AnyShapeStyle(hover ? Glass.secondaryHover : Glass.secondary)
        case .buy: return AnyShapeStyle(hover ? Glass.buyHover : Glass.buy)
        case .danger: return hover ? AnyShapeStyle(Glass.red) : AnyShapeStyle(Moo.dangerWell)
        case .confirmDanger: return AnyShapeStyle(hover ? Glass.redHover : Glass.red)
        case .plain: return AnyShapeStyle(hover ? Moo.raised : .clear)
        }
    }

    private func foreground(_ hover: Bool) -> Color {
        guard isEnabled else { return Moo.textDim }
        switch style.kind {
        case .primary, .confirmDanger: return .white
        case .secondary: return hover ? .white : Moo.accent
        case .buy: return hover ? .white : Moo.buyText
        case .danger: return hover ? .white : Moo.danger
        case .plain: return hover ? .white : Moo.textSoft
        }
    }

    private func edge(_ hover: Bool) -> Color {
        guard isEnabled else { return Moo.line }
        switch style.kind {
        case .danger: return hover ? Moo.dangerFill : Moo.dangerLine
        case .plain: return Moo.lineControl
        case .primary where MooStyle.glass: return Color(hex: "#9BFFF2").opacity(0.44)
        case .confirmDanger where MooStyle.glass: return Color(hex: "#FFA8A2").opacity(0.52)
        case .buy where MooStyle.glass: return Color(hex: "#F0E070").opacity(0.45)
        case .secondary where MooStyle.glass: return Color(hex: "#91CDF0").opacity(hover ? 0.55 : 0.28)
        default: return .clear
        }
    }
}

extension ButtonStyle where Self == MooButtonStyle {
    static func moo(_ kind: MooButtonStyle.Kind, _ size: MooButtonStyle.Size = .medium, expand: Bool = false) -> MooButtonStyle {
        MooButtonStyle(kind: kind, size: size, expand: expand)
    }
}

/// Clic del juego (STARMAP_CLICK) y respuesta táctil común (hover, presión y destello al soltar)
/// para todos los botones que usan `.buttonStyle(.plain)` sin alterar su forma ni su geometría.
struct MooClickButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role) {
            AudioManager.shared.click()
            configuration.trigger()
        } label: {
            configuration.label
        }
        .buttonStyle(MooPlainFeedbackStyle())
    }
}

private struct MooPlainFeedbackStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MooPlainFeedbackBody(configuration: configuration)
    }
}

private struct MooPlainFeedbackBody: View {
    let configuration: ButtonStyleConfiguration

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let hover = isEnabled && isHovered
        let press = isEnabled && configuration.isPressed
        configuration.label
            .brightness(press ? -0.08 : (hover ? 0.07 : 0))
            .offset(y: press ? 1 : 0)
            .onHover { isHovered = $0 }
            .animation(MooAnim.hover(reduceMotion), value: hover)
            .animation(MooAnim.press(reduceMotion), value: press)
    }
}

extension View {
    /// Toda la app usa `.buttonStyle(.plain)`: esta sobrecarga concreta gana a la genérica de SwiftUI,
    /// así esos botones suenan sin tocar cada pantalla (AudioManager.swift).
    func buttonStyle(_ style: PlainButtonStyle) -> some View { mooButtonStyle(MooClickButtonStyle()) }

    /// La genérica de SwiftUI, sin el clic.
    func mooButtonStyle<S: PrimitiveButtonStyle>(_ style: S) -> some View { buttonStyle(style) }
}

/// Botón DONE de la esquina inferior derecha: solo cierra la pantalla, por eso no va relleno en teal.
struct MooDoneButton: View {
    var title = "DONE"
    /// false mientras hay un modal encima, para que Esc cierre el modal y no la pantalla.
    var escape = true
    let action: () -> Void
    @Environment(\.mooStageSize) private var stage
    @State private var frame = CGRect.zero
    @State private var hovered = false

    var body: some View {
        if MooStyle.glass { corner } else {
            Button(action: action) {
                HStack(spacing: 10) {
                    Text(title)
                    MooKeycap("esc")
                }
            }
            .buttonStyle(.moo(.secondary, .large))
            .keyboardShortcut(escape ? KeyboardShortcut(.escape, modifiers: []) : nil)
        }
    }

    /// Con «Glass» va en la esquina de la ventana, donde está Next Turn en el mapa, sin importar dónde lo ponga la pantalla.
    /// El hueco que deja en su fila evita que los botones de al lado queden bajo la curva.
    private var corner: some View {
        Color.clear.frame(width: 232, height: 40)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MooKit.stage)) } action: { frame = $0 }
            .overlay(alignment: .bottomTrailing) {
                Button(action: action) {
                    HStack(spacing: 12) {
                        Text(title).font(Moo.title(16)).tracking(0.6).foregroundStyle(hovered ? .white : Moo.accent)
                        MooKeycap("esc")
                    }
                    .padding(.leading, 60)
                    .frame(width: 264, height: 62)
                    .background { GlassPiece(shape: GlassCornerShape(curve: 84), line: GlassCornerShape(curve: 84, open: true), edge: Glass.edge(curve: 0.26, from: .trailing, to: .leading)) }
                    .contentShape(GlassCornerShape(curve: 84))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(escape ? KeyboardShortcut(.escape, modifiers: []) : nil)
                .onHover { hovered = $0 }
                .offset(x: stage.width - frame.maxX, y: stage.height - frame.maxY)
                .opacity(frame == .zero ? 0 : 1)
            }
    }
}

/// Botón cuadrado con X para cerrar paneles flotantes.
struct MooCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).padding(.horizontal, -5)
        }
        .buttonStyle(.moo(.secondary, .small))
    }
}

/// Selector desplegable del juego: campo oscuro con flecha que abre su lista justo debajo (`NewGameDropdownOverlay`,
/// montada una vez en ContentView vía `MooPickerHost`; el menú de partida nueva usa la suya).
/// Es el único selector de la interfaz: no usar `Menu`/`Picker` de SwiftUI, que abren menús del sistema con otro aspecto.
struct MooDropdown<ID: Hashable>: View {
    var title = "Select option"
    let options: [(id: ID, label: String)]
    @Binding var selection: ID
    var height: CGFloat = 28
    var fontSize: CGFloat = 13
    var coordinator: NewGamePickerCoordinator = .shared
    @State private var hovered = false
    @State private var frame = CGRect.zero
    @State private var activeRequestId: UUID?
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            let currentIdx = options.firstIndex(where: { $0.id == selection }).map { "\($0)" } ?? ""
            let req = NewGamePickerCoordinator.Request(
                title: title,
                options: options.enumerated().map { ("\($0.offset)", $0.element.label) },
                selectedId: currentIdx,
                sessionGeneration: coordinator.currentSessionGeneration,
                anchor: frame,
                onSelect: { idxStr in
                    if let idx = Int(idxStr), options.indices.contains(idx) { selection = options[idx].id }
                }
            )
            activeRequestId = req.id
            coordinator.active = req
        } label: {
            HStack(spacing: 8) {
                Text(options.first(where: { $0.id == selection })?.label ?? "")
                    .font(Moo.body(fontSize, weight: .medium))
                    .foregroundStyle(isEnabled ? Moo.text : Moo.textDim)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                MooChevron()
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .mooField(focused: hovered && isEnabled)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MooKit.stage)) } action: { frame = $0 }
        .onHover { hovered = $0 }
        .onDisappear {
            if let id = activeRequestId {
                coordinator.cancel(id: id)
                activeRequestId = nil
            }
        }
    }
}

/// Capa de ContentView donde se abre la lista de `MooDropdown` (sobre pantallas, popups y barra; cubre también las franjas
/// de ventanas que no son 16:10). Mientras está abierta, ContentView desactiva lo de abajo para que Esc cierre solo la lista.
/// Queda montada aunque no haya lista: si no, la lista no alcanza a salir.
struct MooPickerHost: View {
    @ObservedObject private var picker = NewGamePickerCoordinator.shared

    var body: some View {
        MooStage { NewGameDropdownOverlay(picker: picker) }.allowsHitTesting(picker.active != nil)
    }
}

/// Nivel de 1 a 5 (Size, Biome, Minerals, seguridad, riesgo): cinco barras inclinadas como los puestos de trabajo y NEXT TURN.
struct MooSegmentBar: View {
    let filled: Int
    var total = 5
    var color: Color = Moo.gold
    static let width: CGFloat = 51

    var body: some View {
        // Se montan 1 punto: la inclinación deja una separación pareja
        HStack(spacing: -1) {
            ForEach(0..<total, id: \.self) { i in
                ColonyParallelogramShape(skew: 3)
                    .fill(i < filled ? color : Moo.track)
                    .frame(width: 11, height: 9)
            }
        }
        .frame(width: Self.width)
    }
}

/// Barra fina de progreso (investigación de la barra superior, filas de recursos).
struct MooProgressBar: View {
    let value: Double   // 0...1
    var color: Color = Moo.research
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                MooStyle.bar.fill(Moo.track)
                MooStyle.bar.fill(color).frame(width: geo.size.width * max(0, min(1, value)))
                    .animation(MooAnim.bar(false), value: value)
            }
        }
        .frame(height: height)
    }
}

/// Panel oscuro flotante a la derecha del mapa (Fleets, Known Planets).
struct MooFloatingPanel<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    let onClose: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                MooHeader(text: title, size: 22, subtitle: subtitle)
                Spacer()
                MooCloseButton(action: onClose)
            }
            .padding(.leading, 10)
            .padding(.trailing, 10)
            .padding(.top, 10)
            .padding(.bottom, 10)
            .mooHeaderBand()
            content()
        }
        .mooPanel(floating: true)
    }
}

/// Fondo de pantallas completas (Empire, Research, Diplomacy, Colony): opaco, el mapa queda tapado.
/// Con el estilo «Glass» se ve el mapa desenfocado: lo pone una sola vez ContentView (`shared`) y las pantallas no agregan el suyo.
struct MooScreenBackdrop: View {
    var shared = false
    var body: some View {
        if !MooStyle.glass { Moo.space.mooStageFill() } else if shared { GlassScreenVeil().mooStageFill() }
    }
}
