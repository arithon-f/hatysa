import AppKit
import SwiftUI
import simd

// MARK: - Geometría compartida del mapa (renderer Metal, overlays, flotas y clics)
// Usa las coordenadas reales del servidor (unidades de galaxia): planetas (dx, dy),
// warpgates (dx, dy) y límite exterior (boundaryRadius) comparten exactamente la misma escala.

enum GalaxyLayout {
    /// Inclinación del plano galáctico (ry / rx), idéntica a la cámara 3D del juego original (~0,72).
    static let tilt: Float = 0.72

    static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// Escala de interfaz respecto al escenario lógico 1440×900.
    static func uiScale(for size: CGSize) -> CGFloat {
        min(size.width / Moo.design.width, size.height / Moo.design.height)
    }

    /// Zoom normalizado al escenario 1440×900 (puntos por unidad de galaxia, independiente del tamaño del mapa).
    static func zEff(zoom: Float, viewport: CGSize) -> Float {
        zoom / Float(max(uiScale(for: viewport), 0.01))
    }

    /// 0 en vista galáctica lejana, 1 cuando los límites punteados de sistema son visibles (zoom medio en adelante).
    static func boundaryBlend(zEff: Float) -> Float { smoothstep(52, 74, zEff) }

    /// 0 en vista galáctica lejana, 1 cuando los planetas y widgets de colonia son visibles (zoom medio en adelante).
    static func midBlend(zEff: Float) -> Float { smoothstep(62, 82, zEff) }

    /// 0 en zoom medio (rutas continuas), 1 en vista de sistema cercana (rutas punteadas y conos de salto).
    static func closeBlend(zEff: Float) -> Float { smoothstep(140, 235, zEff) }

    /// 0 en la vista galáctica (triángulos de flota), 1 en zoom medio y vista de sistema (modelos de naves).
    /// Mantiene la firma que consume GalaxyFleetsOverlay.
    static func systemBlend(_ zr: Float) -> Float { smoothstep(2.6, 4.1, zr) }

    /// Umbral de `midBlend` a partir del cual los planetas (y puntos de salto) son visibles y elegibles como destino.
    static let planetSelectableMidBlend: Float = 0.25

    /// true cuando los planetas y puntos de salto del sistema son visibles y elegibles como destino en el mapa.
    static func planetsSelectable(zEff: Float) -> Bool {
        midBlend(zEff: zEff) > planetSelectableMidBlend
    }

    static func planetsSelectable(zoom: Float, viewport: CGSize) -> Bool {
        planetsSelectable(zEff: zEff(zoom: zoom, viewport: viewport))
    }

    /// Umbral mínimo de opacidad con el que se dibuja y se puede seleccionar un marcador de flota.
    static let fleetMinVisibleOpacity: CGFloat = 0.01

    /// true cuando el zoom muestra naves de sistema (agrupadas por nodo) en lugar de triángulos galácticos (por estrella).
    static func isSystemFleetView(zoom: Float, fitZoom: Float) -> Bool {
        systemBlend(zoom / max(fitZoom, 0.001)) >= 0.5
    }

    /// Opacidad efectiva del marcador de flota durante el relevo entre el triángulo galáctico y el ícono de sistema.
    static func fleetMarkerOpacity(zoom: Float, fitZoom: Float) -> CGFloat {
        let sysK = CGFloat(systemBlend(zoom / max(fitZoom, 0.001)))
        return sysK < 0.5 ? (1 - sysK * 2) : ((sysK - 0.5) * 2)
    }

    /// true si los marcadores de flota son visibles (no se omiten durante el fundido de zoom).
    static func fleetMarkersVisible(zoom: Float, fitZoom: Float) -> Bool {
        fleetMarkerOpacity(zoom: zoom, fitZoom: fitZoom) > fleetMinVisibleOpacity
    }

    /// Posición de un planeta (o campo de asteroides) en unidades de galaxia en el instante `t` del reloj de órbitas
    /// (GalaxyOrbit.now() por defecto): la posición del servidor (dx, dy) girada alrededor de su estrella.
    /// Todo lo que dibuja, apunta o prueba clics sobre un planeta debe pasar por aquí.
    static func planetPosition(_ p: MpPlanetDto, star: StarSummary, at t: Double = GalaxyOrbit.now()) -> SIMD2<Float> {
        let a = GalaxyOrbit.angle(p, at: t)
        guard a != 0 else { return SIMD2<Float>(star.x + p.dx, star.y + p.dy) }
        // Sentido horario visto desde arriba (Orbiter de Unity: RotateAround(up, +ángulo)); en el mundo +Y es arriba
        let c = cos(a), s = sin(a)
        return SIMD2<Float>(star.x + p.dx * c + p.dy * s, star.y - p.dx * s + p.dy * c)
    }

    /// Radio en pantalla (pt) de un punto de salto: el del mapa Metal, el selector y el área de clic.
    static func warpgateRadius(zEff: Float, ui: CGFloat) -> CGFloat { (7.5 + 5.5 * CGFloat(closeBlend(zEff: zEff))) * ui }

    /// Posición real de un punto de salto en unidades de galaxia.
    static func warpgatePosition(_ wg: MpWarpgateDto, star: StarSummary) -> SIMD2<Float> {
        SIMD2<Float>(star.x + wg.dx, star.y + wg.dy)
    }

    /// Radio visual del globo de un planeta en unidades de galaxia (a zoom de sistema 360, mediano ≈ 29 px).
    static func globeRadius(_ p: MpPlanetDto) -> Float {
        globeRadius(sizeKey: p.sizeKey, isGasGiant: p.isGasGiant, explored: p.explored)
    }

    /// Radio de una estrella en unidades de galaxia: las azules y las rojas son gigantes, las marrones apenas estrellas.
    static func starRadius(_ s: StarSummary) -> Float {
        let k = s.starTypeKey.lowercased()
        if s.isBlackHole { return 0.09 }
        if k.contains("black_hole") { return 0.085 }
        if k.contains("blue") { return 0.122 }
        if k.contains("red") { return 0.116 }
        if k.contains("brown") { return 0.082 }
        return k.contains("orange") ? 0.100 : 0.106
    }

