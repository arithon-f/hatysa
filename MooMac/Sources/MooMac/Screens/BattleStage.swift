import SwiftUI

/// Dibuja las naves, los disparos y las explosiones en un tiempo dado de la batalla. No guarda nada: todo sale de `t`.
@MainActor
struct BattleStage {
    struct Tile {
        let id: CombatTileKey
        let art: BattleArt.Ship
        let center: CGPoint
        let width: CGFloat
        let right: Bool
        /// Estaciones, bases y baterías: no llegan volando ni avanzan.
        let fixed: Bool
        let order: Int
        var height: CGFloat { width * 0.72 }
        var phase: Double { Double(order) * 1.7 }
    }

    let tiles: [CombatTileKey: Tile]
    let sorted: [Tile]
    let anim: CombatAnimation
    let t: TimeInterval

    init(tiles list: [Tile], anim: CombatAnimation, t: TimeInterval) {
        tiles = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        sorted = list
        self.anim = anim
        self.t = t
    }

    // MARK: Movimiento

    private func arrival(_ s: Tile) -> CGFloat {
        let p = min(1, max(0, (t - 0.05 - Double(s.order % 7) * 0.05) / 0.85))
        return CGFloat(1 - pow(1 - p, 4))
    }

    func position(_ s: Tile) -> CGPoint {
        guard !s.fixed else { return s.center }
        let side: CGFloat = s.right ? 1 : -1
        let advance = 34 * CGFloat(min(1, max(0, (t - BattlePlan.intro) / 6)))
        return CGPoint(x: s.center.x + side * ((1 - arrival(s)) * 760 - advance) + CGFloat(cos(t * 0.7 + s.phase)) * 3,
                       y: s.center.y + CGFloat(sin(t * 0.95 + s.phase)) * 4)
    }

    // MARK: Cuadro

    func draw(_ ctx: inout GraphicsContext) {
        for s in sorted where anim.ships[s.id]?.destroyed == true { wreck(s, &ctx) }
        for s in sorted { ship(s, &ctx) }
        var light = ctx
        light.blendMode = .plusLighter
        for s in anim.plan.shots where s.fireAt <= t && t < s.hitAt + 0.7 { shot(s, &light) }
        for s in sorted { if let st = anim.ships[s.id], st.destroyed { explosion(s, at: st.hitAt, &ctx, &light) } }
    }

    private func ship(_ s: Tile, _ ctx: inout GraphicsContext) {
        guard let st = anim.ships[s.id] else { return }
        let d = t - st.hitAt
        let alpha = st.destroyed ? 1 - min(1, max(0, (d - 0.08) / 0.3)) : s.fixed ? min(1, t / 0.6) : 1
        guard alpha > 0 else { return }
        let p = position(s), flash = anim.flash(st, now: t)
        let shake = flash > 0 ? CGFloat(sin(d * 90)) * 2.5 * flash : 0
        // Estela de la llegada
        let speed = 1 - arrival(s)
        if speed > 0.02, !s.fixed {
            let back = CGPoint(x: p.x + (s.right ? 1 : -1) * (s.width * 0.3 + speed * 420), y: p.y)
            var trail = Path(); trail.move(to: p); trail.addLine(to: back)
            ctx.stroke(trail, with: .linearGradient(Gradient(colors: [Moo.accent.opacity(0.55), .clear]), startPoint: p, endPoint: back),
                       style: StrokeStyle(lineWidth: max(2, s.width * 0.05), lineCap: .round))
        }
        paint(s, image: s.art.image, at: CGPoint(x: p.x + shake, y: p.y), angle: s.fixed ? 0 : sin(t * 0.8 + s.phase) * 1.3, opacity: alpha, &ctx)
        if flash > 0 {
            var glow = ctx
            glow.blendMode = .plusLighter
            paint(s, image: s.art.image, at: CGPoint(x: p.x + shake, y: p.y), angle: 0, opacity: Double(flash) * 0.6 * alpha, &glow)
        }
    }

