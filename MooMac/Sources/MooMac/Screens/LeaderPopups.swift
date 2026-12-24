import SwiftUI

// MARK: - Piezas visuales compartidas de Líderes (minimapa)

/// Mapa pequeño de la galaxia: dónde está cada líder, o qué sistemas pueden recibir a uno.
struct LeaderMinimapView: View {
    enum Mode {
        case overview
        case assign(starIds: Set<Int>, isColony: Bool)
    }

    let minimap: LeaderMinimapDto
    let mode: Mode
    let selectedStarId: Int?
    let onSelectStar: (LeaderMinimapStarDto) -> Void

    @State private var hoveredStarId: Int?

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let pad: CGFloat = 20
                let bounds = starBounds
                let spanX = max(1, bounds.maxX - bounds.minX)
                let spanY = max(1, bounds.maxY - bounds.minY)
                let scale = min((geo.size.width - pad * 2) / spanX, (geo.size.height - pad * 2) / spanY)
                let offX = (geo.size.width - spanX * scale) * 0.5
                let offY = (geo.size.height - spanY * scale) * 0.5
                let project: (Double, Double) -> CGPoint = { x, y in
                    CGPoint(x: offX + CGFloat(x - bounds.minX) * scale, y: offY + CGFloat(bounds.maxY - y) * scale)
                }

                ZStack(alignment: .topLeading) {
                    Canvas { ctx, _ in
                        for lane in minimap.lanes {
                            var path = Path()
                            path.move(to: project(lane.x1, lane.y1))
                            path.addLine(to: project(lane.x2, lane.y2))
                            ctx.stroke(path, with: .color(Moo.line), lineWidth: 1)
                        }
                    }
                    .allowsHitTesting(false)
                    ForEach(minimap.stars) { star in dot(star).position(project(star.x, star.y)) }
                    if let star = minimap.stars.first(where: { $0.known && $0.id == (hoveredStarId ?? selectedStarId) }) {
                        let pt = project(star.x, star.y)
                        MooCaps(star.name, color: star.id == selectedStarId ? Moo.accent : Moo.text)
                            .fixedSize()
                            .padding(.horizontal, 5).padding(.vertical, 2).background(Moo.raised, in: MooStyle.tile(99))
                            .position(x: min(max(pt.x, 56), geo.size.width - 56), y: pt.y < 34 ? pt.y + 20 : pt.y - 20)
                            .allowsHitTesting(false)
                    }
                }
            }
            legend.padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 26, alignment: .leading).background(Moo.raised)
        }
        .background(Moo.well)
        .mooClip()
    }

    private var starBounds: (minX: Double, maxX: Double, minY: Double, maxY: Double) {
        guard let first = minimap.stars.first else { return (0, max(1, minimap.sizeX), 0, max(1, minimap.sizeY)) }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for s in minimap.stars {
            if s.x < minX { minX = s.x }
            if s.x > maxX { maxX = s.x }
            if s.y < minY { minY = s.y }
            if s.y > maxY { maxY = s.y }
        }
        return (minX, maxX, minY, maxY)
    }

    private func dot(_ star: LeaderMinimapStarDto) -> some View {
        let (color, radius, ring, clickable) = style(star)
        let selected = star.id == selectedStarId
        return Button { onSelectStar(star) } label: {
            ZStack {
                if selected || ring {
                    Circle().stroke(selected ? Moo.accent : color, lineWidth: 1.5).frame(width: selected ? 20 : 14, height: selected ? 20 : 14)
                }
                Circle().fill(color).frame(width: radius * 2, height: radius * 2)
            }
            .frame(width: 22, height: 22).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(clickable)
        .onHover { hoveredStarId = $0 ? star.id : (hoveredStarId == star.id ? nil : hoveredStarId) }
    }

    private func style(_ star: LeaderMinimapStarDto) -> (color: Color, radius: CGFloat, ring: Bool, clickable: Bool) {
        guard star.known else { return (Moo.track, 2, false, false) }
        switch mode {
        case .overview:
            guard star.hasColonies || star.hasShips else { return (Moo.textOff, 2.2, false, false) }
            let leader = star.leaderId != nil
            return (star.hasColonies ? Moo.food : Moo.command, leader ? 4.5 : 3.2, leader, leader)
        case .assign(let ids, let isColony):
            if ids.contains(star.id) { return (isColony ? Moo.food : Moo.command, 4.5, false, true) }
            let own = isColony ? star.hasColonies : star.hasShips
            return (own ? Moo.textDim : Moo.textOff, own ? 3.2 : 2.2, false, own)
        }
    }

    private var legend: some View {
        HStack(spacing: 14) {
            switch mode {
            case .overview:
                key(Moo.food, "Colony")
                key(Moo.command, "Fleet")
                HStack(spacing: 5) {
                    Circle().stroke(Moo.textSoft, lineWidth: 1.5).frame(width: 9, height: 9)
                    Text("Has a leader")
                }
            case .assign(_, let isColony):
                key(isColony ? Moo.food : Moo.command, "Can take a leader")
                key(Moo.textDim, "Unavailable")
            }
        }
        .font(Moo.body(11)).foregroundStyle(Moo.textSoft)
    }

    private func key(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
        }
    }
}

