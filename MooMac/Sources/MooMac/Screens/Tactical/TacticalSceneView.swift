import MetalKit
import SwiftUI

/// Lo que la interfaz le pide al dibujo sobre el campo; lo cambia TacticalScreen y lo lee TacticalRenderer en cada cuadro.
@MainActor
final class TacticalMarks {
    struct Line { var points: [SIMD3<Float>]; var attack: Bool; var dimmed: Bool }
    /// Círculo de puntería: `range` alrededor de `from`, `area` en `at`.
    struct Aim { var from: SIMD3<Float>; var range: Float; var at: SIMD3<Float>; var area: Float; var valid: Bool }
    var selected: Set<Int> = []
    var hovered: Int?
    var targets: Set<Int> = []
    var lines: [Line] = []
    var aim: Aim?
    /// Lo pone el renderizador cuando ya cargó el fondo y las naves; antes no dibuja nada.
    var sceneReady = false
}

/// Campo 3D. La interfaz es dueña de `camera` y `marks`; `onTick` se llama una vez por cuadro de pantalla, antes de dibujar, con los segundos reales.
struct TacticalSceneView: NSViewRepresentable {
    let field: TacticalField
    let camera: TacticalCamera
    let marks: TacticalMarks
    /// Devuelve los segundos de batalla que pasaron (0 en pausa).
    let onTick: (Float) -> Float

    @MainActor final class Coordinator { var renderer: TacticalRenderer? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        v.colorPixelFormat = TacticalRenderer.format
        v.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        v.framebufferOnly = true
        v.preferredFramesPerSecond = 60
        v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let device = v.device else { return v }
        do {
            let r = try TacticalRenderer(device: device, field: field, camera: camera, marks: marks, onTick: onTick)
            context.coordinator.renderer = r
            v.delegate = r
        } catch { fputs("[táctico] \(error)\n", stderr) }
        return v
    }

    func updateNSView(_ view: MTKView, context: Context) { context.coordinator.renderer?.onTick = onTick }

    static func dismantleNSView(_ view: MTKView, coordinator: Coordinator) {
        view.isPaused = true
        view.delegate = nil
        coordinator.renderer = nil
    }
}

extension TacticalRenderer: @preconcurrency OffscreenRenderable {}
