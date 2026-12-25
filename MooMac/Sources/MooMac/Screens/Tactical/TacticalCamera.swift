import Foundation
import simd

/// Cámara de la batalla: órbita sobre un punto del plano Y = 0. Las medidas de pantalla van en puntos, origen arriba a la izquierda.
/// `focus`, `distance`, `yaw` y `pitch` son el destino; lo que se ve los alcanza con suavidad.
@MainActor
final class TacticalCamera {
    var focus = SIMD3<Float>() { didSet { focus = clamped(focus) } }
    var distance: Float = 90 { didSet { distance = min(max(distance, nearest), farthest) } }
    /// Radianes. 0 mira hacia −Z, π/2 hacia +X (sentido de Unity).
    var yaw: Float = 0
    /// Radianes bajo el horizonte.
    var pitch: Float = 0.56 { didSet { pitch = min(max(pitch, 10 * .pi / 180), .pi / 2) } }
    var viewport = SIMD2<Float>(1440, 900)
    private(set) var isTopView = false
    /// Campo de visión vertical, en radianes.
    let fov: Float = .pi / 3
    /// Alejamiento 0…1 en la escala del original; desde 0,9 las naves se leen mejor con íconos.
    var zoomLevel: Float {
        let k = (seenDistance - near) / max(farthest - near, 1)
        guard let i = curve.firstIndex(where: { $0 >= k }), i > 0 else { return k <= 0 ? 0 : 1 }
        return (Float(i - 1) + (k - curve[i - 1]) / max(curve[i] - curve[i - 1], 1e-6)) / Float(curve.count - 1)
    }

    private(set) var view = matrix_identity_float4x4
    private(set) var projection = matrix_identity_float4x4
    private(set) var eye = SIMD3<Float>(0, 50, 50)
    var viewProjection: simd_float4x4 { projection * view }

    /// Cuánto se puede acercar ahora: lo sube el renderizador si el centro está sobre una nave grande.
    var nearLimit: Float = 6 { didSet { if nearLimit > distance { distance = nearLimit } } }
    private var nearest: Float { max(near, nearLimit) }
    private var near: Float = 6
    private var farthest: Float = 130
    private var bound: Float = 120
    private var curve: [Float] = [0, 1]
    private var speed: Float = 7
    private var configured = false
    private var before: (pitch: Float, distance: Float)?

    private var seenFocus = SIMD3<Float>(), seenYaw: Float = 0, seenPitch: Float = 0.56
    private(set) var seenDistance: Float = 90
    private var anchor: SIMD2<Float>?

    /// Límites y vista inicial del original según el tamaño del campo (`camera` de fx.json). Solo la primera vez: reabrir la vista no mueve la cámara.
    func configure(_ camera: [String: Any], radius: Float, playerSide: Int) {
        guard !configured else { return }
        configured = true
        func number(_ v: Any?, _ d: Float) -> Float { (v as? NSNumber)?.floatValue ?? d }
        func list(_ v: Any?) -> [Float] { (v as? [NSNumber])?.map(\.floatValue) ?? [] }
        let size = radius < 100 ? "small" : radius < 160 ? "medium" : "large"
        let field = (camera["battlefields"] as? [String: Any])?[size] as? [String: Any] ?? [:]
        near = number(camera["nearHeight"], 6)
        farthest = number(field["zoomFar"], 130) * max(1, radius / 200)
        speed = number(camera["zoomSmoothness"], 7)
        if case let c = list(camera["zoomCurve"]), c.count > 1 { curve = c }
        bound = radius
        let turn = list(field["pitchYaw"]), pan = list(field["pan"])
        if turn.count == 2 { pitch = turn[0] * .pi / 180; yaw = turn[1] * .pi / 180 }
        if pan.count == 3 { focus = SIMD3(pan[0], 0, pan[2]) }
        // La flota propia empieza siempre a la izquierda: quien defiende mira desde el otro lado
        if playerSide == 1 { yaw += .pi; focus = -focus }
        let z = number(field["zoom"], 0.76) * Float(curve.count - 1), i = min(Int(z), curve.count - 2)
        distance = near + (farthest - near) * simd_mix(curve[i], curve[i + 1], z - Float(i))
        snap()
    }

    /// Salta al destino sin transición.
    func snap() {
        seenFocus = focus; seenDistance = distance; seenYaw = yaw; seenPitch = pitch
        anchor = nil
        matrices()
    }