    static func globeRadius(sizeKey: String, isGasGiant: Bool, explored: Bool) -> Float {
        if !explored { return 0.082 }
        let k = sizeKey.lowercased()
        let f: Float
        if isGasGiant || k.contains("gas") { f = 1.50 }
        else if k.contains("tiny") { f = 0.60 }
        else if k.contains("small") { f = 0.78 }
        else if k.contains("large") { f = 1.18 }
        else if k.contains("huge") { f = 1.38 }
        else { f = 1.0 }
        return 0.082 * f
    }

    /// Radio en pantalla (pt) de un planeta, con un mínimo legible en zoom medio.
    static func screenGlobeRadius(_ p: MpPlanetDto, zoom: Float, ui: CGFloat) -> CGFloat {
        max(4.5 * ui, CGFloat(globeRadius(p) * zoom))
    }

    /// Hasta dónde llega por la derecha una tarjeta del mapa que empieza en `top`: a la altura de la ventana de novedades, hasta ella.
    @MainActor static func cardRightLimit(_ width: CGFloat, top: CGFloat, margin: CGFloat, ui: CGFloat) -> CGFloat {
        let news = NewsState.shared.popupHeight
        return width - (news > 0 && top < (58 + news + 8) * ui ? (NewsPopup.width + 78) * ui : margin)
    }

    /// Altura y tamaño de letra del nombre del sistema, bajo su límite exterior.
    static func systemName(_ sys: MpSystemDto, center c: CGPoint, zoom: Float, zEff: Float, ui: CGFloat) -> (y: CGFloat, size: CGFloat) {
        let size = max(11 * ui, min(46 * ui, CGFloat(zEff) * 0.135 * ui))
        return (c.y + CGFloat(max(sys.boundaryRadius, 0.7) * zoom * tilt) + max(10 * ui, min(36 * ui, size * 0.72)), size)
    }

    /// Extremo real de una ruta estelar sobre el borde del sistema `star` hacia `otherStar`.
    static func laneEndpoint(from star: StarSummary, to other: StarSummary, system: MpSystemDto?) -> SIMD2<Float> {
        if let sys = system, sys.showBoundary {
            if let wg = sys.warpgates.first(where: { $0.toStarIds.contains(other.id) }) {
                return warpgatePosition(wg, star: star)
            }
            let d = SIMD2<Float>(other.x - star.x, other.y - star.y)
            let len = simd_length(d)
            if len > 0.001, sys.boundaryRadius > 0 {
                return SIMD2<Float>(star.x, star.y) + (d / len) * sys.boundaryRadius
            }
        }
        return SIMD2<Float>(star.x, star.y)
    }

    /// Un ícono de flota en el mapa: agrupa las flotas del mismo dueño en el mismo lugar.
    struct FleetMarker {
        let fleet: FleetSummary
        let members: [FleetSummary]
        var pos: SIMD2<Float>
        /// Dirección de avance en espacio de pantalla (Y ya escalado por tilt) para orientar el triángulo; nil = en órbita.
        let heading: SIMD2<Float>?
        /// Menos de 1 mientras la traga o la devuelve un agujero de gusano.
        var scale: CGFloat = 1
    }

    // fleetMarkers (posición de los íconos y su animación) vive en GalaxyFleetsMotion.swift

    /// Posición en mundo de un nodo de ruta: en la galaxia se agrupa en la estrella; en cuanto el planeta
    /// (o punto de salto) es visible y elegible como destino, usa su centro proyectable exacto en el sistema.
    static func routeNodePosition(
        _ n: RouteNodeDto,
        snap: GalaxySnapshot,
        zoom: Float,
        fitZoom: Float,
        detail: StarDetail?,
        viewport: CGSize? = nil
    ) -> SIMD2<Float> {
        let k = systemBlend(zoom / max(fitZoom, 0.001))
        guard let sid = n.starId, let st = snap.stars.first(where: { $0.id == sid }) else { return SIMD2<Float>(n.x, n.y) }
        let center = SIMD2<Float>(st.x, st.y)
        var system = SIMD2<Float>(n.x, n.y)
        let selectable = viewport.map { planetsSelectable(zoom: zoom, viewport: $0) } ?? false
        if n.kind == "planet", let planet = snap.map?.planets.first(where: { $0.id == n.id }) {
            system = planetPosition(planet, star: st)
            if selectable { return system }
        } else if n.kind == "warpgate" {
            if let sys = snap.map?.systems.first(where: { $0.starId == sid }),
               let wg = sys.warpgates.first(where: { $0.id == n.id }) {
                system = warpgatePosition(wg, star: st)
            } else {
                let d = system - center
                let r = snap.map?.systems.first(where: { $0.starId == sid })?.boundaryRadius ?? 0.85
                if simd_length(d) > 0.0001 {
                    system = center + simd_normalize(d) * r
                }
            }
            if selectable { return system }
        } else if n.kind == "star" {
            return center
        }
        return center * (1 - k) + system * k
    }
}

// MARK: - Órbitas de los planetas alrededor de su estrella
// La posición orbital depende del turno:
// al terminar un turno los planetas y asteroides recorren el paso nuevo con una animación corta y suave, y el resto del
// tiempo quedan quietos.
//
// Anticolisión: las órbitas del juego están separadas solo 0,15 u. (0,108 verticalmente con tilt 0,72), menos que la suma
// de radios de dos planetas; con velocidades keplerianas distintas los interiores alcanzan a los exteriores y se solapan.
// Por eso todos los cuerpos de una misma estrella giran juntos a la misma velocidad angular (7,5°–10,5° por turno según la
// estrella), preservando la separación de SolarSystemGenerator (MIN_NODE_DISTANCE = 0,55) en todos los turnos. Además,
// `sync(planets:)` aplica una separación angular estática mínima si en algún sistema muy denso dos cuerpos parten más
// cerca que `(R1 + R2 + pad) / tilt`, garantizando cero solapes incluso al pasar por arriba/abajo de la elipse inclinada.

