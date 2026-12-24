import AppKit
import SwiftUI

// MARK: - Fondo espacial del menú (nebulosa libre de la NASA/ESO + planeta terran giratorio + brillo de estrella)

enum MenuBackdropCamera {
    case main
    case loadGame
}

/// Fondo equivalente a la escena 3D del menú original armado con recursos libres:
/// nebulosa de Orión (`libres/app/nebulas/eso_orion_nebula.jpg`), planeta `biome_terran`
/// girando con `PlanetSpin.swift` y brillo de estrella con destello horizontal.
struct MenuSpaceBackdrop: View {
    var camera: MenuBackdropCamera = .main
    var dimmed: Bool = false

    private static let nebulaPath = MooPaths.free + "/nebulas/eso_orion_nebula.jpg"

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let layout = Self.layout(for: camera, width: w, height: h)

            ZStack {
                Color(hex: "#020510")

                // 1. Nebulosa de Orión (ESO/NASA), teñida suavemente hacia azul-índigo espacial
                if let img = AssetCatalog.shared.image(absolutePath: Self.nebulaPath) {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: w * 1.12, height: h * 1.12)
                        .offset(x: layout.nebulaOffset.width, y: layout.nebulaOffset.height)
                        .saturation(0.75)
                        .contrast(1.12)
                        .brightness(-0.18)
                        .opacity(0.62)
                        .clipped()
                }

