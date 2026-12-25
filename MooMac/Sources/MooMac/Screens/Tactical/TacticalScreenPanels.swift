import SwiftUI

// MARK: - Barra superior

struct TacticalTopBar: View {
    @ObservedObject var battle: TacticalBattle

    var body: some View {
        let setup = battle.field.setup
        ZStack {
            HStack(spacing: 0) {
                if let s = setup.sides.first(where: { $0.side == battle.side }) { side(s, trailing: false).background { piece(trailing: false) } }
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    if let s = setup.sides.first(where: { $0.side != battle.side }) { side(s, trailing: true) }
                    menu
                }
                .background { piece(trailing: true) }
            }
            VStack(spacing: 0) {
                Text("BATTLE AT \(setup.place.name.uppercased())").font(Moo.title(16)).tracking(0.4).foregroundStyle(Moo.text).lineLimit(1)
                Text(clock).font(Moo.body(13)).foregroundStyle(Moo.textSoft).monospacedDigit()
            }
            .shadow(color: Moo.space, radius: MooStyle.glass ? 3 : 0)
        }
        .frame(height: Moo.topBarHeight)
        .background { if !MooStyle.glass { Moo.panel.overlay(alignment: .bottom) { Rectangle().fill(Moo.line).frame(height: 1) } } }
        .contentShape(Rectangle()).onTapGesture {}
    }

    @ViewBuilder private func piece(trailing: Bool) -> some View {
        if MooStyle.glass {
            GlassPiece(shape: GlassBarShape(trailing: trailing), line: GlassBarShape(trailing: trailing, open: true), edge: trailing ? Glass.edge(curve: 0.9, from: .trailing, to: .leading) : Glass.edge(curve: 0.9))
                .padding(trailing ? .leading : .trailing, -GlassBarShape.curve)
        }
    }

    private var clock: String {
        let t = Int(battle.field.frame.time)
        return t < 60 ? "\(t) s" : "\(t / 60) min \(t % 60) s"
    }

    private var menu: some View {
        Button { battle.menuOpen.toggle() } label: {
            VStack(spacing: 2) {
                Image(systemName: "gearshape").font(.system(size: 16, weight: .medium))
                Text("MENU").font(Moo.title(11))
            }
            .foregroundStyle(battle.menuOpen ? Moo.accent : Moo.text)
            .frame(width: 48, height: Moo.topBarHeight).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mooTip("Battle menu", "Let your captains finish the battle, or open the game menu.")
        .padding(.horizontal, 16)
    }

    private func side(_ s: TacticalSide, trailing: Bool) -> some View {
        let start = battle.start[s.side] ?? .init(), now = battle.now(s.side), hull = start.hull > 0 ? CGFloat(min(1, now.hull / start.hull)) : 0
        let align: HorizontalAlignment = trailing ? .trailing : .leading
        let count = start.ships > 0 ? "\(now.ships) of \(Moo.plural(start.ships, "ship"))" : "\(now.defenses) of \(Moo.plural(start.defenses, "defense"))"
        return HStack(spacing: 14) {
            HStack(spacing: 10) {
                PostTurnRaceHexBadge(logoPath: "assets/races/\(s.race)/logo_big.png", raceName: s.name, color: Color(hex: s.colorHex), size: 32)
                VStack(alignment: align, spacing: 0) {
                    Text(s.name.uppercased()).font(Moo.title(16)).raceText(Moo.race(s.colorHex)).lineLimit(1)
                    Text(count).font(Moo.body(13)).foregroundStyle(Moo.textSoft).lineLimit(1)
                }
                .environment(\.layoutDirection, .leftToRight)
                .fixedSize()
            }
            VStack(alignment: align, spacing: 4) {
                BattleBar(fraction: hull, color: Self.tone(Float(hull))).frame(width: 110, height: 5)
                Text("Hull at \(Int((hull * 100).rounded()))%").font(Moo.body(11)).foregroundStyle(Moo.textSoft)
            }
            .environment(\.layoutDirection, .leftToRight)
            HStack(spacing: 8) {
                let all = hulls(s.side), shown = all.prefix(all.count > 4 ? 3 : 4), rest = all.dropFirst(shown.count).reduce(0) { $0 + $1.count }
                ForEach(shown, id: \.name) { h in
                    HStack(spacing: 4) {
                        TacticalShipIcon(path: h.icon).frame(width: 46, height: 28)
                        Text("\(h.count)").font(Moo.body(13)).foregroundStyle(Moo.text)
                    }
                    .environment(\.layoutDirection, .leftToRight)
                    .help("\(TacticalWords.count(h.count).capitalized) \(h.name) \(h.count == 1 ? "ship" : "ships") left.")
                }
                if rest > 0 {
                    Text("+\(rest)").font(Moo.body(13)).foregroundStyle(Moo.textSoft).environment(\.layoutDirection, .leftToRight)
                        .help("\(TacticalWords.count(rest).capitalized) smaller \(rest == 1 ? "ship" : "ships") left.")
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: Moo.topBarHeight)
        .environment(\.layoutDirection, trailing ? .rightToLeft : .leftToRight)
    }

    static func tone(_ hull: Float) -> Color { hull > 0.5 ? Moo.positive : hull > 0.25 ? Moo.warning : Moo.danger }

    /// Cascos que siguen en pie, del más grande al más chico.
    private func hulls(_ side: Int) -> [(name: String, icon: String, count: Int, rank: Int)] {
        var out: [String: (name: String, icon: String, count: Int, rank: Int)] = [:]
        for id in battle.fleet {
            guard let o = battle.ship(id), o.info.side == side, battle.field.isVisible(o), let d = battle.field.design(o) else { continue }
            let name = d.hull.replacingOccurrences(of: "hull_", with: "").replacingOccurrences(of: "_", with: " ")
            out[d.hull, default: (name, d.icon ?? "", 0, d.hullClass)].count += 1
        }
        return out.values.sorted { ($0.rank, $0.name) > ($1.rank, $1.name) }
    }
}

// MARK: - Grupos

struct TacticalGroups: View {
    @ObservedObject var battle: TacticalBattle

    var body: some View {
        VStack(spacing: 4) {
            ForEach(battle.groups.keys.sorted(), id: \.self) { n in
                let g = battle.group(n), ships = g.reduce(0) { $0 + $1.ships.count }
                if ships > 0 { tab(n, g, ships) }
            }
        }
    }

    private func tab(_ n: Int, _ g: [TacticalSquadron], _ ships: Int) -> some View {
        let on = g.allSatisfy { battle.selection.contains($0.id) }
        return Button { battle.recallGroup(n, add: ClickHarness.shiftDown) } label: {
            ZStack {
                ship(g).frame(width: 42, height: 28).offset(x: 2, y: 1)
                Text("\(n)").font(Moo.body(11, weight: .medium)).foregroundStyle(Moo.textSoft).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                Text("\(ships)").font(Moo.body(11, weight: .medium)).foregroundStyle(Moo.text).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
            .padding(.horizontal, 7).padding(.vertical, 4)
            .frame(width: 58, height: 48)
            .background { on ? Moo.selected : Moo.panel.opacity(0.94) }
            .overlay(alignment: .leading) { if on { Rectangle().fill(Moo.accent).frame(width: 2) } }
            .mooClip()
            .overlay { MooStyle.tile.strokeBorder(Moo.line, lineWidth: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mooTip("Group \(n)", key: "\(n)", "Press \(n) twice to center the view on it. ⌘\(n) stores the selected ships here.")
    }

    private func ship(_ g: [TacticalSquadron]) -> some View {
        let d = g.compactMap(battle.design).max { $0.hullClass < $1.hullClass }
        return TacticalShipIcon(path: d?.icon, scale: 1.25)
    }
}

// MARK: - Panel del escuadrón

struct TacticalSquadronPanel: View {
    @ObservedObject var battle: TacticalBattle

    var body: some View {
        let shown = battle.shown
        VStack(alignment: .leading, spacing: 0) {
            if shown.isEmpty {
                Text(battle.ended ? "The battle is over." : "Click one of your ships to give it orders, or press Tab.").font(Moo.body(13)).foregroundStyle(Moo.textSoft).fixedSize()
                    .padding(.horizontal, MooStyle.inset).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            } else if let id = battle.inspected, let q = battle.field.squadron(id) { one(q, enemy: true) }
            else if shown.count == 1 { one(shown[0], enemy: false) }
            else { several(shown) }
        }
        .mooPanel(floating: true)
        .contentShape(Rectangle()).onTapGesture {}
    }

    private func header(_ title: String, _ caption: String, enemy: Bool = false, group: Int? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title.uppercased()).font(Moo.title(13)).tracking(0.4).foregroundStyle(Moo.text).lineLimit(1)
            Text(caption).font(Moo.body(13)).foregroundStyle(Moo.textSoft).lineLimit(1).fixedSize()
            Spacer(minLength: 0)
            if enemy { Text("Enemy").font(Moo.body(11)).foregroundStyle(Moo.danger) }
            if let group { Text("Group").font(Moo.body(11)).foregroundStyle(Moo.textSoft); MooKeycap("\(group)") }
        }
        .padding(.horizontal, MooStyle.inset).frame(height: 32).frame(maxWidth: .infinity)
        .mooHeaderBand(enemy ? Moo.dangerWell : Moo.raised)
    }

    // MARK: Uno

    @ViewBuilder private func one(_ q: TacticalSquadron, enemy: Bool) -> some View {
        let d = battle.design(q), ships = q.ships.compactMap(battle.ship).filter { !enemy || battle.field.isVisible($0) }
        header(battle.name(q), Moo.plural(ships.count, d?.structure == true ? "defense" : "ship"), enemy: enemy, group: enemy ? nil : battle.groupOf(q))
        VStack(alignment: .leading, spacing: 10) {
            cells(ships, d)
            VStack(spacing: 4) {
                let s = sums(ships, d)
                if (d?.maxShield ?? 0) > 0 { bar("Shields", s.shield, s.maxShield, Moo.research) }
                bar("Hull", s.hull, s.maxHull, TacticalTopBar.tone(s.maxHull > 0 ? s.hull / s.maxHull : 0))
            }
            HStack(spacing: 8) {
                if let d {
                    stat("bolt.fill", Moo.attack, Moo.num(Double(volley(d) * Float(ships.count))), "Attack", "Damage of one volley from every weapon of the squadron, if all of it hits.")
                    stat("scope", Moo.textSoft, Moo.num(Double(d.weapons.map(\.range).max() ?? 0)), "Range", "Reach of its longest weapon, in the units of the battlefield. Its rings are 20 units apart.")
                    stat("gauge.with.dots.needle.67percent", Moo.textSoft, Moo.num(Double(d.maxSpeed), decimals: 1), "Speed", "Top speed of this design.")
                }
                Spacer(minLength: 0)
                if !enemy { TacticalFormations(battle: battle) }
            }
        }
        .padding(.horizontal, MooStyle.inset).padding(.vertical, 10)
        if !enemy {
            Rectangle().fill(Moo.line).frame(height: 1)
            Text(battle.orderText(q)).font(Moo.body(13)).foregroundStyle(Moo.text).lineLimit(1)
                .padding(.horizontal, MooStyle.inset).frame(height: 34)
        }
    }

    private func volley(_ d: TacticalDesign) -> Float { d.weapons.reduce(0) { $0 + ($1.damageMin + $1.damageMax) / 2 * Float($1.count) } }

    private func sums(_ ships: [TacticalField.Object], _ d: TacticalDesign?) -> (hull: Float, maxHull: Float, shield: Float, maxShield: Float) {
        let n = Float(ships.count), h = d?.maxHull ?? 0, s = d?.maxShield ?? 0
        return (ships.reduce(0) { $0 + ($1.ship?.hull ?? 0) } * h, n * h, ships.reduce(0) { $0 + ($1.ship?.shield ?? 0) } * s, n * s)
    }

    private func bar(_ title: String, _ value: Float, _ top: Float, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Text(title).font(Moo.body(13)).foregroundStyle(Moo.textSoft).frame(width: 46, alignment: .leading)
            BattleBar(fraction: top > 0 ? CGFloat(value / top) : 0, color: color).frame(height: 5)
            Text("\(Moo.num(Double(value))) / \(Moo.num(Double(top)))").font(Moo.body(13)).foregroundStyle(Moo.text).monospacedDigit().fixedSize()
        }
    }

    private func stat(_ icon: String, _ color: Color, _ value: String, _ title: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 11, weight: .bold)).foregroundStyle(color)
            Text(value).font(Moo.body(13)).foregroundStyle(Moo.text)
        }
        .fixedSize()
        .mooTip(title, text)
    }

    /// Una celda por nave; con más de cuatro se angostan y desde nueve van en filas de barras.
    private func cells(_ ships: [TacticalField.Object], _ d: TacticalDesign?) -> some View {
        let n = ships.count, row = n <= 4 ? 4 : n <= 8 ? n : 10, gap: CGFloat = n <= 4 ? 6 : 4
        let width = (336 - 2 * MooStyle.inset - gap * CGFloat(row - 1)) / CGFloat(row)
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: gap), count: row), alignment: .leading, spacing: 4) {
            ForEach(ships, id: \.info.id) { o in
                VStack(spacing: 2) {
                    if n <= 8 { TacticalShipIcon(path: d?.icon).frame(height: n <= 4 ? 30 : 18).clipped() }
                    BattleBar(fraction: CGFloat(o.ship?.shield ?? 0), color: Moo.research).frame(height: 3)
                    BattleBar(fraction: CGFloat(o.ship?.hull ?? 0), color: TacticalTopBar.tone(o.ship?.hull ?? 0)).frame(height: 3)
                }
                .padding(3).background(MooStyle.tile.fill(Moo.well))
            }
        }
    }

    // MARK: Varios

    @ViewBuilder private func several(_ all: [TacticalSquadron]) -> some View {
        header(Moo.plural(all.count, "squadron"), Moo.plural(all.reduce(0) { $0 + $1.ships.count }, "ship"))
        ScrollView(.vertical) {
            VStack(spacing: 0) { ForEach(all) { row($0) } }
        }
        .scrollDisabled(all.count <= 6)
        .frame(height: CGFloat(min(all.count, 6)) * 42)
        HStack {
            Text("Formation").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
            Spacer(minLength: 0)
            TacticalFormations(battle: battle)
        }
        .padding(.horizontal, MooStyle.inset).frame(height: 44)
    }

    private func row(_ q: TacticalSquadron) -> some View {
        let d = battle.design(q), ships = q.ships.compactMap(battle.ship), s = sums(ships, d)
        return Button { if ClickHarness.shiftDown { battle.drop(q.id) } else { battle.select([q.id]) } } label: {
            HStack(spacing: 8) {
                TacticalShipIcon(path: d?.icon).frame(width: 46, height: 24)
                VStack(alignment: .leading, spacing: 0) {
                    Text(battle.name(q).uppercased()).font(Moo.title(13)).foregroundStyle(Moo.text).lineLimit(1)
                    Text(TacticalWords.ships(ships.count, d)).font(Moo.body(11)).foregroundStyle(Moo.textSoft)
                }
                Spacer(minLength: 0)
                VStack(spacing: 3) {
                    if s.maxShield > 0 { BattleBar(fraction: CGFloat(s.shield / s.maxShield), color: Moo.research).frame(height: 4) }
                    BattleBar(fraction: s.maxHull > 0 ? CGFloat(s.hull / s.maxHull) : 0, color: TacticalTopBar.tone(s.maxHull > 0 ? s.hull / s.maxHull : 0)).frame(height: 4)
                }
                .frame(width: 110)
            }
            .padding(.horizontal, MooStyle.inset)
            .mooRow(height: 42)
        }
        .buttonStyle(.plain)
        .help("Click to select only this squadron. Shift-click to take it out of the selection.")
    }
}