enum GalaxyOrbit {
    /// Grados por turno base (cada estrella varía suavemente entre 7,5° y 10,5°).
    static let degreesPerTurn: Double = 9.0
    /// Duración de la animación de un turno, en segundos de mapa visible.
    /// MOO_ORBIT_DUR=<segundos> la alarga para capturar cuadros intermedios (cada captura bloquea ~0,6 s el hilo principal).
    static let animationSeconds: Double = ProcessInfo.processInfo.environment["MOO_ORBIT_DUR"].flatMap(Double.init) ?? 1.6
    /// Gancho de capturas: MOO_ORBIT_T=<turnos> fija la fase de las órbitas (0 = posiciones del servidor; admite decimales).
    static let fixedTime: Double? = ProcessInfo.processInfo.environment["MOO_ORBIT_T"].flatMap(Double.init)
    /// MOO_NO_ORBIT=1 deja todo en las posiciones del servidor; MOO_ORBIT=1 (o `defaults write <bundle> MOO_ORBIT -bool true`)
    /// anima el paso aunque MOO_NO_ANIM=1 o «Reducir animaciones» estén activos, como MOO_SPIN con el giro.
    static let frozenByEnv = ProcessInfo.processInfo.environment["MOO_NO_ORBIT"] == "1"
    static let forced = ProcessInfo.processInfo.environment["MOO_ORBIT"] == "1" || UserDefaults.standard.bool(forKey: "MOO_ORBIT")
    /// Con las animaciones apagadas la posición del turno nuevo aparece de golpe.
    static var instant: Bool { frozenByEnv || fixedTime != nil || (!forced && MooAnim.disabled()) }
    /// true solo mientras se anima el paso de un turno con el mapa a la vista.
    static var moving: Bool { animating && !covered && fixedTime == nil }

    private static var target: Double = 0        // fase del turno actual
    private static var from: Double = 0          // fase donde arrancó la animación
    private static var elapsed: Double = 0       // segundos de animación ya recorridos
    private static var runningSince: CFTimeInterval?
    private static var animating = false
    private static var known = false             // ya se vio un turno (el primero salta sin animar)
    private static var frames = 0
    private static var timer: Timer?
    /// Un menú opaco, una pantalla o el proceso del turno tapan el mapa (GameStore.orbitaTapada, lo fija ContentView):
    /// la animación espera y sigue donde iba al destaparlo, para que se vea.
    private static var covered = false

    /// Ajuste angular estático (radianes, horario) por planeta para separar pares que ya partieran demasiado cerca.
    private static var lastSyncSignature: Int = 0
    private static var staticOffsetByPlanet: [Int: Float] = [:]

    /// Recalcula ajustes estáticos mínimos por estrella solo cuando cambia el conjunto de planetas del snapshot.
    static func sync(planets: [MpPlanetDto]) {
        guard !frozenByEnv else { return }
        var hasher = Hasher()
        hasher.combine(planets.count)
        for p in planets {
            hasher.combine(p.id)
            hasher.combine(p.starId)
            hasher.combine(p.dx.bitPattern)
            hasher.combine(p.dy.bitPattern)
        }
        let sig = hasher.finalize()
        guard sig != lastSyncSignature else { return }
        lastSyncSignature = sig

        let byStar = Dictionary(grouping: planets, by: \.starId)
        var offsets: [Int: Float] = [:]
        let tilt = GalaxyLayout.tilt
        let pad: Float = 0.04

        for (_, group) in byStar where group.count > 1 {
            let sorted = group.sorted { $0.id < $1.id }
            let n = sorted.count
            var radii = [Float](repeating: 0, count: n)
            var visR = [Float](repeating: 0, count: n)
            var phiInit = [Float](repeating: 0, count: n)
            for i in 0..<n {
                let p = sorted[i]
                radii[i] = hypot(p.dx, p.dy)
                // Radio visual invariante (peor caso gigante gaseoso = 0,123) para que explorar un planeta
                // nunca cambie su separación ni lo haga saltar entre partidas guardadas y recargadas.
                visR[i] = (p.isAsteroid || p.isAntaranRelic) ? 0.10 : 0.123
                phiInit[i] = atan2(p.dy, p.dx)
            }

            var phi = phiInit
            var moved = false
            for _ in 0..<32 {
                var anyConflict = false
                for i in 0..<n {
                    guard radii[i] > 0.01 else { continue }
                    for j in (i + 1)..<n {
                        guard radii[j] > 0.01 else { continue }
                        let ix = radii[i] * cos(phi[i]), iy = radii[i] * sin(phi[i])
                        let jx = radii[j] * cos(phi[j]), jy = radii[j] * sin(phi[j])
                        let d = hypot(jx - ix, jy - iy)
                        let maxPossible = (radii[i] + radii[j]) * 0.94
                        let req = min((visR[i] + visR[j] + pad) / tilt, maxPossible)
                        if d < req {
                            anyConflict = true
                            moved = true
                            var dPhi = phi[j] - phi[i]
                            while dPhi > .pi { dPhi -= 2 * .pi }
                            while dPhi < -.pi { dPhi += 2 * .pi }
                            let sign: Float = abs(dPhi) < 1e-4 ? 1 : (dPhi >= 0 ? 1 : -1)
                            let avgR = max(0.25, 0.5 * (radii[i] + radii[j]))
                            let step = min(0.22, ((req - d) / avgR) * 0.48 + 0.015)
                            phi[i] -= sign * step
                            phi[j] += sign * step
                        }
                    }
                }
                if !anyConflict { break }
            }

            if moved {
                for i in 0..<n {
                    var cw = phiInit[i] - phi[i]
                    while cw > .pi { cw -= 2 * .pi }
                    while cw < -.pi { cw += 2 * .pi }
                    if abs(cw) > 1e-4 {
                        offsets[sorted[i].id] = cw
                    }
                }
            }
        }
        staticOffsetByPlanet = offsets
    }

    /// Velocidad angular uniforme por estrella (grados por turno, horario) para que sus planetas nunca se alcancen ni solapen.
    private static func starDegreesPerTurn(starId: Int) -> Double {
        let h = UInt64(bitPattern: Int64(starId)) &* 6364136223846793005 &+ 1442695040888963407
        let frac = Double((h >> 33) & 0xFFFF) / 65535.0
        return (degreesPerTurn - 1.5) + frac * 3.0
    }

