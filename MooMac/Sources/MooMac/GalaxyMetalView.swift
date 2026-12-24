import AppKit
import Metal
import MetalKit
import SwiftUI

// MARK: - Objetivo bajo el cursor (popups con retardo de 0,5 s en GalaxyMapExtras)

enum GalaxyHoverTarget: Equatable {
    case planet(Int)
    case star(Int)
    case warpgate(starId: Int, warpgateId: Int)
    /// Estructura de la Space Factory (GalaxyMapExtras.swift: MapObjects).
    case development(Int)
    /// Marca de una flota (la primera de las que comparten marca).
    case fleet(Int)
    /// Anomalía espacial (MapAnomalies).
    case anomaly(Int)
}

// MARK: - Shared Camera State (Metal <-> SwiftUI Retina Labels)

@MainActor
final class GalaxyCamera: ObservableObject {
    @Published var center = SIMD2<Float>(0, 0)
    @Published var zoom: Float = 12.0 { // points per world unit (eje X; eje Y usa GalaxyLayout.tilt)
        didSet { syncSystemFleetView() }
    }
    @Published var viewportSize = CGSize(width: 1000, height: 700) { didSet { if viewportSize != oldValue { refit() } } }
    @Published var hoveredStarId: Int?
    @Published var hoverTarget: GalaxyHoverTarget?
    @Published var hoverScreenPoint: CGPoint?
    /// Nodo al que viajaría la flota propia elegida con un clic aquí: lleva el selector (GalaxyFleetsOverlay).
    @Published var destinationNodeId: Int?
    /// Últimos objetos elegidos, que GalaxyPicker suelta con algo de resistencia para que la selección no parpadee.
    var pickKey: String?, destinationKey: String?
    /// Estructura de la Space Factory abierta en el mapa para inspeccionar o desguazar (SWFPlanetBuildingInfo).
    @Published var inspectedDevelopmentId: Int?
    /// Anillo de población o producción bajo el cursor en el mapa galáctico (PlanetColonyInfo).
    @Published var hoveredColonyRing: ColonyWidgetHover?
    /// Zoom con que se ajustó la galaxia completa (zr = zoom / fitZoom).
    @Published var fitZoom: Float = 12.0 {
        didSet { syncSystemFleetView() }
    }

    /// Encuadre de la galaxia entera en el tamaño actual de la ventana: límite y centro al alejarse.
    private var home: (center: SIMD2<Float>, zoom: Float)?
    private var homeStars: [StarSummary] = []
    private func refit() {
        guard !homeStars.isEmpty, viewportSize.width > 50, viewportSize.height > 50 else { return }
        home = fitted(stars: homeStars, in: viewportSize)
    }

    private func syncSystemFleetView() {
        FleetMotion.shared.setSystemFleetView(GalaxyLayout.isSystemFleetView(zoom: zoom, fitZoom: fitZoom))
    }
    /// Zoom de la vista de sistema (con geometría real 1:1, R=0,85 mide ~306 px de radio horizontal).
    nonisolated static let systemZoom: Float = 360
    static let maxZoom: Float = 680   // un paso de rueda más que antes (480)
    /// El zoom más cercano con el territorio y los destinos a la vista (en `zEff`).
    static let orderZoom: Float = 50

    // MARK: Movimiento, una vez por refresco
    // Arrastre, bordes, zoom y vuelos se aplican al ritmo de la pantalla. Con los eventos del mouse o un Timer caían a veces dos
    // cambios en un mismo refresco: SwiftUI mostraba el último y las capas Metal lo dejaban para el siguiente, y todo temblaba.
    /// Vista del mapa, que da el ritmo.
    weak var view: NSView? {
        didSet {
            // El display link de una vista que se fue no vuelve a llamar: sin esto la cámara quedaría sin movimiento
            guard view !== oldValue, link != nil else { return }
            link?.invalidate(); link = nil
            if view != nil { startMotion() }
        }
    }
    private var link: CADisplayLink?
    private var ticker: Timer?
    private var pendingPan = SIMD2<Float>(0, 0)
    private var lastMotion: CFTimeInterval = 0
    private var zoomStep: (() -> Void)?
    private var flyStep: (() -> Void)?

