import SwiftUI
import simd

/// Naves y satélites alrededor del planeta de la colonia (ActivityManager): más naves mientras más poblada, cada una con una estela de
/// 0,8 s y su propia órbita, y unos satélites altos que destellan en rojo. Las que pasan por detrás no se ven.
struct ColonyTraffic: View {
    let people: Int, room: Int, seed: Int
    /// Con un menú o una pantalla del turno encima.
    var paused = false

    private struct Craft { let u: SIMD3<Double>, v: SIMD3<Double>, r: Double, speed: Double, start: Double }
    @State private var crafts: [Craft] = []
    private static let satellites = 8, ships = 70

    var body: some View {
        if !MooAnim.disabled() {
            let crafts = crafts   // leída aquí: el lienzo por sí solo no se entera cuando cambia
            let radius = Double(ColonyScreen.disc / 2)
            let full = Double(people) / Double(max(1, room))
            TimelineView(.animation(minimumInterval: 1 / 30, paused: paused)) { tl in
                Canvas { ctx, size in
                    let t = tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 86400), c = CGPoint(x: size.width / 2, y: size.height / 2)
                    var light = ctx
                    light.blendMode = .plusLighter
                    for (i, s) in crafts.enumerated() {
                        let satellite = i < Self.satellites
                        guard satellite ? Double(i) < 2 + full * 6 : Double(i - Self.satellites) < 6 + full * 64 else { continue }
                        func at(_ back: Double) -> CGPoint? {
                            let a = s.start + s.speed * (t - back), p = (s.u * cos(a) + s.v * sin(a)) * (radius + (s.r - 1) * 400)   // la altura de vuelo no crece con el planeta de «Glass»
                            guard p.z > 0 || hypot(p.x, p.y) > radius else { return nil }
                            return CGPoint(x: c.x + p.x, y: c.y + p.y)
                        }
                        guard let head = at(0) else { continue }
                        if satellite {
                            light.fill(Path(CGRect(x: head.x - 3.5, y: head.y - 0.8, width: 7, height: 1.6)), with: .color(Color(hex: "#9FB4C8")))
                            light.fill(Path(ellipseIn: CGRect(x: head.x - 1.5, y: head.y - 1.5, width: 3, height: 3)), with: .color(.white))
                            BattleStage.glow(at: head, radius: 9, color: Color(hex: "#FF4A3A"), opacity: pow(max(0, sin(t * 3.4 + s.start * 9)), 8), &light)
                        } else {
                            var last = head
                            for k in 1...4 {
                                guard let p = at(0.2 * Double(k)) else { break }
                                var piece = Path()
                                piece.move(to: last); piece.addLine(to: p)
                                light.stroke(piece, with: .color(Color(hex: "#A9D8FF").opacity(0.75 * (1 - Double(k - 1) / 4))), lineWidth: 1.7 - 0.3 * Double(k))
                                last = p
                            }
                            light.fill(Path(ellipseIn: CGRect(x: head.x - 1.2, y: head.y - 1.2, width: 2.4, height: 2.4)), with: .color(.white))
                        }
                    }
                }
            }
            .frame(width: radius * 2.75, height: radius * 2.75)
            .position(ColonyScreen.discCenter)
            .mooStageAnchor(.bottomTrailing)
            .allowsHitTesting(false)
            .onAppear(perform: launch)
            .onChange(of: seed) { launch() }
        }
    }

    private func launch() {
        crafts = (0..<Self.satellites + Self.ships).map { i in
            // Dos ejes al azar, perpendiculares: el plano de su órbita
            func axis() -> SIMD3<Double> { simd_normalize(SIMD3(.random(in: -1...1), .random(in: -1...1), .random(in: -1...1)) + 0.001) }
            let u = axis(), v = simd_normalize(simd_cross(u, axis())), high = i < Self.satellites
            return Craft(u: u, v: v, r: high ? .random(in: 1.12...1.22) : .random(in: 1.015...1.09), speed: (high ? .random(in: 1...2) : .random(in: 3.5...8)) * .pi / 180,
                         start: .random(in: 0...(2 * .pi)))
        }
    }
}