    /// Lo que queda de una nave destruida: el casco apagado, a la deriva.
    private func wreck(_ s: Tile, _ ctx: inout GraphicsContext) {
        guard let st = anim.ships[s.id] else { return }
        let d = max(0, t - st.hitAt), p = position(s), dir: CGFloat = s.order % 2 == 0 ? 1 : -1
        let drift = s.fixed ? 0 : CGFloat(1 - exp(-d * 0.35))
        paint(s, image: s.art.wreck, at: CGPoint(x: p.x + (s.right ? 1 : -1) * 26 * drift, y: p.y + dir * 22 * drift),
              angle: Double(dir * drift) * 13, opacity: 0.5 * min(1, max(0, (d - 0.15) / 0.4)), &ctx)
    }

    private func paint(_ s: Tile, image: Image, at p: CGPoint, angle: Double, opacity: Double, _ ctx: inout GraphicsContext) {
        var c = ctx
        c.opacity = opacity
        c.translateBy(x: p.x, y: p.y)
        c.rotate(by: .degrees(angle))
        if s.right { c.scaleBy(x: -1, y: 1) }
        let box = CGSize(width: s.width, height: s.height), k = min(box.width / s.art.size.width, box.height / s.art.size.height)
        let size = CGSize(width: s.art.size.width * k, height: s.art.size.height * k)
        c.draw(image, in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
    }

    // MARK: Disparos

    private func shot(_ s: BattleShot, _ ctx: inout GraphicsContext) {
        guard let from = tiles[s.from], let to = tiles[s.to] else { return }
        let a0 = position(from), c = position(to)
        let a = CGPoint(x: a0.x + (from.right ? -1 : 1) * from.width * 0.36, y: a0.y)
        // Los que fallan pasan de largo; los demás pegan en algún punto del casco o en el borde del escudo
        var b = CGPoint(x: c.x + s.spread * to.width * 0.16, y: c.y + s.spread * to.height * 0.14)
        let angle = atan2(b.y - a.y, b.x - a.x)
        switch s.effect {
        case .miss: b = CGPoint(x: c.x + cos(angle) * 90, y: c.y + (s.spread < 0 ? -1 : 1) * (to.height * 0.6 + 12))
        case .shield: b = shieldPoint(to, center: c, angle: angle)
        case .hull: break
        }
        let p = CGFloat(min(1, (t - s.fireAt) / s.weapon.flight)), after = t - s.hitAt
        let color = s.weapon.color
        // Destello en la boca
        if t - s.fireAt < 0.16 { glow(at: a, radius: from.width * 0.11, color: color, opacity: 1 - (t - s.fireAt) / 0.16, &ctx) }

        switch s.weapon.kind {
        case .bolt where after < 0.1:
            // Ráfaga de tres
            for i in 0..<3 {
                let q = min(1.12, max(0, p * 1.25 - CGFloat(i) * 0.12))
                guard q > 0, q < (s.effect == .miss ? 1.12 : 1) else { continue }
                let off = CGFloat(i - 1) * 5
                let head = CGPoint(x: a.x + (b.x - a.x) * q - sin(angle) * off, y: a.y + (b.y - a.y) * q + cos(angle) * off)
                line(from: CGPoint(x: head.x - cos(angle) * 30, y: head.y - sin(angle) * 30), to: head, color: color, width: 2.6, opacity: 1, &ctx)
            }
        case .beam where after < 0.28:
            let fade = after < 0 ? Double(p) : 1 - after / 0.28
            line(from: a, to: CGPoint(x: a.x + (b.x - a.x) * p, y: a.y + (b.y - a.y) * p), color: color, width: 3 + CGFloat(sin(t * 70)), opacity: fade, &ctx)
        case .missile where after < 0:
            for i in 0..<2 { rocket(a, b, bend: s.spread * 90 + (i == 0 ? 70 : -70), p: max(0, p - CGFloat(i) * 0.05), color: color, &ctx) }
        case .torpedo where after < 0:
            let q = CGPoint(x: a.x + (b.x - a.x) * p, y: a.y + (b.y - a.y) * p)
            for i in 1..<7 {
                let k = max(0, p - CGFloat(i) * 0.035)
                glow(at: CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k), radius: 11 - CGFloat(i), color: color, opacity: 0.35 / Double(i), &ctx)
            }
            glow(at: q, radius: 17 + CGFloat(sin(t * 24)) * 3, color: color, opacity: 1, &ctx)
            ctx.fill(Path(ellipseIn: CGRect(x: q.x - 3.5, y: q.y - 3.5, width: 7, height: 7)), with: .color(.white))
        case .fighter: fighters(s, a, b, &ctx)
        default: break
        }
        guard after >= 0, s.effect != .miss else { return }
        if s.effect == .shield { shieldHit(to, center: c, angle: angle, after: after, &ctx) } else { sparks(at: b, seed: s.id, size: to.width, after: after, color: color, &ctx) }
    }