    private func startMotion() {
        lastMotion = CACurrentMediaTime()
        guard link == nil, ticker == nil else { return }
        // Tapada o con la captura sin pantalla no hay refrescos: un Timer
        if let view, view.window?.occlusionState.contains(.visible) == true, !HeadlessCapture.enabled {
            let l = view.displayLink(target: self, selector: #selector(motionFrame))
            let cap = Float(MooPrefs.frameRateCap)
            l.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, cap), maximum: cap, preferred: cap)
            l.add(to: .main, forMode: .common)
            link = l
        } else {
            let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.motionFrame() } }
            RunLoop.main.add(t, forMode: .common)
            ticker = t
        }
    }

    @objc private func motionFrame() {
        if pendingPan != .zero {
            // Pasos de píxeles enteros: lo que SwiftUI ajusta a la grilla y lo que Metal no, se mueven igual
            let d = snapped(pendingPan)
            pendingPan -= d
            if d != .zero { center -= SIMD2(d.x / zoom, d.y / (zoom * GalaxyLayout.tilt)) }
        }
        zoomStep?()
        flyStep?()
        let now = CACurrentMediaTime()
        if zoomStep != nil || flyStep != nil { lastMotion = now }
        if now - lastMotion > 0.5 {
            link?.invalidate(); link = nil
            ticker?.invalidate(); ticker = nil
        }
    }

    /// Redondea puntos de pantalla a píxeles.
    private func snapped(_ p: SIMD2<Float>) -> SIMD2<Float> {
        let s = Float(view?.window?.backingScaleFactor ?? 2)
        return (p * s).rounded(.toNearestOrAwayFromZero) / s
    }

    /// Corre el mapa lo que se movió el mouse, en puntos.
    func drag(_ dx: CGFloat, _ dy: CGFloat) {
        clearHover()
        stopZoom()
        flyStep = nil; panTarget = nil   // el arrastre corta el vuelo en curso
        pendingPan += SIMD2(Float(dx), Float(dy))
        startMotion()
    }

    /// Destino del desplazamiento con flechas en curso.
    private var panTarget: SIMD2<Float>?

    // MARK: Zoom de rueda y pellizco
    // El original (GalaxyCamera.Zoom) mueve un targetZoom por paso de rueda y la cámara lo alcanza con
    // zoomSmoothness = 98 (9,8 % de la distancia por cuadro a 60 fps); además salta de la galaxia a la vista de sistema
    // con un solo paso (barrera altZoom). Aquí el zoom es continuo, pero cada paso es ~2,9 veces más largo que antes
    // (ln 0,35 por línea, ×1,42; antes ln 0,12, ×1,127) y se suaviza hacia el objetivo.
    /// ln del zoom por línea de rueda de mouse (antes 0,12).
    static let wheelStep: Float = 0.35
    /// ln del zoom por punto de desplazamiento preciso del trackpad (antes 0,015).
    static let preciseStep: Float = 0.04
    /// ln del zoom por unidad de magnificación del pellizco (antes no había pellizco).
    static let pinchStep: Float = 2.2
    /// Tope por evento, para que una rueda acelerada no salte de la galaxia a un planeta de un golpe.
    static let maxStepPerEvent: Float = 1.2
    /// Fracción del camino que recorre el suavizado por cuadro de 60 fps (el original usa 0,098; aquí algo más vivo).
    static let zoomSmoothing: Float = 0.22

    private var zoomTarget: Float?
    private var zoomAnchor: (world: SIMD2<Float>, screen: CGPoint)?

    /// Zoom final del gesto en curso (o el actual si no hay ninguno).
    var settledZoom: Float { zoomTarget ?? zoom }
    /// Centro final del gesto en curso (el punto bajo el cursor queda fijo).
    var settledCenter: SIMD2<Float> {
        guard let z = zoomTarget, let a = zoomAnchor else { return center }
        return centerKeeping(a.world, at: a.screen, zoom: z)
    }

    private func centerKeeping(_ world: SIMD2<Float>, at pt: CGPoint, zoom z: Float) -> SIMD2<Float> {
        SIMD2<Float>(world.x - (Float(pt.x) - Float(viewportSize.width) * 0.5) / z,
                     world.y + (Float(pt.y) - Float(viewportSize.height) * 0.5) / (z * GalaxyLayout.tilt))
    }

    /// Acerca o aleja `ln` (logaritmo del factor) dejando fijo el punto del mapa bajo `pt`.
    /// smooth: la rueda del mouse se suaviza como en el original; el trackpad ya llega suave y se aplica al tiro.
    func zoom(by ln: Float, at pt: CGPoint, smooth: Bool) {
        flyStep = nil; panTarget = nil
        let step = max(-Self.maxStepPerEvent, min(Self.maxStepPerEvent, ln))
        // Hasta que cabe la galaxia; si ya estaba más lejos (encuadre con el panel de flota), no se acerca de golpe
        let target = max(min((home?.zoom ?? fitZoom) * 0.9, settledZoom), min(Self.maxZoom, settledZoom * exp(step)))
        let anchor = screenToWorld(pt)
        guard smooth, !MooAnim.disabled() else {
            stopZoom()
            let before = zoom
            zoom = target
            center = centerKeeping(anchor, at: pt, zoom: target)
            pullHome(from: before)
            return
        }
        zoomAnchor = (anchor, pt)
        zoomTarget = target
        guard zoomStep == nil else { return }
        var last = CACurrentMediaTime()
        zoomStep = { [weak self] in
            guard let self, let target = self.zoomTarget, let a = self.zoomAnchor else { self?.stopZoom(); return }
            let now = CACurrentMediaTime()
            let k = 1 - pow(1 - Self.zoomSmoothing, Float(now - last) * 60)
            last = now
            let lz = log(self.zoom) + (log(target) - log(self.zoom)) * k
            let done = abs(log(target) - lz) < 0.002, before = self.zoom
            self.zoom = done ? target : exp(lz)
            self.center = self.centerKeeping(a.world, at: a.screen, zoom: self.zoom)
            self.pullHome(from: before)
            self.zoomAnchor = (self.screenToWorld(a.screen), a.screen)
            if done { self.stopZoom() }
        }
        startMotion()
    }

    /// Al alejarse hasta ver la galaxia entera, el centro se acerca al de la galaxia, corrido si la lista de novedades está abierta.
    private func pullHome(from before: Float) {
        guard zoom < before, let home, zoom < home.zoom * 1.6 else { return }
        let ui = Float(GalaxyLayout.uiScale(for: viewportSize)), list: Float = NewsState.shared.popupHeight > 0 ? 193 * ui / zoom : 0
        center += (home.center + SIMD2(list, 0) - center) * (1 - pow(zoom / min(before, home.zoom * 1.6), 6))
    }

    /// Corta el suavizado donde va (al arrastrar el mapa o volar a otro punto).
    func stopZoom() {
        zoomStep = nil
        zoomTarget = nil
        zoomAnchor = nil
    }

    func clearHover() {
        if hoverTarget != nil { hoverTarget = nil }
        if hoverScreenPoint != nil { hoverScreenPoint = nil }
        if hoveredStarId != nil { hoveredStarId = nil }
        if hoveredColonyRing != nil { hoveredColonyRing = nil }
        if destinationNodeId != nil { destinationNodeId = nil }
        pickKey = nil
        destinationKey = nil
    }

    /// Vuela suavemente hacia un punto y zoom. La duración se divide por CAMERA FLY-TO SPEED (Options ▸ GAMEPLAY); con
    /// KEEP ZOOM ON FOCUS (MaintainZoomDuringCameraMove) los enfoques (avisos, flotas, sistema centrado) conservan el zoom.
    /// `focus: false` = un acercamiento pedido a propósito (clic en una estrella), que siempre cambia el zoom.
    func fly(to target: SIMD2<Float>, zoom requestedZoom: Float, duration requestedDuration: Double = 0.55, focus: Bool = true) {
        flyStep = nil
        pendingPan = .zero
        panTarget = nil
        let targetZoom = focus && MooPrefs.keepZoomOnFocus ? settledZoom : requestedZoom
        let duration = max(0.05, requestedDuration / MooPrefs.cameraFlySpeed)
        stopZoom()
        let c0 = center, z0 = zoom
        let start = CACurrentMediaTime()
        flyStep = { [weak self] in
            guard let self else { return }
            let k = Float(min(1, (CACurrentMediaTime() - start) / duration))
            let e = k < 0.5 ? 4 * k * k * k : 1 - pow(-2 * k + 2, 3) / 2
            if targetZoom == z0 {
                let toPx = SIMD2(z0, z0 * GalaxyLayout.tilt)
                self.center = c0 + self.snapped((target - c0) * e * toPx) / toPx
            } else {
                // interpolación logarítmica del zoom para que el acercamiento se sienta uniforme
                self.zoom = exp(log(z0) + (log(targetZoom) - log(z0)) * e)
                self.center = c0 + (target - c0) * e
            }
            if k >= 1 { self.flyStep = nil; self.panTarget = nil }
        }
        startMotion()
    }

    /// Flechas: un octavo de la ventana por pulsación, encadenadas si la tecla sigue apretada.
    func pan(_ x: Float, _ y: Float) {
        let step = Float(min(viewportSize.width, viewportSize.height)) / 8 / zoom
        let from = panTarget ?? center
        let to = from + SIMD2<Float>(x * step, -y * step / GalaxyLayout.tilt)
        fly(to: to, zoom: settledZoom, duration: 0.18, focus: false)
        panTarget = to
    }

    /// + y −, Page Up y Page Down: un paso de rueda sobre el centro de la ventana.
    func step(_ direction: Float) {
        zoom(by: direction * Self.wheelStep, at: CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2), smooth: true)
    }

    func fit(stars: [StarSummary], in size: CGSize) {
        guard !stars.isEmpty, size.width > 50, size.height > 50 else { return }
        let f = fitted(stars: stars, in: size)
        center = f.center
        zoom = f.zoom
        fitZoom = f.zoom
        home = f
        homeStars = stars
    }

    /// Toda la galaxia sin estrellas bajo el panel de la flota: corre el centro lo mínimo y achica solo si no alcanza.
    func fittedClear(stars: [StarSummary], in size: CGSize) -> (center: SIMD2<Float>, zoom: Float) {
        let f = fitted(stars: stars, in: size), ui = GalaxyLayout.uiScale(for: size)
        let covered = FleetControlPanel.covered(size, ui: ui)
        guard !covered.isEmpty else { return f }
        let reach = 34 * ui   // radio del clic en una estrella más 12 pt
        let area = CGRect(origin: .zero, size: size).insetBy(dx: reach, dy: reach).divided(atDistance: Moo.topBarHeight * ui, from: .minYEdge).remainder
        for k in stride(from: Float(1), through: 0.6, by: -0.05) {
            let z = f.zoom * k
            let pts = stars.map { CGPoint(x: size.width / 2 + CGFloat(($0.x - f.center.x) * z), y: size.height / 2 - CGFloat(($0.y - f.center.y) * z * GalaxyLayout.tilt)) }
            var best: (dx: CGFloat, dy: CGFloat)?
            for dx in stride(from: 0, through: size.width / 2, by: 8 * ui) {
                for dy in stride(from: 0, through: size.height / 2, by: 8 * ui) where hypot(dx, dy) < best.map({ hypot($0.dx, $0.dy) }) ?? .infinity {
                    if pts.allSatisfy({ p in
                        let q = CGPoint(x: p.x + dx, y: p.y - dy)
                        return area.contains(q) && !covered.contains { $0.insetBy(dx: -reach, dy: -reach).contains(q) }
                    }) { best = (dx, dy) }
                }
            }
            if let best { return (f.center + SIMD2(-Float(best.dx) / z, -Float(best.dy) / (z * GalaxyLayout.tilt)), z) }
        }
        return f
    }

    /// Centro y zoom con toda la galaxia a la vista.
    func fitted(stars: [StarSummary], in size: CGSize) -> (center: SIMD2<Float>, zoom: Float) {
        var minX = Float.greatestFiniteMagnitude
        var maxX = -Float.greatestFiniteMagnitude
        var minY = Float.greatestFiniteMagnitude
        var maxY = -Float.greatestFiniteMagnitude
        for s in stars {
            minX = min(minX, s.x)
            maxX = max(maxX, s.x)
            minY = min(minY, s.y)
            maxY = max(maxY, s.y)
        }
        let spanX = max(maxX - minX, 20)
        let spanY = max(maxY - minY, 20)
        let fitX = Float(size.width * 0.80) / spanX
        let fitY = Float(size.height * 0.78) / (spanY * GalaxyLayout.tilt)
        return (SIMD2<Float>((minX + maxX) * 0.5, (minY + maxY) * 0.5), max(2.0, min(60.0, min(fitX, fitY))))
    }

    func worldToScreen(_ world: SIMD2<Float>) -> CGPoint {
        let sx = Float(viewportSize.width) * 0.5 + (world.x - center.x) * zoom
        let sy = Float(viewportSize.height) * 0.5 - (world.y - center.y) * zoom * GalaxyLayout.tilt
        return CGPoint(x: CGFloat(sx), y: CGFloat(sy))
    }

    func screenToWorld(_ pt: CGPoint) -> SIMD2<Float> {
        let wx = center.x + (Float(pt.x) - Float(viewportSize.width) * 0.5) / zoom
        let wy = center.y - (Float(pt.y) - Float(viewportSize.height) * 0.5) / (zoom * GalaxyLayout.tilt)
        return SIMD2<Float>(wx, wy)
    }
}

// MARK: - Metal Vertex / Uniform Structures

private struct CameraUniforms {
    var center: SIMD2<Float>
    var viewport: SIMD2<Float>
    var zoom: Float
    var time: Float
    var fitZoom: Float = 12
    var dash: Float = 0          // periodo en px de las rutas punteadas
    var galaxyCenter: SIMD2<Float> = .zero
    var galaxySpan: Float = 60
    var yTilt: Float = GalaxyLayout.tilt
    var dashMix: Float = 0       // 0 = continuas (galaxia y zoom medio), 1 = punteadas (vista de sistema)
    var nebAspect: Float = 1     // ancho/alto de la nebulosa fotográfica
    var nebGain: Float = 1       // normaliza el brillo medio de la nebulosa elegida
    var laneFlow: Float = 0      // desplazamiento (pt) del flujo de luz de las rutas
    var laneAmp: Float = 0       // 0 = rutas quietas (animaciones apagadas); 1 = flujo sutil
    var nebBright: Float = 0.6   // Options ▸ DISPLAY ▸ GALAXY BACKGROUND BRIGHTNESS (0,2–1,2)
}

private struct LaneVertex {
    var pos: SIMD2<Float>        // posición en mundo
    var offsetPx: SIMD2<Float>   // desplazamiento perpendicular en puntos de pantalla (grosor)
    var alongPx: Float           // distancia recorrida en puntos de pantalla (para punteado uniforme)
    var across: Float            // -1 ... +1 a través del ancho de la ruta (antialiasing suave)
    var dots: Float = 0          // > 0: hilera de puntos redondos; periodo medido en medios anchos (rutas que aún no se pueden cruzar)
    var color: SIMD4<Float>
}

private struct DiscInstance {
    var worldPos: SIMD2<Float>
    var radiusPx: Float
    var kind: Float       // 0 = soft halo, 1 = estrella, 2 = ring, 3 = wormhole, 4 = fleet diamond, 5 = punto de salto, 6 = agujero negro
    var color: SIMD4<Float>
    /// Estrellas: radio de la esfera respecto al del cuadro, semilla, contraste de la superficie y franjas (enanas marrones)
    var sun = SIMD4<Float>(0, 0, 0, 0)
}

// MARK: - Inline Metal Shaders (compiled at startup, no Xcode .metallib needed)

private let galaxyShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct CameraUniforms {
    float2 center;
    float2 viewport;
    float zoom;
    float time;
    float fitZoom;
    float dash;
    float2 galaxyCenter;
    float galaxySpan;
    float yTilt;
    float dashMix;
    float nebAspect;
    float nebGain;
    float laneFlow;
    float laneAmp;
    float nebBright;
};

struct BgOut {
    float4 position [[position]];
    float2 uv;
};

