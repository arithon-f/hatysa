import AppKit
import CoreImage
import MetalKit
import SceneKit

/// Una vista Metal que sabe dibujarse en una textura offscreen (para la captura sin pantalla).
protocol OffscreenRenderable: AnyObject {
    func renderOffscreen(_ view: MTKView, scale: CGFloat, colorSpace: CGColorSpace) -> CGImage?
}

extension GalaxyMetalCoordinator: OffscreenRenderable {}

/// Captura interna de la ventana, sin depender del WindowServer (sirve con la pantalla apagada o bloqueada).
/// Con MOO_CAPTURE_PREFIX=<ruta/prefijo> escribe <prefijo>_<etiqueta>.png con el contenido de la ventana sin la
/// barra de título, al tamaño en píxeles de la ventana (igual que `screencapture -l`):
/// - cada MTKView se renderiza offscreen con su mismo renderer y su misma cámara, y se pone en su lugar
///   como una NSImageView temporal, así queda bajo las capas SwiftUI que tenga encima;
/// - la jerarquía AppKit/SwiftUI completa se dibuja con bitmapImageRepForCachingDisplay + cacheDisplay.
/// La llama el arnés (ClickHarness) en cada paso pedido en MOO_CAPTURE_STEPS ("1 2 3a"; sin la variable, todos),
/// y también la señal SIGUSR1 (tools/capturar.sh), que escribe <prefijo>_s<n>.png.
@MainActor
enum HeadlessCapture {
    static let prefix = ProcessInfo.processInfo.environment["MOO_CAPTURE_PREFIX"]
    static var enabled: Bool { prefix != nil }
    private static let steps = ProcessInfo.processInfo.environment["MOO_CAPTURE_STEPS"]
        .map { Set($0.split(separator: " ").map(String.init)) }
    private static var signalSource: DispatchSourceSignal?
    private static var signalCount = 0

    /// true si la pantalla de la ventana (o la principal) está dormida.
    static func displayAsleep(for window: NSWindow?) -> Bool {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let id = (window?.screen ?? NSScreen.main)?.deviceDescription[key] as? CGDirectDisplayID ?? CGMainDisplayID()
        return CGDisplayIsAsleep(id) != 0
    }

    /// SIGUSR1 → captura inmediata (para tools/capturar.sh, que no usa el arnés).
    static func installSignal() {
        startStallMonitor()
        guard enabled, signalSource == nil else { return }
        signal(SIGUSR1, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        src.setEventHandler {
            MainActor.assumeIsolated {
                signalCount += 1
                capture("s\(signalCount)")
            }
        }
        src.resume()
        signalSource = src
    }

    /// Solo para medir: MOO_MAIN_STALL=1 escribe "[stall] N ms" cada vez que el hilo principal tarda más de 25 ms
    /// en atender un bloque encolado (un hilo aparte lo sondea cada 5 ms).
    private static var stallMonitor: Thread?
    private static func startStallMonitor() {
        guard stallMonitor == nil, ProcessInfo.processInfo.environment["MOO_MAIN_STALL"] == "1" else { return }
        let t = Thread {
            while true {
                let t0 = CACurrentMediaTime()
                let sem = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { sem.signal() }
                sem.wait()
                let ms = Int((CACurrentMediaTime() - t0) * 1000)
                if ms > 25 { fputs("[stall] \(ms) ms\n", stderr) }
                usleep(5000)
            }
        }
        t.start()
        stallMonitor = t
    }

    /// Captura del paso <label> del arnés, si se pidió.
    static func captureStep(_ label: String) {
        guard enabled, steps?.contains(label) ?? true else { return }
        capture(label)
    }

    private static func capture(_ label: String) {
        guard let prefix else { return }
        let t0 = CACurrentMediaTime()
        let path = "\(prefix)_\(label).png"
        guard let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
              let data = image(of: w)?.representation(using: .png, properties: [:]),
              (try? data.write(to: URL(fileURLWithPath: path))) != nil else {
            fputs("[harness] captura fallida \(label)\n", stderr)
            return
        }
        let ms = Int((CACurrentMediaTime() - t0) * 1000)
        fputs("[harness] capturado \(label) \(path) (\(ms) ms, pantalla dormida=\(displayAsleep(for: w)))\n", stderr)
    }

    private static func image(of w: NSWindow) -> NSBitmapImageRep? {
        guard let cv = w.contentView else { return nil }
        let rect = cv.convert(w.contentLayoutRect, from: nil)   // sin la barra de título
        let scale = w.backingScaleFactor
        // Como screencapture -l: valores en el espacio de color de la pantalla de la ventana (con su perfil).
        // El MTKView no gestiona color, así que sus valores van tal cual, etiquetados en ese espacio.
        let space = w.colorSpace ?? w.screen?.colorSpace ?? .sRGB
        var temps: [NSView] = []
        defer { temps.forEach { $0.removeFromSuperview() } }
        for v in metalViews(in: cv) where !v.isHiddenOrHasHiddenAncestor {
            guard let r = v.delegate as? OffscreenRenderable, let cg = space.cgColorSpace,
                  let img = r.renderOffscreen(v, scale: scale, colorSpace: cg) else { continue }
            let iv = NSImageView(frame: v.bounds)
            iv.imageScaling = .scaleAxesIndependently
            iv.image = NSImage(cgImage: img, size: v.bounds.size)
            v.addSubview(iv)
            temps.append(iv)
        }
        // Las SCNView (líder 3D de la audiencia) se dibujan con su propio snapshot offscreen
        for v in sceneViews(in: cv) where !v.isHiddenOrHasHiddenAncestor {
            let iv = NSImageView(frame: v.bounds)
            iv.imageScaling = .scaleAxesIndependently
            iv.image = v.snapshot()
            v.addSubview(iv)
            temps.append(iv)
        }
        if MooStyle.glass, let rep = composite(cv, rect, scale: scale, space: space) { return rep }
        let undo3D = cv.layer.map { flatten3D($0, scale: scale) } ?? []
        defer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            undo3D.forEach { $0() }
            CATransaction.commit()
        }
        guard let base = cv.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        let rep = base.retagging(with: space) ?? base
        cv.cacheDisplay(in: rect, to: rep)
        return rep
    }

