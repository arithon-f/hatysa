import AppKit
import SwiftUI

// MARK: - Placa de colonia (Options ▸ Display ▸ Planet labels ▸ Plates; apagada por defecto)
// Población, nombre y producción en una sola placa: sus extremos curvos son el avance del crecimiento y de la construcción.

/// Medidas de la placa sin escalar, desde la punta de la muesca. Las usan el dibujo, el reparto de lugares y el mouse.
struct PlateLayout {
    static let top: CGFloat = 28.5, height: CGFloat = 23
    static let markPitch: CGFloat = 18.5, marksTop: CGFloat = 51.5
    let left, right, name: CGFloat      // hasta cada borde y media franja del nombre
    let pop, eta, turns: String
    let popWidth: CGFloat

    @MainActor init(_ c: MpColonyWidgetDto) {
        name = ColonyWidgetFit.nameWidth(c) / 2 + 9
        pop = "\(c.population)"
        eta = c.popEta == 0 ? "" : "\(abs(c.popEta))"
        turns = c.prodEta > 0 && c.prodEta < 999 ? "\(c.prodEta)" : "–"
        popWidth = PlateInk.width(pop, 13)
        left = name + (!c.isOwn ? 0 : eta.isEmpty ? popWidth + 13 : popWidth + 17 + PlateInk.width(eta, 10))
        right = name + (!c.isOwn || !c.isBuilding ? 0 : c.isRepeating ? 25 : PlateInk.width(turns, 12) + 32)
    }
}

extension MpColonyWidgetDto {
    /// Trade Goods y otros proyectos sin término: no avanzan hacia nada.
    var isRepeating: Bool { prodKind == "project" && prodTooltipLines?.contains("Continuous project") == true }
}

@MainActor enum PlateInk {
    static let production = Color(hex: "#FF8F6B")
    private static let fill = Color(hex: "#0B1220").opacity(0.92), track = Color(hex: "#26344C")

    private static var widths: [String: CGFloat] = [:]
    static func width(_ s: String, _ size: CGFloat) -> CGFloat {
        let key = "\(s)|\(size)"
        if let w = widths[key] { return w }
        let w = (s as NSString).size(withAttributes: [.font: NSFont(name: FontBook.titleName, size: size) ?? .boldSystemFont(ofSize: size)]).width
        widths[key] = w
        return w
    }

