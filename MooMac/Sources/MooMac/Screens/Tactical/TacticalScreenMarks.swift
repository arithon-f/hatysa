import SwiftUI
import simd

// MARK: - Barras, marcas y números sobre las naves (medidas fijas en pantalla)

struct TacticalFieldMarks: View {
    let battle: TacticalBattle
    @ObservedObject var pulse: TacticalPulse

    init(_ battle: TacticalBattle) { self.battle = battle; pulse = battle.pulse }

    var body: some View {
        let frame = pulse.frame
        Canvas { c, _ in _ = frame; draw(&c) }.allowsHitTesting(false)
    }

    private static let widths: [CGFloat] = [26, 26, 32, 42, 58, 70, 84]
    private static let ink = GraphicsContext.Shading.color(Moo.space.opacity(0.8))

    private func draw(_ c: inout GraphicsContext) {
        let field = battle.field, camera = battle.camera
        let selected = battle.marks.selected, hovered = battle.marks.hovered
        var back = Path(), shields = Path(), good = Path(), low = Path(), bad = Path(), ours = Path(), theirs = Path(), away = Path()
        let aiming = battle.aiming
        for id in battle.fleet {
            guard let o = field.objects[id], let s = o.ship, field.isVisible(o), let d = field.design(o), let q = camera.project(field.pose(o).p) else { continue }
            let mine = field.isOurs(o), e = battle.extent(o, at: q), width = Self.widths[min(max(d.hullClass, 0), 6)]
            func mark(_ p: CGPoint, _ r: CGFloat) { if mine { Self.mark(true, p, r, &ours) } else { Self.mark(false, p, r, &theirs) } }
            let far = max(e.x, e.y) < 9
            let x = CGFloat(q.x), focus = selected.contains(id) || hovered == id
            if far {   // demasiado chica para verse: la marca la reemplaza
                mark(CGPoint(x: x, y: CGFloat(q.y)), 5 + CGFloat(d.hullClass))
            }
            let bars = battle.alwaysBars != 2 && (battle.alwaysBars == 1 || focus || s.hull < 0.995 || (d.maxShield > 0 && s.shield < 0.98))
            let top = CGFloat(q.y) - max(CGFloat(e.y), 6) - 10
            if bars {
                let r = CGRect(x: x - width / 2, y: top, width: width, height: 6)
                back.addRect(r.insetBy(dx: -1, dy: -1))
                if d.maxShield > 0 { shields.addRect(CGRect(x: r.minX, y: r.minY, width: width * CGFloat(min(s.shield, 1)), height: 2.5)) }
                let hull = CGRect(x: r.minX, y: r.minY + 3.5, width: width * CGFloat(min(max(s.hull, 0), 1)), height: 2.5)
                if s.hull > 0.5 { good.addRect(hull) } else if s.hull > 0.25 { low.addRect(hull) } else { bad.addRect(hull) }
            }
            if !far { mark(CGPoint(x: bars ? x - width / 2 - 8 : x, y: top + 3), 4) }
            if s.flags.contains(.retreating) {   // se va: dos cuñas hacia afuera
                let a = CGPoint(x: x + (bars ? width / 2 + 6 : 9), y: top + 3)
                for k in [0, 5] as [CGFloat] { away.move(to: CGPoint(x: a.x + k + 4, y: a.y - 4)); away.addLine(to: CGPoint(x: a.x + k, y: a.y)); away.addLine(to: CGPoint(x: a.x + k + 4, y: a.y + 4)) }
            }
        }
        c.fill(back, with: Self.ink)
        c.fill(shields, with: .color(Moo.research))
        c.fill(good, with: .color(Moo.positive)); c.fill(low, with: .color(Moo.warning)); c.fill(bad, with: .color(Moo.danger))
        for (path, color) in [(ours, Moo.accent), (theirs, Moo.danger)] {
            c.stroke(path, with: Self.ink, lineWidth: 2.5)
            c.fill(path, with: .color(color))
            c.stroke(path, with: Self.ink, lineWidth: 0.8)   // separa las que se tapan entre sí
        }
        c.stroke(away, with: .color(Moo.warning), style: StrokeStyle(lineWidth: 2, lineJoin: .round))

        if let id = hovered, !selected.contains(id), let o = field.objects[id], let d = field.design(o), let q = camera.project(field.pose(o).p) {
            let e = battle.extent(o, at: q)
            label(&c, d.name, CGPoint(x: CGFloat(q.x), y: CGFloat(q.y) + max(CGFloat(e.y), 8) + 14), field.isOurs(o) ? Moo.text : Moo.danger)
        }
        for s in battle.stops {
            guard let q = camera.project(s.point) else { continue }
            let r = CGRect(x: CGFloat(q.x) - 9, y: CGFloat(q.y) - 9, width: 18, height: 18)
            c.fill(Path(ellipseIn: r), with: .color(Moo.primary))
            c.stroke(Path(ellipseIn: r), with: .color(Moo.accent), lineWidth: 1)
            c.draw(Text("\(s.number)").font(Moo.body(11, weight: .bold)).foregroundStyle(.white), at: CGPoint(x: r.midX, y: r.midY))
        }
        if let a = aiming { aim(&c, a) }
        if let r = battle.box {
            c.fill(Path(r), with: .color(Moo.accent.opacity(0.04)))
            c.stroke(Path(r), with: .color(Moo.accent), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        }
    }

    /// Avisos propios de la puntería: naves nuestras dentro del área y dónde caerá cada una en un salto.
    private func aim(_ c: inout GraphicsContext, _ a: TacticalBattle.Aiming) {
        let field = battle.field, camera = battle.camera
        for id in a.friends {
            guard let p = field.pose(id)?.p, let q = camera.project(p) else { continue }
            c.draw(c.resolve(Text(Image(systemName: "exclamationmark.triangle.fill")).font(.system(size: 14)).foregroundStyle(Moo.warning)), at: CGPoint(x: CGFloat(q.x) - 20, y: CGFloat(q.y)))
        }
        guard a.info.category == "displacement" else { return }
        var dots = Path()
        for q in battle.selected where battle.special(q, a.info.key) != nil {
            for id in q.ships {
                guard let p = field.pose(id)?.p, let s = camera.project(a.at + (p - a.from)) else { continue }
                dots.addEllipse(in: CGRect(x: CGFloat(s.x) - 4, y: CGFloat(s.y) - 4, width: 8, height: 8))
            }
        }
        c.fill(dots, with: .color(Moo.accent))
        c.stroke(dots, with: Self.ink, lineWidth: 1)
    }

    private func label(_ c: inout GraphicsContext, _ text: String, _ at: CGPoint, _ color: Color) {
        let under = c.resolve(Text(text).font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.space)), over = c.resolve(Text(text).font(Moo.body(13, weight: .medium)).foregroundStyle(color))
        for (dx, dy) in [(-1.5, 0), (1.5, 0), (0, -1.5), (0, 1.5), (-1, -1), (1, 1), (1, -1), (-1, 1)] as [(CGFloat, CGFloat)] { c.draw(under, at: CGPoint(x: at.x + dx, y: at.y + dy)) }
        c.draw(over, at: at)
    }

