import SwiftUI

// MARK: - Batalla del turno: la animación (BattleAnimationView) y el resultado sobre el mapa (maquetas anim-B y battle-B)

struct PostTurnBattleView: View {
    @ObservedObject var store: GameStore
    let battle: MpBattleDto
    /// Abre con la animación; si no, directo en el resultado (REPLAY la muestra).
    let animate: Bool
    @StateObject private var anim: CombatAnimation

    init(store: GameStore, battle: MpBattleDto, animate: Bool) {
        self.store = store
        self.battle = battle
        self.animate = animate
        _anim = StateObject(wrappedValue: CombatAnimation(battle: battle))
    }

    private var itemId: String { PostTurnItem.battle(battle).id }

    var body: some View {
        ZStack {
            if anim.finished {
                BattleResultPanel(store: store, battle: battle, onReplay: anim.steps.isEmpty ? nil : { play() }, onClose: close)
            } else {
                BattleAnimationView(store: store, battle: battle, anim: anim)
            }
        }
        .onChange(of: store.mapaTapado, initial: true) { _, covered in anim.setCovered(covered) }
        .onChange(of: anim.finished) { _, done in
            guard done else { return }
            store.fullScreenItem = nil
            store.frontChanged()   // la tecla que saltaba la animación no cierra el resultado que recién aparece
            playResultSound()
        }
        .onAppear { if animate, !anim.steps.isEmpty, !MooAnim.disabled() { play() } else { playResultSound() } }
        .onDisappear { anim.stop() }
    }

    private func play() {
        store.fullScreenItem = itemId
        anim.play()
    }

    /// SWFCombatFleet.OnCombatEnded: SOUND_COMBAT_VICTORY / DEFEAT al aparecer el resultado.
    private func playResultSound() {
        if battle.playerInvolved { AudioManager.shared.play(battle.playerWon || battle.bombed ? "SOUND_COMBAT_VICTORY" : "SOUND_COMBAT_DEFEAT") }
    }

    private func close() {
        guard store.frontAcceptsInput else { return }
        Task { await store.dismissPostTurn(itemId) }
    }
}

// MARK: - Resultado

private struct BattleResultPanel: View {
    let store: GameStore
    let battle: MpBattleDto
    let onReplay: (() -> Void)?
    let onClose: () -> Void
    /// La colonia enemiga quedó sin defensas: el botón principal lleva a bombardear o invadir.
    @State private var assault: AssaultDto?

    private var isColony: Bool { battle.kind == "colony" }
    private var good: Bool { battle.playerInvolved ? battle.playerWon || battle.bombed : true }
    /// Una colonia propia que aguantó un ataque: ni victoria ni derrota.
    private var held: Bool { battle.isRaidOnPlayer && !battle.colonyLost }
    private var tone: Color { !battle.playerInvolved ? Moo.lineControl : held || battle.retreated == true ? Moo.warning : good ? Moo.credits : Moo.danger }

    var body: some View {
        ZStack {
            Moo.scrim.mooStageScrim(onTap: onClose)
            VStack(spacing: 0) {
                header
                HStack(alignment: .top, spacing: 0) {
                    column(battle.mine)
                    Rectangle().fill(Moo.line).frame(width: 1)
                    column(battle.theirs)
                }
                .fixedSize(horizontal: false, vertical: true)
                footer
            }
            .frame(width: 840)
            .mooPanel(floating: true)
            .contentShape(Rectangle())
        }
        .mooSelfEnter(scale: 0.98)
        .task { assault = await store.assault(after: battle) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Moo.title(26)).foregroundStyle(Moo.text).lineLimit(1)
            Text(summary).font(Moo.body(16)).foregroundStyle(Moo.textSoft).lineLimit(1)
        }
        .padding(.leading, 28)
        .frame(maxWidth: .infinity, minHeight: 92, maxHeight: 92, alignment: .leading)
        .background {
            Moo.raised
                .overlay(alignment: .topTrailing) { BattleGlobe(store: store, battle: battle, size: 190).offset(x: -40, y: 1) }
                .overlay { LinearGradient(colors: [tone.opacity(0.24), .clear], startPoint: .leading, endPoint: UnitPoint(x: 0.6, y: 0.5)) }
            .clipped()
        }
        .overlay(alignment: .leading) { Rectangle().fill(tone).frame(width: 6) }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Spacer()
            if let onReplay { MooButton("Replay", key: "r", action: onReplay) }
            if let star = battle.starId {
                MooButton("Go to system", key: "g") { guard store.frontAcceptsInput else { return }; onClose(); store.centerOnStar(star) }
            }
            MooButton(assault == nil ? "Continue" : "Hold fire", assault == nil ? .primary : .secondary, key: assault == nil ? .return : .escape, action: onClose)
                .background { if assault == nil { Button("", action: onClose).keyboardShortcut(.escape, modifiers: []).opacity(0) } }
            if let assault {
                MooButton(assault.isColony && assault.pirateBase != true ? "Bombard or invade" : "Bombard", .primary, key: .return) { guard store.frontAcceptsInput else { return }; store.openAssault(assault, after: battle) }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .overlay(alignment: .top) { Rectangle().fill(Moo.line).frame(height: 1) }
    }