    /// Turno de la partida. `animate` solo al terminar un turno (GameStore.applySnapshot); al cargar o crear una partida
    /// los planetas aparecen ya en la posición de ese turno.
    @MainActor static func setTurn(_ turn: Int, animate: Bool) {
        let new = Double(turn)
        let was = known
        known = true
        guard new != target else { return }
        if animate && was && new > target && !instant {
            from = animating ? now() : target
            target = new
            elapsed = 0
            animating = true
            frames = 0
            if covered {
                runningSince = nil
                stopTimer()
            } else {
                runningSince = CACurrentMediaTime()
                startTimer()
            }
            fputs("[orbitas] turno \(turn): anima la órbita desde fase \(String(format: "%.2f", from))\(covered ? " (espera: mapa tapado)" : "")\n", stderr)
        } else {
            target = new
            finish()
            fputs("[orbitas] turno \(turn): posición sin animar\n", stderr)
        }
        OrbitClock.shared.frame &+= 1
    }

    static func setCovered(_ value: Bool) {
        guard value != covered else { return }
        covered = value
        if animating {
            if value {
                elapsed += runningSince.map { CACurrentMediaTime() - $0 } ?? 0
                runningSince = nil
                stopTimer()
            } else {
                runningSince = CACurrentMediaTime()
                startTimer()
            }
        } else if value {
            stopTimer()
        }
        fputs("[orbitas] reloj \(value ? "en pausa (mapa tapado)" : "corriendo")\(animating ? " con animación pendiente" : "")\n", stderr)
    }

    /// Fase de las órbitas en turnos. Se llama por cada planeta en cada cuadro: no escribe nada.
    static func now() -> Double {
        if let fixedTime { return fixedTime }
        if frozenByEnv { return 0 }
        guard animating else { return target }
        let e = elapsed + (runningSince.map { CACurrentMediaTime() - $0 } ?? 0)
        let k = min(1, e / animationSeconds)
        return from + (target - from) * (k * k * (3 - 2 * k))
    }

    private static func finish() {
        animating = false
        runningSince = nil
        stopTimer()
    }