                // Lavado azul profundo para unificar el tono con el menú original y dar contraste al texto
                LinearGradient(
                    colors: [
                        Color(hex: "#030718").opacity(0.78),
                        Color(hex: "#0A183D").opacity(0.32),
                        Color(hex: "#020510").opacity(0.68)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                // 2. Campo estelar determinístico + anillo orbital sutil tras el planeta
                Canvas { ctx, size in
                    drawStars(in: &ctx, size: size)
                    drawOrbitalRings(in: &ctx, planetCenter: layout.planetCenter, planetRadius: layout.planetDiameter * 0.45)
                }

                // 3. Brillo de estrella detrás del limbo izquierdo del planeta
                starFlareLayer(at: layout.starCenter, in: CGSize(width: w, height: h))

                // 4. Planeta terran gigante que rota sobre su eje (PlanetSpin.swift): es parte del menú, no del mapa tapado
                SpinningGiantPlanet(
                    biomeKey: ProcessInfo.processInfo.environment["MOO_MENU_BIOMA"] ?? "biome_terran",  // MOO_MENU_BIOMA: solo pruebas
                    pauseWhenMapCovered: false
                )
                    .frame(width: layout.planetDiameter, height: layout.planetDiameter)
                    .position(x: layout.planetCenter.x, y: layout.planetCenter.y)

                // Sombra de terminador suave sobre el extremo derecho para integrar el planeta con el espacio
                RadialGradient(
                    colors: [Color.clear, Color.black.opacity(0.55)],
                    center: UnitPoint(x: 0.36, y: 0.52),
                    startRadius: 240,
                    endRadius: 960
                )

                // Viñeta izquierda discreta para que el logo y los botones destaquen siempre
                LinearGradient(
                    colors: [Color(hex: "#020612").opacity(0.68), Color(hex: "#020612").opacity(0.18), Color.clear],
                    startPoint: .leading,
                    endPoint: UnitPoint(x: 0.42, y: 0.5)
                )

                if dimmed {
                    Color(hex: "#030816").opacity(0.58)
                }
            }
            .frame(width: w, height: h)
            .clipped()
            .allowsHitTesting(false)
        }
        .ignoresSafeArea()
    }

    private struct BackdropLayout {
        let planetCenter: CGPoint
        let planetDiameter: CGFloat
        let starCenter: CGPoint
        let nebulaOffset: CGSize
    }

    private static func layout(for camera: MenuBackdropCamera, width w: CGFloat, height h: CGFloat) -> BackdropLayout {
        switch camera {
        case .main:
            // Como 01_main_menu.png: planeta enorme a la derecha (se corta por el borde) y estrella al centro-izquierda
            return BackdropLayout(
                planetCenter: CGPoint(x: w * 0.81, y: h * 0.52),
                planetDiameter: 1080,
                starCenter: CGPoint(x: w * 0.34, y: h * 0.562),
                nebulaOffset: CGSize(width: -20, height: 10)
            )
        case .loadGame:
            return BackdropLayout(
                planetCenter: CGPoint(x: w * 0.72, y: h * 0.54),
                planetDiameter: 760,
                starCenter: CGPoint(x: w * 0.22, y: h * 0.60),
                nebulaOffset: CGSize(width: 34, height: -16)
            )
        }
    }

    private func starFlareLayer(at pt: CGPoint, in size: CGSize) -> some View {
        ZStack {
            // Halo azulado amplio
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color(hex: "#B8F4FF").opacity(0.72),
                            Color(hex: "#2D8BFF").opacity(0.42),
                            Color(hex: "#1146A8").opacity(0.14),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: 2,
                        endRadius: 195
                    )
                )
                .frame(width: 390, height: 390)
                .position(pt)

            // Destello anamórfico horizontal (como el flare azul-celeste del original)
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [
                            Color.clear,
                            Color(hex: "#1E78FF").opacity(0.32),
                            Color(hex: "#90E6FF").opacity(0.85),
                            Color.white.opacity(0.95),
                            Color(hex: "#90E6FF").opacity(0.85),
                            Color(hex: "#1E78FF").opacity(0.32),
                            Color.clear
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: 680, height: 8)
                .blur(radius: 3.5)
                .position(pt)

            Capsule()
                .fill(
                    LinearGradient(
                        colors: [Color.clear, Color.white.opacity(0.85), Color.clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: 410, height: 2.2)
                .blur(radius: 0.8)
                .position(pt)

            // Núcleo blanco de la estrella
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color.white, Color(hex: "#D6FAFF").opacity(0.92), Color(hex: "#3DA8FF").opacity(0.35), Color.clear],
                        center: .center,
                        startRadius: 1,
                        endRadius: 42
                    )
                )
                .frame(width: 84, height: 84)
                .position(pt)
        }
        .frame(width: size.width, height: size.height)
        .blendMode(.screen)
    }

    private func drawStars(in ctx: inout GraphicsContext, size: CGSize) {
        var seed: UInt64 = 0x4D4F_4F32_016A_91B3
        func nextRand() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double((seed >> 33) & 0xFFFF) / 65535.0
        }
        for _ in 0..<260 {
            let x = nextRand() * size.width
            let y = nextRand() * size.height
            let b = nextRand()
            let r: CGFloat = b > 0.96 ? 1.6 : (b > 0.80 ? 1.05 : 0.65)
            let alpha = 0.14 + b * 0.60
            let tint: Color = b > 0.86 ? Color(hex: "#A8DCFF") : (b < 0.15 ? Color(hex: "#D6C4FF") : .white)
            ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r * 2, height: r * 2)), with: .color(tint.opacity(alpha)))
        }
    }

    private func drawOrbitalRings(in ctx: inout GraphicsContext, planetCenter: CGPoint, planetRadius: CGFloat) {
        ctx.drawLayer { layer in
            layer.translateBy(x: planetCenter.x, y: planetCenter.y)
            layer.rotate(by: .degrees(-13))
            let rx = planetRadius * 1.92
            let ry = planetRadius * 0.44
            let bands: [(scale: CGFloat, lineWidth: CGFloat, opacity: Double)] = [
                (0.92, 18, 0.10),
                (1.00, 10, 0.16),
                (1.07, 22, 0.12),
                (1.16, 6, 0.08)
            ]
            for b in bands {
                let rect = CGRect(x: -rx * b.scale, y: -ry * b.scale, width: rx * b.scale * 2, height: ry * b.scale * 2)
                layer.stroke(
                    Path(ellipseIn: rect),
                    with: .color(Color(hex: "#78B8FF").opacity(b.opacity)),
                    lineWidth: b.lineWidth
                )
            }
        }
    }
}

// MARK: - Piezas comunes de los menús

extension EnvironmentValues {
    /// Con un popup o una lista abierta encima, los botones de atrás conservan su tecla dibujada pero no la escuchan.
    var mooKeysOff: Bool {
        get { self[MooKeysOffKey.self] }
        set { self[MooKeysOffKey.self] = newValue }
    }
}

private struct MooKeysOffKey: EnvironmentKey { static let defaultValue = false }

