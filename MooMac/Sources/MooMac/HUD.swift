import AppKit
import SwiftUI

// HUD del mapa galáctico medido sobre ui-reference/1440/03 y 04 (coordenadas del escenario 1440×900).
// Iconos: bitmaps reales de EmpireTopBar.swf y EmpireBottomBar.swf.

/// Los bitmaps de EmpireTopBar traen el RGB ya multiplicado por el alfa (premultiplicado: en todo píxel parcial, RGB ≤ alfa).
/// Leídos como alfa recto se oscurecen dos veces donde el alfa es bajo, que es la parte de arriba del degradado de cada ícono.
/// Se reinterpretan los mismos bytes como premultiplicados, que es como los compone Flash.
@MainActor private var topBarIconCache: [String: NSImage] = [:]

@MainActor func topBarIcon(_ id: Int) -> NSImage? {
    if MooStyle.on, let img = AssetCatalog.shared.styled("TopBar:\(id)", { nil }) { return img }
    return premultipliedIcon(MooPaths.extracted + "/swf/EmpireTopBar/trim/\(id).png")
}

@MainActor private func premultipliedIcon(_ path: String) -> NSImage? {
    if let hit = topBarIconCache[path] { return hit }
    let url = URL(fileURLWithPath: path)
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          var cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    if cg.alphaInfo == .last, let space = cg.colorSpace, let provider = cg.dataProvider {
        let info = CGBitmapInfo(rawValue: (cg.bitmapInfo.rawValue & ~CGBitmapInfo.alphaInfoMask.rawValue) | CGImageAlphaInfo.premultipliedLast.rawValue)
        if let fixed = CGImage(width: cg.width, height: cg.height, bitsPerComponent: cg.bitsPerComponent, bitsPerPixel: cg.bitsPerPixel,
                               bytesPerRow: cg.bytesPerRow, space: space, bitmapInfo: info, provider: provider, decode: nil,
                               shouldInterpolate: true, intent: .defaultIntent) { cg = fixed }
    }
    let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    topBarIconCache[path] = img
    return img
}

// MARK: - Barra superior

private struct NavItem {
    let base: Int, hover: Int, pressed: Int, height: CGFloat
    let label: String, help: String, fKey: Int?
    let action: @MainActor (GameStore) -> Void
    let isActive: @MainActor (GameStore) -> Bool
}

/// Barra superior: dinero, mando e investigación a la izquierda y las pantallas, con nombre, a la derecha.
/// El nivel de seguridad está en Espionage.
struct MooTopBar: View {
    @ObservedObject var store: GameStore
    /// Hay un popup abierto. Solo la usa «Glass», que se atenúa a sí misma: en los demás estilos el velo cubre toda la franja.
    var dimmed = false
    @Environment(\.mooStageSize) private var stage
    @State private var resourcesWidth: CGFloat = 480
    @Namespace private var marks

    private let items: [NavItem] = [
        NavItem(base: 256, hover: 260, pressed: 266, height: 22, label: "Empire", help: "Empire", fKey: 1,
                action: { $0.screen == .empire ? $0.closeScreen() : $0.open(.empire) }, isActive: { $0.screen == .empire }),
        NavItem(base: 241, hover: 245, pressed: 251, height: 19, label: "Research", help: "Research", fKey: 3,
                action: { $0.screen == .research ? $0.closeScreen() : $0.open(.research) }, isActive: { $0.screen == .research }),
        NavItem(base: 226, hover: 230, pressed: 236, height: 21.6, label: "Races", help: "Races", fKey: 4,
                action: { $0.screen == .diplomacy ? $0.closeScreen() : $0.open(.diplomacy) }, isActive: { $0.screen == .diplomacy }),
        NavItem(base: 211, hover: 215, pressed: 221, height: 18.4, label: "Espionage", help: "Espionage", fKey: nil,
                action: { $0.screen == .espionage ? $0.closeScreen() : $0.open(.espionage) }, isActive: { $0.screen == .espionage }),
        NavItem(base: 121, hover: 125, pressed: 131, height: 20, label: "Leaders", help: "Leaders", fKey: nil,
                action: { $0.screen == .leaders ? $0.closeScreen() : $0.open(.leaders) }, isActive: { $0.screen == .leaders }),
        NavItem(base: 196, hover: 200, pressed: 206, height: 24, label: "Design", help: "Ship Design", fKey: nil,
                action: { $0.screen == .shipDesign ? $0.closeScreen() : $0.open(.shipDesign) }, isActive: { $0.screen == .shipDesign }),
        NavItem(base: 181, hover: 185, pressed: 191, height: 22, label: "Planets", help: "Known Planets", fKey: 5,
                action: { $0.toggle(.planets) }, isActive: { $0.rightPanel == .planets }),
        NavItem(base: 166, hover: 170, pressed: 176, height: 23, label: "Fleets", help: "Fleets", fKey: 2,
                action: { $0.toggle(.fleets) }, isActive: { $0.rightPanel == .fleets }),
        NavItem(base: 151, hover: 155, pressed: 161, height: 20, label: "Victory", help: "Path to Victory", fKey: 6,
                action: { $0.screen == .pathToVictory ? $0.closeScreen() : $0.open(.pathToVictory) }, isActive: { $0.screen == .pathToVictory }),
        NavItem(base: 136, hover: 140, pressed: 146, height: 20, label: "Menu", help: "Game Menu", fKey: nil,
                action: { $0.openInGameMenu() }, isActive: { $0.menuRoute == .inGame }),
    ]