    private static func startTimer() {
        guard timer == nil, animating, !covered else { return }
        let t = Timer(timeInterval: 1 / 30, repeats: true) { _ in MainActor.assumeIsolated { tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private static func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    /// 30 Hz solo mientras dura la animación: avisa a las capas SwiftUI y al hover, y la cierra al llegar.
    @MainActor private static func tick() {
        guard animating, !covered, let since = runningSince else { stopTimer(); return }
        frames += 1
        let e = elapsed + (CACurrentMediaTime() - since)
        if e >= animationSeconds {
            finish()
            fputs("[orbitas] animación terminada (\(frames) cuadros); el reloj queda detenido\n", stderr)
        }
        OrbitClock.shared.frame &+= 1
        NotificationCenter.default.post(name: .galaxyOrbitFrame, object: nil)
    }

    /// Ángulo recorrido (radianes, positivo = horario) por el planeta en la fase `t` (turnos).
    static func angle(_ p: MpPlanetDto, at t: Double) -> Float {
        if frozenByEnv { return 0 }
        let baseOffset = staticOffsetByPlanet[p.id] ?? 0
        guard t != 0 else { return baseOffset }
        let r = Double(p.orbitDistance > 0.01 ? p.orbitDistance : simd_length(SIMD2<Float>(p.dx, p.dy)))
        guard r > 0.01 else { return baseOffset }
        let w = starDegreesPerTurn(starId: p.starId)
        let deg = (w * t).truncatingRemainder(dividingBy: 360)
        return baseOffset + Float(deg * .pi / 180)
    }
}

extension Notification.Name {
    /// Un cuadro de la animación de órbitas (también el último, con `GalaxyOrbit.moving` ya en false).
    static let galaxyOrbitFrame = Notification.Name("galaxyOrbitFrame")
}

/// Reloj de las capas SwiftUI: cambia solo mientras se anima el paso de un turno (o al saltar a otro), así que con el
/// mapa quieto no se redibuja nada.
@MainActor final class OrbitClock: ObservableObject {
    static let shared = OrbitClock()
    @Published var frame = 0
}

/// Redibuja su contenido en cada cuadro de la animación de órbitas y en los saltos de turno; quieto, solo cuando cambian la
/// cámara o la partida. El contenido recibe la fase de órbita del cuadro: un Canvas debe usarla dentro de su cierre (si el
/// cierre captura los mismos valores que el cuadro anterior, SwiftUI no lo vuelve a dibujar). `visible` ya no hace falta
/// (no hay reloj propio que pausar) y se mantiene para no tocar las llamadas existentes.
struct OrbitTicker<Content: View>: View {
    let visible: Bool
    @ViewBuilder let content: (Double) -> Content
    @ObservedObject private var clock = OrbitClock.shared

    var body: some View {
        let _ = clock.frame
        content(GalaxyOrbit.now())
    }
}

extension GameStore {
    /// El mapa no se ve del todo: la animación de la órbita (GalaxyOrbit) y las rutas esperan a que vuelva.
    var orbitaTapada: Bool {
        mapaTapado || screen != .galaxy || isBusy || !postTurnQueue.isEmpty || colonizacion != nil || endGame != nil || loadingOverlay != nil
    }
}

// MARK: - Nombres de estrellas (galaxia) y widgets de colonias (zoom medio y vista de sistema)
// Esta capa se dibuja encima de GalaxyFleetsOverlay para que los widgets de colonia nunca queden
// tapados por las insignias de flotas (ref: raw_31_paradise_widgets.png).

struct GalaxyLabelsOverlay: View {
    @ObservedObject var store: GameStore
    @ObservedObject var camera: GalaxyCamera
    @ObservedObject private var prefs = GamePrefs.shared
    @State private var tooltipSize: CGSize = CGSize(width: 210, height: 96)

    var body: some View {
        GeometryReader { geo in
            if let snap = store.snapshot, store.screen == .galaxy {
                let _ = snap.map.map { GalaxyOrbit.sync(planets: $0.planets) }
                let ui = GalaxyLayout.uiScale(for: geo.size)
                let zEff = GalaxyLayout.zEff(zoom: camera.zoom, viewport: geo.size)
                let starTagFade = 1 - Double(GalaxyLayout.smoothstep(54, 68, zEff))
                let colonyFade = Double(GalaxyLayout.smoothstep(56, 70, zEff))   // entra cuando sale el nombre de la estrella
                let ringsInteractive = colonyFade > 0.25 && !store.mapaTapado && store.pendingMoveFleetId == nil

                // Los widgets de colonia siguen a su planeta en órbita (30 Hz solo mientras se ven)
                OrbitTicker(visible: colonyFade > 0.01 && !store.mapaOculto) { orbitT in
                ZStack(alignment: .topLeading) {
                    // 1. Etiquetas de estrella en vista galáctica (UUIGalaxyStarNames)
                    if starTagFade > 0.01 {
                        GalaxyStarNames(stars: snap.stars, camera: camera, capitalId: store.capitalStarId,
                                        selectedId: store.selectedStarId, zEff: zEff, ui: ui)
                        .opacity(starTagFade)
                        .allowsHitTesting(false)
                    }

                    // 2. Widgets de colonia (PlanetColonyInfo) sobre todos los planetas colonizados visibles
                    if colonyFade > 0.01, let map = snap.map {
                        let starById = Dictionary(uniqueKeysWithValues: snap.stars.map { ($0.id, $0) })
                        // Escala ligeramente más compacta en zoom medio, tamaño completo en vista de sistema
                        let widgetScale = ui * (0.86 + 0.14 * CGFloat(GalaxyLayout.smoothstep(90, 240, zEff)))
                        let tips: [(colony: MpColonyWidgetDto, tip: CGPoint, radius: CGFloat)] = map.planets.compactMap { planet in
                            guard let col = planet.colony, let star = starById[planet.starId] else { return nil }
                            let p = camera.worldToScreen(GalaxyLayout.planetPosition(planet, star: star, at: orbitT))
                            guard p.x > -140 && p.x < geo.size.width + 140 && p.y > -80 && p.y < geo.size.height + 80 else { return nil }
                            let r = GalaxyLayout.screenGlobeRadius(planet, zoom: camera.zoom, ui: ui)
                            return (col, CGPoint(x: p.x, y: p.y - r - 6 * ui), r)
                        }
                        let threats = MapThreats(snap)
                        let warnings: [(star: Int, text: String, at: CGPoint)] = threats.systems.compactMap { sid, text in
                            guard let star = starById[sid], let sys = map.systems.first(where: { $0.starId == sid }) else { return nil }
                            let c = camera.worldToScreen(SIMD2<Float>(star.x, star.y)), name = GalaxyLayout.systemName(sys, center: c, zoom: camera.zoom, zEff: zEff, ui: ui)
                            guard c.x > -140, c.x < geo.size.width + 140, c.y > -80, c.y < geo.size.height + 80 else { return nil }
                            return (sid, text, CGPoint(x: c.x, y: min(name.y + name.size / 2 + 12 * ui, geo.size.height - 14 * ui)))
                        }
                        let view = CGRect(origin: .zero, size: geo.size).insetBy(dx: -40, dy: -40)
                        let soft: [CGRect] = map.planets.compactMap { p in
                            guard p.explored, !p.isAsteroid, let star = starById[p.starId] else { return nil }
                            let c = camera.worldToScreen(GalaxyLayout.planetPosition(p, star: star, at: orbitT)), r = GalaxyLayout.screenGlobeRadius(p, zoom: camera.zoom, ui: ui)
                            return view.contains(c) ? CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r) : nil
                        } + map.systems.flatMap { sys -> [CGRect] in
                            guard sys.showBoundary, let star = starById[sys.starId] else { return [] }
                            return sys.warpgates.filter(\.discovered).compactMap { w in
                                let c = camera.worldToScreen(GalaxyLayout.warpgatePosition(w, star: star)), r = GalaxyLayout.warpgateRadius(zEff: zEff, ui: ui)
                                return view.contains(c) ? CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r) : nil
                            }
                        }
                        let _ = ColonyWidgetFit.update(tips, threats: threats, reserved: warnings.map {
                            CGRect(x: $0.at.x - 75 * widgetScale, y: $0.at.y - 9 * widgetScale, width: 150 * widgetScale, height: 18 * widgetScale)
                        }, soft: soft, scale: widgetScale, ui: ui)
                        ZStack(alignment: .topLeading) {
                            Canvas { ctx, _ in
                                for w in tips { drawLeader(ctx, w, ui: ui) }
                                guard prefs.planetPlates else { return }
                                for w in tips {
                                    let d = ColonyWidgetFit.offset(w.colony.colonyId)
                                    PlateInk.draw(ctx, w.colony, threat: threats.colonies[w.colony.colonyId], at: CGPoint(x: w.tip.x + d.width, y: w.tip.y + d.height),
                                                  scale: widgetScale, notch: hypot(d.width, d.height) < 2)
                                }
                            }
                            ForEach(prefs.planetPlates ? [] : tips, id: \.colony.colonyId) { w in
                                let d = ColonyWidgetFit.offset(w.colony.colonyId)
                                PlanetColonyWidget(colony: w.colony, threat: threats.colonies[w.colony.colonyId], notch: hypot(d.width, d.height) < 2, interactive: false)
                                    .frame(height: 62, alignment: .bottom)
                                    .scaleEffect(widgetScale, anchor: .bottom)
                                    .position(x: w.tip.x + d.width, y: w.tip.y - 31 + d.height)
                            }
                            ForEach(warnings, id: \.star) { w in
                                ThreatPill(text: w.text, here: w.text.contains("here")).scaleEffect(widgetScale).position(w.at)
                            }
                        }
                        .opacity(colonyFade)

                        // 3. Tooltip flotante de población / producción encima de todos los widgets
                        if ringsInteractive, let active = camera.hoveredColonyRing,
                           let planet = map.planets.first(where: { $0.colony?.colonyId == active.colonyId }),
                           let col = planet.colony, col.isOwn,
                           (active.kind == .population || col.isBuilding),
                           let star = starById[planet.starId] {
                            colonyRingTooltipLayer(
                                colony: col,
                                kind: active.kind,
                                planet: planet,
                                star: star,
                                orbitT: orbitT,
                                widgetScale: widgetScale,
                                viewport: geo.size,
                                ui: ui
                            )
                            .id(active)
                            .zIndex(100)
                        }
                    }
                }
                }
            }
        }
        .allowsHitTesting(false)
        .onChange(of: store.mapaTapado) { _, covered in
            if covered { camera.hoveredColonyRing = nil }
        }
        .onChange(of: store.screen) { _, newScreen in
            if newScreen != .galaxy { camera.hoveredColonyRing = nil }
        }
        .onChange(of: store.pendingMoveFleetId) { _, pending in
            if pending != nil { camera.hoveredColonyRing = nil }
        }
        .onChange(of: camera.zoom) { _, newZoom in
            let zEff = GalaxyLayout.zEff(zoom: newZoom, viewport: camera.viewportSize)
            if GalaxyLayout.midBlend(zEff: zEff) <= 0.25 {
                camera.hoveredColonyRing = nil
            }
        }
    }

    /// Une con su planeta un nombre que no cupo encima.
    private func drawLeader(_ ctx: GraphicsContext, _ w: (colony: MpColonyWidgetDto, tip: CGPoint, radius: CGFloat), ui: CGFloat) {
        guard let place = ColonyWidgetFit.places[w.colony.colonyId], hypot(place.offset.width, place.offset.height) >= 2 else { return }
        let planet = CGPoint(x: w.tip.x, y: w.tip.y + 6 * ui + w.radius)
        let box = place.name.union(place.icons), under = box.midY > planet.y
        let end = CGPoint(x: w.tip.x + place.offset.width, y: under ? box.minY : place.name.maxY)
        let dx = end.x - planet.x, dy = end.y - planet.y, d = max(hypot(dx, dy), 0.1)
        guard d > w.radius + 3 * ui else { return }
        var p = Path()
        p.move(to: CGPoint(x: planet.x + dx / d * (w.radius + 2 * ui), y: planet.y + dy / d * (w.radius + 2 * ui)))
        p.addLine(to: end)
        ctx.stroke(p, with: .color(.black.opacity(0.6)), lineWidth: 2.6 * ui)
        ctx.stroke(p, with: .color(Moo.race(w.colony.ownerColorHex).opacity(0.9)), lineWidth: 1.1 * ui)
    }

    @ViewBuilder
    private func colonyRingTooltipLayer(
        colony: MpColonyWidgetDto,
        kind: ColonyWidgetRingKind,
        planet: MpPlanetDto,
        star: StarSummary,
        orbitT: Double,
        widgetScale: CGFloat,
        viewport: CGSize,
        ui: CGFloat
    ) -> some View {
        let p = camera.worldToScreen(GalaxyLayout.planetPosition(planet, star: star, at: orbitT))
        let r = GalaxyLayout.screenGlobeRadius(planet, zoom: camera.zoom, ui: ui)
        let moved = ColonyWidgetFit.offset(colony.colonyId)
        let notchTipY = p.y - r - 6 * ui + moved.height
        let hasIcons = !colony.icons.isEmpty || (colony.isOwn && colony.pollution > 0)
        let plates = prefs.planetPlates, span = ColonyWidgetFit.span(colony, kind)
        let widgetHeight: CGFloat = (hasIcons ? (plates ? PlateLayout.marksTop : 45) : (plates ? 30 : 28)) * widgetScale
        let ringOffsetX: CGFloat = plates ? (span.lowerBound + span.upperBound) / 2 : (ColonyWidgetFit.nameWidth(colony) / 2 + 28) * (kind == .population ? -1 : 1)
        let anchorX = p.x + moved.width + ringOffsetX * widgetScale

        let cardW = tooltipSize.width * ui
        let cardH = tooltipSize.height * ui
        let margin = 12 * ui
        let topLimit = Moo.topBarHeight * ui + 8 * ui

        let rawX = min(max(margin, anchorX - cardW * 0.5), max(margin, viewport.width - cardW - margin))
        let aboveY = notchTipY - widgetHeight - 10 * ui - cardH
        let rawY = aboveY >= topLimit
            ? aboveY
            : min(max(topLimit, max(p.y + r, notchTipY) + 10 * ui), max(topLimit, viewport.height - cardH - margin))

        ColonyRingTooltipCard(colony: colony, kind: kind)
            .background(
                GeometryReader { g in
                    Color.clear
                        .onAppear {
                            if g.size.width > 10 && g.size.height > 10 { tooltipSize = g.size }
                        }
                        .onChange(of: g.size) { _, newSize in
                            if newSize.width > 10 && newSize.height > 10 { tooltipSize = newSize }
                        }
                }
            )
            .scaleEffect(ui, anchor: .topLeading)
            .offset(x: rawX, y: rawY)
            .allowsHitTesting(false)
    }
}

// MARK: - Zoom medio y vista de sistema: límites punteados (OutterOrbit), órbitas, asteroides y todos los planetas conocidos

struct GalaxySystemOverlay: View {
    @ObservedObject var store: GameStore
    @ObservedObject var camera: GalaxyCamera