// MARK: - Elegir el puesto

/// Tabla completa de colonias, o de flotas con sus naves, para dar un puesto a un líder.
struct LeaderAssignPopup: View {
    let leader: LeaderDto
    let targets: LeaderAssignTargetsDto
    let onSelect: (Int) -> Void
    let onCancel: () -> Void

    @State private var sort: MooSort
    @State private var pickedId: Int?     // colonia o nave que recibe la orden
    @State private var fleetId: Int?

    // Las filas dejan libre el ancho de la barra de desplazamiento, para que calcen con el encabezado
    private enum Col { static let gain: CGFloat = 104, small: CGFloat = 50, row: CGFloat = 743 }

    init(leader: LeaderDto, targets: LeaderAssignTargetsDto, onSelect: @escaping (Int) -> Void, onCancel: @escaping () -> Void) {
        self.leader = leader; self.targets = targets; self.onSelect = onSelect; self.onCancel = onCancel
        _sort = State(initialValue: MooSort(key: leader.isColony ? "gain" : "attack", ascending: false))
    }

    private var colony: LeaderColonyTargetDto? { targets.colonies.first { $0.colonyId == pickedId } }
    private var fleet: LeaderFleetTargetDto? { targets.fleets.first { $0.fleetId == fleetId } }
    private var ship: LeaderShipTargetDto? { fleet?.ships.first { $0.shipId == pickedId } }
    private var ready: Bool { colony?.canAssign == true || ship?.canAssign == true }

    var body: some View {
        MooPopup(title: "Assign \(leader.name.uppercased())", width: 1160, onCancel: onCancel) {
            HStack(alignment: .top, spacing: 16) {
                Group { if leader.isColony { colonies } else { fleets } }.frame(width: 760, height: 520)
                VStack(alignment: .leading, spacing: 12) {
                    LeaderMinimapView(minimap: targets.minimap, mode: .assign(starIds: Set(targets.assignableStarIds), isColony: leader.isColony),
                                      selectedStarId: colony?.starId ?? fleet?.starId, onSelectStar: pick)
                    VStack(alignment: .leading, spacing: 4) { ForEach(leader.bonuses) { LeaderBonusLine(bonus: $0) } }
                    Text(note).font(Moo.body(12)).foregroundStyle(Moo.textSoft).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity).frame(height: 520)
            }
        } buttons: {
            MooButton("Cancel", key: .escape, action: onCancel)
            MooButton("Assign to \(colony?.planetName ?? ship?.name ?? "…")", .primary, key: .return) { if ready, let id = pickedId { onSelect(id) } }
                .disabled(!ready)
        }
        .onAppear {
            if leader.isColony { pickedId = sortedColonies.first(where: \.canAssign)?.colonyId }
            else if let f = sortedFleets.first(where: \.canAssignAny) { choose(f) }
        }
    }

    private var note: String {
        if let c = colony, !c.canAssign { return c.reason ?? "This colony cannot take a leader now." }
        if let f = fleet, !f.canAssignAny { return f.isOrbiting ? "This fleet cannot take a leader now." : "The fleet must be at a star or planet to take a leader." }
        if let s = ship, !s.canAssign { return "\(s.assignedLeaderName ?? "Another leader") is on this ship." }
        let turns = Moo.plural(colony?.travelTurns ?? fleet?.travelTurns ?? 0, "turn")
        return leader.isColony ? "Arrives in \(turns). Colony bonuses apply to the whole star system. One leader per system."
            : "Arrives in \(turns). Ship bonuses apply to the whole fleet. Shared bonuses don't stack; the highest applies."
    }

