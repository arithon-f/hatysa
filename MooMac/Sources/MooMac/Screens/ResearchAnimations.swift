import AppKit
import SwiftUI

// MARK: - Curvas y reloj compartido para las animaciones de Investigación
// Referencias del original:
// - StageResearchView.cs (BlackFade, cámara de laboratorio, Mentat 54_Research_Idle / 53_Discover_Idle, ShowTechApp)
// - ResearchComplete.swf (CompleteResearchButton onSelect 0.5 s / onDeselect 0.3 s; auto-ciclo cada 6 s; animationButton_3)
// - HologramRandom.cs (variación sutil de intensidad y posición del holograma)
// - Capturas 36_research_complete.png y 37_research_complete_item2.png

enum ResearchAnimCurve {
    /// Progreso lineal acotado en 0…1 tras un retraso y una duración.
    static func progress(_ elapsed: Double?, delay: Double, duration: Double) -> Double {
        guard let elapsed else { return 1 }
        guard duration > 0 else { return elapsed >= delay ? 1 : 0 }
        return max(0, min(1, (elapsed - delay) / duration))
    }

    /// Desaceleración cúbica (1 - (1 - t)^3).
    static func easeOutCubic(_ t: Double) -> Double {
        let u = 1 - max(0, min(1, t))
        return 1 - u * u * u
    }

    /// Desaceleración quíntica (entrada rápida con asentamiento sedoso, como Actuate Quad/ExpoOut).
    static func easeOutQuint(_ t: Double) -> Double {
        let u = 1 - max(0, min(1, t))
        return 1 - u * u * u * u * u
    }

    /// Suave con ligero sobrepaso para la expansión de anillos holográficos.
    static func easeOutBack(_ t: Double, overshoot: Double = 1.15) -> Double {
        let x = max(0, min(1, t))
        let c1 = overshoot
        let c3 = c1 + 1
        let d = x - 1
        return 1 + c3 * d * d * d + c1 * d * d
    }

    /// Pulso campana 0 → 1 → 0 para barridos de luz y destellos de encendido.
    static func bell(_ t: Double) -> Double {
        let x = max(0, min(1, t))
        return sin(.pi * x)
    }

    /// Tiempo fijo opcional solo para pruebas visuales (nil en juego normal).
    static let debugFrozenTime: Double? = {
        guard let raw = ProcessInfo.processInfo.environment["MOO_RESEARCH_ANIM_T"],
              let v = Double(raw) else { return nil }
        return max(0, v)
    }()
}

enum ResearchAdvisorSide { case left, right }

/// Entrada y flotación continua del consejero científico (Mentat 54_Research_Idle / 53_Discover_Idle).
private struct ResearchAdvisorMotionModifier: ViewModifier {
    let side: ResearchAdvisorSide
    let elapsed: Double?

    func body(content: Content) -> some View {
        let t = elapsed
        let p = ResearchAnimCurve.easeOutQuint(ResearchAnimCurve.progress(t, delay: 0.06, duration: 0.62))
        let sign: CGFloat = side == .left ? -1 : 1
        let slideX = sign * CGFloat(1 - p) * 38
        let scale = 0.935 + 0.065 * p
        // Flotación suave del Mentat una vez asentado (54_Research_Idle / 53_Discover_Idle)
        let bobY: CGFloat = {
            guard let t else { return 0 }
            let settle = ResearchAnimCurve.easeOutCubic(ResearchAnimCurve.progress(t, delay: 0.45, duration: 0.55))
            return CGFloat(sin(t * 1.32) * 4.5 * settle)
        }()

        content
            .opacity(p)
            .scaleEffect(scale)
            .offset(x: slideX, y: bobY)
    }
}

extension View {
    /// Entrada y flotación suave del consejero científico.
    func researchAdvisorMotion(side: ResearchAdvisorSide, elapsed: Double?) -> some View {
        modifier(ResearchAdvisorMotionModifier(side: side, elapsed: elapsed))
    }
}

// MARK: - Partículas bokeh hexagonales del laboratorio (36_research_complete.png)