    // MARK: Textos

    private var title: String {
        let place = battle.locationName.uppercased()
        guard battle.playerInvolved else { return "\(battle.attackerWon ? battle.attacker.name : battle.defender.name) WON AT \(place)".uppercased() }
        if battle.retreated == true { return "YOU RETREATED FROM \(place)" }
        if battle.colony?.pirateBase != true, let what = battle.lostStructure { return (battle.playerIsAttacker ? "You destroyed the \(what)" : "Your \(what) was destroyed").uppercased() }
        guard let c = battle.colony else { return "\(good ? "VICTORY" : "DEFEAT") AT \(place)" }
        if battle.playerIsAttacker {
            if c.pirateBase == true { return c.colonyDestroyed || c.planetDestroyed ? "YOU DESTROYED THE PIRATE BASE" : "YOU BOMBARDED THE PIRATE BASE" }
            if c.colonyInvaded { return "YOU CAPTURED \(place)" }
            if c.colonyDestroyed || c.planetDestroyed { return "YOU DESTROYED \(place)" }
            return c.invasion ? "THE INVASION OF \(place) FAILED" : "YOU BOMBARDED \(place)"
        }
        if c.colonyInvaded { return "\(place) WAS CAPTURED" }
        if c.colonyDestroyed || c.planetDestroyed { return "\(place) WAS DESTROYED" }
        return c.invasion ? "\(place) HELD OFF AN INVASION" : "\(place) WAS BOMBARDED"
    }

    private var summary: String {
        guard isColony else {
            let me = battle.playerInvolved ? "You" : "The \(battle.mine.pluralName.uppercased())"
            return "\(me) \(losses(battle.mine)) The \(battle.theirs.pluralName.uppercased()) \(losses(battle.theirs))"
        }
        if battle.lostStructure != nil || (battle.colony?.pirateBase == true && battle.colonyLost), battle.playerInvolved { return "Location: \(battle.locationName.uppercased())." }
        let whose = battle.playerIsAttacker && battle.playerInvolved ? "The \(battle.defender.pluralName.uppercased())" : "You"
        var parts: [String] = []
        for item in battle.defender.items where item.lost > 0 {
            switch item.identifier {
            case "COMBAT_RESULT_POPULATION": parts.append(item.quantity == 1 ? (whose == "You" ? "its last colonist" : "their last colonist") : item.lost >= item.quantity ? "all \(Moo.num(item.quantity)) population" : "\(Moo.num(item.lost)) of \(Moo.num(item.quantity)) population")
            case "COMBAT_RESULT_STRUCTURES": parts.append(Moo.plural(item.lost, "building"))
            case "COMBAT_RESULT_MARINES": parts.append(Moo.plural(item.lost, "marine"))
            case "COMBAT_RESULT_ARMOR": parts.append(Moo.plural(item.lost, "tank"))
            default: break
            }
        }
        return parts.isEmpty ? "\(whose) lost nothing." : "\(whose) lost \(parts.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))))."
    }

    private func losses(_ s: MpBattleSideDto) -> String {
        switch (s.shipsLost, s.shipCount) {
        case (0, 1): return "lost nothing."
        case (0, let n): return "lost 0 of \(Moo.num(n))."
        case (1, 1): return "lost 1 of 1."
        case (let l, let n) where l >= n: return "lost all \(Moo.num(n))."
        case (let l, let n): return "lost \(Moo.num(l)) of \(Moo.num(n))."
        }
    }

    // MARK: Columnas