    var body: some View {
        GeometryReader { geo in
            if let snap = store.snapshot, let map = snap.map, store.screen == .galaxy {
                let ui = GalaxyLayout.uiScale(for: geo.size)
                let zEff = GalaxyLayout.zEff(zoom: camera.zoom, viewport: geo.size)
                let bFade = Double(GalaxyLayout.boundaryBlend(zEff: zEff))
                let pFade = Double(GalaxyLayout.midBlend(zEff: zEff))
                let closeK = Double(GalaxyLayout.closeBlend(zEff: zEff))

                if bFade > 0.01 {
                    let _ = GalaxyOrbit.sync(planets: map.planets)
                    let starById = Dictionary(uniqueKeysWithValues: snap.stars.map { ($0.id, $0) })
                    let planetsByStar = Dictionary(grouping: map.planets, by: \.starId)
                    let z = CGFloat(camera.zoom)
                    let tilt = CGFloat(GalaxyLayout.tilt)

                    // Filtrar sistemas visibles en pantalla para mantener 60 fps en galaxias grandes
                    let visibleSystems: [(MpSystemDto, StarSummary, CGPoint)] = map.systems.compactMap { sys in
                        guard let star = starById[sys.starId] else { return nil }
                        let c = camera.worldToScreen(SIMD2<Float>(star.x, star.y))
                        let rPx = CGFloat(max(sys.boundaryRadius, 0.85)) * z + 120 * ui
                        guard c.x + rPx > 0, c.x - rPx < geo.size.width,
                              c.y + rPx > 0, c.y - rPx < geo.size.height else { return nil }
                        return (sys, star, c)
                    }

                    ZStack(alignment: .topLeading) {
                        // Planetas en órbita: solo el Canvas sigue sus posiciones a 30 Hz mientras se ven
                        OrbitTicker(visible: pFade > 0.01 && !store.mapaOculto) { orbitT in
                        Canvas { ctx, _ in
                            for (sys, star, c) in visibleSystems {
                                let sysPlanets = planetsByStar[star.id] ?? []

                                // 1. Brillo ambiental suave del color de la estrella dentro del sistema
                                if pFade > 0.01 && (star.discovered || sys.showBoundary) {
                                    drawSystemAmbiance(ctx, star: star, center: c, boundaryR: sys.boundaryRadius, zoom: z, tilt: tilt, alpha: pFade)
                                }

                                // 2. Órbitas sólidas finas de cada planeta (no asteroides)
                                if pFade > 0.01 && !sysPlanets.isEmpty {
                                    drawPlanetOrbits(ctx, planets: sysPlanets, center: c, zoom: z, tilt: tilt, alpha: pFade, closeK: closeK)
                                }

                                // 3. Límite punteado del sistema (OutterOrbit) cuando showBoundary == true
                                if sys.showBoundary && sys.boundaryRadius > 0.05 {
                                    drawSystemBoundary(ctx, radius: sys.boundaryRadius, center: c, zoom: z, tilt: tilt, alpha: bFade, closeK: closeK, ui: ui)
                                    // Conos sutiles de salto hacia afuera en vista cercana (ref 54 y raw_32)
                                    if closeK > 0.05 {
                                        drawWarpFunnels(ctx, system: sys, star: star, zoom: z, alpha: closeK, ui: ui)
                                    }
                                }

                                // 4. Cinturones de asteroides y globos planetarios de todos los sistemas conocidos
                                if pFade > 0.01 && !sysPlanets.isEmpty {
                                    var pCtx = ctx
                                    pCtx.opacity = pFade
                                    for planet in sysPlanets.sorted(by: { $0.orbitDistance < $1.orbitDistance }) {
                                        if planet.isAsteroid || planet.isAntaranRelic {
                                            // Anillo de rocas, cúmulo y ruinas antaranas en 3D: GalaxySystemObjects3D.swift
                                            continue
                                        } else {
                                            drawPlanet(pCtx, planet: planet, star: star, starCenter: c, zoom: z, ui: ui, t: orbitT)
                                        }
                                    }
                                }
                            }
                        }
                        }

                        // 5. Nombre sutil del sistema tendido bajo el límite exterior (ref 53 y 54)
                        if pFade > 0.01 {
                            ForEach(visibleSystems, id: \.0.starId) { sys, star, c in
                                if sys.showBoundary && (star.nameVisible ?? star.explored) {
                                    let name = GalaxyLayout.systemName(sys, center: c, zoom: camera.zoom, zEff: zEff, ui: ui), fontSize = name.size
                                    Text(star.name.uppercased())
                                        .font(Moo.titleLightExact(fontSize))
                                        .kerning(max(1.2, fontSize * 0.085))
                                        .foregroundStyle(Color(hex: "#A9B8D8").opacity(0.32 + 0.24 * closeK))
                                        .fixedSize()
                                        .rotation3DEffect(.degrees(44), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
                                        .position(x: c.x, y: name.y)
                                }
                            }
                            .opacity(pFade)
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// Halo ambiental sutil del color de la estrella dentro del círculo del sistema (refs 53, 32, 54).
    private func drawSystemAmbiance(_ ctx: GraphicsContext, star: StarSummary, center c: CGPoint, boundaryR: Float, zoom z: CGFloat, tilt: CGFloat, alpha: Double) {
        let rgba = starTypeRGBA(star.starTypeKey, isBlackHole: star.isBlackHole, isOrion: star.isOrion)
        let tint = Color(red: Double(rgba.x), green: Double(rgba.y), blue: Double(rgba.z))
        let rx = CGFloat(max(boundaryR, 0.85)) * z * 1.05
        let ry = rx * tilt
        var g = ctx
        g.translateBy(x: c.x, y: c.y)
        // No tiñe el disco de la estrella (ni la sombra de un agujero negro), que está debajo
        let disc = CGFloat(GalaxyLayout.starRadius(star)) * z * (star.starTypeKey.contains("black_hole") ? 0.8 : 1)
        g.clip(to: Path(ellipseIn: CGRect(x: -disc, y: -disc, width: disc * 2, height: disc * 2)), options: .inverse)
        g.scaleBy(x: 1, y: tilt)
        let rect = CGRect(x: -rx, y: -rx, width: rx * 2, height: rx * 2)
        g.fill(
            Path(ellipseIn: rect),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: tint.opacity(0.24 * alpha), location: 0),
                    .init(color: tint.opacity(0.11 * alpha), location: 0.42),
                    .init(color: tint.opacity(0.03 * alpha), location: 0.80),
                    .init(color: tint.opacity(0), location: 1.0),
                ]),
                center: .zero,
                startRadius: 0,
                endRadius: rx
            )
        )
        _ = ry
    }

    /// Órbitas individuales de los planetas: muy sutiles en zoom medio, definidas en vista de sistema (ref 53, 54, 23).
    private func drawPlanetOrbits(_ ctx: GraphicsContext, planets: [MpPlanetDto], center c: CGPoint, zoom z: CGFloat, tilt: CGFloat, alpha: Double, closeK: Double) {
        let strokeAlpha = (0.045 + 0.175 * closeK) * alpha
        let lw: CGFloat = 0.8 + 0.3 * CGFloat(closeK)
        let color = Color(red: 0.46, green: 0.68, blue: 0.98).opacity(strokeAlpha)
        for planet in planets where !planet.isAsteroid && !planet.isAntaranRelic && planet.orbitDistance > 0.01 {
            let rx = CGFloat(planet.orbitDistance) * z
            let ry = rx * tilt
            let path = Path(ellipseIn: CGRect(x: c.x - rx, y: c.y - ry, width: rx * 2, height: ry * 2))
            ctx.stroke(path, with: .color(color), lineWidth: lw)
        }
    }

    /// Círculo de límite exterior del sistema (OutterOrbit): punteado tenue azul-celeste (refs 32, raw_32, 53, 54).
    private func drawSystemBoundary(_ ctx: GraphicsContext, radius: Float, center c: CGPoint, zoom z: CGFloat, tilt: CGFloat, alpha: Double, closeK: Double, ui: CGFloat) {
        let rx = CGFloat(radius) * z
        let ry = rx * tilt
        let dotStep = (3.4 + 2.4 * CGFloat(closeK)) * ui
        let lw = (1.15 + 0.65 * CGFloat(closeK)) * ui
        let style = StrokeStyle(lineWidth: lw, lineCap: .round, dash: [0.25, dotStep])
        let color = Color(red: 0.48, green: 0.72, blue: 1.0).opacity((0.38 + 0.22 * closeK) * alpha)
        let path = Path(ellipseIn: CGRect(x: c.x - rx, y: c.y - ry, width: rx * 2, height: ry * 2))
        ctx.stroke(path, with: .color(color), style: style)
    }

    /// Cono translúcido sutil saliendo de cada warpgate descubierto en vista de sistema (refs raw_32 y 54).
    private func drawWarpFunnels(_ ctx: GraphicsContext, system: MpSystemDto, star: StarSummary, zoom z: CGFloat, alpha: Double, ui: CGFloat) {
        for wg in system.warpgates where wg.discovered {
            let wgWorld = GalaxyLayout.warpgatePosition(wg, star: star)
            let p0 = camera.worldToScreen(wgWorld)
            let dirWorld = SIMD2<Float>(wg.dx, wg.dy)
            let lenW = simd_length(dirWorld)
            guard lenW > 0.001 else { continue }
            let u = dirWorld / lenW
            let p1 = camera.worldToScreen(wgWorld + u * 0.28)
            let vx = p1.x - p0.x, vy = p1.y - p0.y
            let vLen = hypot(vx, vy)
            guard vLen > 2 else { continue }
            let nx = -vy / vLen, ny = vx / vLen
            let halfW = 14 * ui * CGFloat(alpha)

            var cone = Path()
            cone.move(to: p0)
            cone.addLine(to: CGPoint(x: p1.x + nx * halfW, y: p1.y + ny * halfW))
            cone.addLine(to: CGPoint(x: p1.x - nx * halfW, y: p1.y - ny * halfW))
            cone.closeSubpath()

            ctx.fill(
                cone,
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.45, green: 0.72, blue: 1.0).opacity(0.20 * alpha),
                        Color(red: 0.35, green: 0.62, blue: 0.98).opacity(0.06 * alpha),
                        Color(red: 0.35, green: 0.62, blue: 0.98).opacity(0.0),
                    ]),
                    startPoint: p0,
                    endPoint: p1
                )
            )
        }
    }

