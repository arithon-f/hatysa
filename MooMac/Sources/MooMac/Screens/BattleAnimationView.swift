import SwiftUI

/// Animación de una batalla ya resuelta (maqueta anim-B): los tuyos a la izquierda, el planeta al centro y los impactos en el
/// orden del motor (BattlePlan pone los disparos y BattleStage los dibuja). Saltarla o acelerarla no cambia nada: el resultado viene del servidor.
struct BattleAnimationView: View {
    @ObservedObject var store: GameStore
    let battle: MpBattleDto
    @ObservedObject var anim: CombatAnimation
    private let tiles: [BattleStage.Tile]

    init(store: GameStore, battle: MpBattleDto, anim: CombatAnimation) {
        self.store = store
        self.battle = battle
        self.anim = anim
        let left = !battle.playerInvolved || battle.playerIsAttacker
        tiles = battle.kind == "colony" ? [] : Self.layout(battle.mine, battle, attacker: left, right: false) + Self.layout(battle.theirs, battle, attacker: !left, right: true)
    }

    private var isColony: Bool { battle.kind == "colony" }
    private var leftIsAttacker: Bool { !battle.playerInvolved || battle.playerIsAttacker }

    var body: some View {
        // Solo lo que se mueve se redibuja en cada cuadro: el resto cambia con los pasos
        ZStack(alignment: .topLeading) {
            backdrop
            if isColony {
                AssaultStage(setup: setup, script: anim.plan.assault, clock: { [anim] in anim.time() }, paused: still)
                    .frame(width: AssaultStage.size.width, height: AssaultStage.size.height)
                    .position(x: 720, y: 440)
                    .allowsHitTesting(false)
                items(battle.mine, attacker: leftIsAttacker).frame(width: 330, alignment: .leading).position(x: 56 + 165, y: 440)
                items(battle.theirs, attacker: !leftIsAttacker).frame(width: 330, alignment: .leading).position(x: 1384 - 165, y: 440)
            } else {
                BattleGlobe(store: store, battle: battle, size: 440).position(x: 720, y: 440)
                ticking { now in
                    let stage = BattleStage(tiles: tiles, anim: anim, t: now)
                    Canvas { ctx, _ in stage.draw(&ctx) }
                }
                .allowsHitTesting(false)
            }
            top
            controls
        }
        .frame(width: Moo.design.width, height: Moo.design.height)
        .contentShape(Rectangle())
    }

    private var still: Bool { anim.frozen || store.mapaTapado }

