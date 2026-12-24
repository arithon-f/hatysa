import AppKit
import SwiftUI

// MARK: - Estilo «Plates» de la interfaz (Options ▸ Display ▸ Interface style; apagado por defecto)
// Recursos en dos tonos, insignias hexagonales y formas curvas, como las placas del mapa. Las etiquetas de los planetas
// tienen su propia opción (GalaxyMapColonyPlate.swift): ninguna de las dos cambia lo que dibuja la otra.

enum MooStyle {
    /// Copia de `GamePrefs.interfaceStyle` para leerla fuera del hilo principal (AssetCatalog).
    /// `on`: íconos y curvas de las placas, que también usa «Glass»; `glass`: además, el vidrio (GlassStyle.swift).
    nonisolated(unsafe) static var on = MooPrefs.interfaceStyle != .original
    nonisolated(unsafe) static var glass = MooPrefs.interfaceStyle == .glass
    /// Un segundo tras cambiar el estilo: las pantallas abiertas se crean de nuevo (mooRestyles) y no deben repetir
    /// sus sonidos de entrada ni borrar, al irse la vista vieja, lo que ya midió la nueva.
    @MainActor private(set) static var restyling = false
    @MainActor static func set(_ value: InterfaceStyle) {
        guard (value != .original) != on || (value == .glass) != glass else { return }
        on = value != .original; glass = value == .glass; restyling = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { restyling = false }
    }

    static let coral = Color(hex: "#FF8F6B")
    /// Radio de lo que se opera (botón, campo, insignia): extremos curvos o las esquinas de siempre.
    static var control: CGFloat { on ? 99 : 2 }
    /// Radio de casillas y teclas; de tooltips y tarjetas que ya tenían esquinas de 2; de los paneles.
    static var small: CGFloat { on ? 5 : 2 }
    static var card: CGFloat { on ? 8 : 2 }
    static var panel: CGFloat { glass ? 14 : on ? 12 : 0 }
    /// Margen lateral del texto en paneles y tarjetas: las esquinas de «Glass» son más curvas.
    static var inset: CGFloat { glass ? 18 : 12 }
    /// Cajas, imágenes y marcos de selección que sin el estilo son rectángulos.
    static var tile: Box { Box(radius: on ? 8 : 0) }
    static func tile(_ radius: CGFloat) -> Box { Box(radius: on ? radius : 0, far: glass && radius == panel ? 32 : nil) }

    /// Rectángulo cuyo radio no pasa de la mitad de su lado menor (con uno mayor, `RoundedRectangle` deja rayitas en los bordes).
    struct Box: InsettableShape {
        var radius: CGFloat, far: CGFloat? = nil, inset: CGFloat = 0
        func path(in rect: CGRect) -> Path {
            let r = rect.insetBy(dx: inset, dy: inset)
            if let far {   // «Glass»: arriba a la derecha y abajo a la izquierda, más curvas
                let near = max(0, min(radius - inset, r.width / 2, r.height / 2)), wide = max(0, min(far - inset, r.width / 2, r.height / 2))
                return Path(roundedRect: r, cornerRadii: RectangleCornerRadii(topLeading: near, bottomLeading: wide, bottomTrailing: near, topTrailing: wide), style: .circular)
            }
            return Path(roundedRect: r, cornerRadius: max(0, min(radius - inset, r.width / 2, r.height / 2)), style: .circular)
        }
        func inset(by amount: CGFloat) -> Box { Box(radius: radius, far: far, inset: inset + amount) }
    }

    // Tecnologías ya conocidas del árbol: dorado, o coral apagado
    static var knownFill: Color { Color(hex: on ? "#1E1519" : "#17140E") }
    static var knownLine: Color { Color(hex: on ? "#8A5045" : "#7D6030") }
    static var knownEdge: Color { Color(hex: on ? "#99584B" : "#9A7434") }
    static var knownText: Color { Color(hex: on ? "#EDA089" : "#D2A052") }

    /// Barra de avance.
    static var bar: AnyShape { on ? AnyShape(Capsule()) : AnyShape(Rectangle()) }

    // MARK: Íconos