    /// Cohete con estela, en curva y acelerando.
    private func rocket(_ a: CGPoint, _ b: CGPoint, bend: CGFloat, p: CGFloat, color: Color, _ ctx: inout GraphicsContext) {
        guard p > 0 else { return }
        func at(_ x: CGFloat) -> CGPoint {
            let q = x * (0.35 + 0.65 * x), m = CGPoint(x: a.x + (b.x - a.x) * 0.45, y: (a.y + b.y) / 2 + bend * 1.6)
            return CGPoint(x: (1 - q) * (1 - q) * a.x + 2 * (1 - q) * q * m.x + q * q * b.x, y: (1 - q) * (1 - q) * a.y + 2 * (1 - q) * q * m.y + q * q * b.y)
        }
        var old = at(p)
        for i in 1..<13 {
            let k = p - CGFloat(i) * 0.022
            guard k > 0 else { break }
            let q = at(k)
            var seg = Path(); seg.move(to: old); seg.addLine(to: q)
            ctx.stroke(seg, with: .color((i < 4 ? color : Moo.textSoft).opacity(0.55 * (1 - Double(i) / 13))), style: StrokeStyle(lineWidth: 1.5 + CGFloat(i) * 0.25, lineCap: .round))
            old = q
        }
        glow(at: at(p), radius: 9, color: color, opacity: 0.9, &ctx)
        let h = at(p)
        ctx.fill(Path(ellipseIn: CGRect(x: h.x - 2, y: h.y - 2, width: 4, height: 4)), with: .color(.white))
    }