    private func ticking<V: View>(@ViewBuilder _ content: @escaping (TimeInterval) -> V) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: still)) { _ in content(anim.time()) }
    }

    /// El planeta o la estructura que se ataca y quién la ataca.
    private var setup: AssaultSetup {
        AssaultSetup(skin: battle.assaultModel == nil ? BattleGlobe.biome(store, battle) : AssaultSetup.world(store, battle.nodeId), model: battle.assaultModel, ships: battle.colony?.ships ?? [],
                     transport: battle.colony?.transport, fromLeft: leftIsAttacker, attackerHex: battle.attacker.colorHex, defenderHex: battle.defender.colorHex)
    }

    private var backdrop: some View {
        ZStack {
            Moo.space
            RadialGradient(colors: [Moo.raised, .clear], center: UnitPoint(x: 0.5, y: 0.45), startRadius: 0, endRadius: 700)
        }
        .mooStageFill()
    }

    // MARK: Encabezado y botones

    private var top: some View {
        HStack(alignment: .top) {
            sideHead(battle.mine, attacker: leftIsAttacker, color: Moo.positive, trailing: false)
            Spacer()
            VStack(spacing: 2) {
                MooLabel(isColony ? (anim.attackLabel ?? "Attack on") : "Battle at", color: Moo.textSoft)
                Text(battle.locationName.uppercased()).font(Moo.title(26)).foregroundStyle(Moo.text).lineLimit(1)
            }
            Spacer()
            sideHead(battle.theirs, attacker: !leftIsAttacker, color: Moo.danger, trailing: true)
        }
        .padding(.horizontal, 56)
        .padding(.top, 30)
    }

    private func sideHead(_ side: MpBattleSideDto, attacker: Bool, color: Color, trailing: Bool) -> some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 8) {
            BattleSideName(side: side, trailing: trailing)
            if !isColony { ticking { BattleBar(fraction: anim.hull(attacker: attacker, now: $0), color: color, trailing: trailing) }.frame(height: 8) }
        }
        .frame(width: 420, alignment: trailing ? .trailing : .leading)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                MooButton(anim.fast ? "Normal speed" : "2× speed", size: .large, key: "f") { anim.fast.toggle() }
                MooButton("Skip to the result", .primary, size: .large, key: .return, action: skip)
                    .background { Button("", action: skip).keyboardShortcut(.escape, modifiers: []).opacity(0) }
            }
            Text("Always skip in Options > Events").font(Moo.body(11)).foregroundStyle(Moo.textDim)
        }
        .frame(width: Moo.design.width)
        .position(x: 720, y: 838)
    }

    private func skip() { if store.frontAcceptsInput { anim.skip() } }

    // MARK: Naves

    static func scale(_ flag: String) -> CGFloat {
        switch flag {
        case "titan", "dreadnought", "doomstar", "defense_large": return 1
        case "battleship", "battlecruiser", "cruiser": return 0.84
        case "destroyer", "defense_small": return 0.7
        default: return 0.55
        }
    }

    /// Reparte las naves en la mitad de su lado: la columna más ancha (hasta 190 pt) con la que caben todas.
    private static func layout(_ side: MpBattleSideDto, _ battle: MpBattleDto, attacker: Bool, right: Bool) -> [BattleStage.Tile] {
        let ships = side.groups.flatMap { g in g.ships.indices.map { (g, $0) } }
        guard !ships.isEmpty else { return [] }
        // La clase más grande de la batalla usa la celda completa
        let biggest = (battle.mine.groups + battle.theirs.groups).map { Self.scale($0.flagType) }.max() ?? 1
        let area = CGRect(x: right ? 940 : 40, y: 140, width: 460, height: 620)
        var cols = 1
        while cols < 24 {
            let w = min(190, area.width / CGFloat(cols))
            if CGFloat((ships.count + cols - 1) / cols) * w * 0.72 <= area.height { break }
            cols += 1
        }
        let w = min(190, area.width / CGFloat(cols)), h = w * 0.72
        let rows = (ships.count + cols - 1) / cols
        // Sin llenar el alto, las filas se separan un poco y quedan centradas
        let pitch = min(h * 1.35, area.height / CGFloat(rows))
        return ships.enumerated().map { n, s in
            let row = n / cols, inRow = min(cols, ships.count - row * cols), col = n % cols
            let x = CGFloat(col) - CGFloat(inRow - 1) / 2 + (row % 2 == 1 && cols > 1 && inRow == cols ? 0.18 : 0)
            return BattleStage.Tile(id: CombatTileKey(attacker: attacker, blueprintId: s.0.blueprintId, index: s.1), art: BattleArt.shared.ship(s.0.icon),
                        center: CGPoint(x: area.midX + x * w * 0.96, y: area.midY + (CGFloat(row) - CGFloat(rows - 1) / 2) * pitch),
                        width: w * Self.scale(s.0.flagType) / biggest, right: right, fixed: s.0.flagType.hasPrefix("defense"), order: n + (right ? 100 : 0))
        }
    }

    // MARK: Asalto a una colonia

    private func items(_ side: MpBattleSideDto, attacker: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(side.items.filter { $0.quantity > 0 }) { item in
                let lost = min(item.lost, anim.colonyLostSoFar(attacker: attacker, identifier: item.identifier) ?? item.lost)
                BattleItemRow(item: item, lost: lost, side: side, shield: item.health == nil ? nil : anim.colonyShield[attacker])
            }
        }
    }
}
