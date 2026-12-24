import AppKit
import SwiftUI

// MARK: - Color de un imperio como relleno, borde y tinta, y su emblema en el mapa

/// Casi todos los imperios van llenos de su color con el logo oscuro. Un mod puede pedir lo contrario para su raza (negro con borde y logo de su
/// color) con ese color en extracted/personajes/<raza>/borde.txt.
struct EmpireInk {
    let fill: Color, edge: Color, glyph: Color
    /// El color que identifica al imperio en el servidor (racetypes: colorR/G/B) es el del borde.
    static let gildedHex: String? = {
        let dir = MooPaths.extracted + "/personajes"
        return (try? FileManager.default.contentsOfDirectory(atPath: dir))?.lazy
            .compactMap { try? String(contentsOfFile: "\(dir)/\($0)/borde.txt", encoding: .utf8) }.first?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }()
    static let ink = Color(hex: "#05070B")

    init(_ hex: String?) {
        let c = Color(hex: hex ?? "#8899AA")
        if let hex, hex.uppercased() == Self.gildedHex {
            (fill, edge, glyph) = (Color(hex: "#0C0A07"), c, c)
        } else {
            (fill, edge, glyph) = (c, c, Self.ink)
        }
    }

    /// Negro con borde dorado: donde un color plano se vería igual que el fondo hace falta dibujar el borde.
    var outlined: Bool { fill != edge }
}

/// Texto con el color de una raza. El dorado va negro con contorno dorado si es grande; chico no se lee así y va dorado con
/// borde oscuro.
extension View {
    @ViewBuilder func raceText(_ color: Color) -> some View {
        if color == EmpireInk.gildedText {
            tracking(1.1).foregroundStyle(color).textRenderer(GoldOutline())
        } else {
            foregroundStyle(color)
        }
    }
}

/// Dibuja el texto (que viene dorado) corrido en ocho direcciones y encima el mismo texto en negro; en los chicos, al revés.
private struct GoldOutline: TextRenderer {
    var displayPadding: EdgeInsets { EdgeInsets(top: 3, leading: 3, bottom: 3, trailing: 3) }

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        var black = ctx
        black.addFilter(.colorMultiply(.black))
        for line in layout {
            let ascent = line.typographicBounds.ascent, small = ascent < 18, w = small ? 1 : EmpireInk.outlineWidth(ascent)
            for (dx, dy) in EmpireInk.around {
                var c = small ? black : ctx
                c.translateBy(x: dx * w, y: dy * w)
                c.draw(line)
            }
        }
        for line in layout { (line.typographicBounds.ascent < 18 ? ctx : black).draw(line) }
    }
}

extension EmpireInk {
    static let gildedText = gildedHex.map { Moo.race($0) }
    static let around: [(CGFloat, CGFloat)] = (0..<8).map { (CGFloat(cos(Double($0) * .pi / 4)), CGFloat(sin(Double($0) * .pi / 4))) }
    /// Fino: más grueso, las letras se cierran.
    static func outlineWidth(_ size: CGFloat) -> CGFloat { max(0.5, size * 0.036) }
}

@MainActor
enum MapEmblem {
    private static var logos: [String: NSImage?] = [:]

    static func logo(_ folder: String) -> NSImage? {
        if let hit = logos[folder] { return hit }
        // Independientes, Orion, monstruos y piratas solo traen logo.png
        let img = AssetCatalog.shared.image(relativePath: "assets/races/\(folder)/logo_big.png") ?? AssetCatalog.shared.image(relativePath: "assets/races/\(folder)/logo.png")
        logos[folder] = img
        return img
    }

    /// Hexágono del color del imperio con su logo, como en las tarjetas; `side` es el ancho.
    static func draw(_ ctx: GraphicsContext, folder: String, name: String, hex: String, at p: CGPoint, side: CGFloat, own: Bool = false) {
        let ink = EmpireInk(hex)
        let hexagon = PostTurnHexagon().path(in: CGRect(x: p.x - side / 2, y: p.y - side * 0.435, width: side, height: side * 0.87))
        ctx.stroke(hexagon, with: .color(own ? .white : Moo.space), lineWidth: side * (own ? 0.2 : 0.16))
        ctx.fill(hexagon, with: .color(ink.fill))
        if ink.outlined { ctx.stroke(hexagon, with: .color(ink.edge), lineWidth: side * 0.07) }
        let s = side * 0.66
        if let img = logo(folder) {
            var logo = ctx.resolve(Image(nsImage: img).renderingMode(.template))
            logo.shading = .color(ink.glyph)
            let k = s / max(img.size.width, img.size.height, 1), w = img.size.width * k, h = img.size.height * k
            ctx.draw(logo, in: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h))
        } else {
            ctx.draw(Text(verbatim: String(name.prefix(1)).uppercased()).font(Moo.titleExact(side * 0.5)).foregroundColor(ink.glyph), at: p)
        }
    }
}
