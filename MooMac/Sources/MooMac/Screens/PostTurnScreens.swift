import AppKit
import SwiftUI

// MARK: - Pantallas sobre el mapa después del turno: resultado de combate e investigación terminada

struct PostTurnOverlay: View {
    @ObservedObject var store: GameStore

    var body: some View {
        ZStack {
            if let item = store.postTurnQueue.first {
                screen(item).id(item.id)
            }
        }
        .onChange(of: store.postTurnQueue.first?.id, initial: true) { _, _ in store.frontChanged() }
    }

    @ViewBuilder private func screen(_ item: PostTurnItem) -> some View {
        // Las ventanas (MooPopup) traen su transición; las que ocupan todo se funden
        let panel = store.eventStyle(item) == .panel, full = MooAnim.fadeTransition()
        switch item {
        case .battle(let battle): PostTurnBattleView(store: store, battle: battle, animate: !panel).mooTransition(full)
        case .research(let research):
            if panel { ResearchPanel(store: store, research: research) } else { PostTurnResearchView(store: store, research: research).mooTransition(full) }
        case .council(let election): CouncilScreenView(store: store, election: election, showBallots: !panel).mooTransition(full)
        case .gnn(let broadcast):
            if panel { GnnPanel(store: store, broadcast: broadcast) } else { GnnScreenView(store: store, broadcast: broadcast).mooTransition(full) }
        case .aiDiplomacy(let diplo):
            if panel {
                WarDeclaredPanel(store: store, diplo: diplo)
            } else {
                Group {
                    if diplo.kind == "antaran" { AntaranAudienceScreen(store: store, diplo: diplo) } else {
                        AiDiplomacyAudienceScreen(store: store, diplo: diplo)
                            // StageGalaxyView: el destello del primer contacto, justo antes de la presentación
                            .onAppear { if diplo.kind == "introduction" { AudioManager.shared.play("FIRST_CONTACT_BLING") } }
                    }
                }
                    .background { if !diplo.needsResponse { audienceKeys(diplo) } }
                    .mooTransition(full)
            }
        case .leader(let popup): LeaderPostTurnView(store: store, popup: popup)
        case .assault(let assault): AssaultScreen(store: store, assault: assault).mooTransition(full)
        case .retreat(let offer): RetreatPanel(store: store, offer: offer)
        case .victoryThreat(let threat): VictoryThreatPanel(store: store, threat: threat)
        case .discovery(let info): DiscoveryPanel(store: store, info: info)
        }
    }

    /// Return y Esc cierran una audiencia que no pide respuesta.
    private func audienceKeys(_ diplo: AiDiplomacyDto) -> some View {
        ForEach([KeyEquivalent.return, .escape], id: \.character) { key in
            Button("") { if store.frontAcceptsInput { Task { await store.finishAiDiplomacy(diplo, answered: true) } } }
                .keyboardShortcut(key, modifiers: []).opacity(0)
        }
    }
}

// MARK: - Piezas compartidas de post-turno