struct ResearchLabBokehCanvas: View {
    enum Variant { case complete }
    let elapsed: Double?
    let variant: Variant

    private struct BokehParticle {
        let baseX: Double
        let baseY: Double
        let radius: Double
        let speedY: Double
        let driftX: Double
        let phase: Double
        let opacity: Double
        let isCyan: Bool
    }

    private static let completeParticles: [BokehParticle] = [
        .init(baseX: 0.26, baseY: 0.24, radius: 26, speedY: 0.010, driftX: 9,  phase: 0.5, opacity: 0.055, isCyan: true),
        .init(baseX: 0.38, baseY: 0.78, radius: 42, speedY: 0.008, driftX: 11, phase: 1.7, opacity: 0.050, isCyan: false),
        .init(baseX: 0.64, baseY: 0.22, radius: 30, speedY: 0.011, driftX: 8,  phase: 2.8, opacity: 0.060, isCyan: true),
        .init(baseX: 0.76, baseY: 0.76, radius: 48, speedY: 0.007, driftX: 13, phase: 3.9, opacity: 0.045, isCyan: true),
        .init(baseX: 0.88, baseY: 0.20, radius: 22, speedY: 0.013, driftX: 7,  phase: 4.8, opacity: 0.065, isCyan: true),
        .init(baseX: 0.52, baseY: 0.14, radius: 18, speedY: 0.014, driftX: 6,  phase: 2.1, opacity: 0.055, isCyan: true),
    ]