    var body: some View {
        if MooStyle.glass { glass } else { plain }
    }

    /// Dos piezas de vidrio con el mapa entre medio; si no queda espacio para las curvas, una sola.
    private var glass: some View {
        let curve = GlassBarShape.curve, nav = CGFloat(items.count) * 62 + 4
        let joined = stage.width - (16 + resourcesWidth + 22 + curve) - (curve + 10 + nav) < 40
        return HStack(spacing: 0) {
            Group { if let p = store.snapshot?.player { resources(p) } }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { resourcesWidth = $0 }
                .padding(.leading, 16).padding(.trailing, joined ? 0 : 22 + curve)
                .frame(height: Moo.topBarHeight)
                .background { if !joined { piece(trailing: false) } }
                .overlay { if dimmed, !joined { GlassBarShape().fill(Moo.scrim) } }
            Spacer(minLength: 0)
            HStack(spacing: 0) { buttons }
                .overlay { underline }
                .padding(.leading, joined ? 0 : curve + 10).padding(.trailing, 4)
                .background { if !joined { piece(trailing: true) } }
                .overlay { if dimmed, !joined { GlassBarShape(trailing: true).fill(Moo.scrim) } }
        }
        .frame(height: Moo.topBarHeight)
        .background {
            if joined {
                ZStack { GlassBackdrop(); Rectangle().fill(Glass.bar) }
                    .overlay(alignment: .bottom) { Rectangle().fill(Moo.lineControl).frame(height: 1) }
            }
        }
        .overlay { if dimmed, joined { Moo.scrim } }
        .disabled(store.branchPending)
        .opacity(store.branchPending ? 0.45 : 1)
    }

    private func piece(trailing: Bool) -> some View {
        GlassPiece(shape: GlassBarShape(trailing: trailing), line: GlassBarShape(trailing: trailing, open: true),
                   edge: trailing ? Glass.edge(curve: 0.9, from: .trailing, to: .leading) : Glass.edge(curve: 0.9))
    }

    private var buttons: some View {
        ForEach(items.indices, id: \.self) { i in
            TopBarButton(item: items[i], number: i < 9 ? i + 1 : nil, store: store, count: items[i].label == "Fleets" ? idleFleets : 0)
                .matchedGeometryEffect(id: i, in: marks)
        }
    }

    /// La raya de la pantalla abierta se desliza de un botón a otro.
    @ViewBuilder private var underline: some View {
        if let on = items.firstIndex(where: { $0.isActive(store) }) {
            Color.clear.overlay(alignment: .bottom) {
                if MooStyle.glass {
                    ZStack(alignment: .bottom) {
                        RadialGradient(colors: [Glass.mint.opacity(0.28), .clear], center: .bottom, startRadius: 0, endRadius: 36)
                        Capsule().fill(Moo.accent).frame(height: 2.5).padding(.horizontal, 8).shadow(color: Glass.mint.opacity(0.85), radius: 5)
                    }
                    .clipped()
                } else { MooStyle.bar.fill(Moo.accent).frame(height: 2).padding(.horizontal, 4) }
            }
            .matchedGeometryEffect(id: on, in: marks, isSource: false)
            .animation(MooAnim.tab(false), value: on)
            .allowsHitTesting(false)
            .mooTransition(MooAnim.fadeTransition())
        }
    }