    /// Tres cazas: llegan, disparan y se van en curva.
    private func fighters(_ s: BattleShot, _ a: CGPoint, _ b: CGPoint, _ ctx: inout GraphicsContext) {
        let life = (t - s.fireAt) / s.weapon.flight   // 1 = el golpe
        guard life < 1.6 else { return }
        for i in 0..<3 {
            func at(_ x: Double) -> CGPoint {
                let lane = CGFloat(i - 1) * 15, turn = max(0, x - 0.8)
                let q = CGFloat(min(x, 0.8) + turn * 0.35)
                return CGPoint(x: a.x + (b.x - a.x) * q, y: a.y + (b.y - a.y) * q + lane * (0.4 + q) + s.spread * 60 * sin(.pi * q)
                               - CGFloat(turn * turn) * (s.spread < 0 ? -1 : 1) * 330)
            }
            let x = life - Double(i) * 0.04
            guard x > 0 else { continue }
            let p = at(x), q = at(x - 0.02), h = atan2(p.y - q.y, p.x - q.x), fade = life > 1.2 ? 1 - (life - 1.2) / 0.4 : 1
            func pt(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: p.x + dx * cos(h) - dy * sin(h), y: p.y + dx * sin(h) + dy * cos(h)) }
            line(from: pt(-22, 0), to: pt(-5, 0), color: Moo.accent, width: 1.6, opacity: 0.6 * fade, &ctx)
            var body = Path(); body.move(to: pt(7, 0)); body.addLine(to: pt(-5, 5)); body.addLine(to: pt(-2.5, 0)); body.addLine(to: pt(-5, -5)); body.closeSubpath()
            ctx.fill(body, with: .color(.white.opacity(0.9 * fade)))
            if life > 0.62, life < 1 {
                let k = CGFloat((life * 9 + Double(i) * 0.33).truncatingRemainder(dividingBy: 1))
                let m = CGPoint(x: p.x + (b.x - p.x) * k, y: p.y + (b.y - p.y) * k), g = atan2(b.y - p.y, b.x - p.x)
                line(from: m, to: CGPoint(x: m.x + cos(g) * 11, y: m.y + sin(g) * 11), color: Moo.warning, width: 1.6, opacity: 1, &ctx)
            }
        }
    }

    // MARK: Golpes

    private func shieldSize(_ s: Tile) -> CGSize { CGSize(width: s.width * 0.54, height: s.height * 0.5) }

    private func shieldPoint(_ s: Tile, center c: CGPoint, angle: CGFloat) -> CGPoint {
        let r = shieldSize(s)
        return CGPoint(x: c.x - cos(angle) * r.width, y: c.y - sin(angle) * r.height)
    }

    /// El escudo se enciende del lado del golpe y la luz se corre alrededor.
    private func shieldHit(_ s: Tile, center c: CGPoint, angle: CGFloat, after: TimeInterval, _ ctx: inout GraphicsContext) {
        let k = 1 - after / 0.55
        guard k > 0, anim.ships[s.id]?.destroyed == false else { return }
        let r = shieldSize(s), rect = CGRect(x: c.x - r.width, y: c.y - r.height, width: r.width * 2, height: r.height * 2)
        let hit = shieldPoint(s, center: c, angle: angle), reach = r.width * (0.5 + CGFloat(after) * 3.2)
        let shell = Path(ellipseIn: rect)
        ctx.fill(shell, with: .radialGradient(Gradient(colors: [Moo.research.opacity(0.42 * k), Moo.research.opacity(0.05 * k), .clear]), center: hit, startRadius: 0, endRadius: reach))
        ctx.stroke(shell, with: .radialGradient(Gradient(colors: [.white.opacity(k), Moo.research.opacity(0.75 * k), .clear]), center: hit, startRadius: 0, endRadius: reach), lineWidth: 2)
    }

    private func sparks(at p: CGPoint, seed: Int, size: CGFloat, after: TimeInterval, color: Color, _ ctx: inout GraphicsContext) {
        let k = 1 - after / 0.45
        guard k > 0 else { return }
        glow(at: p, radius: size * 0.2 * CGFloat(1.2 - k * 0.5), color: Moo.warning, opacity: k, &ctx)
        for i in 0..<6 {
            let h = CGFloat(BattleArt.noise(seed, i)) * 2 * .pi, r = size * 0.3 * CGFloat(1 - k * k) * CGFloat(0.6 + BattleArt.noise(seed, i + 9))
            let q = CGPoint(x: p.x + cos(h) * r, y: p.y + sin(h) * r)
            line(from: q, to: CGPoint(x: q.x + cos(h) * 7, y: q.y + sin(h) * 7), color: color, width: 1.4, opacity: k, &ctx)
        }
    }

    private func explosion(_ s: Tile, at hit: TimeInterval, _ ctx: inout GraphicsContext, _ light: inout GraphicsContext) {
        let d = t - hit
        guard d >= 0, d < 1.9 else { return }
        let c = position(s), w = s.width, big = w > 110
        // Varias bocanadas: la primera al centro y las demás por el casco
        for i in 0..<(big ? 5 : 3) {
            let x = d - Double(i) * 0.11
            guard x > 0, x < 1.3 else { continue }
            let o = i == 0 ? CGPoint.zero : CGPoint(x: (BattleArt.noise(s.order, i) - 0.5) * w * 0.7, y: (BattleArt.noise(s.order, i + 5) - 0.5) * s.height * 0.6)
            let p = CGPoint(x: c.x + o.x, y: c.y + o.y), k = x / 1.3
            let r = w * (i == 0 ? 0.5 : 0.32) * CGFloat(0.35 + 0.75 * (1 - pow(1 - k, 3)))
            puff(BattleArt.shared.smoke, at: p, radius: r, angle: Double(i) * 80 + k * 40, opacity: 0.75 * min(1, k * 5) * (1 - k), &ctx)
            puff(BattleArt.shared.fire, at: p, radius: r * 0.92, angle: Double(i) * 130 - k * 50, opacity: max(0, 1 - k * 1.7), &light)
            glow(at: p, radius: r * 1.1, color: Moo.warning, opacity: max(0, 1 - k * 2.6), &light)
        }
        if d < 0.22 { glow(at: c, radius: w * 0.75, color: .white, opacity: 1 - d / 0.22, &light) }
        if big, d < 0.75 {
            let k = d / 0.75, r = w * CGFloat(0.25 + 0.95 * (1 - pow(1 - k, 2)))
            light.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r * 0.42, width: r * 2, height: r * 0.84)), with: .color(Moo.warning.opacity(0.7 * (1 - k))), lineWidth: 3 * (1 - k) + 0.5)
        }
        // Restos
        for i in 0..<(big ? 16 : 9) {
            let k = d / (1.1 + BattleArt.noise(s.order, i + 40) * 0.8)
            guard k < 1 else { continue }
            let h = BattleArt.noise(s.order, i + 20) * 2 * .pi, r = w * CGFloat(0.25 + BattleArt.noise(s.order, i + 60) * 0.75) * CGFloat(1 - pow(1 - k, 2))
            let p = CGPoint(x: c.x + CGFloat(cos(h)) * r, y: c.y + CGFloat(sin(h)) * r * 0.8), z = 2 + CGFloat(BattleArt.noise(s.order, i + 80)) * w * 0.03
            var g = ctx
            g.translateBy(x: p.x, y: p.y)
            g.rotate(by: .radians(d * 7 * (BattleArt.noise(s.order, i) - 0.5) + h))
            g.fill(Path(CGRect(x: -z, y: -z * 0.4, width: z * 2, height: z * 0.8)), with: .color((k < 0.35 ? Moo.warning : Color(hex: "#6E6A66")).opacity(1 - k)))
        }
    }

    // MARK: Trazos

    private func puff(_ image: Image?, at p: CGPoint, radius r: CGFloat, angle: Double, opacity: Double, _ ctx: inout GraphicsContext) {
        guard let image, opacity > 0 else { return }
        var c = ctx
        c.opacity = opacity
        c.translateBy(x: p.x, y: p.y)
        c.rotate(by: .degrees(angle))
        c.draw(image, in: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
    }

    private func line(from a: CGPoint, to b: CGPoint, color: Color, width: CGFloat, opacity: Double, _ ctx: inout GraphicsContext) {
        var p = Path(); p.move(to: a); p.addLine(to: b)
        ctx.stroke(p, with: .color(color.opacity(0.32 * opacity)), style: StrokeStyle(lineWidth: width * 3.2, lineCap: .round))
        ctx.stroke(p, with: .color(color.opacity(opacity)), style: StrokeStyle(lineWidth: width, lineCap: .round))
        ctx.stroke(p, with: .color(.white.opacity(0.75 * opacity)), style: StrokeStyle(lineWidth: width * 0.4, lineCap: .round))
    }

    private func glow(at p: CGPoint, radius r: CGFloat, color: Color, opacity: Double, _ ctx: inout GraphicsContext) {
        Self.glow(at: p, radius: r, color: color, opacity: opacity, &ctx)
    }

    static func glow(at p: CGPoint, radius r: CGFloat, color: Color, opacity: Double, _ ctx: inout GraphicsContext) {
        guard opacity > 0, r > 0 else { return }
        ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                 with: .radialGradient(Gradient(colors: [.white.opacity(opacity), color.opacity(opacity * 0.7), color.opacity(0)]), center: p, startRadius: 0, endRadius: r))
    }

    /// Bola de fuego con humo, destello y un rescoldo que tarda en apagarse.
    static func burst(at hit: CGPoint, size: CGFloat, seed: Int, after d: TimeInterval, germs: Bool = false, _ ctx: inout GraphicsContext, _ light: inout GraphicsContext) {
        let k = min(1, d / 0.9)
        if d < 0.9, let smoke = BattleArt.shared.smoke, let fire = germs ? BattleArt.shared.germs : BattleArt.shared.fire {
            for (image, o, spin) in [(smoke, 0.55 * (1 - k), 40.0), (fire, max(0, 1 - k * 1.6), -60.0)] {
                var g = image == fire ? light : ctx
                g.opacity = o
                g.translateBy(x: hit.x, y: hit.y)
                g.rotate(by: .degrees(Double(seed) * 71 + k * spin))
                let z = size * CGFloat(0.5 + 0.9 * (1 - pow(1 - k, 3)))
                g.draw(image, in: CGRect(x: -z, y: -z, width: z * 2, height: z * 2))
            }
        }
        glow(at: hit, radius: size * 1.5, color: germs ? Moo.positive : Moo.warning, opacity: max(0, 1 - d / 0.3), &light)
        glow(at: hit, radius: 13, color: germs ? Moo.positive : Moo.attack, opacity: 0.55 * max(0, 1 - d / 2), &light)
    }
}