    private func pick(_ star: LeaderMinimapStarDto) {
        if leader.isColony {
            let here = sortedColonies.filter { $0.starId == star.id }
            pickedId = (here.first(where: \.canAssign) ?? here.first)?.colonyId ?? pickedId
        } else {
            let here = sortedFleets.filter { $0.starId == star.id }
            if let f = here.first(where: \.canAssignAny) ?? here.first { choose(f) }
        }
    }

    // MARK: Colonias

    private var systemGain: [Int: Double] { Dictionary(targets.colonies.map { ($0.starId, $0.gain.total) }, uniquingKeysWith: +) }

    private var sortedColonies: [LeaderColonyTargetDto] {
        let gain = systemGain
        func before(_ a: LeaderColonyTargetDto, _ b: LeaderColonyTargetDto) -> Bool {
            switch sort.key {
            case "gain": (gain[a.starId] ?? 0, a.population, a.colonyId) < (gain[b.starId] ?? 0, b.population, b.colonyId)
            case "population": (a.population, a.colonyId) < (b.population, b.colonyId)
            case "credits": (a.netCredits, a.colonyId) < (b.netCredits, b.colonyId)
            case "marines": (a.marinesCount, a.colonyId) < (b.marinesCount, b.colonyId)
            case "security": (a.securityLevel, a.colonyId) < (b.securityLevel, b.colonyId)
            case "morale": (a.moralePercent, a.colonyId) < (b.moralePercent, b.colonyId)
            case "pollution": (a.pollutionPercent, a.colonyId) < (b.pollutionPercent, b.colonyId)
            case "food": (a.foodNet, a.colonyId) < (b.foodNet, b.colonyId)
            case "research": (a.research, a.colonyId) < (b.research, b.colonyId)
            case "production": (a.production, a.colonyId) < (b.production, b.colonyId)
            default: a.planetName.localizedStandardCompare(b.planetName) == .orderedAscending
            }
        }
        return targets.colonies.sorted { sort.ascending ? before($0, $1) : before($1, $0) }
    }

    private var hasGain: Bool { targets.colonies.contains { $0.gain.total >= 0.5 } }