struct TacticalFormations: View {
    @ObservedObject var battle: TacticalBattle

    var body: some View {
        HStack(spacing: 3) {
            ForEach(TacticalKeys.formations, id: \.key) { f in
                if battle.field.setup.formations.contains(where: { $0.key == f.key }) { button(f) }
            }
        }
    }

    private func button(_ f: (letter: String, key: String, name: String)) -> some View {
        let all = battle.selected, auto = f.key == "formation_automatic", info = battle.field.setup.formations.first { $0.key == f.key }
        let least = info?.minShips ?? 1, can = auto || all.contains { $0.ships.count >= least }
        // Con Automatic encendida la formación en curso la eligió el capitán: se ve cuál es, sin contar como orden
        let on = auto ? all.allSatisfy(battle.automatic) : all.allSatisfy { battle.formation($0) == f.key && !battle.automatic($0) }
        let chosen = !auto && !on && all.allSatisfy { battle.formation($0) == f.key }
        return Button { battle.setFormation(f.key) } label: {
            TacticalFormationIcon(key: f.key).frame(width: 16, height: 16)
                .foregroundStyle(on ? .white : can ? Moo.accent : Moo.textOff)
                .frame(width: 27, height: 28)
                .background(MooStyle.Box(radius: MooStyle.card).fill(on ? Moo.primary : can ? Moo.control : Moo.panel))
                .overlay(MooStyle.Box(radius: MooStyle.card).strokeBorder(chosen ? Moo.accent.opacity(0.6) : can ? .clear : Moo.line, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!can)
        .mooTip("\(f.name) formation", key: f.letter.uppercased(), auto ? "The captain picks the formation." : Self.text(info?.description), warning: can ? nil : "It needs at least \(TacticalWords.count(least)) ships.")
    }

    /// Descripción del juego sin su título, sus etiquetas ni la tecla vieja.
    private static func text(_ raw: String?) -> String? { raw?.components(separatedBy: "/n").last?.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression) }
}

struct TacticalFormationIcon: View {
    let key: String
    private static let dots: [String: [(CGFloat, CGFloat)]] = [
        "formation_circle": [(0.5, 0.12), (0.88, 0.5), (0.5, 0.88), (0.12, 0.5)], "formation_square": [(0.2, 0.2), (0.8, 0.2), (0.2, 0.8), (0.8, 0.8)],
        "formation_arrow": [(0.82, 0.5), (0.5, 0.26), (0.5, 0.74), (0.18, 0.08), (0.18, 0.92)], "formation_line": [(0.5, 0.1), (0.5, 0.5), (0.5, 0.9)]]
    var body: some View {
        if let dots = Self.dots[key] {
            GeometryReader { g in
                Path { p in for (x, y) in dots { p.addEllipse(in: CGRect(x: x * g.size.width - 2.2, y: y * g.size.height - 2.2, width: 4.4, height: 4.4)) } }
            }
        } else { Text("A").font(Moo.title(16)) }
    }
}

// MARK: - Órdenes, armas y especiales

struct TacticalOrders: View {
    @ObservedObject var battle: TacticalBattle
    @State private var more = false