    private var plain: some View {
        HStack(spacing: 0) {
            if let p = store.snapshot?.player { resources(p) }
            Spacer(minLength: 0)
            buttons
        }
        .overlay { underline }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .frame(height: Moo.topBarHeight)
        // Falta elegir la rama de investigación: primero se responde eso
        .disabled(store.branchPending)
        .opacity(store.branchPending ? 0.45 : 1)
        .background(Moo.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Moo.line).frame(height: 1) }
    }

    private var idleFleets: Int { store.snapshot?.fleets.filter { $0.isIdle }.count ?? 0 }

    /// Cada dato muestra su cuenta (servidor: topbar_tooltips) y, al hacer clic, abre su pantalla.
    private func resources(_ p: PlayerSummary) -> some View {
        let used = Int(abs(p.topBarFleetSupportUsed).rounded()), top = Int(p.topBarFleetSupportMax.rounded())
        return HStack(spacing: 26) {
            BarDatum(store: store, tip: "economy", dato: .economy) {
                datum(423, Moo.credits, "Credits") {
                    MooGrowingNumber(Double(p.credits.rounded(.down))) { Moo.num($0.rounded()) }.foregroundStyle(p.credits < 0 ? Moo.danger : Moo.credits)
                    MooGrowingNumber(p.topBarNetCredits) { Moo.signed($0) }.font(Moo.body(13, weight: .medium)).foregroundStyle(p.topBarNetCredits < 0 ? Moo.danger : Moo.positive)
                }
            }
            BarDatum(store: store, tip: "commandPoints", dato: .commandPoints) {
                let penalty = p.topBarFleetPenalty ?? 0
                datum(418, Moo.command, used > top && penalty < 0 ? "\(Moo.num(used - top)) over · \(Moo.num(penalty)) BC" : "Command points", penalty < 0 ? Moo.danger : Moo.textDim) {
                    MooGrowingNumber(used) { Moo.num($0) }.foregroundStyle(used > top ? Moo.danger : Moo.command)
                    Text("/ \(Moo.num(top))").font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.command)
                }
            }
            // Los puntos y lo que se investiga son un solo dato
            BarDatum(store: store, tip: "research", dato: .research) {
                HStack(spacing: 14) {
                    datum(400, Moo.research, "Research") { MooGrowingNumber(Double(p.topBarResearchPoints)) { Moo.signed($0.rounded()) }.foregroundStyle(Moo.research) }
                    researchBar(p)
                }
            }
        }
    }

    private func datum<V: View>(_ icon: Int, _ color: Color, _ caption: String, _ captionColor: Color = Moo.textDim, @ViewBuilder _ value: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                GameAssetImage(topBarIcon(icon), fallback: "circle.fill", color: color).frame(height: 14)
                value()
            }
            .font(Moo.body(16, weight: .bold))
            Text(caption).font(Moo.body(11)).foregroundStyle(captionColor)
        }
        .lineLimit(1)
        .fixedSize()
    }

    /// Lo que se investiga, a la altura del número, y debajo, a la de su nombre, el avance y los turnos.
    private func researchBar(_ p: PlayerSummary) -> some View {
        let width: CGFloat = 116
        return VStack(alignment: .leading, spacing: 1) {
            Text((p.currentResearchName ?? "Choose research").uppercased())
                .font(Moo.title(13)).foregroundStyle(p.currentResearchName == nil ? Moo.warning : Moo.text)
                .lineLimit(1)
                .frame(maxWidth: 250, alignment: .leading).frame(height: 19)
                .fixedSize(horizontal: MooStyle.glass, vertical: false)   // la pieza de vidrio termina donde termina el nombre
            HStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    MooStyle.bar.fill(Moo.track)
                    MooStyle.bar.fill(Moo.researchNext).frame(width: width * CGFloat(max(0, min(1, p.topBarResearchProjected))))
                    MooStyle.bar.fill(Moo.research).frame(width: width * CGFloat(max(0, min(1, p.topBarResearchProgress))))
                }
                .frame(width: width, height: MooStyle.on ? 5 : 4)
                .animation(MooAnim.bar(false), value: p.topBarResearchProgress)
                .animation(MooAnim.bar(false), value: p.topBarResearchProjected)
                if p.topBarResearchEta > 0 && p.topBarResearchEta < 10000 {
                    Text(Moo.plural(p.topBarResearchEta, "turn")).font(Moo.body(11)).foregroundStyle(Moo.research).fixedSize()
                }
            }
            .frame(height: 13)
        }
    }
}