    private var colonies: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                MooColumnHeader(key: "name", text: "Colony", sort: $sort)
                if hasGain { MooColumnHeader(key: "gain", text: "System gain", numeric: true, tip: "Estimated gain per turn from this leader across all colonies in the system.", sort: $sort).frame(width: Col.gain) }
                icon("population", ColonyIcon.population, "Population")
                icon("credits", ColonyIcon.credits, "Credits per turn")
                icon("marines", ColonyIcon.marines, "Marines")
                icon("security", ColonyIcon.security, "Security level")
                icon("morale", ColonyIcon.morale, "Morale")
                icon("pollution", ColonyIcon.pollution, "Pollution")
                icon("food", ColonyIcon.food, "Food")
                icon("research", ColonyIcon.research, "Research")
                icon("production", ColonyIcon.production, "Production")
            }
            .padding(.horizontal, 12).frame(width: Col.row, height: 28).frame(maxWidth: .infinity, alignment: .leading).background(Moo.raised)
            ScrollView { LazyVStack(spacing: 0) { let gain = systemGain; ForEach(sortedColonies) { row($0, gain: gain[$0.starId] ?? 0) } } }
        }
        .background(Moo.well)
        .mooClip()
    }

    private func icon(_ key: String, _ id: Int, _ tip: String) -> some View {
        MooColumnHeader(key: key, icon: ColonyIcon.image(id), numeric: true, tip: tip, sort: $sort).frame(width: Col.small)
    }

    private func row(_ c: LeaderColonyTargetDto, gain: Double) -> some View {
        let main = c.canAssign ? Moo.text : Moo.textDim
        func cell(_ t: String, _ color: Color? = nil) -> some View {
            Text(t).foregroundStyle(c.canAssign ? color ?? main : main).frame(width: Col.small, alignment: .trailing)
        }
        return Button { pickedId = c.colonyId } label: {
            HStack(spacing: 0) {
                GameAssetImage(AssetCatalog.shared.planetGlobe(biomeKey: PlanetSpin.skin(c.biomeKey, c.planetId)) ?? AssetCatalog.shared.image(relativePath: c.biomeIcon), fallback: "globe", color: Moo.textDim)
                    .frame(width: 24, height: 24).padding(.trailing, 8)
                VStack(alignment: .leading, spacing: 0) {
                    Text(c.planetName).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(main)
                    if let r = c.reason { Text(r).font(Moo.body(11)).foregroundStyle(Moo.textDim) }
                }
                Spacer(minLength: 6)
                if hasGain { Text(gain >= 0.5 ? Moo.signed(gain) : "").fontWeight(.bold).foregroundStyle(main).frame(width: Col.gain, alignment: .trailing) }
                cell(Moo.num(c.population))
                cell(Moo.signed(c.netCredits), c.netCredits < 0 ? Moo.danger : nil)
                cell(c.marinesText)
                cell(Moo.num(c.securityLevel))
                cell("\(c.moralePercent)%", c.moralePercent < 0 ? Moo.danger : c.strikers > 0 ? Moo.warning : nil)
                cell("\(c.pollutionPercent)%", c.pollutionPercent >= 50 ? Moo.warning : nil)
                cell(Moo.signed(c.foodNet), c.foodNet < 0 ? Moo.danger : nil)
                cell(Moo.num(c.research))
                cell(Moo.num(c.production))
            }
            .font(Moo.body(13)).lineLimit(1).padding(.horizontal, 12).frame(width: Col.row)
            .mooRow(selected: pickedId == c.colonyId, height: 36)
        }
        .buttonStyle(.plain)
    }

    // MARK: Flotas

    private var sortedFleets: [LeaderFleetTargetDto] {
        func before(_ a: LeaderFleetTargetDto, _ b: LeaderFleetTargetDto) -> Bool {
            switch sort.key {
            case "location": a.locationName.localizedStandardCompare(b.locationName) == .orderedAscending
            case "ships": (a.ships.count, a.fleetId) < (b.ships.count, b.fleetId)
            case "defense": (a.defenseRating, a.fleetId) < (b.defenseRating, b.fleetId)
            default: (a.attackRating, a.fleetId) < (b.attackRating, b.fleetId)
            }
        }
        return targets.fleets.sorted { sort.ascending ? before($0, $1) : before($1, $0) }
    }

    private func choose(_ f: LeaderFleetTargetDto) {
        fleetId = f.fleetId
        pickedId = f.ships.first(where: \.canAssign)?.shipId
    }

    private var fleets: some View {
        VStack(spacing: 12) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    MooColumnHeader(key: "location", text: "Fleet", sort: $sort)
                    MooColumnHeader(key: "ships", text: "Ships", numeric: true, sort: $sort).frame(width: 80)
                    MooColumnHeader(key: "attack", text: "Attack", numeric: true, sort: $sort).frame(width: 100)
                    MooColumnHeader(key: "defense", text: "Defense", numeric: true, sort: $sort).frame(width: 100)
                }
                .padding(.horizontal, 12).frame(width: Col.row, height: 28).frame(maxWidth: .infinity, alignment: .leading).background(Moo.raised)
                if targets.fleets.isEmpty { MooEmptyState(title: "You have no fleets") }
                else { ScrollView { LazyVStack(spacing: 0) { ForEach(sortedFleets) { row($0) } } } }
            }
            .background(Moo.well)
            .mooClip()
            VStack(alignment: .leading, spacing: 8) {
                MooLabel("Ship")
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 8) { ForEach(fleet?.ships ?? []) { card($0) } }
                }
                .frame(height: 142)
            }
        }
    }

    private func row(_ f: LeaderFleetTargetDto) -> some View {
        let main = f.canAssignAny ? Moo.text : Moo.textDim
        return Button { choose(f) } label: {
            HStack(spacing: 0) {
                LeaderShipIcon(path: f.ships.first?.icon ?? "").padding(.trailing, 10)
                VStack(alignment: .leading, spacing: 1) {
                    Text(f.place).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(main)
                    Text(f.composition).font(Moo.body(12)).foregroundStyle(Moo.textDim)
                }
                Spacer(minLength: 6)
                Text(Moo.num(f.ships.count)).foregroundStyle(main).frame(width: 80, alignment: .trailing)
                Text(Moo.num(f.attackRating)).foregroundStyle(f.canAssignAny ? Moo.attack : main).frame(width: 100, alignment: .trailing)
                Text(Moo.num(f.defenseRating)).foregroundStyle(f.canAssignAny ? Moo.defense : main).frame(width: 100, alignment: .trailing)
            }
            .font(Moo.body(13)).lineLimit(1).padding(.horizontal, 12).frame(width: Col.row)
            .mooRow(selected: fleetId == f.fleetId, height: 44)
        }
        .buttonStyle(.plain)
    }

    private func card(_ s: LeaderShipTargetDto) -> some View {
        let on = pickedId == s.shipId
        return Button { pickedId = s.shipId } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(s.name).font(Moo.title(12)).textCase(.uppercase).foregroundStyle(s.canAssign ? Moo.text : Moo.textDim)
                GameAssetImage(AssetCatalog.shared.image(relativePath: s.icon), fallback: "airplane", color: Moo.textDim)
                    .frame(width: 120, height: 62).frame(maxWidth: .infinity)
                Text(s.assignedLeaderName ?? s.hullClass).font(Moo.body(11)).foregroundStyle(s.hasLeader ? Moo.command : Moo.textDim)
                MooProgressBar(value: s.hullIntegrity, color: s.hullIntegrity > 0.5 ? Moo.positive : (s.hullIntegrity > 0.25 ? Moo.warning : Moo.danger))
            }
            .lineLimit(1).padding(10).frame(width: 148, height: 134)
            .background(on ? Moo.selected : Moo.raised, in: MooStyle.tile)
            .overlay { if on { MooStyle.tile.strokeBorder(Moo.accent, lineWidth: 1) } }
        }
        .buttonStyle(.plain)
        .disabled(!s.canAssign)
        .help("Hull \(Moo.num(s.hullIntegrity * 100))%")
    }
}