    /// Cuña = nuestra, rombo = enemiga. `r`: medio tamaño.
    private static func mark(_ mine: Bool, _ p: CGPoint, _ r: CGFloat, _ path: inout Path) {
        if mine {
            path.move(to: CGPoint(x: p.x, y: p.y - r)); path.addLine(to: CGPoint(x: p.x + r * 0.9, y: p.y + r))
            path.addLine(to: CGPoint(x: p.x, y: p.y + r * 0.45)); path.addLine(to: CGPoint(x: p.x - r * 0.9, y: p.y + r))
        } else {
            path.move(to: CGPoint(x: p.x, y: p.y - r)); path.addLine(to: CGPoint(x: p.x + r, y: p.y))
            path.addLine(to: CGPoint(x: p.x, y: p.y + r)); path.addLine(to: CGPoint(x: p.x - r, y: p.y))
        }
        path.closeSubpath()
    }
}

/// Tarjeta que acompaña al círculo de puntería: qué va a pasar si se dispara ahí.
struct TacticalAimLabel: View {
    let battle: TacticalBattle
    let topInset: CGFloat
    @ObservedObject var pulse: TacticalPulse
    @Environment(\.mooStageSize) private var stage

    init(_ battle: TacticalBattle, topInset: CGFloat) { self.battle = battle; self.topInset = topInset; pulse = battle.pulse }

    var body: some View {
        if let a = battle.aiming, battle.camera.viewport.x > 0, let s = battle.camera.project(a.at) {
            let k = stage.width / CGFloat(battle.camera.viewport.x)
            let edge = battle.camera.project(a.at + SIMD3(-sin(battle.camera.yaw), 0, cos(battle.camera.yaw)) * max(a.info.area, 3)).map { abs($0.y - s.y) } ?? 30
            let x = CGFloat(s.x) * k, y = (CGFloat(s.y) - topInset) * k, down = CGFloat(edge) * k + 14
            // Bajo el área; si ahí están los paneles, encima
            let above = y + down + 90 > stage.height - 250
            TacticalAimCard(aiming: a)
                .frame(width: 262, height: 0, alignment: above ? .bottomLeading : .topLeading)
                .position(x: min(max(x, 145), stage.width - 145), y: above ? max(y - down, 200) : y + down)
                .allowsHitTesting(false)
        }
    }
}

private struct TacticalAimCard: View {
    let aiming: TacticalBattle.Aiming

    private var line: String {
        let a = aiming, name = a.info.targeting
        if !a.inRange { return "Out of range. The ships will move closer first." }
        if name == "ship" { return a.target == nil ? "Point at an enemy ship." : "It will hit this ship." }
        if a.info.category == "displacement" { return "The ships will land here." }
        if a.info.area > 0 { return a.enemies.isEmpty ? "It won't catch any enemy ship here." : "It will catch \(TacticalWords.count(a.enemies.count)) enemy \(a.enemies.count == 1 ? "ship" : "ships")." }
        return "It will fire at this point."
    }
    /// El agujero negro es lo único que también daña a los nuestros.
    private var warning: String? {
        guard aiming.info.key.contains("black_hole"), !aiming.friends.isEmpty else { return nil }
        return "It will also pull in \(TacticalWords.count(aiming.friends.count)) of your ships."
    }

    var body: some View {
        MooTipBox(width: 262) {
            MooLabel(aiming.info.name)
            Text(line).font(Moo.body(13)).foregroundStyle(aiming.inRange ? Moo.text : Moo.warning).fixedSize(horizontal: false, vertical: true)
            if let warning {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 11, weight: .bold))
                    Text(warning).font(Moo.body(13)).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(Moo.warning)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