private struct TopBarButton: View {
    let item: NavItem
    /// ⌘1 a ⌘9, de izquierda a derecha.
    let number: Int?
    @ObservedObject var store: GameStore
    /// Contador sobre el ícono (flotas sin órdenes).
    var count = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover = false

    var body: some View {
        let active = item.isActive(store)
        Button { store.fromTopBar(item.action) } label: {
            VStack(spacing: 1) {
                // Bitmaps reales de EmpireTopBar/trim/: base, hover (base+4) y activo (pressed)
                Group {
                    if MooStyle.glass {   // el mismo dibujo, teñido
                        Rectangle().fill(active ? AnyShapeStyle(Moo.accent) : hover ? AnyShapeStyle(.white) : AnyShapeStyle(number == nil ? Glass.menuIcon : Glass.navIcon)).mask {
                            GameAssetImage(topBarIcon(item.base), fallback: "circle", color: .white)
                        }
                        .frame(height: item.height * 0.9).frame(width: 34, height: 23)
                    } else {
                        GameAssetImage(topBarIcon(active ? item.pressed : (hover ? item.hover : item.base)), fallback: "circle", color: Moo.tealIcon)
                            .frame(height: item.height)
                            .frame(width: 34, height: 26)
                    }
                }
                    .overlay(alignment: .topTrailing) {
                        if count > 0 {
                            Text(Moo.num(count)).font(Moo.body(11, weight: .bold)).foregroundStyle(Color(hex: "#04110F"))
                                .padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15)
                                .background(MooStyle.Box(radius: MooStyle.control).fill(Moo.accent)).fixedSize().offset(x: 6, y: 1)
                        }
                    }
                MooCaps(item.label, color: active ? Moo.accent : (hover ? .white : Moo.textSoft)).tracking(-0.2).fixedSize()
            }
            .frame(width: 62, height: Moo.topBarHeight)
            .contentShape(Rectangle())
            .animation(MooAnim.hover(reduceMotion), value: hover)
        }
        .buttonStyle(.plain)
        .mooTip(item.help, key: number.map { n in item.fKey.map { "F\($0)  ⌘\(n)" } ?? "⌘\(n)" } ?? "esc", count > 0 ? "\(Moo.plural(count, "fleet")) without orders." : nil)
        .onHover { hover = $0 }
        .background(fKeyShortcut)
    }

    @ViewBuilder private var fKeyShortcut: some View {
        if let number {
            Button("") { store.fromTopBar(item.action) }
                .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
                .opacity(0)
                .allowsHitTesting(false)
        }
        if let f = item.fKey, let scalar = UnicodeScalar(0xF703 + f) {
            Button("") { store.fromTopBar(item.action) }
                .keyboardShortcut(KeyEquivalent(Character(scalar)), modifiers: [])
                .opacity(0)
                .allowsHitTesting(false)
        }
    }
}

/// Un dato de la barra superior: al pasar el mouse, su cuenta; al hacer clic, su pantalla.
private struct BarDatum<Content: View>: View {
    @ObservedObject var store: GameStore
    let tip: String
    let dato: BarraDato
    @ViewBuilder let content: Content

    var body: some View {
        Button { store.fromTopBar { $0.openFromBar(dato) } } label: {
            content.frame(height: Moo.topBarHeight).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mooTip(load: { await store.loadBarTips() }) { MooTipData(lines: store.barTips[tip] ?? [], width: 300) }
    }
}

/// Lanza los pasos del turno automático (GameStore+Barra.swift). Vive fuera del panel de turno para seguir activo con cualquier pantalla abierta.
struct AutoTurnDriver: View {
    @ObservedObject var store: GameStore

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .task(id: store.autoTurnSignature) { await store.autoTurnStep() }
    }
}

