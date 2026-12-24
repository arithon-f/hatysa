import AppKit
import SwiftUI

// MARK: - Eventos de Colonia (fiel a 55_colony_blockaded.png y 56_colony_blockade_tooltip.png)

/// Cuadrado octogonal biselado (37×37) que usa el juego para los íconos de eventos junto a POLLUTION.
struct ColonyChamferedSquare: Shape {
    var bevel: CGFloat = 6.5

    func path(in rect: CGRect) -> Path {
        let b = min(bevel, min(rect.width, rect.height) * 0.45)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + b, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - b, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + b))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - b))
        p.addLine(to: CGPoint(x: rect.maxX - b, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + b, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - b))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + b))
        p.closeSubpath()
        return p
    }
}

/// Ícono de un evento de colonia con color de fondo, barra de progreso y valor opcional.
struct ColonyEventBadge: View {
    let event: ColonyEventDto
    @State private var isHovered = false

    var body: some View {
        let accent = Color(hex: event.colorHex)
        let progress = max(0, min(1, CGFloat(event.progress ?? 1)))
        let valueText = (event.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasValue = !valueText.isEmpty
        let shape = ColonyChamferedSquare(bevel: 6.5)

        HStack(spacing: 8) {
        ZStack {
            // Fondo atenuado visible cuando progress < 1
            shape.fill(accent.opacity(isHovered ? 0.50 : 0.36))

            // Relleno de progreso desde la base (1.0 = cuadrado completo, como en Blockaded)
            if progress > 0 {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Rectangle()
                        .fill(accent.opacity(isHovered ? 1.0 : 0.92))
                        .frame(height: 37 * progress)
                }
                .clipShape(shape)
            }

            if progress < 1 {
                shape.stroke(accent.opacity(isHovered ? 0.95 : 0.78), lineWidth: 1)
            }

            // Ícono del evento en silueta oscura (igual al juego sobre el octágono de color)
            if let img = AssetCatalog.shared.image(relativePath: event.icon, styled: false) {
                Image(nsImage: img)
                    .resizable()
                    .renderingMode(.template)
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(Color(hex: "#090606"))
                    .frame(width: hasValue ? 18 : 23, height: hasValue ? 18 : 23)
                    .offset(y: hasValue ? -5 : 0)
            } else {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: hasValue ? 14 : 17))
                    .foregroundStyle(Color(hex: "#090606"))
                    .offset(y: hasValue ? -5 : 0)
            }

            if hasValue {
                VStack {
                    Spacer(minLength: 0)
                    Text(verbatim: valueText)
                        .font(Moo.title(11))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 2)
                        .frame(maxWidth: .infinity)
                        .background(Color.black.opacity(0.58))
                }
                .clipShape(shape)
            }
        }
        .frame(width: 37, height: 37)
            // Solo el bloqueo lleva su nombre: con varios sucesos, los textos no caben junto al panel del planeta
            if event.label == "Blockaded" { Text(event.label).font(Moo.body(13, weight: .bold)).foregroundStyle(accent.mix(with: .white, by: 0.35)).lineLimit(1).fixedSize() }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .mooTip {
            MooTipData(lines: event.tooltipRuns.map { $0.isEmpty ? [] : [BarraLineaDto(indent: 0, left: $0, center: [], right: [], separator: false)] } ?? [],
                       text: event.tooltipRuns?.isEmpty == false ? nil : (event.tooltip?.isEmpty == false ? event.tooltip : event.label))
        }
    }
}

/// Convierte `[MpRunDto]` en `Text` de SwiftUI concatenando texto coloreado e íconos en línea a 13 pt.
/// Un tramo que es solo un número se escribe con el formato de la app.
struct ColonyRichRunsText: View {
    let runs: [MpRunDto]
    let fallback: String
    /// Peso único; sin él, los tramos con color van en medium.
    var weight: Font.Weight?
    var fontSize: CGFloat = 13
    var iconSize: CGFloat = 13

    var body: some View {
        builtText
    }

    private var builtText: Text {
        guard !runs.isEmpty else {
            return Text(verbatim: fallback)
                .font(Moo.body(fontSize))
                .foregroundStyle(Moo.text)
        }
        var combined = Text(verbatim: "")
        var prevWasIcon = false
        for run in runs {
            if let iconPath = run.icon, !iconPath.isEmpty,
               let img = ColonyInlineIconCache.shared.icon(relativePath: iconPath, size: iconSize) {
                let piece = Text(Image(nsImage: img)).baselineOffset(-2)
                combined = Text("\(combined)\(piece)")
                prevWasIcon = true
            } else if !run.text.isEmpty {
                // Espacio no separable tras un ícono para que no quede huérfano al final de línea
                let text = (prevWasIcon && run.text == " ") ? "\u{00A0}" : Self.format(run.text)
                let color = run.color.map(Moo.run) ?? Moo.text
                let weight = weight ?? (run.color != nil ? .medium : .regular)
                let piece = Text(verbatim: text)
                    .font(Moo.body(fontSize, weight: weight))
                    .foregroundStyle(color)
                combined = Text("\(combined)\(piece)")
                prevWasIcon = false
            }
        }
        return combined
    }

    /// «+11569.61» → «+11,570»; en cualquier otro texto solo se cambia el guion de los números negativos.
    private static func format(_ text: String) -> String {
        guard text.range(of: "^[+-]?\\d+(\\.\\d+)?%?$", options: .regularExpression) != nil,
              let v = Double(text.replacingOccurrences(of: "%", with: "")) else { return Moo.minus(text) }
        return (text.hasPrefix("+") ? "+" : "") + Moo.num(v, decimals: 1) + (text.hasSuffix("%") ? "%" : "")
    }
}

/// Caché de copias escaladas en puntos de íconos en línea para `Text(Image(nsImage:))` sin mutar `AssetCatalog`.
final class ColonyInlineIconCache: @unchecked Sendable {
    static let shared = ColonyInlineIconCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 128
    }

    func icon(relativePath: String, size: CGFloat) -> NSImage? {
        let key = "\(relativePath)@\(Int(size.rounded()))\(MooStyle.on)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let raw = AssetCatalog.shared.image(relativePath: relativePath) else { return nil }
        let target = NSSize(width: size, height: size)
        let scaled = NSImage(size: target, flipped: false) { rect in
            NSGraphicsContext.current?.imageInterpolation = .high
            raw.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            return true
        }
        cache.setObject(scaled, forKey: key)
        return scaled
    }
}