/// Imágenes de la batalla: las naves, su versión destruida y la bocanada de humo del original.
@MainActor
final class BattleArt {
    struct Ship { let image: Image; let wreck: Image; let size: CGSize }
    static let shared = BattleArt()
    private var ships: [String: Ship] = [:]
    let fire: Image?, smoke: Image?, germs: Image?

    private init() {
        let puff = NSImage(contentsOfFile: MooPaths.extracted + "/victoria/tex/Explo_01.png")
        fire = puff.flatMap { Self.tint($0, size: 256, NSColor(red: 1, green: 0.52, blue: 0.16, alpha: 1), gain: 2.6) }
        germs = puff.flatMap { Self.tint($0, size: 256, NSColor(red: 0.45, green: 0.95, blue: 0.35, alpha: 1), gain: 1.8) }
        smoke = puff.flatMap { Self.tint($0, size: 256, NSColor(red: 0.5, green: 0.44, blue: 0.4, alpha: 1), gain: 1) }
    }

    func ship(_ icon: String) -> Ship {
        if let hit = ships[icon] { return hit }
        let ns = AssetCatalog.shared.image(relativePath: icon) ?? NSImage(systemSymbolName: "airplane", accessibilityDescription: nil) ?? NSImage()
        let made = Ship(image: Image(nsImage: ns), wreck: Self.tint(ns, size: 256, NSColor(red: 0.62, green: 0.4, blue: 0.36, alpha: 1), gain: 0.75) ?? Image(nsImage: ns),
                        size: CGSize(width: max(1, ns.size.width), height: max(1, ns.size.height)))
        ships[icon] = made
        return made
    }