/// El punto junto al número de turno (SWFAutoTurn): interruptor del turno automático. Bitmaps de AutoTurn.swf:
/// 3 = apagado, 6 = apagado con el mouse encima, 12 = encendido, 9 = arco que gira mientras el turno corre solo.
private struct AutoTurnDot: View {
    @ObservedObject var store: GameStore
    @State private var hovering = false

    private func bitmap(_ id: Int) -> NSImage? { premultipliedIcon(MooPaths.extracted + "/swf/AutoTurn/\(id).png") }

    var body: some View {
        Button { store.toggleAutoTurn() } label: {
            ZStack {
                GameAssetImage(bitmap(store.autoTurnOn ? 12 : (hovering ? 6 : 3)), fallback: "circle.fill", color: Moo.teal)
                if store.autoTurnRunning { AutoTurnSpinner(image: bitmap(9)) }
            }
            .frame(width: 16, height: 16)
            .padding(6).contentShape(Circle())
        }
        .buttonStyle(.plain).padding(-6)   // 28 pt para apuntarle; dentro del botón no agranda la zona
        .onHover { hovering = $0 }
        // Textos de TOOLTIP_AUTO_TURN y FE_CONTROLS_PAUSE_AUTO_TURN del original
        .mooTip(store.autoTurnRunning ? "Stop Auto-Turn" : "Enable/Disable Auto-Turn", key: store.autoTurnRunning ? "space" : nil)
    }
}

private struct AutoTurnSpinner: View {
    let image: NSImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var angle = 0.0

    var body: some View {
        GameAssetImage(image, fallback: "circle", color: .clear)
            .rotationEffect(.degrees(angle))
            .onAppear {
                guard !MooAnim.disabled(reduceMotion: reduceMotion) else { return }
                withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) { angle = 360 }
            }
    }
}

// MARK: - Bloque inferior derecho: novedades, turno, MOVE y NEXT TURN