private struct MenuKeyModifier: ViewModifier {
    let key: KeyEquivalent
    let action: () -> Void
    @Environment(\.mooKeysOff) private var off
    func body(content: Content) -> some View {
        content.background {
            Button("", action: action).keyboardShortcut(off ? nil : KeyboardShortcut(key, modifiers: []))
                .buttonStyle(.borderless).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

extension View {
    /// Apaga las teclas de lo de adentro si `off`, y las deja apagadas si ya lo estaban (un menú que sale).
    func mooKeys(off: Bool) -> some View { transformEnvironment(\.mooKeysOff) { if off { $0 = true } } }

    /// Tecla sin botón visible (flechas, Return de una lista).
    func menuKey(_ key: KeyEquivalent, _ action: @escaping () -> Void) -> some View { modifier(MenuKeyModifier(key: key, action: action)) }

    /// Entrada escalonada del menú principal (como los botones del original): aparece y se desliza hasta su lugar.
    func menuEntrance(_ shown: Bool, _ i: Int) -> some View {
        opacity(shown ? 1 : 0).offset(x: shown ? 0 : -22)
            .animation(MooAnim.disabled() ? nil : .easeOut(duration: 0.35).delay(0.07 * Double(i)), value: shown)
    }

    /// Avisa al store de que hay una confirmación abierta: ⌘O, ⌘S y ⌘T esperan mientras tanto (GameStore+Menu.swift).
    func reportsMenuConfirmation(_ open: Bool, store: GameStore) -> some View {
        self
            .onChange(of: open) { _, now in store.menuConfirmationOpen = now }
            .mooOnLeave { store.menuConfirmationOpen = false }
    }
}

/// Fondo de las pantallas de menú: nebulosa apagada y, si se pide, un halo del color de la raza.
struct MenuBackdrop: View {
    var accent: Color? = nil
    @Environment(\.mooStageSize) private var stage

    var body: some View {
        ZStack {
            Moo.space
            if let img = AssetCatalog.shared.image(absolutePath: MooPaths.free + "/nebulas/eso_orion_nebula.jpg") {
                Image(nsImage: img).resizable().scaledToFill().frame(width: stage.width, height: stage.height).clipped().opacity(0.24)
            }
            LinearGradient(colors: [Moo.space.opacity(0.75), Moo.space.opacity(0.35), Moo.space.opacity(0.92)], startPoint: .top, endPoint: .bottom)
            if let accent {
                RadialGradient(colors: [accent.opacity(0.22), accent.opacity(0.06), .clear], center: UnitPoint(x: 0.5, y: 0.46), startRadius: 30, endRadius: 480)
            }
        }
        .mooStageFill()
        .frame(width: Moo.design.width, height: Moo.design.height)
        .allowsHitTesting(false)
    }
}

/// Pantalla de menú de 1440×900: título arriba, contenido entre y 96 y 816, y botones abajo (volver a la izquierda, órdenes a la derecha).
struct MenuPage<Content: View, Leading: View, Trailing: View>: View {
    let title: String
    var accent: Color? = nil
    /// Un popup o una lista encima: las teclas de esta página esperan.
    var keysOff = false
    @ViewBuilder var content: () -> Content
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        ZStack(alignment: .topLeading) {
            MenuBackdrop(accent: accent)
            ZStack(alignment: .topLeading) {
                content()
                MooHeader(text: title).offset(x: 28, y: 32)
                HStack(spacing: 8) {
                    leading()
                    Spacer(minLength: 0)
                    trailing()
                }
                .frame(width: 1384, height: 40)
                .offset(x: 28, y: 838)
            }
            .frame(width: Moo.design.width, height: Moo.design.height, alignment: .topLeading)
            .mooMenuCard()
        }
        .frame(width: Moo.design.width, height: Moo.design.height, alignment: .topLeading)
        .mooKeys(off: keysOff)
        .onChange(of: keysOff) { if keysOff { MooKit.endEditing() } }   // un campo con foco se queda con el primer Esc
    }
}

/// Orden de un menú de texto.
struct MenuItem {
    let title: String
    var key: String? = nil
    var enabled = true
    let action: () -> Void
}

/// Lista de texto del menú principal y de la pausa. El mouse y las flechas mueven la misma marca.
struct MenuList: View {
    let items: [MenuItem]
    @Binding var cursor: Int
    /// Índice de la primera orden (la tarjeta CONTINUE ocupa el 0).
    var first = 0
    var shown = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                let on = cursor == i + first && item.enabled
                Button(action: item.action) {
                    HStack(spacing: 12) {
                        Text(item.title).font(Moo.titleLightExact(23)).tracking(0.8)
                            .foregroundStyle(!item.enabled ? Moo.textDim : (on ? Color.white : Moo.accent))
                            .shadow(color: .black, radius: 4)
                        if let key = item.key { MooKeycap(key) }
                        Spacer(minLength: 0)
                    }
                    .frame(height: 44)
                    .overlay(alignment: .leading) {
                        MooStyle.bar.fill(Moo.accent).frame(width: 3, height: 20).scaleEffect(y: on ? 1 : 0).offset(x: -14)
                            .animation(MooAnim.state(false), value: on)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!item.enabled)
                .onHover { if $0, item.enabled { cursor = i + first } }
                .menuEntrance(shown, i + first)
            }
        }
    }
}