    var body: some View {
        Canvas { ctx, size in
            ctx.addFilter(.blur(radius: 3.5))
            let t = elapsed ?? 0
            let fadeIn = ResearchAnimCurve.easeOutCubic(ResearchAnimCurve.progress(elapsed, delay: 0.15, duration: 0.65))
            let items = Self.completeParticles

            for p in items {
                let yNorm = (p.baseY - t * p.speedY).truncatingRemainder(dividingBy: 1.15)
                let wrappedY = yNorm < -0.08 ? yNorm + 1.15 : yNorm
                let cx = size.width * p.baseX + sin(t * 0.45 + p.phase) * p.driftX
                let cy = size.height * wrappedY
                let pulse = elapsed == nil ? 1.0 : (0.78 + 0.22 * sin(t * 0.9 + p.phase))
                let alpha = p.opacity * fadeIn * pulse

                var hex = Path()
                for i in 0..<6 {
                    let angle = Double(i) * .pi / 3.0 + .pi / 6.0
                    let pt = CGPoint(x: cx + cos(angle) * p.radius, y: cy + sin(angle) * p.radius)
                    if i == 0 { hex.move(to: pt) } else { hex.addLine(to: pt) }
                }
                hex.closeSubpath()

                let col = p.isCyan ? Color(hex: "#2AC4E8") : Color(hex: "#3E78C8")
                ctx.fill(hex, with: .color(col.opacity(alpha)))
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Proyector holográfico animado de Research Complete (36 y 37_research_complete.png)

/// Escenario central de tecnología descubierta:
/// 1) Encendido del pedestal y núcleo emisor;
/// 2) Columna de plasma cyan multicapa con ondulación orgánica;
/// 3) Anillos técnicos concéntricos que se expanden al entrar y rotan en sentidos opuestos;
/// 4) Estelas verticales luminosas ascendentes desde el emisor;
/// 5) Materialización ascendente del holograma con barrido de escaneo y parpadeo sutil (HologramRandom).
struct ResearchHologramStage: View {
    let app: MpResearchAppDto
    /// Segundos desde la apertura de la pantalla (`nil` si animaciones desactivadas).
    let elapsed: Double?
    /// Segundos desde el último cambio de ítem en la lista (`nil` si desactivadas).
    let appElapsed: Double?
    /// El proyector 3D del juego (ResearchMentat3D) ya dibuja el pedestal: aquí van los anillos, el haz y el holograma.
    var projector3D = false

    private struct LightStreak {
        let xOffset: Double   // desplazamiento en px respecto al centro (-210..210)
        let width: Double
        let length: Double
        let speed: Double     // px/s
        let phase: Double
        let maxOpacity: Double
    }

    private static let streaks: [LightStreak] = [
        .init(xOffset: -188, width: 1.3, length: 62, speed: 92,  phase: 0.12, maxOpacity: 0.58),
        .init(xOffset: -162, width: 1.0, length: 44, speed: 124, phase: 0.65, maxOpacity: 0.45),
        .init(xOffset: -132, width: 1.6, length: 78, speed: 108, phase: 0.34, maxOpacity: 0.66),
        .init(xOffset: -98,  width: 1.1, length: 50, speed: 138, phase: 0.82, maxOpacity: 0.55),
        .init(xOffset: -64,  width: 1.8, length: 84, speed: 118, phase: 0.48, maxOpacity: 0.72),
        .init(xOffset: -28,  width: 1.2, length: 56, speed: 145, phase: 0.05, maxOpacity: 0.60),
        .init(xOffset: 12,   width: 1.6, length: 74, speed: 112, phase: 0.71, maxOpacity: 0.68),
        .init(xOffset: 48,   width: 1.1, length: 48, speed: 134, phase: 0.22, maxOpacity: 0.52),
        .init(xOffset: 84,   width: 1.7, length: 80, speed: 104, phase: 0.57, maxOpacity: 0.64),
        .init(xOffset: 118,  width: 1.2, length: 54, speed: 142, phase: 0.91, maxOpacity: 0.50),
        .init(xOffset: 152,  width: 1.5, length: 68, speed: 98,  phase: 0.39, maxOpacity: 0.58),
        .init(xOffset: 184,  width: 1.0, length: 46, speed: 126, phase: 0.78, maxOpacity: 0.44),
        .init(xOffset: -146, width: 1.1, length: 38, speed: 156, phase: 0.18, maxOpacity: 0.48),
        .init(xOffset: -42,  width: 1.3, length: 66, speed: 128, phase: 0.88, maxOpacity: 0.62),
        .init(xOffset: 68,   width: 1.2, length: 52, speed: 150, phase: 0.43, maxOpacity: 0.54),
        .init(xOffset: 134,  width: 1.4, length: 60, speed: 116, phase: 0.61, maxOpacity: 0.52),
    ]

    var body: some View {
        let detailImg = AssetCatalog.shared.image(relativePath: app.detailIcon)
            ?? AssetCatalog.shared.image(relativePath: app.icon)

        // Tiempos de encendido del escenario (al abrir la pantalla)
        let pedestalP = ResearchAnimCurve.easeOutCubic(ResearchAnimCurve.progress(elapsed, delay: 0.04, duration: 0.36))
        let coreP = ResearchAnimCurve.easeOutCubic(ResearchAnimCurve.progress(elapsed, delay: 0.08, duration: 0.34))
        let coreFlash = elapsed == nil ? 0.0 : ResearchAnimCurve.bell(ResearchAnimCurve.progress(elapsed, delay: 0.14, duration: 0.36))
        let beamP = ResearchAnimCurve.easeOutQuint(ResearchAnimCurve.progress(elapsed, delay: 0.12, duration: 0.46))
        let ringsP = ResearchAnimCurve.progress(elapsed, delay: 0.16, duration: 0.56)
        let ringsScale = elapsed == nil ? 1.0 : (0.48 + 0.52 * ResearchAnimCurve.easeOutBack(ringsP, overshoot: 0.95))
        let ringsAlpha = ResearchAnimCurve.easeOutCubic(ResearchAnimCurve.progress(elapsed, delay: 0.16, duration: 0.42))
        let shockP = ResearchAnimCurve.easeOutCubic(ResearchAnimCurve.progress(elapsed, delay: 0.20, duration: 0.62))
        let shockAlpha = elapsed == nil ? 0.0 : ResearchAnimCurve.bell(ResearchAnimCurve.progress(elapsed, delay: 0.20, duration: 0.62)) * 0.55

        // Materialización del ítem holográfico (al abrir la pantalla O al cambiar de ítem)
        let projElapsed: Double? = {
            guard let elapsed else { return nil }
            if let appElapsed, appElapsed < elapsed {
                return appElapsed
            }
            return max(0, elapsed - 0.24)
        }()
        let holoP = ResearchAnimCurve.easeOutQuint(ResearchAnimCurve.progress(projElapsed, delay: 0.0, duration: 0.54))
        let scanRaw = ResearchAnimCurve.progress(projElapsed, delay: 0.04, duration: 0.46)
        let scanAlpha = projElapsed == nil ? 0.0 : ResearchAnimCurve.bell(scanRaw)
        let switchFlash = projElapsed == nil ? 0.0 : ResearchAnimCurve.bell(ResearchAnimCurve.progress(projElapsed, delay: 0.0, duration: 0.34))

        // Vida continua (rotación, levitación, parpadeo HologramRandom)
        let t = elapsed ?? 0
        let hoverY: CGFloat = elapsed == nil ? 0 : CGFloat(sin(t * 1.65) * 5.2 * holoP)
        let flickerOpacity: Double = {
            guard let elapsed else { return 1.0 }
            // Micro-variación tipo HologramRandom (sutil, siempre legible)
            let wave = sin(elapsed * 19.0) * 0.025 + sin(elapsed * 43.0) * 0.015
            return max(0.88, min(1.0, 0.97 + wave))
        }()
        let microJitterX: CGFloat = {
            guard let elapsed else { return 0 }
            let spike = sin(elapsed * 2.7) * sin(elapsed * 11.3)
            return spike > 0.92 ? CGFloat(sin(elapsed * 71.0) * 1.1) : 0
        }()

        ZStack {
            // 1. Anillos holográficos técnicos concéntricos en contra-rotación (como 36 vs 37)
            rotatingRingsCanvas(time: t, animated: elapsed != nil)
                .frame(width: 520, height: 520)
                .scaleEffect(ringsScale)
                .opacity(ringsAlpha)
                .position(x: 720, y: 428)

            // Onda expansiva breve al encender el proyector
            if shockAlpha > 0.002 {
                Circle()
                    .stroke(Color(hex: "#72F4FF").opacity(shockAlpha), lineWidth: 2.0)
                    .frame(width: 120 + 390 * shockP, height: 120 + 390 * shockP)
                    .blur(radius: 1.5)
                    .position(x: 720, y: 428)
            }

            // 2. Haz y pluma de plasma cyan multicapa desde el proyector (como 36_research_complete.png)
            plasmaBeamCanvas(time: t, animated: elapsed != nil, surge: beamP, flash: coreFlash + switchFlash * 0.5)
                .frame(width: 480, height: 420)
                .scaleEffect(x: 0.72 + 0.28 * beamP, y: max(0.04, beamP), anchor: .bottom)
                .opacity(beamP)
                .position(x: 720, y: 582)

            // 3. Estelas verticales luminosas ascendentes (como 36 y 37)
            risingStreaksCanvas(time: t, animated: elapsed != nil)
                .frame(width: 480, height: 640)
                .opacity(beamP)
                .position(x: 720, y: 440)

            // 4. Pedestal metálico inferior del proyector
            if !projector3D {
            ZStack {
                Ellipse()
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: "#263038"), Color(hex: "#0E1318")],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 660, height: 220)
                    .offset(y: 65)
                Ellipse()
                    .fill(Color(hex: "#0D1A22"))
                    .frame(width: 440, height: 112)
                    .overlay(
                        Ellipse()
                            .stroke(Color(hex: "#205B73").opacity(0.65 + 0.35 * coreP), lineWidth: 2)
                    )
                // Núcleo emisor brillante con pulso vivo y destello de encendido
                let pulse = elapsed == nil ? 1.0 : (0.94 + 0.06 * sin(t * 3.2))
                Ellipse()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.white.opacity(min(1.0, (0.95 + coreFlash * 0.25) * coreP)),
                                Color(hex: "#28ECFF").opacity(coreP * pulse),
                                Color(hex: "#0086C8").opacity(0.55 * coreP),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: 10,
                            endRadius: 185
                        )
                    )
                    .frame(width: 370, height: 76)
                    .scaleEffect(0.45 + 0.55 * coreP + coreFlash * 0.10)
            }
            .opacity(pedestalP)
            .offset(y: CGFloat(1 - pedestalP) * 18)
            .position(x: 720, y: 782)
            }

            // 5. Holograma del desbloqueo (materialización ascendente + líneas de escaneo + levitación)
            ZStack {
                // Halo holográfico detrás del objeto
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color(hex: "#38ECFF").opacity((0.26 + switchFlash * 0.24) * holoP),
                                Color(hex: "#0078D8").opacity(0.10 * holoP),
                                .clear
                            ],
                            center: .center,
                            startRadius: 12,
                            endRadius: 155
                        )
                    )
                    .frame(width: 310, height: 310)
                    .blendMode(.plusLighter)

                Group {
                    if let detailImg {
                        Image(nsImage: detailImg)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: 248, height: 248)
                            .colorMultiply(Color(hex: "#8AF4FF"))
                            .brightness(0.06 + switchFlash * 0.22)
                            .shadow(color: Color(hex: "#00D8FF").opacity(0.72), radius: 26)
                            .shadow(color: Color(hex: "#0088FF").opacity(0.48), radius: 10)
                    } else {
                        GameAssetImage(AssetCatalog.shared.swf("ResearchComplete", 27), fallback: "flask.fill", color: Moo.tealText)
                            .frame(width: 140, height: 140)
                            .brightness(switchFlash * 0.20)
                            .shadow(color: Color(hex: "#00D8FF").opacity(0.65), radius: 22)
                    }
                }
                // Líneas de escaneo holográfico muy finas enmascaradas a la silueta del holograma (sin caja cuadrada)
                .overlay {
                    if elapsed != nil {
                        hologramScanlinesOverlay(time: t)
                            .frame(width: 248, height: 248)
                            .blendMode(.plusLighter)
                            .mask {
                                if let detailImg {
                                    Image(nsImage: detailImg)
                                        .resizable()
                                        .interpolation(.high)
                                        .scaledToFit()
                                        .frame(width: 248, height: 248)
                                } else {
                                    Circle().frame(width: 170, height: 170)
                                }
                            }
                            .allowsHitTesting(false)
                    }
                }
                // Barrido de materialización de abajo hacia arriba al proyectar el holograma
                .overlay {
                    if scanAlpha > 0.002 {
                        let sweepY = 126.0 - 252.0 * scanRaw
                        ZStack {
                            LinearGradient(
                                colors: [.clear, Color(hex: "#6EF8FF").opacity(0.45 * scanAlpha), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 34)
                            Rectangle()
                                .fill(Color.white.opacity(0.90 * scanAlpha))
                                .frame(height: 2.0)
                        }
                        .frame(width: 280)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .white, location: 0.22),
                                    .init(color: .white, location: 0.78),
                                    .init(color: .clear, location: 1.0),
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .offset(y: sweepY)
                        .blendMode(.plusLighter)
                    }
                }
                .scaleEffect(
                    x: 0.80 + 0.20 * holoP,
                    y: 0.62 + 0.38 * holoP,
                    anchor: .bottom
                )
                .opacity(holoP * flickerOpacity)
                .offset(x: microJitterX, y: CGFloat(1 - holoP) * 58 + hoverY)
            }
            .position(x: 720, y: 430)
        }
    }

    // MARK: - Capas Canvas del proyector

    private func rotatingRingsCanvas(time: Double, animated: Bool) -> some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let cyan = Color(hex: "#00D8FF")
            let bright = Color(hex: "#8CF6FF")

            // 1) Anillo exterior con muescas y rotación horaria lenta
            let a1 = animated ? time * 0.11 : 0.0
            ctx.drawLayer { layer in
                layer.translateBy(x: center.x, y: center.y)
                layer.rotate(by: .radians(a1))
                let r: CGFloat = 226
                let rect = CGRect(x: -r, y: -r, width: r * 2, height: r * 2)
                layer.stroke(Path(ellipseIn: rect), with: .color(cyan.opacity(0.22)),
                             style: StrokeStyle(lineWidth: 1.6, dash: [48, 16, 14, 18]))
                // 4 arcos gruesos de encuadre
                for q in 0..<4 {
                    let base = Double(q) * .pi * 0.5 + 0.18
                    var arc = Path()
                    arc.addArc(center: .zero, radius: r + 4, startAngle: .radians(base), endAngle: .radians(base + 0.42), clockwise: false)
                    layer.stroke(arc, with: .color(bright.opacity(0.28)), lineWidth: 2.5)
                }
            }

            // 2) Corona de muescas radiales en contra-rotación
            let a2 = animated ? -time * 0.17 : 0.0
            ctx.drawLayer { layer in
                layer.translateBy(x: center.x, y: center.y)
                layer.rotate(by: .radians(a2))
                let rIn: CGFloat = 194
                let rOut: CGFloat = 204
                for i in 0..<72 {
                    let ang = Double(i) * (.pi * 2.0 / 72.0)
                    let major = (i % 6 == 0)
                    let lenOut = major ? rOut + 4 : rOut
                    var tick = Path()
                    tick.move(to: CGPoint(x: cos(ang) * Double(rIn), y: sin(ang) * Double(rIn)))
                    tick.addLine(to: CGPoint(x: cos(ang) * Double(lenOut), y: sin(ang) * Double(lenOut)))
                    layer.stroke(tick, with: .color(cyan.opacity(major ? 0.34 : 0.16)), lineWidth: major ? 2.0 : 1.1)
                }
            }

            // 3) Anillo continuo intermedio con ligero brillo
            let r3: CGFloat = 180
            ctx.stroke(
                Path(ellipseIn: CGRect(x: center.x - r3, y: center.y - r3, width: r3 * 2, height: r3 * 2)),
                with: .color(cyan.opacity(0.28)),
                lineWidth: 1.2
            )

            // 4) Segmentos técnicos interiores en rotación horaria
            let a4 = animated ? time * 0.24 : 0.0
            ctx.drawLayer { layer in
                layer.translateBy(x: center.x, y: center.y)
                layer.rotate(by: .radians(a4))
                let r: CGFloat = 158
                let rect = CGRect(x: -r, y: -r, width: r * 2, height: r * 2)
                layer.stroke(Path(ellipseIn: rect), with: .color(bright.opacity(0.22)),
                             style: StrokeStyle(lineWidth: 3.2, dash: [28, 16, 8, 16]))
            }

            // 5) Anillo interior punteado en contra-rotación rápida
            let a5 = animated ? -time * 0.32 : 0.0
            ctx.drawLayer { layer in
                layer.translateBy(x: center.x, y: center.y)
                layer.rotate(by: .radians(a5))
                let r: CGFloat = 128
                let rect = CGRect(x: -r, y: -r, width: r * 2, height: r * 2)
                layer.stroke(Path(ellipseIn: rect), with: .color(cyan.opacity(0.18)),
                             style: StrokeStyle(lineWidth: 1.2, dash: [7, 9]))
            }
        }
    }

    private func plasmaBeamCanvas(time: Double, animated: Bool, surge: Double, flash: Double) -> some View {
        Canvas { ctx, size in
            ctx.addFilter(.blur(radius: 10))
            let w = size.width
            let h = size.height
            let cx = w * 0.5
            let baseY = h

            // Base difusa del cono luminoso
            let coneRect = CGRect(x: cx - 190, y: 40, width: 380, height: h - 40)
            ctx.fill(
                Path(coneRect),
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: Color(hex: "#008CFF").opacity(0.12 + flash * 0.08), location: 0.45),
                        .init(color: Color(hex: "#00D8FF").opacity(0.32 + flash * 0.16), location: 0.82),
                        .init(color: Color(hex: "#90FAFF").opacity(0.50 + flash * 0.20), location: 1.0),
                    ]),
                    startPoint: CGPoint(x: cx, y: 40),
                    endPoint: CGPoint(x: cx, y: baseY)
                )
            )

            // Lenguas de plasma cyan ascendentes con fase orgánica (evoca el haz de 36_research_complete.png)
            let plumeCount = 13
            for i in 0..<plumeCount {
                let frac = (Double(i) / Double(plumeCount - 1)) * 2.0 - 1.0  // -1..+1
                let centerBias = 1.0 - abs(frac) * 0.58
                let phase = Double(i) * 1.37
                let sway = animated ? sin(time * (2.1 + Double(i % 3) * 0.55) + phase) * 10.0 : 0.0
                let heightMod = animated ? (0.84 + 0.16 * sin(time * (2.8 + Double(i % 4) * 0.4) + phase * 1.7)) : 0.94
                let plumeH = h * (0.44 + 0.42 * centerBias) * heightMod * (0.7 + 0.3 * surge)
                let plumeW = 58.0 + 48.0 * centerBias
                let px = cx + frac * 142.0 + sway

                var path = Path()
                path.move(to: CGPoint(x: px - plumeW * 0.5, y: baseY))
                path.addQuadCurve(
                    to: CGPoint(x: px, y: baseY - plumeH),
                    control: CGPoint(x: px - plumeW * 0.28 + sway * 0.45, y: baseY - plumeH * 0.52)
                )
                path.addQuadCurve(
                    to: CGPoint(x: px + plumeW * 0.5, y: baseY),
                    control: CGPoint(x: px + plumeW * 0.28 + sway * 0.45, y: baseY - plumeH * 0.52)
                )
                path.closeSubpath()

                let alpha = (0.20 + 0.24 * centerBias + flash * 0.12)
                ctx.fill(
                    path,
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: Color(hex: "#00B4FF").opacity(alpha * 0.85), location: 0.42),
                            .init(color: Color(hex: "#28ECFF").opacity(alpha * 1.25), location: 0.82),
                            .init(color: Color(hex: "#C4FEFF").opacity(alpha * 1.45), location: 1.0),
                        ]),
                        startPoint: CGPoint(x: px, y: baseY - plumeH),
                        endPoint: CGPoint(x: px, y: baseY)
                    )
                )
            }
        }
        // Suaviza los bordes laterales para que el haz nunca muestre aristas rectangulares
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .white.opacity(0.75), location: 0.20),
                    .init(color: .white, location: 0.50),
                    .init(color: .white.opacity(0.75), location: 0.80),
                    .init(color: .clear, location: 1.0),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
        .blendMode(.plusLighter)
    }

    private func risingStreaksCanvas(time: Double, animated: Bool) -> some View {
        Canvas { ctx, size in
            let cx = size.width * 0.5
            let travel = size.height + 90.0

            for s in Self.streaks {
                let norm: Double = {
                    if !animated { return s.phase }
                    return (s.phase + time * (s.speed / travel)).truncatingRemainder(dividingBy: 1.0)
                }()
                // Sube desde abajo (y = size.height) hacia arriba (y = -40)
                let yBottom = size.height - norm * travel + 40
                let yTop = yBottom - s.length
                let env = sin(.pi * max(0, min(1, norm)))
                let alpha = s.maxOpacity * env
                guard alpha > 0.01 else { continue }

                let x = cx + s.xOffset
                let rect = CGRect(x: x - s.width * 0.5, y: yTop, width: s.width, height: s.length)
                ctx.fill(
                    Path(rect),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: Color(hex: "#7BF6FF").opacity(alpha), location: 0.35),
                            .init(color: Color(hex: "#00CCFF").opacity(alpha * 0.65), location: 0.75),
                            .init(color: .clear, location: 1.0),
                        ]),
                        startPoint: CGPoint(x: x, y: yTop),
                        endPoint: CGPoint(x: x, y: yBottom)
                    )
                )
            }
        }
        .blendMode(.plusLighter)
    }

    private func hologramScanlinesOverlay(time: Double) -> some View {
        Canvas { ctx, size in
            let step: CGFloat = 5
            let shift = CGFloat((time * 24.0).truncatingRemainder(dividingBy: Double(step)))
            var y = -shift
            while y < size.height {
                let rect = CGRect(x: 0, y: y, width: size.width, height: 1)
                ctx.fill(Path(rect), with: .color(Color(hex: "#72F4FF").opacity(0.10)))
                y += step
            }
        }
    }
}