/// Hexágono de lados planos arriba y abajo (insignias de raza de CombatFleet/CombatColony).
struct PostTurnHexagon: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let rx = rect.width * 0.5
        let ry = rect.height * 0.5
        var p = Path()
        for i in 0..<6 {
            let deg = Double(i) * 60.0
            let rad = deg * .pi / 180.0
            let pt = CGPoint(x: cx + rx * CGFloat(cos(rad)), y: cy + ry * CGFloat(sin(rad)))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

/// Insignia hexagonal con el color de la raza y el logo en negro dentro.
struct PostTurnRaceHexBadge: View {
    let logoPath: String
    let raceName: String
    let color: Color
    var size: CGFloat = 38

    var body: some View {
        let gilded = EmpireInk.gildedHex.map { color == Color(hex: $0) } ?? false, glyph = gilded ? color : EmpireInk.ink
        ZStack {
            PostTurnHexagon()
                .fill(gilded ? EmpireInk(EmpireInk.gildedHex).fill : color)
                .overlay { if gilded { PostTurnHexagon().stroke(color, lineWidth: max(1, size * 0.05)) } }
                .frame(width: size, height: size * 0.87)
            // Independientes, Orion, monstruos y piratas solo traen logo.png
            if let img = AssetCatalog.shared.image(relativePath: logoPath)
                ?? AssetCatalog.shared.image(relativePath: logoPath.replacingOccurrences(of: "logo_big.png", with: "logo.png")) {
                Image(nsImage: img)
                    .resizable()
                    .renderingMode(.template)
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(glyph)
                    .frame(width: size * 0.62, height: size * 0.62)
            } else {
                Text(String(raceName.prefix(1)).uppercased())
                    .font(Moo.title(size * 0.45))
                    .foregroundStyle(glyph)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Marcador vertical de dos puntos rojos usado en cabeceras principales (SPACE BATTLE AT, RESEARCH COMPLETE!).
struct PostTurnDoubleMarker: View {
    var size: CGFloat = 20

    var body: some View {
        VStack(spacing: max(2, size * 0.14)) {
            Rectangle().fill(Moo.marker).frame(width: max(3.5, size * 0.2), height: max(3.5, size * 0.22))
            Rectangle().fill(Moo.marker).frame(width: max(3.5, size * 0.2), height: max(3.5, size * 0.22))
        }
    }
}

/// Cabecera de sección con un cuadrado rojo (ACTIVE FLEETS, BONUS, COSTS, DESCRIPTION:, EXPLOSIVE BOMBS…).
struct PostTurnSectionLabel: View {
    let text: String
    var fontSize: CGFloat = 12.5
    var textColor: Color = .white
    var useBodyFont: Bool = false

    var body: some View {
        HStack(spacing: 6) {
            Rectangle()
                .fill(Moo.marker)
                .frame(width: 5, height: 5)
            Text(text.uppercased())
                .font(useBodyFont ? Moo.body(fontSize, weight: .medium) : Moo.title(fontSize))
                .foregroundStyle(textColor)
        }
    }
}

// MARK: - Texto enriquecido del juego ([MpRunDto]) con íconos en línea (~14 pt)

@MainActor
private enum PostTurnInlineIconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(relativePath: String, size: CGFloat) -> NSImage? {
        let key = "\(relativePath)@\(Int(size.rounded()))\(MooStyle.on)"
        if let hit = cache[key] { return hit }
        guard let src = AssetCatalog.shared.image(relativePath: relativePath) else { return nil }
        let target = NSSize(width: size, height: size)
        let resized = NSImage(size: target, flipped: false) { rect in
            NSGraphicsContext.current?.imageInterpolation = .high
            let srcSize = src.size
            guard srcSize.width > 0, srcSize.height > 0 else { return false }
            let scale = min(rect.width / srcSize.width, rect.height / srcSize.height)
            let w = srcSize.width * scale
            let h = srcSize.height * scale
            let drawRect = NSRect(x: (rect.width - w) * 0.5, y: (rect.height - h) * 0.5, width: w, height: h)
            src.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            return true
        }
        resized.isTemplate = false
        cache[key] = resized
        return resized
    }
}

/// Dibuja tramos [MpRunDto] concatenando Text con íconos en línea nítidos a ~14 pt.
struct PostTurnRichText: View {
    let runs: [MpRunDto]
    var fallbackText: String = ""
    var fontSize: CGFloat = 11.5
    var weight: Font.Weight = .medium
    var defaultColor: Color = Moo.text
    var iconSize: CGFloat = 14

    var body: some View {
        composedText
            .font(Moo.body(fontSize, weight: weight))
            .fixedSize(horizontal: false, vertical: true)
    }

    private var composedText: Text {
        if runs.isEmpty {
            return Text(fallbackText).foregroundColor(defaultColor)
        }
        var out = Text("")
        for run in runs {
            if let iconPath = run.icon, !iconPath.isEmpty,
               let img = PostTurnInlineIconCache.icon(relativePath: iconPath, size: iconSize) {
                let piece = Text(Image(nsImage: img)).baselineOffset(-2.5)
                out = Text("\(out)\(piece)")
            } else if !run.text.isEmpty {
                let col = run.color.map(Moo.run) ?? defaultColor
                let piece = Text(run.text).foregroundColor(col)
                out = Text("\(out)\(piece)")
            }
        }
        return out
    }
}