    /// Con el estilo «Glass»: cacheDisplay no dibuja Liquid Glass. CARenderer compone el mismo árbol de capas como el
    /// WindowServer, sin él. La capa de la ventana se muda un instante a una raíz propia: no puede estar en dos contextos.
    private static func composite(_ cv: NSView, _ rect: NSRect, scale: CGFloat, space: NSColorSpace) -> NSBitmapImageRep? {
        cv.layoutSubtreeIfNeeded(); cv.displayIfNeeded()
        CATransaction.flush()
        guard let layer = cv.layer, let home = layer.superlayer, let cgSpace = space.cgColorSpace,
              let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        let size = CGSize(width: (cv.bounds.width * scale).rounded(), height: (cv.bounds.height * scale).rounded())
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(size.width), height: Int(size.height), mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        let was = (layer.transform, layer.anchorPoint, layer.position), index = home.sublayers?.firstIndex(of: layer) ?? 0
        let root = CALayer()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        root.frame = CGRect(origin: .zero, size: size)
        layer.removeFromSuperlayer()
        layer.anchorPoint = .zero; layer.position = .zero; layer.transform = CATransform3DMakeScale(scale, scale, 1)
        root.addSublayer(layer)
        CATransaction.commit()
        let renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue, kCARendererColorSpace: cgSpace])
        renderer.layer = root; renderer.bounds = root.frame
        CATransaction.flush()   // después de darle la capa: recién ahí el árbol llega a su contexto
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds); renderer.render(); renderer.endFrame()
        if let done = queue.makeCommandBuffer() { done.commit(); done.waitUntilCompleted() }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.removeFromSuperlayer()
        (layer.transform, layer.anchorPoint, layer.position) = was
        home.insertSublayer(layer, at: UInt32(index))
        CATransaction.commit(); CATransaction.flush()
        guard let ci = CIImage(mtlTexture: texture, options: [.colorSpace: cgSpace]) else { return nil }
        let crop = CGRect(x: rect.minX * scale, y: (cv.isFlipped ? cv.bounds.height - rect.maxY : rect.minY) * scale, width: rect.width * scale, height: rect.height * scale)
        return ciContext.createCGImage(ci, from: crop, format: .RGBA8, colorSpace: cgSpace).map(NSBitmapImageRep.init(cgImage:))
    }

    /// cacheDisplay dibuja las capas con CALayer.render(in:), que ignora las transformaciones 3D (rotation3DEffect,
    /// p. ej. el nombre del sistema tendido bajo su límite). Mientras dura la captura, cada capa con transformación
    /// no afín se oculta y en su mismo lugar del árbol se pone una capa con su imagen ya proyectada.
    private static func flatten3D(_ root: CALayer, scale: CGFloat) -> [() -> Void] {
        var undo: [() -> Void] = []
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        func visit(_ l: CALayer) {
            if !CATransform3DIsAffine(l.transform), !l.isHidden, let sup = l.superlayer {
                if let tmp = projected(l, scale: scale) {
                    sup.insertSublayer(tmp, above: l)
                    l.isHidden = true
                    undo.append { tmp.removeFromSuperlayer(); l.isHidden = false }
                }
                return
            }
            l.sublayers?.forEach(visit)
        }
        visit(root)
        CATransaction.commit()
        return undo
    }

    /// Imagen de la capa (sin su transformación) proyectada con su matriz 4×4, como capa hermana en coordenadas del padre.
    private static func projected(_ l: CALayer, scale: CGFloat) -> CALayer? {
        let b = l.bounds
        guard b.width > 0, b.height > 0, b.width * b.height < 16_000_000 else { return nil }
        // 1. La capa plana, en sus propias coordenadas
        let w = Int((b.width * scale).rounded(.up)), h = Int((b.height * scale).rounded(.up))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -b.minX, y: -b.minY)
        l.render(in: ctx)
        guard let flat = ctx.makeImage() else { return nil }
        // 2. Esquinas proyectadas en coordenadas del padre (convención de fila de Core Animation + división por w)
        let t = l.transform
        let ax = b.minX + l.anchorPoint.x * b.width, ay = b.minY + l.anchorPoint.y * b.height
        func project(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let vx = x - ax, vy = y - ay, vz = -l.anchorPointZ
            let px = vx * t.m11 + vy * t.m21 + vz * t.m31 + t.m41
            let py = vx * t.m12 + vy * t.m22 + vz * t.m32 + t.m42
            let pw = vx * t.m14 + vy * t.m24 + vz * t.m34 + t.m44
            return CGPoint(x: l.position.x + px / pw, y: l.position.y + py / pw)
        }
        let q00 = project(b.minX, b.minY), q10 = project(b.maxX, b.minY)
        let q01 = project(b.minX, b.maxY), q11 = project(b.maxX, b.maxY)
        let xs = [q00.x, q10.x, q01.x, q11.x], ys = [q00.y, q10.y, q01.y, q11.y]
        let bb = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!).integral
        guard bb.width > 0, bb.height > 0, bb.width * bb.height < 16_000_000 else { return nil }
        // 3. Deformar con Core Image (origen abajo a la izquierda, igual que el contexto de render(in:)). En una jerarquía
        //    volteada (y hacia abajo) la fila de arriba de la imagen de la capa nueva va en bb.minY.
        let down = l.contentsAreFlipped()
        func ci(_ q: CGPoint) -> CIVector {
            CIVector(x: (q.x - bb.minX) * scale, y: (down ? bb.maxY - q.y : q.y - bb.minY) * scale)
        }
        let f = CIFilter(name: "CIPerspectiveTransform")!
        f.setValue(CIImage(cgImage: flat), forKey: kCIInputImageKey)
        f.setValue(ci(q00), forKey: "inputBottomLeft")
        f.setValue(ci(q10), forKey: "inputBottomRight")
        f.setValue(ci(q01), forKey: "inputTopLeft")
        f.setValue(ci(q11), forKey: "inputTopRight")
        let out = CGRect(x: 0, y: 0, width: bb.width * scale, height: bb.height * scale)
        guard let img = f.outputImage, let cg = ciContext.createCGImage(img, from: out) else { return nil }
        let tmp = CALayer()
        tmp.frame = bb
        tmp.contentsScale = scale
        tmp.contents = cg
        tmp.contentsGravity = .resize
        tmp.opacity = l.opacity
        tmp.zPosition = l.zPosition
        return tmp
    }

    /// Un solo contexto de Core Image para todas las capas proyectadas (crearlo en cada una es caro).
    private static let ciContext = CIContext()

    private static func metalViews(in v: NSView) -> [MTKView] {
        if let m = v as? MTKView { return [m] }
        return v.subviews.flatMap(metalViews)
    }

    private static func sceneViews(in v: NSView) -> [SCNView] {
        if let s = v as? SCNView { return [s] }
        return v.subviews.flatMap(sceneViews)
    }
}