// MARK: - Anillo holográfico decorativo para las tarjetas de elección de rama (SWFResearchSelectBranch)

struct ResearchBranchHoloRing: View {
    let elapsed: Double?
    let isHovered: Bool

    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let t = elapsed ?? 0
            let cyan = isHovered ? Color(hex: "#58F4FF") : Color(hex: "#00D8FF")

            ctx.drawLayer { layer in
                layer.translateBy(x: center.x, y: center.y)
                layer.rotate(by: .radians(elapsed == nil ? 0 : t * 0.22))
                let r: CGFloat = min(size.width, size.height) * 0.45
                let rect = CGRect(x: -r, y: -r, width: r * 2, height: r * 2)
                layer.stroke(Path(ellipseIn: rect), with: .color(cyan.opacity(isHovered ? 0.45 : 0.22)),
                             style: StrokeStyle(lineWidth: 1.4, dash: [18, 10, 6, 10]))
            }
            ctx.drawLayer { layer in
                layer.translateBy(x: center.x, y: center.y)
                layer.rotate(by: .radians(elapsed == nil ? 0 : -t * 0.34))
                let r: CGFloat = min(size.width, size.height) * 0.37
                let rect = CGRect(x: -r, y: -r, width: r * 2, height: r * 2)
                layer.stroke(Path(ellipseIn: rect), with: .color(cyan.opacity(isHovered ? 0.32 : 0.14)),
                             style: StrokeStyle(lineWidth: 1.0, dash: [6, 8]))
            }
        }
    }
}