    private func column(_ side: MpBattleSideDto) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            BattleSideName(side: side, caption: side.composition)
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(side.groups) { groupRow($0) }
                    ForEach(side.items.filter { $0.quantity > 0 }) { BattleItemRow(item: $0, lost: $0.lost, side: side) }
                    if side.civId == battle.defender.civId, let lost = battle.colony?.destroyedStructures, !lost.isEmpty {
                        Text("Destroyed: \(lost.joined(separator: ", ").uppercased())")
                            .font(Moo.body(13)).foregroundStyle(Moo.danger).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
                    }
                    if side.shipCount == 0, side.items.allSatisfy({ $0.quantity == 0 }) {
                        Text("No defenders").font(Moo.body(13)).foregroundStyle(Moo.textDim).padding(.vertical, 12)
                    }
                }
            }
            .scrollIndicators(.automatic)
            .frame(height: listHeight)
        }
        .padding(.horizontal, 22).padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// Alto de la lista: el del lado con más filas, hasta cinco y media; el resto se desplaza.
    private var listHeight: CGFloat {
        func height(_ s: MpBattleSideDto) -> CGFloat {
            CGFloat(s.groups.count) * 73 + CGFloat(s.items.filter { $0.quantity > 0 }.count) * 48
                + (s.civId == battle.defender.civId && !(battle.colony?.destroyedStructures ?? []).isEmpty ? 44 : 0)
        }
        // De una batalla ajena solo llegan los totales: sin lista
        return min(402, max(battle.playerInvolved ? 73 : 0, height(battle.mine), height(battle.theirs)))
    }

    private func groupRow(_ g: MpBattleGroupDto) -> some View {
        let lost = g.ships.filter(\.destroyed).count, left = g.ships.count - lost
        let dead = left == 0
        let hull = left > 0 ? g.ships.filter { !$0.destroyed }.reduce(0) { $0 + $1.endHealth } / Float(left) : 0
        return HStack(spacing: 12) {
            GameAssetImage(AssetCatalog.shared.image(relativePath: g.icon), fallback: "airplane", color: Moo.textSoft)
                .frame(width: 92, height: 57)
                .saturation(dead ? 0 : 1)
                .colorMultiply(dead ? Moo.danger : .white)
                .overlay { if dead { Rectangle().fill(Moo.danger).frame(width: 84, height: 2).rotationEffect(.degrees(-24)) } }
            VStack(alignment: .leading, spacing: 3) {
                Text("\(Moo.num(g.ships.count)) × \(g.name.uppercased())").font(Moo.title(13)).foregroundStyle(Moo.text).lineLimit(1)
                if lost > 0 {
                    Text(dead ? "\(Moo.num(lost)) lost" : "\(Moo.num(lost)) lost, \(Moo.num(left)) left").font(Moo.body(13)).foregroundStyle(Moo.danger)
                } else {
                    Text("none lost").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                }
                if left > 0, hull < 0.995 {
                    HStack(spacing: 6) {
                        BattleBar(fraction: CGFloat(hull), color: Moo.warning).frame(width: 90, height: 4)
                        Text("\(Int((hull * 100).rounded()))% hull").font(Moo.body(11)).foregroundStyle(Moo.textSoft)
                    }
                }
            }
        }
        .frame(height: 73)
    }
}

// MARK: - Piezas de la batalla

extension MpBattleSideDto {
    /// «4 defenses», «12 ships» o ambos.
    var composition: String {
        let defenses = groups.filter { $0.flagType.hasPrefix("defense") }.reduce(0) { $0 + $1.ships.count }
        let ships = shipCount - defenses
        return [ships > 0 ? Moo.plural(ships, "ship") : nil, defenses > 0 ? Moo.plural(defenses, "defense") : nil].compactMap { $0 }.joined(separator: ", ")
    }
}

struct BattleSideName: View {
    let side: MpBattleSideDto
    var caption = ""
    var trailing = false

    var body: some View {
        HStack(spacing: 12) {
            PostTurnRaceHexBadge(logoPath: side.logo, raceName: side.name, color: Color(hex: side.colorHex), size: 40)
            Text(side.name.uppercased()).font(Moo.title(20)).raceText(Moo.race(side.colorHex)).lineLimit(1)
                .environment(\.layoutDirection, .leftToRight)
            Text(caption).font(Moo.body(13)).foregroundStyle(Moo.textSoft).lineLimit(1)
                .environment(\.layoutDirection, .leftToRight)
        }
        .environment(\.layoutDirection, trailing ? .rightToLeft : .leftToRight)
    }
}

