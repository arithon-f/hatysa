import AppKit
import SwiftUI

/// Capa transparente que avisa de un arrastre o un doble clic, en coordenadas del diseño 1440×900.
/// Es una NSView y no un DragGesture para recibir igual el mouse real y los eventos del arnés.
struct ColonyDragArea: NSViewRepresentable {
    var enabled = true
    var onDoubleClick: () -> Void = {}
    let onDrag: (_ start: CGPoint, _ at: CGPoint) -> Void
    let onDrop: (_ at: CGPoint) -> Void

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ v: DragView, context: Context) { v.owner = self }

    final class DragView: NSView {
        var owner: ColonyDragArea?
        private var start: CGPoint?
        private var dragging = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        // Un arrastre ya empezado sigue aunque la vista se deshabilite
        override func hitTest(_ point: NSPoint) -> NSView? { owner?.enabled == true ? super.hitTest(point) : nil }

        /// Inverso de MooStage + mooDesignScreen: escala uniforme y diseño centrado en la ventana.
        private func design(_ e: NSEvent) -> CGPoint {
            guard var r = window?.contentLayoutRect else { return .zero }
            r.size.height -= DisplayManager.shared.menuBarInset   // sin bordes, el juego empieza más abajo (ContentView)
            let k = min(r.width / Moo.design.width, r.height / Moo.design.height)
            return CGPoint(x: (e.locationInWindow.x - r.minX) / k - (r.width / k - Moo.design.width) / 2,
                           y: (r.maxY - e.locationInWindow.y) / k - (r.height / k - Moo.design.height) / 2)
        }

        override func mouseDown(with event: NSEvent) {
            start = design(event)
            dragging = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let p = design(event)
            if !dragging, hypot(p.x - start.x, p.y - start.y) < 6 { return }
            dragging = true
            owner?.onDrag(start, p)
        }

        override func mouseUp(with event: NSEvent) {
            if dragging { owner?.onDrop(design(event)) } else if event.clickCount == 2 { owner?.onDoubleClick() }
            start = nil
            dragging = false
        }
    }
}