/// Emblema, nombre, turno y retrato de una partida (CONTINUE del menú principal y encabezado de la pausa).
struct MenuGameCard: View {
    let folder: String
    let raceName: String
    let turn: Int?
    let colonies: Int?
    var lines: [String] = []
    var caption: String? = nil
    var marked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let caption { MooCaps(caption, color: Moo.accent).padding(.bottom, 4) }
            HStack(spacing: 8) {
                GameAssetImage(AssetCatalog.shared.raceLogo(folder: folder), fallback: "shield.fill").frame(width: 28, height: 28)
                Text(raceName.uppercased()).font(Moo.title(20)).foregroundStyle(Moo.text).lineLimit(1)
            }
            HStack(spacing: 6) {
                if let turn { Text(verbatim: "Turn \(turn)").font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text) }
                if let colonies { Text("· " + Moo.plural(colonies, "colony", "colonies")).font(Moo.body(13)).foregroundStyle(Moo.textSoft) }
            }
            .padding(.top, 6)
            VStack(alignment: .leading, spacing: 1) {
                ForEach(lines, id: \.self) { Text($0).font(Moo.body(13)).foregroundStyle(Moo.textSoft).lineLimit(1) }
            }
            .padding(.top, 3)
        }
        .padding(.leading, 18)
        .frame(width: 400, height: 142, alignment: .leading)
        .background(alignment: .topTrailing) {
            if let portrait = AssetCatalog.shared.racePortrait(folder: folder) {
                Image(nsImage: portrait).resizable().interpolation(.high).scaledToFit().frame(height: 284)
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.4)], startPoint: .leading, endPoint: .trailing))
                    .offset(x: 4, y: 4)
                    .frame(width: 400, height: 142, alignment: .topTrailing)
                    .clipped()
            }
        }
        .background(Moo.panel)
        .mooClip(MooStyle.tile(MooStyle.panel))
        .overlay(MooStyle.tile(MooStyle.panel).strokeBorder(marked ? Moo.accent : Moo.line, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

/// Nombre y valor apilados (detalle de un save, resumen del imperio).
struct MenuFact: View {
    let label: String
    let value: String
    init(_ label: String, _ value: String) { self.label = label; self.value = value }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
            Text(value).font(Moo.body(16, weight: .bold)).foregroundStyle(Moo.text).lineLimit(1)
        }
    }
}

// MARK: - Pantalla de carga (LoadingScreen.png + SWFLoadingScreen.cs)

/// Tapa todo mientras corre `load_save` o `new_game`. Sin barra: el motor no informa cuánto falta.
struct LoadingOverlayView: View {
    let info: MenuLoadingInfo

    private static let tips = [
        "Star bases and military outposts at warp points keep your borders safe.",
        "Colonists can grow food, produce or research. Move them to suit each planet.",
        "Early trade and research treaties help your economy grow.",
        "Colonize nearby systems before your rivals do."
    ]
    @State private var tip = Int.random(in: 0..<4)

    var body: some View {
        ZStack {
            MenuBackdrop()
            VStack(spacing: 0) {
                HatysaWordmark()
                HStack(spacing: 14) {
                    if let folder = info.raceFolder {
                        GameAssetImage(AssetCatalog.shared.raceLogo(folder: folder), fallback: "shield.fill").frame(width: 46, height: 46)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.title.uppercased()).font(Moo.title(20)).foregroundStyle(Moo.text)
                        Text(info.subtitle).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                    }
                }
                .padding(.top, 56)
                ProgressView().controlSize(.small).padding(.top, 24)
            }
            Text(Self.tips[tip]).font(Moo.body(13)).foregroundStyle(Moo.textSoft).offset(y: 392)
        }
        .frame(width: Moo.design.width, height: Moo.design.height)
        .mooDesignScreen()
        .onAppear { PlanetSpin.pushMenuCover() }
        .mooOnLeave(back: { PlanetSpin.pushMenuCover() }) { PlanetSpin.popMenuCover() }
    }
}