    /// Uno para todas: crear un contexto por imagen detenía el primer impacto unos 40 ms.
    private static let ci = CIContext()

    /// En gris, teñida y con otra ganancia, sin tocar el alfa.
    private static func tint(_ image: NSImage, size: CGFloat, _ color: NSColor, gain: CGFloat) -> Image? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil), let c = color.usingColorSpace(.sRGB) else { return nil }
        let src = CIImage(cgImage: cg)
        let k = min(1, size / max(src.extent.width, src.extent.height))
        let gray = [0.35, 0.5, 0.15].map { CGFloat($0) * gain }
        let out = src.transformed(by: CGAffineTransform(scaleX: k, y: k)).applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: gray[0] * c.redComponent, y: gray[1] * c.redComponent, z: gray[2] * c.redComponent, w: 0),
            "inputGVector": CIVector(x: gray[0] * c.greenComponent, y: gray[1] * c.greenComponent, z: gray[2] * c.greenComponent, w: 0),
            "inputBVector": CIVector(x: gray[0] * c.blueComponent, y: gray[1] * c.blueComponent, z: gray[2] * c.blueComponent, w: 0)])
        guard let made = ci.createCGImage(out, from: out.extent) else { return nil }
        return Image(nsImage: NSImage(cgImage: made, size: CGSize(width: made.width, height: made.height)))
    }

    /// 0…1, siempre el mismo para los mismos números.
    static func noise(_ a: Int, _ b: Int) -> Double {
        let x = sin(Double(a) * 127.1 + Double(b) * 311.7) * 43758.5453
        return x - x.rounded(.down)
    }
}