struct BattleBar: View {
    let fraction: CGFloat
    let color: Color
    var trailing = false
    var body: some View {
        GeometryReader { g in
            Rectangle().fill(Moo.track)
            Rectangle().fill(color).frame(width: g.size.width * min(1, max(0, fraction)))
                .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
        }
    }
}

/// Bombas, infantes, población, edificios o escudo de un asalto a una colonia.
struct BattleItemRow: View {
    let item: MpColonyItemDto
    let lost: Int
    let side: MpBattleSideDto
    var shield: CGFloat? = nil

    private var isBomb: Bool { item.identifier.hasSuffix("_BOMBS") }

    var body: some View {
        HStack(spacing: 12) {
            GameAssetImage(AssetCatalog.shared.image(relativePath: item.image), fallback: "circle.fill", color: Color(hex: side.colorHex))
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                if let health = shield ?? item.health.map(CGFloat.init) {
                    Text(item.label.uppercased()).font(Moo.title(13)).foregroundStyle(Moo.text)
                    Text("\(Int((health * 100).rounded()))% left").font(Moo.body(13)).foregroundStyle(health < 0.995 ? Moo.warning : Moo.textSoft)
                } else {
                    Text("\(Moo.num(item.quantity)) × \(item.label.uppercased())").font(Moo.title(13)).foregroundStyle(Moo.text).lineLimit(1)
                    if isBomb {
                        Text("\(Moo.num(lost)) dropped").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                    } else if lost > 0 {
                        Text("\(Moo.num(lost)) lost, \(Moo.num(max(0, item.quantity - lost))) left").font(Moo.body(13)).foregroundStyle(Moo.danger)
                    } else {
                        Text("none lost").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                    }
                }
            }
        }
        .frame(height: 48)
    }
}

/// Planeta del lugar de la batalla. El globo trae un 10 % de margen para su halo.
struct BattleGlobe: View {
    let store: GameStore
    let battle: MpBattleDto
    let size: CGFloat

    private var biome: String { Self.biome(store, battle) }

    static func biome(_ store: GameStore, _ battle: MpBattleDto) -> String {
        let planets = store.snapshot?.map?.planets ?? []
        return (planets.first { $0.id == battle.nodeId && $0.explored }
            ?? planets.first { $0.starId == battle.starId && $0.explored }).map { PlanetSpin.skin($0.biomeKey, $0.id) } ?? "biome_gas_giant"
    }

    /// Una estructura en un punto de salto no está en ningún planeta.
    private var atWarpPoint: Bool { battle.colony?.structureIcon != nil }

    var body: some View {
        if !atWarpPoint, let img = ColonySwfAssets.shared.litGlobe(biomeKey: biome, size: Int(size * (NSScreen.main?.backingScaleFactor ?? 2)))
            ?? AssetCatalog.shared.planetGlobe(biomeKey: biome) {
            Image(nsImage: img).resizable().interpolation(.high).scaledToFit().scaleEffect(PlanetSpin.stillScale(biome)).frame(width: size, height: size).allowsHitTesting(false)
        } else if atWarpPoint, let img = structureImage {
            Image(nsImage: img).resizable().interpolation(.high).scaledToFit().frame(width: size * 0.62, height: size * 0.62).allowsHitTesting(false)
        }
    }

    /// La estructura atacada. A medio construir no tiene dibujo: el andamio.
    private var structureImage: NSImage? {
        let icon = battle.colony?.structureIcon ?? ""
        return AssetCatalog.shared.image(relativePath: icon.isEmpty ? "assets/structures/battlestation.png" : icon)
    }
}

extension MpBattleDto {
    /// Estructura de nodo que se destruyó (mina, portal de salto, base…): no tenía población.
    var lostStructure: String? {
        guard let c = colony, c.colonyDestroyed, c.destroyedStructures.count < 2,
              !defender.items.contains(where: { $0.identifier == "COMBAT_RESULT_POPULATION" && $0.quantity > 0 }) else { return nil }
        return c.destroyedStructures.first ?? "construction site"
    }
}

extension MpBattleSideDto {
    /// «Human» y «Antaran» llevan plural en una frase; los demás nombres de raza ya sirven («the Klackon»).
    var pluralName: String { name.hasSuffix("an") ? name + "s" : name }
}
