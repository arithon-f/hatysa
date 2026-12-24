import SwiftUI

// Aviso central del año al empezar el turno del jugador (NowPlayingTurn.swf).
//
// Qué hace el original (SWFNowPlayingTurn + UIStateGalaxy):
// - Al llegar `ServerStatus.TurnComplete` (turno nuevo ya calculado) llama a SetData("<CurrentYear> <FE_AD>"), p. ej. «2341 U.C.P.».
//   No muestra el nombre de la civilización ni «TURN N»: solo el año, con la etiqueta «YEAR» entre dos filetes.
// - El SWF no tiene bitmaps: son dos textos y un filete. Dura 92 cuadros a 60 fps (≈1,53 s):
//   cuadros 0–20 aparece (alfa 0→1), 20–60 se mantiene, 60–90 se desvanece; el año crece 1,00→1,20 de principio a fin.
// - Es AlwaysOnTop y no acepta eventos de mouse (SWFMouseButton.None), así que no bloquea clics.
// - No tiene sonido propio (solo suena STARMAP_ENDTURN al apretar NEXT TURN, que ya reproduce el store).
//
// Aquí se muestra cuando el turno ya se procesó y la cola de pantallas posteriores quedó vacía (el jugador vuelve al mapa).
// Depuración (solo arneses): MOO_TURN_BANNER_SCALE=<factor> estira la duración para poder capturar la animación a mitad.

private enum TurnBannerTiming {
    static let fps = 60.0
    static let frames = 92.0                 // cuadros del clip original
    static let fadeIn = 20.0                 // alfa 0→1
    static let fadeOutStart = 60.0           // desde aquí baja a 0 en el cuadro 90
    static let fadeOutEnd = 90.0
    static let growth = 0.2                  // escala del año al final (1,0→1,2)

    static let timeScale: Double = {
        Double(ProcessInfo.processInfo.environment["MOO_TURN_BANNER_SCALE"] ?? "") ?? 1
    }()
    static var duration: Double { frames / fps * timeScale }

    /// Alfa y escala del clip en el instante `t` (segundos desde que arranca).
    static func state(at t: Double) -> (alpha: Double, scale: Double) {
        let f = max(0, t / timeScale * fps)
        let alpha: Double
        if f < fadeIn { alpha = f / fadeIn }
        else if f < fadeOutStart { alpha = 1 }
        else { alpha = max(0, (fadeOutEnd - f) / (fadeOutEnd - fadeOutStart)) }
        return (alpha, 1 + growth * min(f, fadeOutEnd) / fadeOutEnd)
    }
}

struct NowPlayingTurnBanner: View {
    @ObservedObject var store: GameStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pendingTurn = false
    @State private var shownAt: Date?
    @State private var year = 0

    /// Turno procesado y de vuelta en el mapa: sin procesar, sin pantallas posteriores al turno por delante y con el
    /// mapa visible (no sale sobre la colonia, la investigación u otra pantalla completa).
    private var backOnMap: Bool { !store.isBusy && store.postTurnQueue.isEmpty && store.screen == .galaxy }

    var body: some View {
        ZStack {
            if let shownAt {
                TurnBannerContent(year: year, start: shownAt, animated: !MooAnim.disabled(reduceMotion: reduceMotion))
                    .transition(MooAnim.fadeTransition(reduceMotion: reduceMotion))
                    .task(id: shownAt) {
                        try? await Task.sleep(for: .seconds(TurnBannerTiming.duration))
                        if self.shownAt == shownAt { self.shownAt = nil }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)   // AcceptMouseEvents() = None
        // lastTurnElapsedMs se asigna cada vez que llega el resultado de un turno (endTurn y la ruta de diplomacia de IA)
        // Se reevalúa al marcar el turno pendiente (si ya se está en el mapa, backOnMap no cambia y no avisaría); en la
        // siguiente pasada del hilo principal, cuando el store ya encoló las pantallas que trae ese resultado
        .onReceive(store.$lastTurnElapsedMs.dropFirst()) { _ in
            pendingTurn = true
            DispatchQueue.main.async { showIfReady() }
        }
        .onChange(of: backOnMap) { _, _ in showIfReady() }
    }

    private func showIfReady() {
        guard pendingTurn, backOnMap, let y = store.snapshot?.year else { return }
        pendingTurn = false
        year = y
        withAnimation(MooAnim.notice(reduceMotion)) { shownAt = Date() }
        FileHandle.standardError.write(Data("[turnbanner] mostrado año \(y)\n".utf8))
    }
}

/// Dibujo del clip a 1440×900: el SWF es de 1920×1080 y el juego lo escala a 0,75.
private struct TurnBannerContent: View {
    let year: Int
    let start: Date
    let animated: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !animated)) { ctx in
            let s = animated ? TurnBannerTiming.state(at: ctx.date.timeIntervalSince(start)) : (alpha: 1.0, scale: 1.1)
            ZStack(alignment: .topLeading) {
                // Velo oscuro difuso detrás del año: sobre el mapa, las etiquetas de estrellas competían con el texto (mejora menor)
                Rectangle()
                    .fill(EllipticalGradient(colors: [.black.opacity(0.5), .black.opacity(0.25), .clear],
                                             center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5))
                    .frame(width: 620, height: 190)
                    .position(x: 720, y: 458)
                // Filetes teal a cada lado de la etiqueta (116 px del SWF → 87)
                Rectangle().fill(Color(hex: "#379392").opacity(0.5)).frame(width: 87, height: 1.5).position(x: 560.5, y: 439.5)
                Rectangle().fill(Color(hex: "#379392").opacity(0.5)).frame(width: 87, height: 1.5).position(x: 888.5, y: 439.5)
                Text("YEAR")
                    .font(Moo.title(18))
                    .foregroundStyle(Color(hex: "#53F5E4").opacity(0.5))
                    .position(x: 720, y: 437)
                Text(verbatim: "\(year) U.C.P.")
                    .font(Moo.title(40))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .scaleEffect(s.scale)
                    // el clip escala desde el borde superior de la caja de texto (y=58 del SWF): el centro baja 22,75 px por unidad de escala
                    .position(x: 720, y: 466 + 22.75 * (s.scale - 1))
            }
            .shadow(color: .black.opacity(0.7), radius: 5)   // legibilidad sobre el mapa claro (mejora menor)
            .opacity(s.alpha)
        }
        .frame(width: Moo.design.width, height: Moo.design.height, alignment: .topLeading)
    }
}