// MARK: - Soporte solo para pruebas de MOO_SCREEN=research_complete[:delay=<seg>]

extension GameStore {
    /// Abre la pantalla de tecnología descubierta para pruebas automatizadas (`MOO_SCREEN=research_complete`
    /// o `MOO_SCREEN=research_complete:delay=2.0`). Si la partida ya tiene un aviso real lo abre; si no,
    /// arma uno con datos y assets reales de `research_get_overview` para ejercitar las animaciones sin tocar el save.
    func openDebugResearchComplete(delaySeconds: Double = 0) async {
        if delaySeconds > 0 {
            try? await Task.sleep(for: .seconds(delaySeconds))
        }
        await openResearchCompleted()
        if postTurnQueue.contains(where: { if case .research = $0 { return true }; return false }) {
            return
        }
        guard let overview: ResearchOverviewDto = try? await client.call("research_get_overview") else { return }
        // Elegir una tecnología con varios desbloqueos para ejercitar lista, detalle y cambio de holograma
        let candidate = overview.nodes.first { $0.unlocks.count >= 3 && !$0.unlocks.first!.app.detailIcon.isEmpty }
            ?? overview.nodes.first { $0.unlocks.count >= 2 }
            ?? overview.nodes.first { !$0.unlocks.isEmpty }
        guard let node = candidate else { return }

        let apps = node.unlocks.map(\.app).map { app in
            let cleanDesc = app.description.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            return MpResearchAppDto(
                key: app.key,
                name: app.name,
                icon: app.icon,
                detailIcon: app.detailIcon,
                hologram: "",
                description: cleanDesc,
                positives: ["Unlocks \(app.name)"],
                negatives: [],
                descriptionRuns: [MpRunDto(text: cleanDesc, color: nil, icon: nil)],
                positiveRuns: [[MpRunDto(text: "Unlocks \(app.name)", color: "#7CE8B2", icon: nil)]],
                negativeRuns: []
            )
        }
        let demo = MpResearchCompletedDto(
            notificationId: -9901,
            techKey: node.key,
            techName: node.name,
            title: "Research Complete!",
            subtitle: "Demo:",
            branch: -1,
            needsBranchSelection: false,
            branchTitle: "",
            apps: apps,
            branchChoices: [],
            shipUpgradesAvailable: true,
            hasCurrentResearch: overview.currentResearchKey != nil
        )
        postTurnQueue.removeAll { $0.id == "research:\(demo.notificationId)" }
        postTurnQueue.insert(.research(demo), at: 0)
    }
}