    /// Dibuja un planeta conocido: esfera gris desconocida si `!explored` o globo real si está explorado.
    private func drawPlanet(_ ctx: GraphicsContext, planet: MpPlanetDto, star: StarSummary, starCenter: CGPoint, zoom z: CGFloat, ui: CGFloat, t: Double) {
        let sp = camera.worldToScreen(GalaxyLayout.planetPosition(planet, star: star, at: t))
        let sx = sp.x, sy = sp.y
        let r = GalaxyLayout.screenGlobeRadius(planet, zoom: Float(z), ui: ui)
        let rect = CGRect(x: sx - r, y: sy - r, width: r * 2, height: r * 2)

        if !planet.explored {
            // Planeta sin explorar: esfera gris oscura con sutil iluminación en el borde hacia la estrella (ref 53 Tammech)
            let dx = starCenter.x - sx, dy = starCenter.y - sy
            let dist = max(1, hypot(dx, dy))
            let lightCenter = CGPoint(x: sx + (dx / dist) * r * 0.42, y: sy + (dy / dist) * r * 0.42)
            ctx.fill(
                Path(ellipseIn: rect),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: Color(red: 0.36, green: 0.40, blue: 0.48), location: 0.0),
                        .init(color: Color(red: 0.17, green: 0.20, blue: 0.27), location: 0.55),
                        .init(color: Color(red: 0.07, green: 0.09, blue: 0.14), location: 1.0),
                    ]),
                    center: lightCenter,
                    startRadius: r * 0.05,
                    endRadius: r * 1.35
                )
            )
            ctx.stroke(Path(ellipseIn: rect), with: .color(Color.white.opacity(0.14)), lineWidth: 0.7)
            return
        }

        // Atmósfera / halo suave (más marcado en colonias o planetas habitables)
        let ownerHex = planet.colony?.ownerColorHex
        let glow: Color
        let glowStrength: Double
        if let hex = ownerHex {
            glow = Color(hex: hex)
            glowStrength = 0.52
        } else if planet.isGasGiant {
            let a = ColonySwfAssets.atmosphereRGB(for: PlanetSpin.skin(planet.biomeKey.lowercased(), planet.id))
            glow = Color(red: Double(a.0), green: Double(a.1), blue: Double(a.2))
            glowStrength = 0.22
        } else if planet.biomeKey.lowercased().contains("terran") || planet.biomeKey.lowercased().contains("ocean") || planet.biomeKey.lowercased().contains("gaia") {
            glow = Color(red: 0.30, green: 0.72, blue: 1.0)
            glowStrength = 0.44
        } else {
            // El color de su atmósfera; la roca pelada (barren) no tiene
            let a = ColonySwfAssets.atmosphereRGB(for: planet.biomeKey.lowercased())
            glow = Color(red: Double(a.0), green: Double(a.1), blue: Double(a.2))
            glowStrength = planet.biomeKey.lowercased().contains("barren") ? 0 : 0.30
        }

        let haloR = r * 1.38
        ctx.fill(
            Path(ellipseIn: CGRect(x: sx - haloR, y: sy - haloR, width: haloR * 2, height: haloR * 2)),
            with: .radialGradient(
                Gradient(colors: [glow.opacity(glowStrength), glow.opacity(0)]),
                center: CGPoint(x: sx, y: sy),
                startRadius: r * 0.82,
                endRadius: haloR
            )
        )

        // El globo con textura libre lo dibuja, girando, GalaxyPlanetsSpinOverlay (PlanetSpin.swift), encima de este halo
        if PlanetSpinRenderer.drawsSystemGlobe(biomeKey: planet.biomeKey) {
            return
        } else if let img = AssetCatalog.shared.planetGlobe(biomeKey: PlanetSpin.skin(planet.biomeKey, planet.id)) {
            var lit = ctx
            lit.addFilter(.brightness(0.08))
            lit.addFilter(.saturation(1.12))
            lit.draw(Image(nsImage: img), in: rect)
        } else {
            ctx.fill(Path(ellipseIn: rect), with: .color(Color(white: 0.42)))
        }
    }
}