struct MooTurnPanel: View {
    @ObservedObject var store: GameStore
    @ObservedObject private var news = NewsState.shared   // flotas ya mostradas: cambian lo que sigue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            // Con el panel de flotas o de planetas abierto, la franja le deja el borde derecho
            if store.rightPanel == .none { NewsStrip(store: store).mooTransition(MooAnim.panelTransition()) }
            if MooStyle.glass {
                HStack(alignment: .bottom, spacing: 0) {
                    if hasPendingMoves { moveButton.padding(.bottom, 14).offset(x: 20).mooTransition(MooAnim.popupTransition(reduceMotion: reduceMotion)) }
                    nextTurnBar
                        .frame(width: 352, height: 78, alignment: .bottomTrailing)
                        .overlay(alignment: .topTrailing) { turnLabel.frame(height: 26).padding(.trailing, 14) }
                        .background {
                            GlassPiece(shape: GlassCornerShape(curve: 100), line: GlassCornerShape(curve: 100, open: true), edge: Glass.edge(curve: 0.74, from: .trailing, to: .leading))
                        }
                }
            } else {
                VStack(alignment: .trailing, spacing: 6) {
                    turnLabel.padding(.trailing, 4)
                    HStack(spacing: 10) {
                        if hasPendingMoves { moveButton.mooTransition(MooAnim.popupTransition(reduceMotion: reduceMotion)) }
                        nextTurnBar
                    }
                }
                .padding(.trailing, 15).padding(.bottom, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }

    private var turnLabel: some View {
        HStack(spacing: 7) {
            if store.autoTurnRunning { MooKeycap("space") }
            Text(verbatim: "Turn \(Moo.num(store.snapshot?.turn ?? 0))").font(Moo.body(11)).foregroundStyle(MooStyle.glass ? Moo.textSoft : Moo.text)
            AutoTurnDot(store: store)
        }
    }

    /// Lo que dice el bloque: la decisión obligatoria, la flota sin órdenes o el turno, y debajo lo que viene después.
    private struct Face { let title: String, caption: String, fill: Color, icon: Int }

    private var face: Face {
        let idle = store.snapshot?.fleets.filter { $0.isIdle }.count ?? 0
        switch store.nextTurnMode {
        case .decision(let d):
            let more = store.pendingDecisions.count - 1
            let next = [more > 0 ? "\(Moo.num(more)) more to decide" : nil, idle > 0 ? "\(Moo.plural(idle, "fleet")) idle" : nil].compactMap { $0 }
            // Con las dos cosas no cabe nada más
            return Face(title: d.label, caption: (next.count > 1 ? next : next + ["then Next Turn"]).joined(separator: " · "), fill: Self.fill(d.kind), icon: Self.icon(d.kind))
        case .idleFleet:
            let left = store.idleFleetsLeft
            let next = left.first?.orbitingStarId.flatMap { id in store.snapshot?.stars.first { $0.id == id }?.name }
            return Face(title: "FLEET NEEDS ORDERS", caption: "\(Moo.num(left.count)) left to review" + (next.map { " · next \($0)" } ?? ""), fill: Moo.dangerFill, icon: 193)
        case .turn:
            let year = "\(String(store.snapshot?.year ?? 0)) U.C.P."
            return Face(title: "NEXT TURN", caption: idle > 0 ? "\(year) · \(Moo.num(idle)) idle" : year, fill: Moo.primary, icon: 181)
        }
    }

    // Íconos 185 (matraz), 183 (martillo), 197 (ojo) y 195 (alerta) de EmpireBottomBar.swf, con el color de cada modo del original
    private static func icon(_ kind: String) -> Int {
        switch kind { case "research": 185; case "build": 183; case "espionage", "new_agent": 197; default: 195 }
    }
    private static func fill(_ kind: String) -> Color {
        switch kind {
        case "research": Color(hex: "#1E4E54")
        case "build": Color(hex: "#6D4B1C")
        case "espionage", "new_agent": Color(hex: "#624788")
        default: Moo.dangerFill
        }
    }

    private var nextTurnBar: some View {
        let f = face
        return Button { store.nextThing() } label: {
            HStack(spacing: 8) {
                Group {
                    if store.isBusy { ProcessingSpinner().frame(width: 22, height: 22) }
                    else if MooStyle.glass, f.icon == 181 { GlassTurnDial() }
                    else { GameAssetImage(AssetCatalog.shared.swf("EmpireBottomBar", f.icon), fallback: "arrow.right.circle", color: .white) }
                }
                .frame(width: MooStyle.glass ? 50 : 42, height: 42)
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.isBusy ? "PROCESSING TURN" : f.title).font(Moo.title(16)).lineLimit(1).minimumScaleFactor(0.75)
                    if !store.isBusy { Text(f.caption).font(Moo.body(11)).lineLimit(1).minimumScaleFactor(0.9) }
                }
                .foregroundStyle(.white)
                Spacer(minLength: 0)
            }
            .padding(.leading, MooStyle.glass ? 78 : 14).padding(.trailing, 8)
            .frame(width: MooStyle.glass ? 318 : 263, height: MooStyle.glass ? 52 : 51)
            .background {
                if MooStyle.glass { glassTurnFill(f.fill) }
                else { NextTurnShape().fill(store.isBusy ? Moo.control : f.fill).brightness(hovered && !store.isBusy ? 0.05 : 0) }
            }
            .contentShape(MooStyle.glass ? AnyShape(GlassCornerShape(curve: 78)) : AnyShape(NextTurnShape()))
            .animation(MooAnim.turnBar(reduceMotion), value: f.title)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        // (no se desactiva con isBusy: SwiftUI atenuaría el texto; nextThing() ya ignora la pulsación mientras procesa)
        .disabled(store.turnBlocked)
        .mooTip {
            MooTipData(title: store.isBusy ? nil : f.title.capitalized, key: store.isBusy ? nil : "⏎",
                       text: store.isBusy ? nil : (store.pendingDecisions.map { "\($0.title): \($0.description)" } + ["⇧⏎: end turn with idle fleets."]).joined(separator: "\n"))
        }
        // Al volver al mapa (p. ej. desde la colonia) la lista se pide de nuevo
        .task(id: store.screen) { if store.screen == .galaxy { await store.refreshPending() } }
    }