    // Contrato con la interfaz (lo llena quien dibuja):
    /// Avanza la suavidad y recalcula las matrices. Una vez por cuadro, antes de dibujar.
    func update(_ dt: Float) {
        let k = 1 - exp(-speed * dt), quick = 1 - exp(-18 * dt)
        matrices()
        let fixed = anchor.flatMap { ground($0) }
        seenDistance *= pow(distance / seenDistance, k)
        if let a = anchor, let g = fixed {
            matrices()
            if let now = ground(a) {
                var move = g - now
                if simd_length(move) > 15 { move = simd_normalize(move) * 15 }
                let to = clamped(focus + move), done = to - focus
                focus = to
                seenFocus += done
            }
            if abs(distance / seenDistance - 1) < 0.002 { anchor = nil }
        }
        seenFocus += (focus - seenFocus) * k
        seenYaw += (yaw - seenYaw) * quick
        seenPitch += (pitch - seenPitch) * (before == nil ? quick : k)
        matrices()
    }

    /// El campo sigue a los dedos: arrastrar hacia la derecha lleva el centro hacia la izquierda.
    func pan(points: SIMD2<Float>) {
        let unit = 2 * seenDistance * tan(fov / 2) / max(viewport.y, 1)
        let right = SIMD3(cos(yaw), 0, sin(yaw)), ahead = SIMD3(sin(yaw), 0, -cos(yaw))
        let old = focus
        focus += (ahead * points.y / max(sin(seenPitch), 0.35) - right * points.x) * unit
        seenFocus += focus - old
        anchor = nil
    }
    /// factor > 1 acerca; `anchor` queda quieto en pantalla.
    func zoom(_ factor: Float, anchor: SIMD2<Float>) {
        guard factor > 0 else { return }
        distance /= factor
        self.anchor = anchor
    }
    func rotate(_ radians: Float) { yaw += radians }
    /// Inclina la vista; positivo la lleva hacia arriba del campo. Sale de la vista superior.
    func tilt(_ radians: Float) { isTopView = false; before = nil; pitch += radians }
    func toggleTopView() {
        isTopView.toggle()
        anchor = nil
        if isTopView {
            before = (pitch, distance)
            pitch = 78 * .pi / 180
            distance = farthest
        } else if let b = before {
            pitch = b.pitch
            distance = b.distance
        }
    }
    func center(on point: SIMD3<Float>, distance: Float? = nil) {
        focus = point
        anchor = nil
        if let distance { self.distance = distance }
    }
    /// nil si queda detrás de la cámara.
    func project(_ p: SIMD3<Float>) -> SIMD2<Float>? {
        let q = viewProjection * SIMD4(p, 1)
        guard q.w > 0.01 else { return nil }
        return SIMD2(q.x / q.w * 0.5 + 0.5, 0.5 - q.y / q.w * 0.5) * viewport
    }
    /// Dirección del mundo que pasa por ese punto de la pantalla.
    func ray(_ screen: SIMD2<Float>) -> SIMD3<Float> {
        let t = tan(fov / 2), n = SIMD2(screen.x / viewport.x * 2 - 1, 1 - screen.y / viewport.y * 2)
        let v = SIMD4(n.x * t * viewport.x / viewport.y, n.y * t, -1, 0), w = view.transpose * v
        return simd_normalize(SIMD3(w.x, w.y, w.z))
    }
    /// Donde el rayo de ese punto de la pantalla corta el plano Y = 0.
    func ground(_ screen: SIMD2<Float>) -> SIMD3<Float>? {
        let d = ray(screen)
        guard d.y < -1e-4 else { return nil }
        let p = eye - d * (eye.y / d.y)
        return SIMD3(p.x, 0, p.z)
    }

    private func clamped(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let q = SIMD3(p.x, 0, p.z), r = simd_length(q)
        return r > bound ? q * (bound / r) : q
    }

    private func matrices() {
        let ahead = SIMD3(sin(seenYaw) * cos(seenPitch), -sin(seenPitch), -cos(seenYaw) * cos(seenPitch))
        let x = SIMD3(cos(seenYaw), 0, sin(seenYaw)), z = -ahead, y = simd_cross(z, x)
        eye = seenFocus - ahead * seenDistance
        view = simd_float4x4(columns: (SIMD4(x.x, y.x, z.x, 0), SIMD4(x.y, y.y, z.y, 0), SIMD4(x.z, y.z, z.z, 0),
                                       SIMD4(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1)))
        let f = 1 / tan(fov / 2), n: Float = 0.3, far: Float = 60_000
        projection = simd_float4x4(columns: (SIMD4(f * viewport.y / max(viewport.x, 1), 0, 0, 0), SIMD4(0, f, 0, 0),
                                             SIMD4(0, 0, far / (n - far), -1), SIMD4(0, 0, far * n / (n - far), 0)))
    }
}