static float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static float noise2d(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

vertex BgOut bg_vertex(uint vid [[vertex_id]]) {
    float2 corners[6] = {
        float2(-1.0, -1.0), float2(1.0, -1.0), float2(-1.0, 1.0),
        float2(-1.0,  1.0), float2(1.0, -1.0), float2( 1.0, 1.0)
    };
    BgOut out;
    out.position = float4(corners[vid], 0.0, 1.0);
    out.uv = corners[vid] * 0.5 + 0.5;
    return out;
}

fragment float4 bg_fragment(BgOut in [[stage_in]],
                            constant CameraUniforms& u [[buffer(0)]],
                            texture2d<float> nebTex [[texture(0)]]) {
    constexpr sampler mir(address::mirrored_repeat, filter::linear, mip_filter::linear);
    float2 px = in.uv * u.viewport;                       // origen abajo-izquierda, en puntos
    float zr = u.zoom / max(u.fitZoom, 0.001);            // 1 = galaxia completa
    float vh = u.viewport.y;
    float2 rel = (px - u.viewport * 0.5) / vh;

    // Base azul profundo como el juego
    float3 col = mix(float3(0.050, 0.070, 0.165), float3(0.016, 0.020, 0.055), smoothstep(0.0, 0.95, length(rel)));

    // Nebulosa fotográfica de la partida (NASA/ESA/ESO): brillo normalizado, desaturada y con las
    // zonas claras comprimidas para que rutas, nombres y flotas se lean; paralaje lento con la cámara
    float2 nOff = (u.center - u.galaxyCenter) / max(u.galaxySpan, 1.0) * float2(0.12, -0.12);
    float2 nebUV = float2(rel.x / u.nebAspect, -rel.y) * 0.62 + 0.5 + nOff;
    float3 neb = nebTex.sample(mir, nebUV).rgb * u.nebGain;
    neb = mix(float3(dot(neb, float3(0.299, 0.587, 0.114))), neb, 0.82);
    neb = pow(max(neb, 0.0), 1.5) * 0.6;
    neb = neb / (1.0 + neb * 0.6);
    // En vista de sistema se atenúa: ahí se suma el resplandor azul y el nombre gris grande debe leerse.
    // Umbral propio, independiente de GalaxyLayout.systemBlend (2,6–4,1, cambio de íconos de flota). Antes 6–14: la
    // neblina llegaba 2,5 pasos de rueda más tarde (×1,42 cada uno, GalaxyCamera.wheelStep).
    float sys = smoothstep(2.5, 5.8, zr);
    // ×0.6 por defecto: a la intensidad completa distrae; se cambia con la opción
    // GALAXY BACKGROUND BRIGHTNESS (nebBright, 0,2–1,2)
    col = col * 0.35 + neb * u.nebBright * (1.0 - 0.4 * sys);

    // Vista de sistema: resplandor azul sutil alrededor del centro
    float d2 = dot(rel, rel);
    col += float3(0.04, 0.10, 0.28) * exp(-d2 * 2.6) * sys;
    col += float3(0.06, 0.12, 0.30) * exp(-d2 * 10.0) * sys * 0.45;

    // Estrellas de fondo procedurales (dos capas con paralaje)
    for (int layer = 0; layer < 2; layer++) {
        float scale = (layer == 0) ? 90.0 : 170.0;
        float parallax = (layer == 0) ? 0.12 : 0.22;
        float2 sp = in.uv * scale + u.center * parallax * 0.04;
        float2 cell = floor(sp);
        float2 f = fract(sp) - 0.5;
        float h = hash21(cell + float(layer) * 71.0);
        if (h > 0.965) {
            float2 jitter = float2(hash21(cell + 19.1), hash21(cell + 43.7)) - 0.5;
            float dist = length(f - jitter * 0.65);
            float twinkle = 0.78 + 0.22 * sin(u.time * (1.2 + h * 2.0) + h * 40.0);
            float starGlow = exp(-dist * dist * 55.0) * twinkle * (layer == 0 ? 0.45 : 0.28);
            float3 tint = mix(float3(0.75, 0.85, 1.0), float3(1.0, 0.90, 0.75), fract(h * 17.3));
            col += tint * starGlow;
        }
    }

    // Viñeta
    col *= 1.0 - d2 * 0.35;
    return float4(col, 1.0);
}

struct LaneVertex {
    float2 pos;
    float2 offsetPx;
    float alongPx;
    float across;
    float dots;
    float4 color;
};

struct LaneOut {
    float4 position [[position]];
    float4 color;
    float alongPx;
    float across;
    float dots [[flat]];
};

vertex LaneOut lane_vertex(const device LaneVertex* verts [[buffer(0)]],
                           constant CameraUniforms& u [[buffer(1)]],
                           uint vid [[vertex_id]]) {
    LaneVertex v = verts[vid];
    float2 screen = float2((v.pos.x - u.center.x) * u.zoom,
                           (v.pos.y - u.center.y) * u.zoom * u.yTilt) + v.offsetPx;
    float2 ndc = float2(screen.x / (u.viewport.x * 0.5),
                        screen.y / (u.viewport.y * 0.5));
    LaneOut out;
    out.position = float4(ndc, 0.0, 1.0);
    out.color = v.color;
    out.alongPx = v.alongPx;
    out.across = v.across;
    out.dots = v.dots;
    return out;
}

fragment float4 lane_fragment(LaneOut in [[stage_in]], constant CameraUniforms& u [[buffer(0)]]) {
    if (in.dots > 0.0) {
        float x = (fract(in.alongPx) - 0.5) * in.dots;
        float a = in.color.a * smoothstep(1.0, 0.55, length(float2(x, in.across)));
        if (a < 0.004) discard_fragment();
        return float4(in.color.rgb, a);
    }
    float edge = smoothstep(1.0, 0.22, abs(in.across));
    float alpha = in.color.a * edge;
    float3 rgb = in.color.rgb;
    // Animación sutil de las rutas (laneAmp = 0 la apaga): los puntos de la ruta punteada avanzan despacio y pasan
    // pulsos suaves de luz de un extremo al otro, como el scroll de la textura de WarpNodeLine del original.
    if (u.dashMix > 0.001 && u.dash > 0.5) {
        float ph = fract((in.alongPx - u.laneFlow * 0.5) / u.dash);
        float dashMask = smoothstep(0.0, 0.09, ph) * (1.0 - smoothstep(0.42, 0.52, ph));
        alpha *= mix(1.0, dashMask, u.dashMix);
    }
    if (u.laneAmp > 0.001 && u.dash > 0.5) {
        float pulse = pow(0.5 + 0.5 * sin(6.2831853 * (in.alongPx - u.laneFlow) / (u.dash * 8.0)), 3.0);
        alpha *= 1.0 + 0.45 * u.laneAmp * pulse;
        rgb = mix(rgb, float3(1.0), 0.22 * u.laneAmp * pulse);
    }
    if (alpha < 0.004) discard_fragment();
    return float4(rgb, alpha);
}

struct DiscInstance {
    float2 worldPos;
    float radiusPx;
    float kind;
    float4 color;
    float4 sun;
};

struct DiscOut {
    float4 position [[position]];
    float2 localUV;
    float4 color;
    float kind;
    float time;
    float laneAmp;
    float4 sun [[flat]];
    float px [[flat]];
};

vertex DiscOut disc_vertex(const device DiscInstance* instances [[buffer(0)]],
                           constant CameraUniforms& u [[buffer(1)]],
                           uint vid [[vertex_id]],
                           uint iid [[instance_id]]) {
    float2 quad[6] = {
        float2(-1.0, -1.0), float2(1.0, -1.0), float2(-1.0, 1.0),
        float2(-1.0,  1.0), float2(1.0, -1.0), float2( 1.0, 1.0)
    };
    DiscInstance inst = instances[iid];
    float2 q = quad[vid];
    float2 screenCenter = float2((inst.worldPos.x - u.center.x) * u.zoom,
                                 (inst.worldPos.y - u.center.y) * u.zoom * u.yTilt);
    float2 screenPos = screenCenter + q * inst.radiusPx;
    float2 ndc = float2(screenPos.x / (u.viewport.x * 0.5),
                        screenPos.y / (u.viewport.y * 0.5));
    DiscOut out;
    out.position = float4(ndc, 0.0, 1.0);
    out.localUV = q;
    out.color = inst.color;
    out.kind = inst.kind;
    out.time = u.time;
    out.laneAmp = u.laneAmp;
    out.sun = inst.sun;
    out.px = inst.radiusPx;
    return out;
}

// Estrella de cerca: la superficie real del Sol (STEREO/SDO) teñida con el color de la estrella, y su corona (SDO)
static float4 sun_color(DiscOut in, texture2d<float> face, texture2d<float> crown) {
    constexpr sampler wrap(address::repeat, filter::linear, mip_filter::linear, max_anisotropy(8));
    constexpr sampler polar(s_address::repeat, t_address::clamp_to_edge, filter::linear);
    float2 d = in.localUV / in.sun.x;
    float rho = length(d), seed = in.sun.y;
    float t = in.laneAmp > 0.0 ? in.time : 0.0;
    float3 tint = in.color.rgb;
    float3 hot = pow(tint, float3(0.32));
    float pale = smoothstep(0.6, 0.9, min(tint.r, tint.b));
    float3 deep = mix(tint * tint * float3(0.66, 0.46, 0.46), tint * float3(0.62, 0.72, 0.90), pale);

    // Corona: rayos reales estirados hacia afuera, con el brillo cayendo hasta el borde del cuadro
    float h = max(rho - 1.0, 0.0), reach = 1.0 / in.sun.x - 1.0;
    float ang = atan2(d.y, d.x) / 6.2831853 + seed;
    float ray = crown.sample(polar, float2(ang + t * 0.003, clamp(h / 1.5, 0.0, 1.0)), level(0.0)).r;
    float glow = (0.62 * exp(-h * 3.6) + 0.26 * exp(-h * 1.3)) * mix(0.75, 0.35 + ray * 1.3, smoothstep(0.02, 0.35, h));
    glow *= 1.0 - smoothstep(0.55, 1.0, h / reach);
    glow *= in.sun.w > 0.5 ? 0.6 : 1.0;
    float4 aura = float4(mix(tint, hot, exp(-h * 9.0) * 0.8), clamp(glow, 0.0, 1.0));
    float aa = fwidth(rho);
    if (rho > 1.0 + aa) { return aura; }

    float nz = sqrt(max(0.0, 1.0 - rho * rho));
    float lon = atan2(d.x, nz) / 6.2831853 + seed + t * 0.0125, lat = 0.5 - asin(clamp(d.y, -1.0, 1.0)) / 3.14159265;
    float2 st = in.sun.w > 0.5 ? float2(lon * 0.25, lat * 1.0) : float2(lon, lat);
    float2 cont = float2(asin(clamp(d.x, -1.0, 1.0)) / 6.2831853, lat);   // continuo en el borde: solo para elegir el nivel de detalle
    float2 gx = dfdx(cont), gy = dfdy(cont);
    float v = face.sample(wrap, st, gradient2d(gx, gy)).r;
    float wide = face.sample(wrap, st * 0.5 + 0.31, level(4.0)).r;
    // La granulación hierve despacio: dos muestras que se deslizan y se relevan
    float v2 = face.sample(wrap, st * 2.0 + float2(t * 0.0009, 0.37), gradient2d(gx * 2.0, gy * 2.0)).r;
    v = mix(v, v2, 0.30 + 0.12 * sin(t * 0.35 + wide * 9.0));
    if (in.sun.w > 0.5) { v = mix(v, 0.5 + 0.32 * sin(lat * 46.0 + wide * 7.0), 0.55); }
    v = clamp(0.56 + (v - 0.42) * in.sun.z + (wide - 0.42) * in.sun.z * 0.9, 0.0, 1.0);
    float3 col = v < 0.5 ? mix(deep, tint, v * 2.0) : mix(tint, hot, (v - 0.5) * 2.0);
    col *= 0.68 + 0.44 * pow(nz, 0.55);                                   // el borde se oscurece…
    col += tint * pow(1.0 - nz, 5.0) * 0.55;                              // …salvo el filo, donde asoma la corona
    col = mix(col, hot, 0.26 * nz * nz);
    return mix(float4(min(col, 1.0), 1.0), aura, smoothstep(1.0 - aa, 1.0 + aa, rho));
}

// Agujero negro: cada píxel sigue un rayo de luz curvado por la gravedad (Schwarzschild, radio del horizonte = 1) y suma el
// disco cada vez que lo cruza; por eso el borde de atrás se ve doblado por encima y por debajo de la sombra.
static float4 black_hole(DiscOut in) {
    const float span = 9.0, inner = 2.15, outer = 8.4;
    float t = in.laneAmp > 0.0 ? in.time : 0.0;
    float roll = -0.32, c = cos(roll), s = sin(roll);
    float2 q = float2(in.localUV.x * c - in.localUV.y * s, in.localUV.x * s + in.localUV.y * c) * span;
    float3 p = float3(q, 14.0), v = float3(0.0, 0.0, -1.0);
    const float3 n = float3(0.0, 0.978, 0.208), ax = float3(1.0, 0.0, 0.0), ay = cross(n, ax);   // disco casi de canto
    float h2 = length_squared(cross(p, v));
    float3 light = float3(0.0);
    float through = 1.0;
    bool gone = false;
    float side = dot(p, n), closest = 99.0;
    for (int i = 0; i < 90; i++) {
        float r2 = dot(p, p), r = sqrt(r2);
        closest = min(closest, r);
        if (r < 1.02) { gone = true; break; }
        if (r > 15.0 && dot(p, v) > 0.0) { break; }
        float dt = clamp(r * 0.13, 0.05, 1.0);
        v += -1.5 * h2 * p / (r2 * r2 * r) * dt;
        float3 next = p + v * dt;
        float ns = dot(next, n);
        if (ns * side < 0.0) {
            float3 hit = mix(p, next, side / (side - ns));
            float rad = length(hit);
            if (rad > inner && rad < outer) {
                float a = atan2(dot(hit, ay), dot(hit, ax));
                // Lo de adentro gira más rápido y con el tiempo el dibujo se enrollaría hasta ser ruido: dos copias que se
                // desenrollan por turnos, cada una invisible cuando vuelve a empezar
                float w = 1.12 / pow(rad, 1.5), swirl = noise2d(float2(rad * 3.2, 40.0)) * 0.35;
                for (int c2 = 0; c2 < 2; c2++) {
                    float f = fract(t / 24.0 + float(c2) * 0.5);
                    float spin = a - (f - 0.5) * 24.0 * w + float(c2) * 2.4;
                    swirl += noise2d(float2(rad * 1.7 + 3.0, (cos(spin + rad * 0.5) + 1.0) * 3.0)) * 0.65 * (1.0 - abs(2.0 * f - 1.0));
                }
                float heat = pow(inner / rad, 1.35);
                float edge = smoothstep(inner, inner + 0.35, rad) * (1.0 - smoothstep(outer * 0.55, outer, rad));
                float beam = pow(1.0 + 0.42 * dot(normalize(cross(n, hit)), float3(-1.0, 0.0, 0.0)) * sqrt(inner / rad), 3.0);   // el lado que se acerca brilla más
                float glow = edge * heat * (0.35 + 1.1 * swirl) * beam;
                float3 tone = mix(float3(0.85, 0.20, 0.03), mix(float3(1.0, 0.56, 0.16), float3(1.0, 0.94, 0.80), smoothstep(0.5, 1.3, glow)), smoothstep(0.05, 0.6, glow));
                float a1 = clamp(glow * 2.2, 0.0, 0.94);
                light += tone * min(glow * 1.9, 1.35) * through;
                through *= 1.0 - a1;
            }
        }
        p = next; side = ns;
    }
    if (!gone) { light += float3(1.0, 0.82, 0.55) * exp(-pow((closest - 1.5) / 0.16, 2.0)) * through; }   // anillo de fotones
    float r = length(in.localUV);
    float fade = 1.0 - smoothstep(0.86, 1.0, r);
    float halo = exp(-r * 3.0) * 0.30 * fade;
    light += float3(1.0, 0.45, 0.14) * halo * through * (gone ? 0.0 : 1.0);
    float alpha = gone ? 1.0 : clamp(max(1.0 - through, max(light.r, light.g)), 0.0, 1.0);
    return float4(min(light / max(alpha, 0.001), 1.0), alpha * fade * in.color.a);
}

fragment float4 disc_fragment(DiscOut in [[stage_in]], texture2d<float> face [[texture(0)]], texture2d<float> crown [[texture(1)]]) {
    float r = length(in.localUV);
    if (r > 1.0) discard_fragment();

    int k = int(in.kind + 0.5);
    if (k == 0) {
        // Soft territory / starlight halo
        float alpha = smoothstep(1.0, 0.15, r);
        alpha = alpha * alpha * in.color.a;
        return float4(in.color.rgb, alpha);
    } else if (k == 1) {
        // De lejos, un punto luminoso con su cruz de difracción; al acercarse aparece la esfera
        float near = smoothstep(5.0, 13.0, in.px * in.sun.x);
        float4 sphere = near > 0.0 ? sun_color(in, face, crown) : float4(0.0);
        float core = exp(-r * r * 14.0);
        float corona = exp(-r * 3.4) * 0.65;
        float crossH = exp(-abs(in.localUV.y) * 18.0) * exp(-abs(in.localUV.x) * 3.2) * 0.30;
        float crossV = exp(-abs(in.localUV.x) * 18.0) * exp(-abs(in.localUV.y) * 3.2) * 0.30;
        float intensity = clamp(core + corona + crossH + crossV, 0.0, 1.5);
        float3 col = mix(in.color.rgb, float3(1.0, 1.0, 1.0), clamp(core * 0.85, 0.0, 1.0));
        float alpha = clamp(intensity * in.color.a, 0.0, 1.0);
        if (near > 0.0) {
            float a = mix(alpha, sphere.a * in.color.a, near);
            return float4(mix(col * alpha, sphere.rgb * sphere.a * in.color.a, near) / max(a, 0.001), a);
        }
        return float4(col, alpha);
    } else if (k == 6) {
        return black_hole(in);
    } else if (k == 2) {
        // Crisp selection / hover reticle ring
        float ring = smoothstep(0.11, 0.0, abs(r - 0.84));
        return float4(in.color.rgb, ring * in.color.a);
    } else if (k == 3) {
        // Black hole event horizon + accretion ring
        float eventHorizon = smoothstep(0.42, 0.35, r);
        float accretion = smoothstep(0.24, 0.0, abs(r - 0.52)) * 0.9;
        float3 col = mix(in.color.rgb, float3(0.02, 0.01, 0.04), eventHorizon);
        float alpha = max(eventHorizon, accretion) * in.color.a;
        return float4(col, alpha);
    } else if (k == 5) {
        // Punto de salto: portal con núcleo blanco, fondo oscuro, aro nítido con dos arcos que giran y resplandor
        float ring = smoothstep(0.085, 0.03, abs(r - 0.60));
        float turn = in.laneAmp > 0.0 ? in.time * 0.9 : 0.0;
        float arc = 0.55 + 0.45 * smoothstep(-0.2, 0.6, cos(2.0 * (atan2(in.localUV.y, in.localUV.x) - turn)));
        float core = exp(-r * r * 38.0);
        float glow = exp(-abs(r - 0.60) * 6.5) * (1.0 - smoothstep(0.8, 1.0, r)) * 0.42;
        float disc = smoothstep(0.62, 0.56, r) * 0.55;
        float light = clamp(ring * arc + core + glow, 0.0, 1.0);
        float3 lit = mix(in.color.rgb, float3(1.0), clamp(core * 0.9 + ring * arc * 0.35, 0.0, 1.0));
        float alpha = max(light, disc);
        return float4(lit * (light / max(alpha, 0.001)), alpha * in.color.a);
    } else {
        // Flota: triángulo apuntando hacia arriba
        float2 q = in.localUV;
        float inside = min(q.y + 0.75, min(0.85 - q.y - 1.6 * q.x, 0.85 - q.y + 1.6 * q.x));
        if (inside < 0.0) discard_fragment();
        float edge = smoothstep(0.0, 0.12, inside);
        return float4(in.color.rgb, edge * in.color.a);
    }
}
"""

// MARK: - Capas del mapa en el mismo cuadro

/// El mapa son varias capas (Metal, globos, objetos 3D y Canvas de SwiftUI). Si cada una se presenta con su propio reloj, al mover
/// la cámara unas van un cuadro detrás de otras y los objetos tiemblan. Las capas Metal se dibujan en el mismo `updateNSView`
/// en que SwiftUI redibuja las suyas y se presentan con su transacción (`presentsWithTransaction`). El display link sigue
/// animando con la cámara quieta, y se salta el cuadro si la cámara cambió y SwiftUI todavía no la dibuja.
@MainActor
final class MapLayerSync {
    private var drawn: (center: SIMD2<Float>, zoom: Float, size: CGSize)?
    private var updating = false
    private var lastUpdateDraw: CFTimeInterval = 0

    /// Desde updateNSView: dibuja al tiro si la cámara cambió.
    func update(_ view: MTKView, camera: GalaxyCamera, visible: Bool) {
        let now = (center: camera.center, zoom: camera.zoom, size: camera.viewportSize)
        defer { drawn = now }
        // Tapada o con la pantalla apagada no hay dónde dibujar, y pedir el drawable detiene el hilo principal
        guard visible, let drawn, drawn != now, view.window?.occlusionState.contains(.visible) == true else { return }
        updating = true
        view.draw()
        updating = false
        lastUpdateDraw = CACurrentMediaTime()
    }

    /// Desde draw(in:): si este cuadro se dibuja.
    func shouldDraw(_ view: MTKView, camera: GalaxyCamera?) -> Bool {
        if updating { return true }
        guard let camera, let drawn else { return true }
        if drawn != (center: camera.center, zoom: camera.zoom, size: camera.viewportSize) { return false }
        let wait = 2.5 / Double(max(view.preferredFramesPerSecond, 30))
        if CACurrentMediaTime() - lastUpdateDraw > wait { return true }   // en movimiento dibuja solo SwiftUI
        if view.isPaused, !retrying {   // en pausa nadie vuelve a pedirlo
            retrying = true
            DispatchQueue.main.asyncAfter(deadline: .now() + wait * 1.5) { [weak self, weak view] in self?.retrying = false; view?.needsDisplay = true }
        }
        return false
    }
    private var retrying = false
}

extension MTLCommandBuffer {
    /// Presenta junto con la transacción de Core Animation si la vista lo pide.
    @MainActor func finish(_ drawable: CAMetalDrawable, in view: MTKView) {
        guard view.presentsWithTransaction else { present(drawable); commit(); return }
        commit()
        waitUntilScheduled()
        drawable.present()
    }
}

// MARK: - Interactive MTKView Subclass

final class InteractiveGalaxyMTKView: MTKView {
    var onPan: ((CGFloat, CGFloat) -> Void)?
    /// (ln del factor de zoom, punto bajo el cursor, suavizar)
    var onZoom: ((CGFloat, CGPoint, Bool) -> Void)?
    var onClick: ((CGPoint) -> Void)?
    var onRightClick: ((CGPoint) -> Void)?
    var onHover: ((CGPoint?) -> Void)?
    /// Paneo por los bordes de la pantalla (CameraBorderPan del original), con el signo de onPan: solo con EDGE PANNING
    /// encendida, en pantalla completa nativa o sin bordes, con la app activa y si `edgePanAllowed` (mapa a la vista).
    var onEdgePan: ((CGFloat, CGFloat) -> Void)?
    var edgePanAllowed: (() -> Bool)?
    private var edgeTimer: Timer?
    private var edgeLast: CFTimeInterval = 0
    private var prefsObserver: NSObjectProtocol?

    private var lastDragPoint: CGPoint?
    private var dragDistance: CGFloat = 0
    private var trackingArea: NSTrackingArea?
    /// Último punto del cursor quieto sobre el mapa (arriba a la izquierda); nil tras salir, arrastrar, hacer clic o zoom.
    private var hoverPoint: CGPoint?
    /// Mientras se anima la órbita de un turno, el objeto bajo el cursor quieto cambia: se reevalúa el hover cada 0,2 s,
    /// solo durante la animación (los avisos de GalaxyOrbit) y una vez más cuando termina.
    private var orbitObserver: NSObjectProtocol?
    private var lastOrbitHover: CFTimeInterval = 0

    private func setHoverPoint(_ p: CGPoint?) {
        hoverPoint = p
        guard p != nil else {
            if let o = orbitObserver { NotificationCenter.default.removeObserver(o); orbitObserver = nil }
            return
        }
        guard orbitObserver == nil else { return }
        orbitObserver = NotificationCenter.default.addObserver(forName: .galaxyOrbitFrame, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let p = self.hoverPoint, !self.isPaused else { return }
                let now = CACurrentMediaTime()
                guard now - self.lastOrbitHover >= 0.2 || !GalaxyOrbit.moving else { return }
                self.lastOrbitHover = now
                self.onHover?(p)
            }
        }
    }

    /// Último draw(in:) que mandó el display link (no el respaldo); lo usa el respaldo sin display link.
    var lastDraw = CACurrentMediaTime()
    var fallbackDrawing = false
    private var fallbackTimer: Timer?
    private var fallbackRetry: CFTimeInterval = 0
    private var fallbackCount = 0

    /// Respaldo sin display link: con la captura interna activa (MOO_CAPTURE_PREFIX), si draw(in:) deja de llegar
    /// por medio segundo (pantalla apagada o bloqueada), un Timer dibuja a 10 fps. Con la pantalla encendida el
    /// display link sigue mandando y el Timer no hace nada; sin la captura interna ni siquiera se crea.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        setupPrefsAndEdgePan()
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        guard window != nil, HeadlessCapture.enabled else { return }
        fallbackTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isPaused else { return }
                let now = CACurrentMediaTime()
                guard now - self.lastDraw > 0.5, now > self.fallbackRetry else { return }
                self.fallbackDrawing = true
                self.draw()
                self.fallbackDrawing = false
                // Si no hay drawable libre, nextDrawable bloquea hasta 1 s: no insistir en 5 s para no trabar la app
                let took = CACurrentMediaTime() - now
                if took > 0.2 { self.fallbackRetry = CACurrentMediaTime() + 5 }
                if self.fallbackCount == 0 || took > 0.2 {
                    fputs("[galaxia] respaldo sin display link: draw \(Int(took * 1000)) ms\n", stderr)
                }
                self.fallbackCount += 1
            }
        }
    }

    /// FRAME RATE CAP y el temporizador del paneo por bordes se reaplican al cambiar las opciones (nunca en los arneses: la
    /// ventana de captura no cambia de modo).
    private func setupPrefsAndEdgePan() {
        edgeTimer?.invalidate()
        edgeTimer = nil
        if let o = prefsObserver { NotificationCenter.default.removeObserver(o); prefsObserver = nil }
        guard window != nil else { return }
        prefsObserver = NotificationCenter.default.addObserver(forName: MooPrefs.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.preferredFramesPerSecond != MooPrefs.frameRateCap { self.preferredFramesPerSecond = MooPrefs.frameRateCap }
                self.updateEdgeTimer()
            }
        }
        updateEdgeTimer()
    }

    /// El temporizador existe solo con EDGE PANNING encendida y la ventana en pantalla completa o sin bordes (al entrar o
    /// salir de esos modos se guarda DISPLAY MODE, que avisa con MooPrefs.changed).
    private func updateEdgeTimer() {
        let wanted = window != nil && !DisplayManager.isHarnessSession && MooPrefs.edgePanInFullscreen && MooPrefs.displayMode != .windowed
        guard wanted != (edgeTimer != nil) else { return }
        edgeTimer?.invalidate()
        edgeTimer = nil
        guard wanted else { return }
        edgeLast = CACurrentMediaTime()
        edgeTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.edgePanTick() }
        }
    }

    private func edgePanTick() {
        let now = CACurrentMediaTime()
        let dt = min(0.05, now - edgeLast)
        edgeLast = now
        guard MooPrefs.edgePanInFullscreen, let window, window.isKeyWindow, NSApp.isActive, !isPaused,
              DisplayManager.isImmersive(window), NSEvent.pressedMouseButtons == 0,
              let screen = window.screen, edgePanAllowed?() ?? true else { return }
        let m = NSEvent.mouseLocation, f = screen.frame, margin: CGFloat = 3
        guard m.x >= f.minX - 1, m.x <= f.maxX + 1, m.y >= f.minY - 1, m.y <= f.maxY + 1 else { return }
        let vx: CGFloat = m.x <= f.minX + margin ? -1 : (m.x >= f.maxX - margin - 1 ? 1 : 0)
        let vy: CGFloat = m.y <= f.minY + margin ? -1 : (m.y >= f.maxY - margin - 1 ? 1 : 0)
        guard vx != 0 || vy != 0 else { return }
        // ~900 pt/s de pantalla, como arrastrar el mapa en sentido contrario al borde
        let step = 900 * CGFloat(dt)
        onEdgePan?(-vx * step, -vy * step)
    }

    override var acceptsFirstResponder: Bool { true }
    /// El mapa responde al primer clic aunque la ventana no esté activa (como los botones SwiftUI encima).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackingArea { removeTrackingArea(ta) }
        let ta = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(ta)
        trackingArea = ta
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        setHoverPoint(nil)
        lastDragPoint = p
        dragDistance = 0
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let prev = lastDragPoint {
            let dx = p.x - prev.x
            let dy = p.y - prev.y
            dragDistance += hypot(dx, dy)
            onPan?(dx, dy)
        }
        lastDragPoint = p
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if dragDistance < 5 {
            // Flip Y to top-left SwiftUI coordinate space
            let topLeft = CGPoint(x: p.x, y: bounds.height - p.y)
            onClick?(topLeft)
        }
        lastDragPoint = nil
    }

    override func rightMouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        setHoverPoint(nil)
        let topLeft = CGPoint(x: p.x, y: bounds.height - p.y)
        onRightClick?(topLeft)
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let topLeft = CGPoint(x: p.x, y: bounds.height - p.y)
        setHoverPoint(topLeft)
        FleetMotion.shared.mouse = topLeft   // la nave seleccionada mira el cursor (GalaxyFleetsOverlay)
        onHover?(topLeft)
    }

    override func mouseExited(with event: NSEvent) {
        setHoverPoint(nil)
        FleetMotion.shared.mouse = nil
        onHover?(nil)
    }

    override func scrollWheel(with event: NSEvent) {
        let winPt = event.window != nil
            ? event.locationInWindow
            : (window?.convertPoint(fromScreen: event.locationInWindow) ?? CGPoint(x: bounds.midX, y: bounds.midY))
        let p = convert(winPt, from: nil)
        let topLeft = CGPoint(x: p.x, y: bounds.height - p.y)
        let precise = event.hasPreciseScrollingDeltas
        let delta = event.scrollingDeltaY * CGFloat(precise ? GalaxyCamera.preciseStep : GalaxyCamera.wheelStep)
        if abs(delta) > 0.0001 {
            setHoverPoint(nil)
            onZoom?(delta, topLeft, !precise)
        }
    }

    // Pellizco del trackpad: acerca o aleja alrededor de los dedos
    override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let delta = event.magnification * CGFloat(GalaxyCamera.pinchStep)
        if abs(delta) > 0.0001 {
            setHoverPoint(nil)
            onZoom?(delta, CGPoint(x: p.x, y: bounds.height - p.y), false)
        }
    }
}

// MARK: - Metal Renderer Coordinator

final class GalaxyMetalCoordinator: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let bgPipeline: MTLRenderPipelineState
    private let lanePipeline: MTLRenderPipelineState
    private let discPipeline: MTLRenderPipelineState
    private let startTime = CACurrentMediaTime()
    // Flujo de luz de las rutas: avanza solo con el mapa dibujándose (la vista Metal se pausa bajo un menú opaco)
    // y respeta «Reducir animaciones» / MOO_NO_ANIM=1; MOO_LANES=1 lo fuerza (capturas del arnés), MOO_NO_LANES=1 lo apaga.
    private static let lanesForced = ProcessInfo.processInfo.environment["MOO_LANES"] == "1"
    private static let lanesOff = ProcessInfo.processInfo.environment["MOO_NO_LANES"] == "1"
    private var laneFlow: Float = 0
    var laneLastDraw: CFTimeInterval = 0   // 0 = sin cuadro previo (primer cuadro o tras una pausa): el flujo no salta
    // Nebulosa fotográfica elegida por partida
    private var nebTex: MTLTexture
    private var nebAspect: Float = 1
    private var nebGain: Float = 1
    private var nebGameKey: String?
    // Superficie y corona del Sol (tools/mundos_nasa.py)
    private let sunFace: MTLTexture, sunCrown: MTLTexture

    var snapshot: GalaxySnapshot?
    var selectedStarId: Int?
    var hoveredStarId: Int?
    var pendingMoveFleetId: Int?
    var selectedFleetId: Int?
    weak var camera: GalaxyCamera?
    @MainActor let sync = MapLayerSync()

    init?(device: MTLDevice) {
        self.device = device
        guard let queue = device.makeCommandQueue() else { return nil }
        self.commandQueue = queue

        do {
            let lib = try device.makeLibrary(source: galaxyShaderSource, options: nil)

            func makePipe(vert: String, frag: String, blending: Bool) throws -> MTLRenderPipelineState {
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = lib.makeFunction(name: vert)
                desc.fragmentFunction = lib.makeFunction(name: frag)
                desc.colorAttachments[0].pixelFormat = .bgra8Unorm
                if blending {
                    desc.colorAttachments[0].isBlendingEnabled = true
                    desc.colorAttachments[0].rgbBlendOperation = .add
                    desc.colorAttachments[0].alphaBlendOperation = .add
                    desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
                    desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
                    desc.colorAttachments[0].sourceAlphaBlendFactor = .one
                    desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
                return try device.makeRenderPipelineState(descriptor: desc)
            }

            self.bgPipeline = try makePipe(vert: "bg_vertex", frag: "bg_fragment", blending: false)
            self.lanePipeline = try makePipe(vert: "lane_vertex", frag: "lane_fragment", blending: true)
            self.discPipeline = try makePipe(vert: "disc_vertex", frag: "disc_fragment", blending: true)
        } catch {
            fputs("[Metal] Failed to compile shaders: \(error)\n", stderr)
            return nil
        }

        func blank() -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
            let t = device.makeTexture(descriptor: d)!
            var px: UInt32 = 0
            t.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &px, bytesPerRow: 4)
            return t
        }
        self.nebTex = blank()
        func map(_ name: String) -> MTLTexture {
            (try? MTKTextureLoader(device: device).newTexture(URL: URL(fileURLWithPath: "\(ColonySwfAssets.mapsDir)/\(name).jpg"), options: [.SRGB: false, .generateMipmaps: true])) ?? blank()
        }
        self.sunFace = map("sun")
        self.sunCrown = map("sun_corona")
    }

    /// Brillo medio de cada nebulosa (nebulas/brillo.json, escrito junto a las copias).
    private static let nebulaBrightness: [String: Float] = {
        let url = URL(fileURLWithPath: "\(GalaxyNebulaCatalog.directoryPath)/brillo.json")
        return (try? JSONDecoder().decode([String: Float].self, from: Data(contentsOf: url))) ?? [:]
    }()

    /// Carga la nebulosa de la partida si cambió. La clave es gameId (fijo en todos los turnos y saves de
    /// una partida); si viniera vacío, se usan las posiciones y nombres de las estrellas, que tampoco cambian.
    private func updateNebula(for snap: GalaxySnapshot) {
        let fallbackKey = snap.gameId.isEmpty
            ? snap.stars.map { "\($0.id):\($0.name):\($0.x),\($0.y)" }.joined(separator: ";")
            : snap.gameId
        let name = GalaxyNebulaCatalog.resolveNebula(forGameId: snap.gameId, fallbackKey: fallbackKey)
        let cacheKey = "\(fallbackKey)|\(name)"
        guard cacheKey != nebGameKey else { return }
        let url = GalaxyNebulaCatalog.imageURL(for: name)
        guard let t = try? MTKTextureLoader(device: device).newTexture(URL: url, options: [.SRGB: false, .generateMipmaps: true]) else { return }
        nebGameKey = cacheKey   // solo tras cargar bien la textura: si falla, se reintenta con el próximo snapshot
        nebTex = t
        nebAspect = Float(t.width) / Float(t.height)
        // Brillo medio precalculado por tools/copias_libres_app.py, para llevarla a un nivel parecido al del juego
        let mean = max(Self.nebulaBrightness[name] ?? 0.2, 0.02)
        nebGain = min(0.29 / mean, 3.0)
        fputs("[galaxia] nebulosa \(name) (gameId \(snap.gameId), brillo medio \(mean))\n", stderr)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        let pts = view.bounds.size
        Task { @MainActor [weak self] in
            self?.camera?.viewportSize = pts
        }
    }

    func draw(in view: MTKView) {
        if let v = view as? InteractiveGalaxyMTKView, !v.fallbackDrawing { v.lastDraw = CACurrentMediaTime() }
        guard MainActor.assumeIsolated({ sync.shouldDraw(view, camera: camera) }),
              let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cmdBuf = commandQueue.makeCommandBuffer(),
              let enc = cmdBuf.makeRenderCommandEncoder(descriptor: pass) else { return }
        encode(enc, pts: view.bounds.size)
        enc.endEncoding()
        MainActor.assumeIsolated { cmdBuf.finish(drawable, in: view) }
    }

    /// Captura sin pantalla (HeadlessCapture): dibuja el mapa con la misma cámara en una textura offscreen
    /// del tamaño en píxeles de la vista y la devuelve como imagen, sin pasar por el drawable ni el WindowServer.
    func renderOffscreen(_ view: MTKView, scale: CGFloat, colorSpace: CGColorSpace) -> CGImage? {
        let w = Int((view.bounds.width * scale).rounded()), h = Int((view.bounds.height * scale).rounded())
        guard w > 0, h > 0 else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: view.colorPixelFormat, width: w, height: h, mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let tex = device.makeTexture(descriptor: d), let cmdBuf = commandQueue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = view.clearColor
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cmdBuf.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encode(enc, pts: view.bounds.size)
        enc.endEncoding()
        if d.storageMode == .managed, let blit = cmdBuf.makeBlitCommandEncoder() {
            blit.synchronize(resource: tex)
            blit.endEncoding()
        }
        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()
        if PlanetSpin.bench { fputs(String(format: "[galaxia] GPU %.2f ms por cuadro (%dx%d)\n", (cmdBuf.gpuEndTime - cmdBuf.gpuStartTime) * 1000, w, h), stderr) }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        // bgra8Unorm; la capa es opaca, así que el alfa se ignora como en pantalla
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private func encode(_ enc: MTLRenderCommandEncoder, pts: CGSize) {
        let camCenter = MainActor.assumeIsolated { camera?.center ?? SIMD2<Float>(0, 0) }
        let camZoom = MainActor.assumeIsolated { camera?.zoom ?? 12.0 }
        let fitZoom = MainActor.assumeIsolated { camera?.fitZoom ?? 12.0 }
        let ui = Float(max(GalaxyLayout.uiScale(for: pts), 0.01))
        let zEff = camZoom / ui
        let bBlend = GalaxyLayout.boundaryBlend(zEff: zEff)
        let closeK = GalaxyLayout.closeBlend(zEff: zEff)

        var uniforms = CameraUniforms(
            center: camCenter,
            viewport: SIMD2<Float>(Float(max(pts.width, 1)), Float(max(pts.height, 1))),
            zoom: camZoom,
            time: Float(CACurrentMediaTime() - startTime),
            fitZoom: fitZoom,
            dash: 11.5 * ui,
            yTilt: GalaxyLayout.tilt,
            dashMix: closeK
        )
        // Flujo de las rutas: ~22 pt/s; tras una pausa (menú opaco) el primer cuadro no avanza; ventana oculta: como mucho 1 s por cuadro
        let now = CACurrentMediaTime()
        if !Self.lanesOff, Self.lanesForced || !MooAnim.disabled() {
            laneFlow = (laneFlow + 22 * ui * Float(laneLastDraw == 0 ? 0 : min(1, max(0, now - laneLastDraw)))).truncatingRemainder(dividingBy: 4096)
            uniforms.laneAmp = 1
        }
        laneLastDraw = now
        uniforms.laneFlow = laneFlow
        if let stars = snapshot?.stars, !stars.isEmpty {
            let xs = stars.map(\.x), ys = stars.map(\.y)
            uniforms.galaxyCenter = SIMD2<Float>((xs.min()! + xs.max()!) / 2, (ys.min()! + ys.max()!) / 2)
            uniforms.galaxySpan = max(xs.max()! - xs.min()!, ys.max()! - ys.min()!)
        }

        // 1. Fondo: nebulosa fotográfica + estrellas procedurales
        if let snap = snapshot { updateNebula(for: snap) }
        uniforms.nebAspect = nebAspect
        uniforms.nebGain = nebGain
        uniforms.nebBright = Float(MooPrefs.nebulaBrightness)
        enc.setRenderPipelineState(bgPipeline)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<CameraUniforms>.stride, index: 0)
        enc.setFragmentTexture(nebTex, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)

        if let snap = snapshot {
            let starById = Dictionary(uniqueKeysWithValues: snap.stars.map { ($0.id, $0) })
            let sysById = Dictionary(uniqueKeysWithValues: (snap.map?.systems ?? []).map { ($0.starId, $0) })

            // 2. Rutas estelares: quads antialiasados con ancho real en puntos.
            //    En vista galáctica unen los centros; desde zoom medio nacen/mueren en los puntos de salto
            //    sobre el borde de cada sistema; en vista de sistema pasan a punteadas (ref 54 y raw_32).
            var laneVerts: [LaneVertex] = []
            var discs: [DiscInstance] = []
            laneVerts.reserveCapacity(snap.starlanes.count * 6)
            discs.reserveCapacity(snap.stars.count * 2 + snap.starlanes.count * 2)

            let baseHalfW: Float = (1.10 + 0.12 * bBlend + 0.18 * closeK) * ui

            for edge in snap.starlanes {
                guard let a = starById[edge.fromStarId], let b = starById[edge.toStarId] else { continue }
                let isSelectedEdge = (edge.fromStarId == selectedStarId || edge.toStarId == selectedStarId)
                let col: SIMD4<Float>
                let halfW: Float
                let locked = edge.locked == true
                if locked {
                    col = SIMD4<Float>(1.0, 0.36, 0.30, isSelectedEdge ? 0.95 : 0.78)
                    halfW = (1.9 + 0.5 * closeK) * ui
                } else if edge.isWormhole {
                    let alpha: Float = isSelectedEdge ? 0.72 : (0.48 + 0.12 * closeK)
                    col = SIMD4<Float>(0.72, 0.44, 1.0, alpha)
                    halfW = baseHalfW + 0.30 * ui
                } else {
                    let alpha: Float = isSelectedEdge ? (0.50 + 0.06 * closeK) : (0.34 + 0.08 * closeK)
                    col = SIMD4<Float>(0.74, 0.84, 0.96, alpha)
                    halfW = baseHalfW
                }

                let ca = SIMD2<Float>(a.x, a.y), cb = SIMD2<Float>(b.x, b.y)
                let ba = GalaxyLayout.laneEndpoint(from: a, to: b, system: sysById[a.id])
                let bb = GalaxyLayout.laneEndpoint(from: b, to: a, system: sysById[b.id])
                let pa = ca * (1 - bBlend) + ba * bBlend
                let pb = cb * (1 - bBlend) + bb * bBlend

                // Dirección y longitud en puntos de pantalla (con yTilt aplicado)
                let screenDelta = SIMD2<Float>((pb.x - pa.x) * camZoom, (pb.y - pa.y) * camZoom * GalaxyLayout.tilt)
                let screenLen = simd_length(screenDelta)
                if screenLen < 1.0 { continue }
                let dirPx = screenDelta / screenLen
                let perp = SIMD2<Float>(-dirPx.y, dirPx.x) * halfW

                // En las bloqueadas `alongPx` cuenta puntos (un número entero, así los dos extremos quedan iguales)
                let period: Float = (7.5 + 2 * closeK) * ui
                let far = locked ? max(1, (screenLen / period).rounded()) : screenLen
                let dots = locked ? screenLen / far / halfW : 0
                let v0 = LaneVertex(pos: pa, offsetPx: -perp, alongPx: 0, across: -1, dots: dots, color: col)
                let v1 = LaneVertex(pos: pa, offsetPx:  perp, alongPx: 0, across:  1, dots: dots, color: col)
                let v2 = LaneVertex(pos: pb, offsetPx: -perp, alongPx: far, across: -1, dots: dots, color: col)
                let v3 = LaneVertex(pos: pb, offsetPx:  perp, alongPx: far, across:  1, dots: dots, color: col)
                laneVerts.append(contentsOf: [v0, v1, v2, v2, v1, v3])
            }

            if !laneVerts.isEmpty {
                enc.setRenderPipelineState(lanePipeline)
                let len = laneVerts.count * MemoryLayout<LaneVertex>.stride
                if let buf = device.makeBuffer(bytes: laneVerts, length: len, options: .storageModeShared) {
                    enc.setVertexBuffer(buf, offset: 0, index: 0)
                    enc.setVertexBytes(&uniforms, length: MemoryLayout<CameraUniforms>.stride, index: 1)
                    enc.setFragmentBytes(&uniforms, length: MemoryLayout<CameraUniforms>.stride, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: laneVerts.count)
                }
            }

            // 2b. Nodos luminosos en cada punto de salto descubierto sobre el límite del sistema
            if bBlend > 0.04, let systems = snap.map?.systems {
                // El aro queda a 0,62 del disco: el resto es resplandor
                let wgRadius = Float(GalaxyLayout.warpgateRadius(zEff: zEff, ui: CGFloat(ui))) / 0.62
                let lockedPairs = Set(snap.starlanes.filter { $0.locked == true }.flatMap { ["\($0.fromStarId)-\($0.toStarId)", "\($0.toStarId)-\($0.fromStarId)"] })
                let alpha = (0.85 + 0.15 * closeK) * bBlend
                for sys in systems where sys.showBoundary {
                    guard let star = starById[sys.starId] else { continue }
                    for wg in sys.warpgates where wg.discovered {
                        let locked = wg.toStarIds.contains { lockedPairs.contains("\(sys.starId)-\($0)") }
                        discs.append(DiscInstance(worldPos: GalaxyLayout.warpgatePosition(wg, star: star), radiusPx: wgRadius, kind: 5,
                                                  color: locked ? SIMD4<Float>(1.0, 0.42, 0.34, alpha) : SIMD4<Float>(0.45, 0.82, 1.0, alpha)))
                    }
                }
            }

            // 3. Estrellas: puntos pequeños en la galaxia, sol luminoso en zoom medio y vista de sistema
            let starScale = pow(max(zEff / 24.0, 0.35), 0.65)
            for star in snap.stars {
                let baseR: Float = star.isOrion ? 14 : (star.isBlackHole ? 13 : 12)
                let far = max(9.0, min(64.0, baseR * starScale)) * ui
                let key = star.starTypeKey.lowercased(), hole = !star.isBlackHole && key.contains("black_hole")
                let col = starTypeRGBA(star.starTypeKey, isBlackHole: star.isBlackHole, isOrion: star.isOrion)
                let sphere = GalaxyLayout.starRadius(star) * camZoom
                let r = star.isBlackHole ? max(far, sphere * 1.9) : hole ? max(far * 1.15, sphere * 2.7) : max(far, sphere * 2.7)
                let rough: Float = key.contains("red") ? 1.5 : key.contains("blue") ? 1.0 : key.contains("white") ? 1.0 : 1.25
                discs.append(DiscInstance(
                    worldPos: SIMD2<Float>(star.x, star.y),
                    radiusPx: r,
                    kind: star.isBlackHole ? 3 : hole ? 6 : 1,
                    color: col,
                    sun: SIMD4(sunFace.width > 1 ? sphere / r : 0,   // sin la imagen del Sol, el punto luminoso de siempre
                                Float(star.id % 97) * 0.137, rough, key.contains("brown") ? 1 : 0)
                ))
            }

            if !discs.isEmpty {
                enc.setRenderPipelineState(discPipeline)
                enc.setFragmentTexture(sunFace, index: 0)
                enc.setFragmentTexture(sunCrown, index: 1)
                let len = discs.count * MemoryLayout<DiscInstance>.stride
                if let buf = device.makeBuffer(bytes: discs, length: len, options: .storageModeShared) {
                    enc.setVertexBuffer(buf, offset: 0, index: 0)
                    enc.setVertexBytes(&uniforms, length: MemoryLayout<CameraUniforms>.stride, index: 1)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: discs.count)
                }
            }
        }
    }
}

// MARK: - SwiftUI Representable + Hit Testing

/// Número del último movimiento del mouse: lo que llega tarde del servidor para uno anterior se descarta.
@MainActor private final class HoverSerial { var value = 0; nonisolated init() {} }

struct GalaxyMetalCanvas: NSViewRepresentable {
    @ObservedObject var store: GameStore
    @ObservedObject var camera: GalaxyCamera

    func makeCoordinator() -> GalaxyMetalCoordinator {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let coord = GalaxyMetalCoordinator(device: dev) else {
            fatalError("Metal is not available on this Mac.")
        }
        coord.camera = camera
        return coord
    }

    func makeNSView(context: Context) -> InteractiveGalaxyMTKView {
        let view = InteractiveGalaxyMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = MooPrefs.frameRateCap   // Options ▸ DISPLAY ▸ FRAME RATE CAP (se reaplica al cambiar)
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.delegate = context.coordinator
        view.presentsWithTransaction = true   // MapLayerSync
        camera.view = view

        view.onPan = { dx, dy in
            MainActor.assumeIsolated {
                if camera.inspectedDevelopmentId != nil { camera.inspectedDevelopmentId = nil }
                camera.drag(dx, dy)
            }
        }

        view.onEdgePan = { dx, dy in
            MainActor.assumeIsolated { camera.drag(dx, dy) }
        }
        view.edgePanAllowed = { [weak store] in
            MainActor.assumeIsolated {
                guard let store else { return false }
                return store.screen == .galaxy && store.menuRoute == nil && store.postTurnQueue.isEmpty
                    && store.colonizacion == nil && !store.mapaTapado && !store.modalPopupOpen
                    && store.loadingOverlay == nil && !GalaxySearchState.shared.isOpen
            }
        }

        view.onZoom = { delta, cursorTopLeft, smooth in
            Task { @MainActor in
                camera.clearHover()
                if camera.inspectedDevelopmentId != nil { camera.inspectedDevelopmentId = nil }
                let z0 = camera.settledZoom
                camera.zoom(by: Float(delta), at: cursorTopLeft, smooth: smooth)
                if ProcessInfo.processInfo.environment["MOO_CLICKS"] != nil {
                    fputs("[zoom] ln=\(delta) suave=\(smooth) zoom \(z0) → \(camera.settledZoom) (×\(camera.settledZoom / z0))\n", stderr)
                }
                let zEff = GalaxyLayout.zEff(zoom: camera.settledZoom, viewport: camera.viewportSize)
                // Al acercarse a un sistema con la rueda, ese sistema pasa a ser el seleccionado
                if zEff > 140, store.pendingMoveFleetId == nil,
                   let near = nearestStar(to: camera.settledCenter, within: 1.6), near.id != store.selectedStarId {
                    await store.selectStar(near.id)
                }
            }
        }

        view.onClick = { pt in
            Task { @MainActor in
                let picker = GalaxyPicker(store: store, camera: camera), pick = picker.pick(at: pt), destination = picker.destination(at: pt)
                camera.clearHover()
                if camera.inspectedDevelopmentId != nil { camera.inspectedDevelopmentId = nil }
                if ProcessInfo.processInfo.environment["MOO_CLICKS"] != nil {
                    fputs("[clic] pt=\(pt) objeto=\(pick?.key ?? "-") mover=\(store.pendingMoveFleetId ?? -1)\n", stderr)
                }
                // Modo mover: el clic izquierdo elige el destino, haya o no naves encima
                if store.pendingMoveFleetId != nil {
                    if let destination { await store.moveSelectedFleet(to: destination); return }
                }
                // ⌃clic en una colonia propia: punto de reunión (GalaxyViewUserInput.SelectFocusedPlanet)
                else if ClickHarness.controlDown, case .planet(let planet) = pick, planet.colony?.isOwn == true {
                    await store.toggleRallyPoint(planet.id)
                    return
                }
                if case .fleet(let marker) = pick {
                    AudioManager.shared.play("FLEET_SELECT")   // GalaxyViewUserInput.SelectFocusedFleet
                    if ClickHarness.shiftDown, marker.fleet.isPlayerOwned { await store.toggleExtraFleet(marker.fleet.id); return }
                    if !marker.members.contains(where: { $0.id == store.selectedFleetId }) {
                        await store.selectFleet(marker.fleet.id)
                    }
                    return
                }
                // Un clic fuera de las flotas suelta la flota elegida
                if store.selectedFleetId != nil { await store.selectFleet(nil) }
                // Anillo de población o producción del widget de colonia propia: abre la colonia
                if let ringHit = hitTestColonyRing(at: pt) {
                    AudioManager.shared.click()
                    store.open(.colony(ringHit.colonyId))
                    return
                }
                switch labelPlanet(at: pt, over: pick) {
                case .structure(let dev):
                    // SWFPlanetBuildingInfo: inspección y opción de desguace
                    if dev.isOwn || dev.nodeKind == "warpgate" {
                        camera.inspectedDevelopmentId = dev.id
                        AudioManager.shared.play("STRUCTURE_SELECTION")
                    } else if let planet = store.mapPlanet(dev.nodeId) {
                        await openPlanet(planet)
                    }
                case .planet(let planet):
                    AudioManager.shared.click()
                    await openPlanet(planet)
                case .star(let star):
                    // La cámara entra al sistema
                    if star.id != store.selectedStarId || GalaxyLayout.zEff(zoom: camera.zoom, viewport: camera.viewportSize) < 220 {
                        camera.fly(to: SIMD2<Float>(star.x, star.y), zoom: GalaxyCamera.systemZoom, focus: false)
                    }
                    await store.selectStar(star.id)
                case .fleet, .warpgate, .anomaly, nil: break
                }
            }
        }

        // Clic derecho con una flota propia elegida: la envía al destino (GalaxyViewUserInput, flag2).
        view.onRightClick = { pt in
            Task { @MainActor in
                let picker = GalaxyPicker(store: store, camera: camera), pick = picker.pick(at: pt, moving: true)
                camera.clearHover()
                if camera.inspectedDevelopmentId != nil { camera.inspectedDevelopmentId = nil }
                if store.pendingMoveFleetId != nil {
                    store.cancelMoveFleet()
                    return
                }
                guard store.fleetControl?.isPlayerOwned == true, let pick else { return }
                if case .star(let s) = pick, picker.isSun(s) {
                    await store.selectFleet(nil)
                } else if let target = picker.node(pick) {
                    await store.moveSelectedFleet(to: target)
                }
            }
        }

        // Hover: detecta planetas, puntos de salto y estrellas (para popup con retardo 0,5 s) y ruta estimada de flota.
        let hoverSerial = HoverSerial()
        view.onHover = { pt in
            Task { @MainActor in
                hoverSerial.value += 1
                let serial = hoverSerial.value
                guard let pt, store.screen == .galaxy else {   // con una pantalla encima el mapa no reacciona al hover
                    camera.clearHover()
                    if store.fleetRoutePreview != nil { store.fleetRoutePreview = nil }
                    await store.updateCombatHover(fleetId: nil, planetId: nil)
                    return
                }

                let picker = GalaxyPicker(store: store, camera: camera)
                let ownFleet = store.fleetControl?.isPlayerOwned == true
                var pick = picker.pick(at: pt, moving: store.pendingMoveFleetId != nil)
                // Anillos de población y producción sobre colonias propias (PlanetColonyInfo); las flotas van encima
                var ringHit: ColonyWidgetHover?
                if case .fleet = pick {} else { ringHit = hitTestColonyRing(at: pt) }
                if ringHit != nil { pick = nil } else { pick = labelPlanet(at: pt, over: pick) }
                if camera.hoveredColonyRing != ringHit { camera.hoveredColonyRing = ringHit }
                camera.pickKey = pick?.key

                let newTarget = pick?.hoverTarget
                if camera.hoverTarget != newTarget {
                    camera.hoverTarget = newTarget
                    if ProcessInfo.processInfo.environment["MOO_CLICKS"] != nil {
                        fputs("[hover] pt=\(pt) objetivo → \(newTarget.map { "\($0)" } ?? "ninguno")\n", stderr)
                    }
                }
                let hoverPt = newTarget != nil ? pt : nil
                if camera.hoverScreenPoint != hoverPt { camera.hoverScreenPoint = hoverPt }
                var star: Int?, planet: Int?, enemyFleet: Int?
                switch pick {
                case .star(let s): star = s.id
                case .planet(let p): planet = p.id
                case .fleet(let m): enemyFleet = m.members.first { !$0.isPlayerOwned }?.id
                default: break
                }
                if camera.hoveredStarId != star { camera.hoveredStarId = star }

                // El selector sale al tiro; la ruta y la probabilidad de victoria llegan del servidor un momento después
                let destination = ownFleet ? picker.pick(at: pt, moving: true) : nil, node = destination.flatMap(picker.node)
                camera.destinationKey = destination?.key
                if camera.destinationNodeId != node { camera.destinationNodeId = node }
                await store.previewFleetRoute(to: node)
                // Si el mouse ya siguió, manda el movimiento más nuevo
                guard serial == hoverSerial.value else { return }
                await store.updateCombatHover(fleetId: enemyFleet, planetId: planet)
            }
        }

        return view
    }

    func updateNSView(_ view: InteractiveGalaxyMTKView, context: Context) {
        let coord = context.coordinator
        coord.snapshot = store.snapshot
        coord.selectedStarId = store.selectedStarId
        coord.hoveredStarId = camera.hoveredStarId
        coord.pendingMoveFleetId = store.pendingMoveFleetId
        coord.selectedFleetId = store.selectedFleetId
        // Tapado por un menú opaco u otra pantalla no se dibuja (enableSetNeedsDisplay sigue en false: en pausa no hay cuadros); al volver, sigue
        let covered = store.mapaOculto || store.screen != .galaxy
        if view.isPaused != covered {
            view.isPaused = covered
            coord.laneLastDraw = 0
            fputs("[galaxia] mapa Metal \(view.isPaused ? "en pausa (tapado)" : "dibujando a 60 fps")\n", stderr)
        }
        if view.bounds.size != .zero && camera.viewportSize != view.bounds.size {
            let sz = view.bounds.size
            DispatchQueue.main.async {
                camera.viewportSize = sz
            }
        }
        coord.sync.update(view, camera: camera, visible: !covered)
    }

    /// Colonia propia: su pantalla. Planeta libre o colonia ajena: la ficha (nada si no está explorado).
    @MainActor
    private func openPlanet(_ planet: MpPlanetDto) async {
        if let col = planet.colony, col.isOwn { store.open(.colony(col.colonyId)) } else { await store.openPlanetInfo(planet.id) }
    }

    @MainActor
    private func nearestStar(to p: SIMD2<Float>, within d: Float) -> StarSummary? {
        store.snapshot?.stars
            .filter { simd_length(SIMD2<Float>($0.x, $0.y) - p) < d }
            .min { simd_length(SIMD2<Float>($0.x, $0.y) - p) < simd_length(SIMD2<Float>($1.x, $1.y) - p) }
    }

    /// Escala de la interfaz (1 = 1440×900), la misma que usan los overlays.
    @MainActor
    private var uiScale: CGFloat {
        GalaxyLayout.uiScale(for: camera.viewportSize)
    }

    /// El nombre y los íconos de una colonia cuentan como su planeta; una flota encima sigue mandando.
    @MainActor
    private func labelPlanet(at pt: CGPoint, over pick: MapPick?) -> MapPick? {
        if case .fleet = pick { return pick }
        guard let map = store.snapshot?.map, !store.mapaTapado, store.pendingMoveFleetId == nil,
              GalaxyLayout.planetsSelectable(zEff: GalaxyLayout.zEff(zoom: camera.zoom, viewport: camera.viewportSize)) else { return pick }
        guard let id = ColonyWidgetFit.places.first(where: { $0.value.name.contains(pt) || $0.value.icons.contains(pt) })?.key,
              let planet = map.planets.first(where: { $0.colony?.colonyId == id }) else { return pick }
        return .planet(planet)
    }

    /// Anillo de población (izquierda) o producción (derecha) en el widget de una colonia propia.
    @MainActor
    private func hitTestColonyRing(at pt: CGPoint) -> ColonyWidgetHover? {
        guard let snap = store.snapshot, let map = snap.map,
              !store.mapaTapado, store.pendingMoveFleetId == nil else { return nil }
        let ui = uiScale
        let zEff = GalaxyLayout.zEff(zoom: camera.zoom, viewport: camera.viewportSize)
        guard GalaxyLayout.midBlend(zEff: zEff) > 0.25 else { return nil }
        let widgetScale = ui * (0.86 + 0.14 * CGFloat(GalaxyLayout.smoothstep(90, 240, zEff)))
        let starById = Dictionary(uniqueKeysWithValues: snap.stars.map { ($0.id, $0) })
        let ringH = 30 * widgetScale

        for planet in map.planets {
            guard let col = planet.colony, col.isOwn, let star = starById[planet.starId] else { continue }
            let p = camera.worldToScreen(GalaxyLayout.planetPosition(planet, star: star)), moved = ColonyWidgetFit.offset(col.colonyId)
            let r = GalaxyLayout.screenGlobeRadius(planet, zoom: camera.zoom, ui: ui)
            let notchTipY = p.y - r - 6 * ui + moved.height, midX = p.x + moved.width
            func rect(_ kind: ColonyWidgetRingKind) -> CGRect {
                let s = ColonyWidgetFit.span(col, kind)
                return CGRect(x: midX + s.lowerBound * widgetScale, y: topY, width: (s.upperBound - s.lowerBound) * widgetScale, height: ringH + 4 * widgetScale)
            }
            let topY = notchTipY - ringH

            if rect(.population).contains(pt) {
                return ColonyWidgetHover(colonyId: col.colonyId, kind: .population)
            }
            if col.isBuilding, rect(.production).contains(pt) {
                return ColonyWidgetHover(colonyId: col.colonyId, kind: .production)
            }
        }
        return nil
    }
}