    /// `tip`: punta de la muesca, en pantalla.
    static func draw(_ canvas: GraphicsContext, _ c: MpColonyWidgetDto, threat: MapThreats.Threat?, at tip: CGPoint, scale: CGFloat, notch: Bool) {
        var ctx = canvas
        ctx.translateBy(x: tip.x, y: tip.y)
        ctx.scaleBy(x: scale, y: scale)
        let m = PlateLayout(c), race = Moo.race(c.ownerColorHex), y0 = -PlateLayout.top, h = PlateLayout.height, y1 = y0 + h, r = h / 2, mid = y0 + r

        var plate = Path()
        plate.move(to: CGPoint(x: -m.left + r, y: y0))
        plate.addArc(center: CGPoint(x: m.right - r, y: mid), radius: r, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        if notch { for p in [(5.0, y1), (0, -0.5), (-5, y1)] { plate.addLine(to: CGPoint(x: p.0, y: p.1)) } }
        plate.addArc(center: CGPoint(x: -m.left + r, y: mid), radius: r, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
        plate.closeSubpath()
        ctx.fill(plate, with: .color(fill))
        ctx.stroke(plate, with: .color(race.opacity(0.55)), lineWidth: 1)

        let tracking = ColonyWidgetFit.tracking(c)
        ctx.draw(Text(c.name.uppercased()).font(Moo.titleExact(13)).tracking(tracking).foregroundStyle(race), at: CGPoint(x: tracking / 2, y: mid))
        if c.isOwn {
            let growth = c.popEta < 0 ? Moo.danger : Moo.food
            if !m.eta.isEmpty {
                end(ctx, x: -m.left, y0, r, now: c.popProgress, next: c.popProgressNext, growth)
                text(ctx, m.eta, 10, Moo.textSoft, CGPoint(x: -m.left + 14 + m.popWidth, y: mid + 0.6), .leading)
            }
            text(ctx, m.pop, 13, growth, CGPoint(x: -m.left + 10, y: mid), .leading)
            if c.isBuilding {
                if c.isRepeating {
                    icon(ctx, "trade", Moo.textDim, at: CGPoint(x: m.right - 14.5, y: mid), side: 13)
                } else {
                    end(ctx, x: m.right, y0, r, now: c.prodProgress, next: c.prodProgressNext, production)
                    icon(ctx, projects[c.prodKind] == nil ? "project" : c.prodKind, production, at: CGPoint(x: m.right - 15.5, y: mid), side: 13)
                    text(ctx, m.turns, 12, production, CGPoint(x: m.right - 26, y: mid), .trailing)
                }
            }
        }
        marks(ctx, c, threat, race)
    }

    private static func text(_ ctx: GraphicsContext, _ s: String, _ size: CGFloat, _ color: Color, _ at: CGPoint, _ anchor: UnitPoint) {
        ctx.draw(Text(verbatim: s).font(Moo.titleExact(size)).foregroundStyle(color), at: at, anchor: anchor)
    }

    /// Un extremo de la placa como medidor: se llena desde abajo, rodea la curva y termina arriba.
    private static func end(_ ctx: GraphicsContext, x: CGFloat, _ y0: CGFloat, _ r: CGFloat, now: Float, next: Float, _ color: Color) {
        let side: CGFloat = x < 0 ? 1 : -1, inner = x + side * (r + 13), c = CGPoint(x: x + side * r, y: y0 + r)
        var p = Path()
        p.move(to: CGPoint(x: inner, y: y0 + 2 * r))
        p.addArc(center: c, radius: r, startAngle: .degrees(90), endAngle: .degrees(x < 0 ? 270 : -90), clockwise: x > 0)
        p.addLine(to: CGPoint(x: inner, y: y0))
        let a = CGFloat(min(1, max(0, now))), b = CGFloat(min(1, max(now, next)))
        ctx.stroke(p, with: .color(track), lineWidth: 3)
        if b > 0.005 { ctx.stroke(p.trimmedPath(from: 0, to: b), with: .color(color.opacity(0.45)), lineWidth: 3) }
        if a > 0.005 { ctx.stroke(p.trimmedPath(from: 0, to: a), with: .color(color), lineWidth: 3) }
    }

    /// Fila sobre la placa: una insignia por estado y el aviso de flotas enemigas.
    private static func marks(_ ctx: GraphicsContext, _ c: MpColonyWidgetDto, _ threat: MapThreats.Threat?, _ race: Color) {
        let list = PlanetColonyWidget.icons(c), y: CGFloat = -PlateLayout.top - 13, pitch = PlateLayout.markPitch
        let warning = threat.map { Moo.plural($0.fleets, "fleet") + ($0.turns <= 0 ? " here" : ", " + Moo.plural($0.turns, "turn")) } ?? ""
        let pill = warning.isEmpty ? 0 : width(warning, 11) + 25
        var x = -(CGFloat(list.count) * pitch + (pill > 0 ? pill + 2 : 0)) / 2
        for path in list {
            let key = ((path as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased(), at = CGPoint(x: x + pitch / 2, y: y)
            if status[key] != nil {
                badge(ctx, key, race, at)
            } else if let img = ColonyStatusIcons.image(path) {
                ctx.draw(Image(nsImage: img), in: CGRect(x: at.x - 8, y: at.y - 8, width: 16, height: 16))
            }
            x += pitch
        }
        guard pill > 0 else { return }
        let here = threat!.turns <= 0, box = CGRect(x: x + 2, y: y - 8, width: pill, height: 16)
        ctx.fill(Path(roundedRect: box, cornerRadius: 8), with: .color(Moo.dangerWell))
        ctx.stroke(Path(roundedRect: box, cornerRadius: 8), with: .color(Moo.danger.opacity(here ? 1 : 0.8)), lineWidth: 1)
        ctx.draw(Text(Image(systemName: "exclamationmark.triangle.fill")).font(.system(size: 8, weight: .bold)).foregroundStyle(Moo.text), at: CGPoint(x: box.minX + 10.5, y: y))
        text(ctx, warning, 11, Moo.text, CGPoint(x: box.minX + 18, y: y), .leading)
    }

    private static func badge(_ ctx: GraphicsContext, _ key: String, _ race: Color, _ at: CGPoint) {
        let bad = problems.contains(key), ink = bad ? Moo.danger : key == "capitol" ? race : Color(hex: "#C6D0E0")
        var hex = Path()
        for k in 0..<6 {
            let a = CGFloat(k) * .pi / 3, p = CGPoint(x: at.x + 8.75 * sin(a), y: at.y - 8.75 * cos(a))
            if k == 0 { hex.move(to: p) } else { hex.addLine(to: p) }
        }
        hex.closeSubpath()
        ctx.fill(hex, with: .color(Color(hex: bad ? "#3A1218" : "#0B1220")))
        ctx.stroke(hex, with: .color(ink.opacity(bad ? 1 : 0.7)), lineWidth: 1.1)
        icon(ctx, key, bad ? Color(hex: "#FFD9D6") : ink, dark: bad ? "#3A1218" : "#0B1220", at: at, side: 9.4)
    }

    // MARK: Íconos (cuadrícula de 16; «@c» color, «@d» fondo)

    private static var images: [String: Image] = [:]
    private static func icon(_ ctx: GraphicsContext, _ key: String, _ color: Color, dark: String = "#0B1220", at: CGPoint, side: CGFloat) {
        let ink = NSColor(color).usingColorSpace(.sRGB) ?? .white
        let hex = String(format: "#%02X%02X%02X", Int(ink.redComponent * 255 + 0.5), Int(ink.greenComponent * 255 + 0.5), Int(ink.blueComponent * 255 + 0.5))
        let id = key + hex + dark
        if images[id] == nil {
            let body = (projects[key] ?? status[key] ?? "").replacingOccurrences(of: "@c", with: hex).replacingOccurrences(of: "@d", with: dark)
            // Rasterizado grande una sola vez: el mapa lo achica en cada cuadro
            guard let svg = NSImage(data: Data("<svg xmlns='http://www.w3.org/2000/svg' width='64' height='64' viewBox='0 0 16 16'>\(body)</svg>".utf8)),
                  let cg = svg.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            images[id] = Image(decorative: cg, scale: 1).interpolation(.high)
        }
        ctx.draw(images[id]!, in: CGRect(x: at.x - side / 2, y: at.y - side / 2, width: side, height: side))
    }

    nonisolated static let problems: Set<String> = ["assimilation", "starvation", "revolt", "blockade", "gravitybad", "plague_small", "pollution", "supernova_small"]
    private static let projects = [
        "ship": "<path fill='@c' fill-opacity='0.5' d='M6.3 7.5 .8 12.2V14.2L6.3 12.6ZM9.7 7.5 15.2 12.2V14.2L9.7 12.6Z'/><path fill='@c' d='M8 .8 10 5.8V12.6L9.3 15.2H6.7L6 12.6V5.8Z'/>",
        "structure": "<path fill='@c' d='M5.2 5 1.3 3V12.8L5.2 15.2ZM11.7 10 9.1 8.6V13.7L11.7 15.2Z'/><path fill='@c' fill-opacity='0.5' d='M5.2 5 9.1 3V13L5.2 15.2ZM11.7 10 14.7 8.5V13.5L11.7 15.2Z'/><path fill='@c' fill-opacity='0.78' d='M5.2.9 9.1 3 5.2 5 1.3 3ZM11.7 7 14.7 8.5 11.7 10 9.1 8.6Z'/>",
        "project": "<circle cx='8' cy='8' r='5' fill='@c' fill-opacity='0.42'/><path fill='@c' d='M8 3A5 5 0 0 0 5.2 12.1C4.8 8.8 6.7 5.2 11 4A5 5 0 0 0 8 3Z'/><g transform='rotate(-22 8 8)'><path fill='none' stroke='@c' stroke-width='1.3' stroke-linecap='round' stroke-linejoin='round' d='M3.4 6.9C1.5 7.7.4 8.6.6 9.3c.5 1.5 4.6 1.7 8.8.7s7-3 6.5-4.3c-.2-.6-1.4-.8-3.1-.7'/></g>",
        "trade": "<path fill='@c' fill-opacity='0.5' d='M1.8 4.5v2.3c0 1.4 2.8 2.6 6.2 2.6s6.2-1.2 6.2-2.6V4.5zM1.8 10v2.3c0 1.4 2.8 2.6 6.2 2.6s6.2-1.2 6.2-2.6V10c-1 1.5-3.5 2.1-6.2 2.1S2.8 11.5 1.8 10z'/><ellipse cx='8' cy='4.2' rx='6.2' ry='2.8' fill='@c'/>",
    ]
    nonisolated static let status = [
        "assimilation": "<path fill='@c' d='M8 1.2c3.800 0 6 2.300 6 5.500 0 3.700-3.300 8.100-6 8.100S2 10.400 2 6.700C2 3.500 4.200 1.200 8 1.200Z'/><path fill='@d' d='M3.700 6.600C5.600 6.700 7 7.900 7.200 9.800 5.200 9.900 3.900 8.600 3.700 6.600ZM12.300 6.600C10.400 6.700 9 7.900 8.800 9.800 10.800 9.900 12.100 8.600 12.300 6.600Z'/>",
        "capitol": "<path fill='@c' d='M1.5 13.5V4.5L5.2 7.7 8 2.2 10.8 7.7 14.5 4.5V13.5Z'/>",
        "icon_starbase": "<path fill='@c' d='M8 1 14 3.2V7.8C14 11.3 11.3 13.7 8 15.2 4.7 13.7 2 11.3 2 7.8V3.2Z'/><path fill='@d' d='M8 3.8L9.06 6.54L11.99 6.7L9.71 8.56L10.47 11.4L8 9.8L5.53 11.4L6.29 8.56L4.01 6.7L6.94 6.54Z'/>",
        "icon_system_unique": "<path fill='@c' d='M4.3 1.8H11.7L15 6 8 15 1 6Z'/><path fill='none' stroke='@d' stroke-width='1' stroke-linecap='round' stroke-linejoin='round' d='M1.5 6.3H14.5M5.6 6.3 8 14 10.4 6.3'/>",
        "jumpgate": "<circle cx='8' cy='8' r='5.9' fill='none' stroke='@c' stroke-width='2'/><path fill='@c' d='M8 4.8 11.2 8 8 11.2 4.8 8Z'/>",
        "icon_rally": "<path fill='@c' d='M3 .9H4.7V15.2H3ZM5.5 1.7H14.2L11.7 5 14.2 8.3H5.5Z'/>",
        "populationgrowth": "<circle cx='5.8' cy='4.5' r='2.9' fill='@c'/><path fill='@c' d='M.7 14.5c0-3.9 2-6 5.1-6s5.1 2.1 5.1 6zM11.7 2.5h1.8v2h2v1.8h-2v2h-1.8v-2h-2V4.5h2z'/>",
        "comet_small": "<circle cx='4.9' cy='11.1' r='3.7' fill='@c'/><path fill='@c' d='M5.8 6 15 1 10 10.2Z'/>",
        "time_anomaly_small": "<path fill='@c' d='M3 1H13V3.3L9.6 8 13 12.7V15H3V12.7L6.4 8 3 3.3Z'/>",
        "starvation": "<path fill='@c' d='M14 1.8C7.3 1.8 2.9 4.5 2.9 9.3c0 1.2.3 2.1.8 2.9L2 15l1.4.7 1.9-2.8C10.7 14 14.3 9.5 14 1.8Z'/>",
        "revolt": "<path fill='@c' d='M2.6 3h2.3v4.3H2.6zM5.5 1.5h2.3v5.8H5.5zM8.4 1.5h2.3v5.8H8.4zM11.3 3h2.3v4.3h-2.3zM2.6 8h11v2.3L11.7 12.5V15.2H4.9V12.5L2.6 10.2Z'/>",
        "blockade": "<circle cx='8' cy='8' r='6.8' fill='@c'/><path fill='@d' d='M3.8 6.7h8.4v2.6H3.8z'/>",
        "gravitybad": "<path fill='@c' d='M6.6 1h2.8v5.8h3.2L8 11.8 3.4 6.8H6.6ZM2.2 13H13.8V15H2.2Z'/>",
        "plague_small": "<circle cx='8' cy='8' r='4.3' fill='@c'/><path fill='none' stroke='@c' stroke-width='1.5' stroke-linecap='round' stroke-linejoin='round' d='M8 4L8 1.1M10.83 5.17L12.88 3.12M12 8L14.9 8M10.83 10.83L12.88 12.88M8 12L8 14.9M5.17 10.83L3.12 12.88M4 8L1.1 8M5.17 5.17L3.12 3.12'/><circle cx='6.7' cy='7' r='1' fill='@d'/><circle cx='9.5' cy='9' r='1' fill='@d'/>",
        "pollution": "<path fill='@c' d='M4.5 13a3.5 3.5 0 0 1-.4-7A4.5 4.5 0 0 1 12.5 6.7 3.2 3.2 0 0 1 11.9 13Z'/>",
        "supernova_small": "<path fill='@c' d='M8 0.5L9.26 4.95L13.3 2.7L11.05 6.74L15.5 8L11.05 9.26L13.3 13.3L9.26 11.05L8 15.5L6.74 11.05L2.7 13.3L4.95 9.26L0.5 8L4.95 6.74L2.7 2.7L6.74 4.95Z'/>",
    ]
}