    /// Turquesa para seguir; con una decisión pendiente, el color de esa decisión.
    private func glassTurnFill(_ fill: Color) -> some View {
        let go = fill == Moo.primary && !store.isBusy
        return GlassCornerShape(curve: 78)
            .fill(go ? LinearGradient(colors: [Color(hex: "#148080").opacity(0.66), Color(hex: "#14807E").opacity(0.90), Color(hex: "#0C4A52").opacity(0.92)], startPoint: .topLeading, endPoint: .bottomTrailing)
                     : LinearGradient(colors: [(store.isBusy ? Moo.control : fill).opacity(0.95), (store.isBusy ? Moo.control : fill).opacity(0.70)], startPoint: .top, endPoint: .bottom))
            .brightness(hovered && !store.isBusy ? 0.05 : 0)
            .overlay(GlassCornerShape(curve: 78, open: true).stroke(LinearGradient(colors: go ? [Glass.mint.opacity(0.10), Color(hex: "#A8FFF2").opacity(0.95), Glass.mint.opacity(0.40)] : [.white.opacity(0.05), .white.opacity(0.55), .white.opacity(0.20)],
                                                                                  startPoint: .leading, endPoint: .trailing), lineWidth: 1.25))
    }

    private var hasPendingMoves: Bool { !store.isBusy && (store.snapshot?.fleets.contains { $0.hasPendingOrders } ?? false) }

    // MOVE: mueve ya las flotas con órdenes pendientes (SWFEmpireBottomBar.OnMOveBtnClicked); solo aparece cuando hay alguna.
    // 159.png trae el hueco central donde calza «MOVE» entre la punta y los motores.
    private var moveButton: some View {
        Button { Task { await store.forceFleetMovement() } } label: {
            ZStack {
                Circle().fill(Moo.primary).overlay(Circle().strokeBorder(Moo.accent, lineWidth: 1))
                GameAssetImage(AssetCatalog.shared.swf("EmpireBottomBar", 159), fallback: "paperplane", color: .white)
                Text("MOVE").font(Moo.titleExact(11)).foregroundStyle(.white)
            }
            .frame(width: 51, height: 51)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(store.turnBlocked)
        .mooTip("Move now", "Moves fleets with orders before the turn ends.")
    }
}

/// Bloque con el borde izquierdo en diagonal; con el estilo «Plates», de extremos curvos.
private struct NextTurnShape: Shape {
    func path(in r: CGRect) -> Path {
        if MooStyle.on { return Path(roundedRect: r, cornerRadius: r.height / 2, style: .circular) }
        return Path { p in
            p.move(to: r.origin)
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX + 14, y: r.maxY))
            p.closeSubpath()
        }
    }
}

/// Media luna blanca que gira, como el indicador de «PROCESSING TURN» del original.
private struct ProcessingSpinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var angle: Double = 0

    var body: some View {
        Circle()
            .trim(from: 0.0, to: 0.3)
            .stroke(Color.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .rotationEffect(.degrees(angle))
            .onAppear {
                guard !MooAnim.disabled(reduceMotion: reduceMotion) else { return }
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { angle = 360 }
            }
    }
}

/// Aviso breve arriba al centro: un error (rojo) o el resultado de algo que el jugador pidió (neutro).
struct MooToast: View {
    @ObservedObject var store: GameStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let error = store.errorMessage, text = error ?? store.statusBanner
            ?? (store.pendingMoveFleetId == nil ? nil : "Click a star to send the fleet. Right-click or press Esc to cancel.")   // queda mientras se elige destino
        VStack {
            if let text {
                Text(text)
                    .font(Moo.body(13, weight: .medium))
                    .foregroundStyle(Moo.text)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(error == nil ? Moo.selected : Moo.dangerWell, in: MooStyle.tile(99))
                    .overlay(MooStyle.tile(99).stroke(error == nil ? Moo.primaryHover : Moo.dangerLine, lineWidth: 1))
                    .padding(.top, Moo.topBarHeight + 12 + (store.screen == .galaxy ? VictoryThreatBanners.height(store) : 0))
                    .mooTransition(MooAnim.noticeTransition())
                    // Detrás de lo que abre el turno (investigación, noticias, batallas) no se ve: el plazo empieza cuando se cierra
                    .task(id: "\(text)\(store.postTurnQueue.isEmpty)") {
                        guard store.postTurnQueue.isEmpty else { return }
                        try? await Task.sleep(for: .seconds(error == nil ? 2.5 : 5))
                        guard !Task.isCancelled else { return }
                        if store.errorMessage == text { store.errorMessage = nil } else if store.statusBanner == text { store.statusBanner = nil }
                    }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
        .animation(MooAnim.popup(reduceMotion), value: text)
    }
}