// MARK: - Subir de nivel

struct LeaderLevelUpPopup: View {
    let leader: LeaderDto
    let onConfirm: (Int) -> Void
    let onCancel: () -> Void

    @State private var picked: Int?   // nada elegido al abrir: mejorar no se deshace

    var body: some View {
        MooPopup(title: "\(leader.name.uppercased()) can improve a skill", width: 640, onCancel: onCancel) {
            VStack(alignment: .leading, spacing: 16) {
                LeaderQuestion(leader: leader, text: "\(leader.title) · \(leader.rankName), level \(leader.level) · \(Moo.plural(leader.bonusPoints, "point")) to spend. Upgrading raises salary (now \(Moo.num(leader.salary)) BC/turn).")
                VStack(spacing: 0) { ForEach(leader.bonuses) { row($0) } }.background(Moo.well).mooClip()
            }
        } buttons: {
            MooButton("Later", key: .escape, action: onCancel)
            MooButton("Improve", .primary, key: .return) { if let picked { onConfirm(picked) } }.disabled(picked == nil)
        }
    }

    private func row(_ b: LeaderBonusDto) -> some View {
        Button { picked = b.index } label: {
            HStack(spacing: 10) {
                GameAssetImage(AssetCatalog.shared.image(relativePath: b.icon), fallback: "sparkles", color: Moo.textSoft).frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(b.shortName).font(Moo.body(13, weight: .medium)).foregroundStyle(b.canUpgrade ? Moo.text : Moo.textDim)
                    Text(b.effect).font(Moo.body(12)).foregroundStyle(Moo.textDim)
                }
                Spacer(minLength: 8)
                if b.canUpgrade {
                    Text(b.formattedValue).foregroundStyle(Moo.textSoft)
                    Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Moo.textDim)
                    Text(b.nextFormattedValue).font(Moo.body(14, weight: .bold)).foregroundStyle(Moo.positive)
                    Text("\(Moo.num(b.nextSalary)) BC").foregroundStyle(Moo.credits).frame(width: 60, alignment: .trailing)
                } else {
                    Text("\(b.formattedValue), the maximum").foregroundStyle(Moo.textDim)
                }
            }
            .font(Moo.body(13)).lineLimit(1).padding(.horizontal, 14)
            .mooRow(selected: picked == b.index, height: 52)
        }
        .buttonStyle(.plain)
        .disabled(!b.canUpgrade)
    }
}

/// La nave que lleva o recibe al líder, en una fila.
struct LeaderShipIcon: View {
    let path: String
    var body: some View {
        GameAssetImage(AssetCatalog.shared.image(relativePath: path), fallback: "airplane", color: Moo.textDim).frame(width: 46, height: 28)
    }
}

/// Retrato y texto de una pregunta sobre un líder.
struct LeaderQuestion: View {
    let leader: LeaderDto
    let text: String
    var body: some View {
        HStack(spacing: 16) {
            LeaderPortrait(path: leader.portraitPath, size: 80)
            Text(text).font(Moo.body(14)).foregroundStyle(Moo.textSoft).fixedSize(horizontal: false, vertical: true)
        }
    }
}