    var body: some View {
        let specials = battle.specialSlots, q = battle.selected.count == 1 ? battle.selected.first : nil
        let weapons = q.flatMap(battle.design)?.weapons.filter { !$0.bomb } ?? []   // las bombas son para las colonias
        // Caben siete casillas: primero los especiales, que piden una decisión
        let crowded = specials.count + weapons.count > 7, room = crowded ? 6 : 7
        let front = Array(specials.prefix(room)), guns = Array(weapons.prefix(room - front.count)), hidden = specials.count + weapons.count - front.count - guns.count
        HStack(alignment: .top, spacing: 14) {
            section("Orders") {
                order("Move", "arrow.up.to.line", "X", on: battle.aim == .move, "Click a point to send the ships there. A right click on space does the same.") { battle.aim = battle.aim == .move ? nil : .move }
                order("Attack", "scope", "Z", on: battle.aim == .attack, "Click an enemy to attack it. A right click on an enemy does the same.") { battle.aim = battle.aim == .attack ? nil : .attack }
                order("Hold", "viewfinder", "H", "The ships stay where they are and fire at what comes into range.") { battle.hold() }
                order("Cease fire", "nosign", "N", on: battle.selected.allSatisfy(battle.ceaseFire), "The ships stop firing until you press it again.") { battle.toggleCeaseFire() }
                retreat
            }
            if !guns.isEmpty, let q { section("Weapons") { ForEach(guns, id: \.index) { weapon($0, q) } } }
            if !front.isEmpty { section("Specials") { ForEach(Array(front.enumerated()), id: \.element.id) { special($1, key: TacticalKeys.specials.indices.contains($0) ? TacticalKeys.specials[$0].uppercased() : nil) } } }
            if hidden > 0 { section("More") { moreCell(hidden) } }
        }
        .padding(12)
        .mooPanel(floating: true)
        .contentShape(Rectangle()).onTapGesture {}
        .overlay(alignment: .topTrailing) {
            if more, hidden > 0 {
                HStack(spacing: 4) {
                    ForEach(Array(specials.dropFirst(front.count))) { special($0, key: nil) }
                    if let q { ForEach(Array(weapons.dropFirst(guns.count)), id: \.index) { weapon($0, q) } }
                }
                .padding(12).mooPanel(floating: true).offset(y: -82)
            }
        }
        .onChange(of: battle.selection) { more = false }
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            MooCaps(title)
            HStack(spacing: 4) { content() }
        }
        .fixedSize()
    }