    /// El ícono del estilo para una imagen del juego, del mismo tamaño que la original; nil = queda la original.
    static func icon(_ key: String, _ original: () -> NSImage?) -> NSImage? {
        let name = ((key as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        if let kind = swfKinds[key] ?? (key.hasPrefix("assets/icons/") ? iconKinds[name] : nil), let (color, body) = resources[kind] {
            var ink = body.replacingOccurrences(of: "@c", with: color)
            // El arte de esta pantalla ocupa la mitad derecha del cuadro (PathToVictoryScreen.icon lo dibuja al doble y corrido)
            if key.hasPrefix("PathToVictory:") { ink = "<g transform='translate(6 4.300) scale(.47)'>\(ink)</g>" }
            return svg(ink, size: original()?.size ?? NSSize(width: 32, height: 32))
        }
        if key.hasPrefix("assets/icons/"), let body = name == "strike" ? picket : PlateInk.status[name] {
            let bad = name == "strike" || PlateInk.problems.contains(name), dark = bad ? "#3A1218" : "#0B1220"
            let ink = body.replacingOccurrences(of: "@c", with: bad ? "#FFD9D6" : "#C6D0E0").replacingOccurrences(of: "@d", with: dark)
            return svg("<path d='M8 .7 14.300 4.350V11.650L8 15.300 1.700 11.650V4.350Z' fill='\(dark)' stroke='\(bad ? "#FF6B63" : "#8C98AC")' stroke-width='1.050'/><g transform='translate(3.800 3.800) scale(.525)'>\(ink)</g>",
                       size: original()?.size ?? NSSize(width: 32, height: 32))
        }
        guard ["assets/tech_apps/", "assets/racial_traits/", "assets/leaders/bonuses/"].contains(where: key.hasPrefix) || badges.contains(key) || name.hasPrefix("icon_tech_"),
              let img = original() else { return nil }
        return hexBadge(img, dashed: name.contains("miniaturization"))
    }

    static func svg(_ body: String, size: NSSize) -> NSImage? {
        guard let vector = NSImage(data: Data("<svg xmlns='http://www.w3.org/2000/svg' width='96' height='96' viewBox='0 0 16 16'>\(body)</svg>".utf8)),
              let cg = vector.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSImage(cgImage: cg, size: size)
    }

    private static let swfKinds = [
        "EmpireManagement:87": "population", "EmpireManagement:104": "credits", "EmpireManagement:133": "research", "EmpireManagement:132": "production",
        "EmpireManagement:134": "food", "EmpireManagement:98": "marines", "EmpireManagement:101": "security", "EmpireManagement:91": "morale",
        "EmpireManagement:95": "pollution", "ShipBlueprintManagement:76": "production", "ShipBlueprintManagement:406": "command", "FleetControl:43": "production",
        "PathToVictory:145": "marines", "PathToVictory:147": "population", "PathToVictory:151": "credits", "Planet:154": "credits", "OverPlanetInfo:18": "population",
        "TopBar:423": "credits", "TopBar:418": "command", "TopBar:400": "research",
    ]
    private static let iconKinds = [
        "icon_food": "food", "icon_production": "production", "icon_industry": "production", "industry_icon": "production", "icon_research": "research", "icon_science": "research",
        "icon_researchpoints": "research", "icon_credits": "credits", "icon_gold": "credits", "credits_icon": "credits", "icon_population": "population", "icon_marine": "marines",
        "marines_icon": "marines", "icon_security": "security", "icon_morale": "morale", "icon_pollution": "pollution", "icon_commandpoint": "command", "icon_command_points": "command",
    ]
    /// Pancarta de «On strike»: el juego usa ahí la figura del colono.
    private static let picket = "<path fill='@c' d='M2 1.300H14V9H9V15.300H7V9H2Z'/><path stroke='@d' stroke-width='1.300' d='M4.300 4H11.700M4.300 6.400H9.500'/>"
    private static let badges: Set<String> = ["ResearchManagement:297"]

    /// Cuadrícula de 16, «@c» el color del recurso: una parte plena y otra a media tinta.
    static let resources: [String: (String, String)] = [
        "population": ("#A8E94B", "<g fill='@c' fill-opacity='.5'><circle cx='11.3' cy='5.2' r='2.3'/><path d='M10.9 8.6c2.700 0 4.400 1.700 4.400 5h-3.300c0-2.100-.5-3.700-1.600-4.900z'/></g><g fill='@c'><circle cx='6' cy='4.300' r='3'/><path d='M.7 14.600c0-3.900 2-6.100 5.300-6.100s5.300 2.200 5.300 6.100z'/></g>"),
        "credits": ("#E9D312", "<circle cx='8' cy='8' r='7' fill='@c' fill-opacity='.4'/><circle cx='8' cy='8' r='6.400' fill='none' stroke='@c' stroke-width='1.300'/><path fill='none' stroke='@c' stroke-width='1.800' stroke-linecap='round' d='M10.500 6.100A3.100 3.100 0 1 0 10.500 9.900M8.100 3.500V4.600M8.100 11.400V12.500'/>"),
        "research": ("#3FBEF5", "<path fill='@c' fill-opacity='.45' d='M6 2h4v4l4 6.700c.7 1.200-.1 2.400-1.400 2.400H3.400C2.100 15.100 1.300 13.900 2 12.700L6 6z'/><path fill='@c' d='M4.300 8.800H11.700L14 12.700c.7 1.200-.1 2.400-1.400 2.400H3.400C2.100 15.100 1.300 13.900 2 12.700ZM5 .8h6v1.700H5z'/>"),
        "food": ("#A8E94B", "<path fill='@c' d='M14.500 1.300C7.300 1.300 2.500 4.300 2.500 9.400c0 1.100.2 2 .6 2.800z'/><path fill='@c' fill-opacity='.5' d='M14.500 1.300 3.900 13.100c.7.600 1.600.9 2.700.9C12 14 14.900 9.300 14.500 1.300z'/><path stroke='@c' stroke-width='1.300' stroke-linecap='round' d='M1.500 15.200 4 12.300'/>"),
        "production": ("#FF8F6B", "<g fill='@c' transform='rotate(45 8 8)'><rect x='6.8' y='4' width='2.6' height='12.6' rx='1.2' fill-opacity='.5'/><path d='M2.600.2H10.600C13 .2 14.600 1.800 15.300 4.600L12 4.200 11 5.400H2.600Z'/></g>"),
        "marines": ("#C29BFF", "<path fill='@c' d='M8 .6 9.250 3.200 12.100 3.550 10 5.500 10.550 8.300 8 6.900 5.450 8.300 6 5.500 3.900 3.550 6.750 3.200Z'/><path fill='@c' fill-opacity='.75' d='M8 8.500 13 11V13L8 10.600 3 13V11Z'/><path fill='@c' fill-opacity='.45' d='M8 11.500 13 14V15.900L8 13.500 3 15.900V14Z'/>"),
        "security": ("#C29BFF", "<path fill='@c' d='M8 .8 2 3V7.700C2 11.300 4.700 13.800 8 15.300Z'/><path fill='@c' fill-opacity='.5' d='M8 .8 14 3V7.700C14 11.300 11.300 13.800 8 15.300Z'/>"),
        "morale": ("#CDD3B4", "<circle cx='8' cy='8' r='7' fill='@c' fill-opacity='.38'/><circle cx='8' cy='8' r='6.400' fill='none' stroke='@c' stroke-width='1.300'/><g fill='@c'><circle cx='5.700' cy='6.500' r='1.150'/><circle cx='10.300' cy='6.500' r='1.150'/></g><path fill='none' stroke='@c' stroke-width='1.500' stroke-linecap='round' d='M4.900 9.700C5.700 11.200 6.700 11.800 8 11.800S10.300 11.200 11.100 9.700'/>"),
        "pollution": ("#FF6B63", "<path fill='@c' fill-opacity='.5' d='M7.500 7.500A3.600 3.600 0 0 1 14.300 6 2.700 2.700 0 0 1 13.500 11H9z'/><path fill='@c' d='M3.800 13.800a3.200 3.200 0 0 1-.3-6.400A4.100 4.100 0 0 1 11.200 8.300 2.850 2.850 0 0 1 10.700 13.800Z'/>"),
        "command": ("#C29BFF", "<path fill='@c' d='M8 .8V12L3 15.200 2 13.600Z'/><path fill='@c' fill-opacity='.5' d='M8 .8V12L13 15.200 14 13.600Z'/>"),
    ]

    /// Convierte un ícono redondo, cuadrado o hexagonal del juego (color parejo y dibujo oscuro o blanco encima) en una insignia hexagonal:
    /// fondo oscuro, borde y dibujo del mismo color.
    private static func hexBadge(_ img: NSImage, dashed: Bool) -> NSImage? {
        let n = 96
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        // Color de relleno: el más repetido entre los píxeles claros
        var votes: [Int: (n: Int, r: Int, g: Int, b: Int)] = [:], clear = 0
        for i in stride(from: 0, to: px.count, by: 4) where px[i + 3] > 200 {
            let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
            guard max(r, g, b) > 95 else { continue }
            clear += 1
            let v = votes[(r / 24) * 256 + (g / 24) * 16 + b / 24] ?? (0, 0, 0, 0)
            votes[(r / 24) * 256 + (g / 24) * 16 + b / 24] = (v.n + 1, v.r + r, v.g + g, v.b + b)
        }
        guard clear > 300, let top = votes.values.max(by: { $0.n < $1.n }) else { return nil }
        let fill = SIMD3<Double>(Double(top.r), Double(top.g), Double(top.b)) / Double(top.n)
        var ink = fill
        if fill.x > 170, fill.x - fill.y > 30, fill.x - fill.y < 110, fill.y - fill.z > 40 { ink = SIMD3(255, 143, 107) }   // el naranjo del juego es producción
        while 0.3 * ink.x + 0.59 * ink.y + 0.11 * ink.z < 130 { ink += (SIMD3(repeating: 255) - ink) * 0.06 }   // rojos y azules puros se aclaran sobre el fondo oscuro

        var mask = [UInt8](repeating: 0, count: n * n * 4)
        let mid = Double(n) / 2
        for y in 0..<n { for x in 0..<n {
            let i = (y * n + x) * 4, d = hypot(Double(x) + 0.5 - mid, Double(y) + 0.5 - mid) / mid
            guard d < 0.72, px[i + 3] > 0 else { continue }
            let r = Double(px[i]), g = Double(px[i + 1]), b = Double(px[i + 2])
            let c = SIMD3(r, g, b) - fill   // el dibujo es lo que se aparta del relleno: oscuro, blanco o de otro color
            let a = max(0, min(1, (sqrt((c * c).sum()) - 25) / 90)) * Double(px[i + 3]) / 255 * min(1, (0.72 - d) / 0.03)
            for (k, c) in [ink.x, ink.y, ink.z, 255].enumerated() { mask[i + k] = UInt8(max(0, min(255, c * a))) }
        } }
        guard let glyph = CGContext(data: &mask, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage(),
              let out = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let color = CGColor(srgbRed: ink.x / 255, green: ink.y / 255, blue: ink.z / 255, alpha: 1), hex = CGMutablePath()
        for k in 0..<6 {
            let t = Double(k) * .pi / 3, p = CGPoint(x: mid + (mid - 4) * sin(t), y: mid + (mid - 4) * cos(t))
            if k == 0 { hex.move(to: p) } else { hex.addLine(to: p) }
        }
        hex.closeSubpath()
        out.addPath(hex); out.setFillColor(CGColor(srgbRed: 0.043, green: 0.07, blue: 0.125, alpha: 1)); out.fillPath()
        out.addPath(hex); out.setStrokeColor(color.copy(alpha: 0.85)!); out.setLineWidth(5.5); out.setLineJoin(.round)
        if dashed { out.setLineDash(phase: 0, lengths: [9, 6]) }
        out.strokePath()
        out.interpolationQuality = .high
        out.draw(glyph, in: CGRect(x: 0, y: 0, width: n, height: n))
        return out.makeImage().map { NSImage(cgImage: $0, size: img.size) }
    }
}

/// Vuelve a crear la vista cuando cambia «Interface style»: los colores y formas de MooStyle no avisan por sí solos.
private struct MooRestyle: ViewModifier {
    @ObservedObject private var prefs = GamePrefs.shared
    func body(content: Content) -> some View { content.id(prefs.interfaceStyle) }
}

extension View {
    func mooRestyles() -> some View { modifier(MooRestyle()) }

    /// Recorta el contenido a la forma curva; sin el estilo no recorta nada.
    @ViewBuilder func mooClip(_ shape: MooStyle.Box = MooStyle.tile) -> some View {
        if MooStyle.on { clipShape(shape) } else { self }
    }
}
