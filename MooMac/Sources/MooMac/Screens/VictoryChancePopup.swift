import AppKit
import SwiftUI

// MARK: - Popup «VICTORY CHANCES» (FleetCompare.swf / SWFFleetCompare), ref. 47
// Se dibuja en GalaxyFleetsOverlay sobre la flota o colonia enemiga bajo el mouse, con una flota propia elegida.

enum CombatArt {
    static func chanceColor(_ c: Float) -> Color { c >= 0.6 ? Moo.positive : c >= 0.4 ? Moo.warning : Moo.danger }

    /// Cuadros del sprite de casco de FleetCompare.swf (amarillos; se tiñen con el color de cada lado).
    /// Orden deducido de la ref. 47 (fragata ▼, destructor ◆ partido, crucero ◆, acorazado ▮…); estructura y civil son supuestos.
    static func flagBitmap(_ flagType: String) -> NSImage? {
        let id: Int
        switch flagType.lowercased() {
        case "frigate": id = 2
        case "destroyer": id = 4
        case "cruiser": id = 6
        case "battleship": id = 8
        case "titan": id = 10
        case "doomstar": id = 12
        case "structure": id = 16
        case "civilian": id = 18
        default: id = 20
        }
        return AssetCatalog.shared.swf("FleetCompare", id)
    }
}

/// Capa del mapa (en coordenadas de pantalla, sobre etiquetas y popups) con la comparación bajo el mouse.
struct VictoryChanceOverlay: View {
    @ObservedObject var store: GameStore
    @ObservedObject var camera: GalaxyCamera
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack {
                let ui = min(geo.size.width / Moo.design.width, geo.size.height / Moo.design.height)
                if store.screen == .galaxy, let snap = store.snapshot, let cmp = store.combat.compare, let anchor = anchor(cmp, snap: snap, ui: ui) {
                    VictoryChancePopup(dto: cmp)
                        .scaleEffect(ui, anchor: .bottom)
                        .frame(height: 0, alignment: .bottom)
                        .position(x: anchor.x, y: anchor.y)
                        .mooTransition(MooAnim.popupTransition(reduceMotion: reduceMotion, anchor: .bottom))
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// Borde inferior del popup: sobre el ícono de la flota comparada, o sobre el globo y el nombre de la colonia.
    private func anchor(_ cmp: VictoryChanceDto, snap: GalaxySnapshot, ui: CGFloat) -> CGPoint? {
        if let fid = cmp.targetFleetId {
            let markers = GalaxyLayout.fleetMarkers(snap, zoom: camera.zoom, fitZoom: camera.fitZoom, detail: store.selectedStarDetail)
            guard let m = markers.first(where: { $0.members.contains { $0.id == fid } }) else { return nil }
            let c = camera.worldToScreen(m.pos)
            return CGPoint(x: c.x, y: c.y - 40 * ui)
        }
        if let pid = cmp.planetId, let planet = store.mapPlanet(pid), let star = snap.stars.first(where: { $0.id == planet.starId }) {
            let c = camera.worldToScreen(GalaxyLayout.planetPosition(planet, star: star))
            return CGPoint(x: c.x, y: c.y - GalaxyLayout.screenGlobeRadius(planet, zoom: camera.zoom, ui: ui) - 56 * ui)
        }
        return nil
    }
}

struct VictoryChancePopup: View {
    let dto: VictoryChanceDto

    var body: some View {
        VStack(spacing: 6) {
            Text("\(Int((dto.chances * 100).rounded()))% chance to win").font(Moo.title(13)).foregroundStyle(CombatArt.chanceColor(dto.chances))
            HStack(spacing: 6) {
                badge(dto.you)
                side(dto.you, alignment: .leading)
                Spacer(minLength: 12)
                side(dto.enemy, alignment: .trailing)
                badge(dto.enemy)
            }
            flagsRow
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(minWidth: 240)
        .fixedSize()
        .mooTipCard()
    }

    private func badge(_ s: CombatSideDto) -> some View {
        PostTurnRaceHexBadge(logoPath: "assets/races/\(s.raceFolder)/logo_big.png", raceName: s.name, color: Color(hex: s.colorHex), size: 24)
    }

    private func side(_ s: CombatSideDto, alignment: HorizontalAlignment) -> some View {
        let trailing = alignment == .trailing
        return VStack(alignment: alignment, spacing: 0) {
            Text(s.name)
                .font(Moo.title(11))
                .raceText(Moo.race(s.colorHex))
                .lineLimit(1)
            stat(s.attack, bitmap: 42, color: Moo.attack, trailing: trailing)
            stat(s.defense, bitmap: 45, color: Moo.defense, trailing: trailing)
        }
    }

    private func stat(_ value: Int, bitmap: Int, color: Color, trailing: Bool) -> some View {
        HStack(spacing: 2) {
            if !trailing { icon(bitmap) }
            Text(Moo.num(value))
                .font(Moo.body(11, weight: .medium))
                .foregroundStyle(color)
            if trailing { icon(bitmap) }
        }
    }

    @ViewBuilder private func icon(_ id: Int) -> some View {
        if let img = AssetCatalog.shared.swf("FleetCompare", id) {
            Image(nsImage: img).resizable().interpolation(.high).frame(width: 9, height: 9)
        }
    }

    /// Naves por casco: las propias de menor a mayor hacia la línea central, las enemigas de mayor a menor (ref. 47).
    private var flagsRow: some View {
        HStack(alignment: .top, spacing: 6) {
            ForEach(Array(dto.you.flags.reversed().enumerated()), id: \.offset) { _, f in flag(f, color: dto.you.colorHex) }
            Rectangle().fill(Moo.line).frame(width: 1, height: 17)
                .padding(.horizontal, 3)
            ForEach(Array(dto.enemy.flags.enumerated()), id: \.offset) { _, f in flag(f, color: dto.enemy.colorHex) }
        }
    }

    private func flag(_ f: CombatFlagDto, color: String) -> some View {
        VStack(spacing: 1) {
            if let img = CombatArt.flagBitmap(f.flagType) {
                Image(nsImage: img)
                    .resizable()
                    .renderingMode(.template)
                    .interpolation(.high)
                    .raceText(Moo.race(color))
                    .frame(width: 8.5, height: 7.5)
            }
            Text(Moo.num(f.count))
                .font(Moo.body(11, weight: .medium))
                .foregroundStyle(Moo.text)
        }
    }
}