    private func order(_ title: String, _ icon: String, _ key: String, on: Bool = false, enabled: Bool = true, count: Int? = nil, warning: String? = nil, _ text: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                if let count { Text("\(count)").font(Moo.body(16, weight: .bold)).monospacedDigit().frame(height: 20) }
                else { Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(on ? .white : enabled ? Moo.accent : Moo.textOff).frame(height: 20) }
                Text(title.uppercased()).font(Moo.title(11)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(on ? .white : enabled ? Moo.text : Moo.textOff)
            .padding(.top, 6)
            .frame(minWidth: 66, maxWidth: 74, minHeight: 50)
            .overlay(alignment: .topTrailing) { Text(key).font(Moo.body(11)).foregroundStyle(Moo.textSoft).padding(.top, 3).padding(.trailing, 5) }
            .background(MooStyle.tile.fill(on ? Moo.primary : enabled ? Moo.control : Moo.panel))
            .overlay(MooStyle.tile.strokeBorder(on ? Moo.accent : enabled ? .clear : Moo.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .mooTip(title, key: key, text, warning: warning)
    }

    /// La cuenta atrás ocupa el lugar del ícono hasta que se puede saltar.
    private var retreat: some View {
        let left = battle.retreatIn, can = battle.canRetreat
        let fixed = battle.selected.allSatisfy { battle.design($0)?.structure == true }
        return order("Retreat", "chevron.left.2", "O", enabled: can && left <= 0 && !fixed, count: can && !fixed && left > 0 ? left : nil,
                     warning: fixed ? "Defenses can't leave." : !can ? "These ships can't leave this battle." : left > 0 ? "Nobody can leave for another \(Moo.plural(left, "second"))." : nil,
                     "The ships stop and warm up for five seconds before they jump away. They can be hit meanwhile, and there is no way back.") { battle.retreat() }
    }

    private func slot(_ icon: String, on: Bool = true, aimed: Bool = false, _ over: String? = nil) -> some View {
        GameAssetImage(AssetCatalog.shared.image(relativePath: icon), fallback: "burst", color: Moo.textSoft)
            .frame(width: 36, height: 36).opacity(on ? 1 : 0.3)
            .overlay { if let over { Text(over).font(Moo.body(16, weight: .bold)).foregroundStyle(.white).shadow(color: .black, radius: 2) } }
            .frame(width: 50, height: 50)
            .background(MooStyle.tile.fill(aimed ? Moo.primary : Moo.well))
            .overlay(MooStyle.tile.strokeBorder(aimed ? Moo.accent : Moo.lineControl, lineWidth: aimed ? 2 : 1))
            .contentShape(Rectangle())
    }

    private func weapon(_ w: TacticalWeapon, _ q: TacticalSquadron) -> some View {
        let on = battle.weaponOn(q, w.index), state = q.weapons?.first { Int($0[0]) == w.index }
        let ammo = state.map { Int($0[3]) } ?? -1
        return Button { battle.toggleWeapon(w.index) } label: {
            slot(w.icon, on: on && ammo != 0)
                .overlay(alignment: .bottomTrailing) { Text("×\(w.count * q.ships.count)").font(Moo.body(11, weight: .medium)).foregroundStyle(Moo.text).shadow(color: .black, radius: 1).padding(3) }
                .overlay { if !on { Image(systemName: "nosign").font(.system(size: 26, weight: .semibold)).foregroundStyle(Moo.danger.opacity(0.8)) } }
        }
        .buttonStyle(.plain)
        .onHover { battle.hoveredWeapon = $0 ? q.lead.map { ($0, w.range) } : nil }
        .mooTip {
            MooTipData(title: w.name, lines: [Self.line("Damage", w.damageMin == w.damageMax ? Moo.num(Double(w.damageMax), decimals: 1) : "\(Moo.num(Double(w.damageMin))) to \(Moo.num(Double(w.damageMax)))"),
                                              Self.line("Range", Moo.num(Double(w.range))), Self.line("Reloads in", "\(Moo.num(Double(w.cooldown), decimals: 1)) s")] + (ammo >= 0 ? [Self.line("Shots left", "\(ammo)")] : []),
                       text: on ? "It fires by itself at what comes into range. Click to turn it off." : "It is turned off. Click to turn it on again.")
        }
    }

    private static func line(_ a: String, _ b: String) -> BarraLineaDto { .init(indent: 0, left: [MpRunDto(text: a, color: nil, icon: nil)], center: [], right: [MpRunDto(text: b, color: nil, icon: nil)], separator: false) }

    private func special(_ s: TacticalBattle.SpecialSlot, key: String?) -> some View {
        let aimed = battle.aim == .special(s.id), wait = s.ready == 0 && s.wait > 0 ? "\(Int(s.wait.rounded(.up)))" : nil
        return Button { battle.pressSpecial(s.id) } label: {
            slot(s.info.icon, on: s.ready > 0, aimed: aimed, wait)
                .overlay(alignment: .topTrailing) { if let key { Text(key).font(Moo.body(11)).foregroundStyle(Moo.text).shadow(color: .black, radius: 1).padding(3) } }
        }
        .buttonStyle(.plain)
        .mooTip {
            MooTipData(title: s.info.name, key: key,
                       lines: (s.info.range > 0 ? [Self.line("Range", Moo.num(Double(s.info.range)))] : []) + (s.info.area > 0 ? [Self.line("Area", Moo.num(Double(s.info.area)))] : [])
                           + [Self.line("Ready again after", "\(Moo.num(Double(s.info.cooldown))) s")] + (s.info.duration > 0 ? [Self.line("Lasts", "\(Moo.num(Double(s.info.duration))) s")] : []),
                       text: Self.how(s.info), warning: s.info.key.contains("black_hole") ? "It pulls in every ship in its circle, yours too." : nil)
        }
    }

    private static func how(_ s: TacticalSpecial) -> String {
        switch s.targeting {
        case "ship": "Choose an enemy ship."
        case "space", "direction": s.category == "displacement" ? "Choose where the ships should land." : "Choose a point on the field."
        default: "It works at once, without aiming."
        }
    }

    private func moreCell(_ n: Int) -> some View {
        Button { more.toggle() } label: {
            Text("+\(n)").font(Moo.body(16, weight: .bold)).foregroundStyle(more ? .white : Moo.accent)
                .frame(width: 50, height: 50).background(MooStyle.tile.fill(more ? Moo.primary : Moo.control)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Shows the rest of the weapons and specials.")
    }
}

// MARK: - Capitanes, velocidad y pausa

struct TacticalTime: View {
    @ObservedObject var battle: TacticalBattle
    @State private var hovered = false

    var body: some View {
        VStack(spacing: 8) {
            VStack(spacing: 5) {
                autoBattle
                speeds
            }
            .padding(5)
            .mooPanel(floating: true)
            plate
        }
        .contentShape(Rectangle()).onTapGesture {}
        .disabled(battle.ended)
    }

    /// Los capitanes del lado del jugador. Encendido se nota de lejos: borde, texto e interruptor del color de acento.
    private var autoBattle: some View {
        let on = battle.captains, shape = MooStyle.Box(radius: MooStyle.control)
        return Button { battle.setCaptains(!on) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text("AUTO-BATTLE").font(Moo.title(15)).foregroundStyle(on ? Moo.accent : Moo.text)
                        MooKeycap("J")
                    }
                    Text(on ? "Your captains are fighting" : "You give the orders").font(Moo.body(11)).foregroundStyle(on ? Moo.text : Moo.textSoft)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Text(on ? "ON" : "OFF").font(Moo.title(13)).foregroundStyle(on ? Moo.accent : Moo.textSoft)
                Capsule().fill(on ? Moo.accent : Moo.well)
                    .overlay(Capsule().strokeBorder(on ? .clear : Moo.lineControl, lineWidth: 1))
                    .overlay(alignment: on ? .trailing : .leading) { Circle().fill(on ? Color(hex: "#04110F") : Moo.textSoft).padding(3) }
                    .frame(width: 38, height: 20)
            }
            .padding(.horizontal, 10).frame(maxWidth: .infinity).frame(height: 48)
            .background(shape.fill(on ? Moo.selected : Moo.control))
            .overlay(shape.strokeBorder(on ? Moo.accent : Moo.lineControl, lineWidth: 1))
            .contentShape(Rectangle())
            .animation(MooAnim.state(false), value: on)
        }
        .buttonStyle(.plain)
        .mooTip("Auto-battle", key: "J", on ? "Your captains choose targets, moves and formations for every ship you haven't given an order to. Your orders always come first."
                                            : "Your ships only move when you say so, and fire at what comes into range.")
    }

    private static func name(_ s: Double) -> String { s == 0.5 ? "½×" : "\(Int(s))×" }

    private var speeds: some View {
        HStack(spacing: 0) {
            ForEach(TacticalBattle.speeds, id: \.self) { s in
                let on = battle.speed == s
                Button { battle.speed = s } label: {
                    Text(Self.name(s)).font(Moo.body(13, weight: .medium)).foregroundStyle(on ? .white : Moo.textSoft)
                        .frame(maxWidth: .infinity).frame(height: 26).background(on ? Moo.primary : .clear).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mooTip(s == 0.5 ? "Half speed" : s == 1 ? "Normal speed" : s == 2 ? "Twice as fast" : "Four times as fast", key: ", .")
            }
        }
        .clipShape(MooStyle.Box(radius: MooStyle.control))
        .mooField()
    }

    private var plate: some View {
        let paused = battle.paused, waiting = battle.plans.values.filter { !$0.legs.isEmpty || $0.hold }.count
        let first = battle.field.frame.tick == 0
        let title = !paused ? "PAUSE" : first ? "START BATTLE" : "RESUME"
        let caption = !paused ? "Running at \(Self.name(battle.speed))" : waiting > 0 ? "\(Moo.plural(waiting, "squadron")) \(waiting == 1 ? "has" : "have") orders" : first ? "Your ships are in position" : "The battle is waiting"
        return Button { battle.togglePause() } label: {
            HStack(spacing: 10) {
                Image(systemName: paused ? "play.fill" : "pause.fill").font(.system(size: 20, weight: .bold)).frame(width: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Moo.title(16)).lineLimit(1)
                    Text(caption).font(Moo.body(11)).lineLimit(1)
                }
                Spacer(minLength: 0)
                MooKeycap("space")
            }
            .foregroundStyle(.white)
            .padding(.leading, 22).padding(.trailing, 14)
            .frame(width: 263, height: 51)
            .background { NextTurnShape().fill(MooStyle.glass ? AnyShapeStyle(Glass.primary) : AnyShapeStyle(Moo.primary)).brightness(hovered ? 0.05 : 0) }
            .contentShape(NextTurnShape())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

// MARK: - Informe

struct TacticalReports: View {
    @ObservedObject var battle: TacticalBattle

    var body: some View {
        if !battle.reports.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                MooLabel("Battle report").padding(.horizontal, MooStyle.inset).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).mooHeaderBand()
                ForEach(battle.reports) { r in
                    Button { if let p = r.place { battle.camera.center(on: p) } } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: icon(r.tone)).font(.system(size: 13, weight: .semibold)).foregroundStyle(color(r.tone)).frame(width: 16)
                            Text(r.text(r.count)).font(Moo.body(13)).foregroundStyle(Moo.text).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, MooStyle.inset).padding(.vertical, 8)
                        .mooRow(height: nil)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(width: 320)
            .mooPanel(floating: true)
        }
    }

    private func icon(_ t: TacticalBattle.Report.Tone) -> String { switch t { case .good: "xmark.circle"; case .ready: "checkmark.circle"; case .bad: "exclamationmark.triangle"; case .info: "chevron.left.2" } }
    private func color(_ t: TacticalBattle.Report.Tone) -> Color { switch t { case .good: Moo.positive; case .ready: Moo.accent; case .bad: Moo.danger; case .info: Moo.textSoft } }
}

/// Imagen de una nave. Las del juego traen mucho margen: se agranda para que llene su lugar.
struct TacticalShipIcon: View {
    let path: String?
    var scale: CGFloat = 1.5
    var body: some View {
        GameAssetImage(path.flatMap { AssetCatalog.shared.image(relativePath: $0) }, fallback: "airplane", color: Moo.textSoft).scaleEffect(scale).allowsHitTesting(false)
    }
}
