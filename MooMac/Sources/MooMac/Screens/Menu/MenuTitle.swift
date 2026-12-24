import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// El nombre de la app: letras de hielo y, debajo de la Y, una hoja de luz que baja hasta Hatysa, la estrella de la punta de la espada
/// de Orión (la misma figura del ícono, tools/generar_icono.py).
struct HatysaWordmark: View {
    static let size = CGSize(width: 446, height: 153)
    /// Centro de la estrella, dentro de `size`.
    static let star = CGPoint(x: 223, y: 126)

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                let s = Self.star
                // Dos hilos que se apagan hacia los lados
                for side in [-1.0, 1.0] {
                    let end = CGPoint(x: s.x + side * 205, y: s.y)
                    var line = Path()
                    line.move(to: CGPoint(x: s.x + side * 18, y: s.y))
                    line.addLine(to: end)
                    ctx.stroke(line, with: .linearGradient(Gradient(colors: [Color(hex: "#BFE0FF").opacity(0.75), .clear]), startPoint: s, endPoint: end), lineWidth: 1)
                }
                Self.drawStar(ctx, at: s, radius: 17)
            }
            Text("HATYSA").font(Moo.titleExact(86)).tracking(14).fixedSize()
                .foregroundStyle(LinearGradient(colors: [.white, Color(hex: "#DCE9F6"), Color(hex: "#8FB0CF")], startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.55), radius: 5, y: 2)
                .position(x: Self.size.width / 2 + 7, y: 52)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .accessibilityLabel("Hatysa")
    }

    /// Estrella de cuatro puntas con su resplandor.
    static func drawStar(_ ctx: GraphicsContext, at p: CGPoint, radius r: CGFloat) {
        ctx.fill(Path(ellipseIn: CGRect(x: p.x - r * 1.5, y: p.y - r * 1.5, width: r * 3, height: r * 3)),
                 with: .radialGradient(Gradient(colors: [Color(hex: "#9ACBFF").opacity(0.75), .clear]), center: p, startRadius: 0, endRadius: r * 1.5))
        var star = Path()
        for i in 0..<8 {
            let a = Double(i) * .pi / 4 - .pi / 2, d = i % 2 == 0 ? r : r * 0.15
            let q = CGPoint(x: p.x + cos(a) * d, y: p.y + sin(a) * d)
            if i == 0 { star.move(to: q) } else { star.addLine(to: q) }
        }
        star.closeSubpath()
        ctx.fill(star, with: .color(.white))
    }

    /// Dibujado una vez, para animarlo como una sola imagen.
    @MainActor static let image: NSImage = {
        let r = ImageRenderer(content: HatysaWordmark())
        r.scale = 3
        return r.nsImage ?? NSImage(size: size)
    }()
}

/// Título del menú principal. Al abrir la app aparece mientras se aleja desde 1,5 veces su tamaño, y ese rato es el que tarda el motor
/// en arrancar. Después sigue la música del menú: crece y se enciende con ella, y la estrella titila.
struct MenuTitle: View {
    static let size = HatysaWordmark.size
    /// Cuándo se vio por primera vez: la entrada es una sola por arranque de la app.
    private static let start = Date.timeIntervalSinceReferenceDate + 0.5
    private static let entrance = 4.5
    /// Solo para capturas: MOO_TITLE=<segundos desde el arranque>,<música 0…1>.
    private static let frozen: [Double]? = ProcessInfo.processInfo.environment["MOO_TITLE"].map { $0.split(separator: ",").compactMap { Double($0) } }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: MooAnim.disabled())) { tl in
            let now = tl.date.timeIntervalSinceReferenceDate
            let t = Self.frozen?.first ?? (MooAnim.disabled() ? 100 : now - Self.start)
            let music = Self.frozen.map { ($0.last ?? 0, $0.last ?? 0) } ?? MenuPulse.shared.follow(now)
            let k = min(1, max(0, t / Self.entrance)), away = (pow(2, -6 * k) - pow(2, -6)) / (1 - pow(2, -6))
            title(t: MooAnim.disabled() && Self.frozen == nil ? 0 : t, swell: music.0, beat: music.1)
                .scaleEffect(1 + 0.5 * away, anchor: .topLeading)
                .offset(x: -200 * away, y: -200 * away)
                .opacity(k)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .allowsHitTesting(false)
    }

    private func title(t: Double, swell: Double, beat: Double) -> some View {
        ZStack {
            if let halo = Self.halo {
                Image(nsImage: halo).resizable().frame(width: Self.size.width + 2 * Self.margin, height: Self.size.height + 2 * Self.margin)
                    .opacity(0.10 + 0.30 * swell + 0.30 * beat)
                    .blendMode(.plusLighter)
            }
            // Con medida propia: el resplandor es más grande que el marco y los estiraría
            Image(nsImage: HatysaWordmark.image).resizable().interpolation(.high).frame(width: Self.size.width, height: Self.size.height)
            Canvas { ctx, _ in
                let twinkle = 0.5 + 0.5 * sin(t * 1.7) * sin(t * 0.63)
                var c = ctx
                c.opacity = min(1, 0.15 + 0.35 * twinkle + 0.3 * swell + 0.4 * beat)
                HatysaWordmark.drawStar(c, at: HatysaWordmark.star, radius: 17 + 4 * twinkle + 5 * beat)
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .blendMode(.plusLighter)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .scaleEffect(1 + 0.004 * sin(t * 0.9) + 0.014 * swell + 0.020 * beat)
    }

    private static let margin: CGFloat = 40
    /// El nombre desenfocado, para el resplandor: se calcula una vez.
    @MainActor private static let halo: NSImage? = {
        guard let cg = HatysaWordmark.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = CIImage(cgImage: cg)
        blur.radius = 26
        let m = margin * CGFloat(cg.width) / size.width
        let area = CGRect(x: 0, y: 0, width: cg.width, height: cg.height).insetBy(dx: -m, dy: -m)
        guard let out = blur.outputImage, let img = CIContext().createCGImage(out, from: area) else { return nil }
        return NSImage(cgImage: img, size: area.size)
    }()
}

/// Sigue el volumen de la música del menú: `swell` es el tramo (sube y baja en segundos) y `beat`, cada golpe por encima de él.
@MainActor
private final class MenuPulse {
    static let shared = MenuPulse()
    private var last = 0.0, slow = -60.0, swell = 0.0, beat = 0.0

    func follow(_ now: Double) -> (Double, Double) {
        let dt = min(0.1, max(0, now - last))
        last = now
        let db = AudioManager.shared.menuMusicLevel ?? -60
        func ease(_ v: inout Double, to target: Double, _ seconds: Double) { v += (target - v) * (1 - exp(-dt / seconds)) }
        ease(&slow, to: db, 1.2)
        ease(&swell, to: min(1, max(0, (slow + 42) / 24)), 0.6)
        let hit = db > -50 ? min(1, max(0, (db - slow) / 5)) : 0
        ease(&beat, to: hit, hit > beat ? 0.06 : 0.35)
        return (swell, beat)
    }
}
