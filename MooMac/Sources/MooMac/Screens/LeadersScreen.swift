import SwiftUI

/// Leaders: a la izquierda los líderes (los que se ofrecen, sin puesto, en viaje y trabajando), a la derecha el elegido
/// con lo que hacen sus bonos, los mejores puestos para él y sus órdenes.
struct LeadersScreen: View {
    @ObservedObject var store: GameStore

    private enum Modal {
        case assign(LeaderAssignTargetsDto), levelUp, hire, dismiss
    }

    @State private var overview: LeadersOverviewDto?
    @State private var selectedId: Int?
    @State private var targets: LeaderAssignTargetsDto?   // puestos posibles del elegido, si no tiene
    @State private var postId: Int?
    // Bloqueo síncrono: impide un segundo envío (doble clic) mientras la acción anterior espera al servidor
    @State private var busy = false
    @State private var modal: Modal?

    private var groups: [(title: String, color: Color, leaders: [LeaderDto])] {
        let all = (overview?.leaders ?? []).sorted {
            $0.isColony != $1.isColony ? $0.isColony : ($0.level, $0.experience, $1.id) > ($1.level, $1.experience, $0.id)
        }
        return [
            ("For hire", Moo.credits, all.filter { !$0.hired }),
            ("Unassigned", Moo.warning, all.filter(\.isIdle)),
            ("Traveling", Moo.research, all.filter { $0.hired && $0.isTravelling }),
            ("Working", Moo.textSoft, all.filter { $0.hired && $0.hasAssignment && !$0.isTravelling }),
        ].filter { !$0.2.isEmpty }
    }

    private var selected: LeaderDto? {
        overview?.leaders.first { $0.id == selectedId } ?? groups.first?.leaders.first
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            MooScreenBackdrop()
            if let ov = overview { content(ov) }
            if let modal, let l = selected { popup(modal, l) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: store.snapshot?.turn) { await load() }
        .task(id: selected.map { "\($0.id)-\($0.canAssign)-\($0.isIdle)-\(store.snapshot?.turn ?? 0)" }) { await loadTargets() }
        .mooWhileShown(modal != nil) { store.modalPopupOpen = $0 }
        // Un clic en la barra superior atenuada pide cerrar el popup
        .onChange(of: store.modalPopupOpen) { _, open in if !open { modal = nil } }
        .mooOnLeave { store.modalPopupOpen = false }
    }

    private func content(_ ov: LeadersOverviewDto) -> some View {
        ZStack(alignment: .topLeading) {
            MooHeader(text: "Leaders").offset(x: 24, y: 58)
            Text("\(ov.leadersCount) of \(ov.leadersMax) leaders · \(Moo.num(abs(ov.totalUpkeep))) BC per turn")
                .font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                .frame(width: 1392, height: 32, alignment: .trailing).offset(x: 24, y: 58)
            list.frame(width: 960, height: 712).mooPanel().mooEnter(0).offset(x: 24, y: 104)
            Group { if let l = selected { detail(l, ov) } }.mooSwap(on: selected?.id)
                .frame(width: 416, height: 712, alignment: .top).mooPanel().mooEnter(1).offset(x: 1000, y: 104)
            MooDoneButton(escape: modal == nil && store.postTurnQueue.isEmpty) { store.closeScreen() }
                .frame(width: 1392, height: 40, alignment: .trailing).offset(x: 24, y: 832)
        }
        .frame(width: Moo.design.width, height: Moo.design.height, alignment: .topLeading)
    }

    // MARK: - Lista

    @ViewBuilder private var list: some View {
        if groups.isEmpty {
            MooEmptyState(title: "No leaders yet", text: "Leaders offer their services as your empire grows.")
        } else {
            ScrollView {
                // Son pocos y cambian de grupo: con LazyVStack la fila movida quedaba con su contenido anterior
                VStack(spacing: 0) {
                    ForEach(groups, id: \.title) { g in
                        HStack {
                            MooCaps(g.title, color: g.color)
                            Spacer(minLength: 0)
                            Text(Moo.num(g.leaders.count)).font(Moo.body(11)).foregroundStyle(Moo.textDim)
                        }
                        .padding(.horizontal, 12).frame(height: 28).background(Moo.raised)
                        ForEach(g.leaders) { row($0) }
                    }
                }
            }
        }
    }

    private func row(_ l: LeaderDto) -> some View {
        Button { selectedId = l.id; postId = nil } label: {
            HStack(spacing: 0) {
                LeaderPortrait(path: l.portraitPath, size: 60).padding(.leading, 12).frame(width: 84, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(l.name).font(Moo.title(16)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(2)
                    Text("\(l.rankName) · level \(l.level)").font(Moo.body(12)).foregroundStyle(Moo.textDim).lineLimit(1)
                    if l.bonusPoints > 0 { MooBadge(text: "Level up", fill: Moo.accent, color: Moo.space) }
                }
                .frame(width: 190, alignment: .leading)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(l.bonuses.prefix(3)) { LeaderBonusLine(bonus: $0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                post(l).frame(width: 190, alignment: .leading)
                Text("\(Moo.num(l.hired ? l.salary : l.cost)) BC").font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.credits)
                    .padding(.trailing, 14).frame(width: 86, alignment: .trailing)
            }
            .mooRow(selected: selected?.id == l.id, height: 76)
        }
        .buttonStyle(.plain)
    }

    private func post(_ l: LeaderDto) -> some View {
        let away = Moo.plural(l.turnsToArrive, "turn")
        let (name, color, note): (String, Color, String) =
            !l.hired ? ("Offers to serve you", Moo.credits, l.onHold ? "Leaves in \(Moo.plural(l.turnsLeftToLeave, "turn"))" : "\(Moo.num(l.salary)) BC per turn")
            : l.hasAssignment ? (l.assignmentName, Moo.text, l.isTravelling ? "Arrives in \(away)" : l.assignmentPlace)
            : l.isTravelling ? ("Returning", Moo.textSoft, "Ready in \(away)")
            : ("Unassigned", Moo.warning, "Bonuses inactive")
        return HStack(spacing: 8) {
            if l.assignmentKind == "ship" { LeaderShipIcon(path: l.assignmentIcon) }
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(l.hasAssignment ? Moo.title(13) : Moo.body(13, weight: .medium)).textCase(l.hasAssignment ? .uppercase : nil).foregroundStyle(color)
                Text(note).font(Moo.body(12)).foregroundStyle(l.isTravelling ? Moo.research : Moo.textDim)
            }
        }
        .lineLimit(1)
    }

    // MARK: - Detalle

    private func detail(_ l: LeaderDto, _ ov: LeadersOverviewDto) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                LeaderPortrait(path: l.portraitPath, size: 104)
                VStack(alignment: .leading, spacing: 4) {
                    Text(l.name).font(Moo.title(20)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(2)
                    Text("\(l.title) · \(l.raceName)").font(Moo.body(13)).foregroundStyle(Moo.textSoft).lineLimit(1)
                    HStack(spacing: 6) {
                        GameAssetImage(AssetCatalog.shared.image(relativePath: l.rankIcon), color: .clear).frame(width: 16, height: 16)
                        Text("\(l.rankName), level \(l.level) · \(Moo.num(l.salary)) BC per turn").font(Moo.body(12)).foregroundStyle(Moo.textDim).lineLimit(1)
                    }
                    MooProgressBar(value: l.levelProgress, color: Moo.accent)
                        .padding(.vertical, 5).contentShape(Rectangle())
                        .help(l.level >= l.maxLevel ? "Highest rank" : "\(Moo.num(l.experience)) of \(Moo.num(l.nextRankMinXp)) experience for the next rank")
                }
            }
            .padding(16)
            .contentShape(Rectangle())
            .mooTip(l.name.uppercased(), l.lore)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(l.bonuses) { b in
                    VStack(alignment: .leading, spacing: 0) {
                        LeaderBonusLine(bonus: b, icon: 20)
                        Text(b.effect).font(Moo.body(12)).foregroundStyle(Moo.textDim).lineLimit(1).padding(.leading, 76)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 14)
            notice(l)
            if l.bonusPoints > 0 {
                HStack {
                    Text("\(Moo.plural(l.bonusPoints, "skill point")) to spend").font(Moo.body(13)).foregroundStyle(Moo.accent)
                    Spacer(minLength: 0)
                    MooButton("Level up", .primary, size: .small) { modal = .levelUp }
                }
                .padding(.horizontal, 16).frame(height: 40).background(Moo.selected)
            }
            Group {
                if l.isIdle { bestPosts(l) } else if l.hired { location(l, ov) }
                else { Text(l.lore).font(Moo.body(13)).foregroundStyle(Moo.textSoft).lineLimit(12).padding(.horizontal, 16) }
            }
            .padding(.top, 14)
            Spacer(minLength: 0)
            orders(l).padding(16)
        }
    }

    /// Franja con lo que hoy no se aplica de sus bonos.
    @ViewBuilder private func notice(_ l: LeaderDto) -> some View {
        let lost = l.bonuses.filter { $0.empireWide && !$0.isApplicable }
        if l.hired, l.bonuses.contains(where: { !$0.isApplicable }) {
            Text(l.isTravelling ? (l.hasAssignment ? "The bonuses start on arrival, in \(Moo.plural(l.turnsToArrive, "turn"))." : "Can take a new post in \(Moo.plural(l.turnsToArrive, "turn")).")
                 : lost.count == 1 ? "\(lost[0].formattedValue) \(lost[0].shortName) is inactive."
                 : l.isIdle ? "Bonuses do not apply while unassigned." : "Some bonuses are inactive.")
                .font(Moo.body(13)).foregroundStyle(Moo.warning).lineLimit(1)
                .padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                .background(Moo.warning.opacity(0.14))
        }
    }

    /// Un puesto posible: un sistema para un líder de colonia, una flota para uno de nave.
    private struct Post: Identifiable {
        let id: Int
        let target: Int       // colonia o nave que recibe la orden
        let name: String
        let icon: String?    // la nave que lo recibe
        let note: String
        let gains: [(icon: Int, value: Double)]
        let rank: Double
    }

    private func posts(_ t: LeaderAssignTargetsDto) -> [Post] {
        guard t.postType == "colony" else {
            // Las que no pelean solo aparecen si no hay ninguna que lo haga
            let free = t.fleets.filter(\.canAssignAny), armed = free.filter { $0.attackRating > 0 }
            return (armed.isEmpty ? free : armed).sorted { $0.attackRating > $1.attackRating }.compactMap { f in
                guard let ship = f.ships.first(where: \.canAssign) else { return nil }
                let leaders = f.ships.filter(\.hasLeader).count
                return Post(id: f.fleetId, target: ship.shipId, name: ship.name, icon: ship.icon,
                            note: "\(f.place) · " + Moo.plural(f.ships.count, "ship") + (leaders > 0 ? " · \(Moo.plural(leaders, "leader")) there" : ""),
                            gains: [], rank: Double(f.attackRating))
            }
        }
        // El bono de colonia vale en todas las del sistema: se suman y se elige la más poblada para el puesto
        return Dictionary(grouping: t.colonies, by: \.starId).compactMap { star, all -> Post? in
            guard let seat = all.filter(\.canAssign).max(by: { $0.population < $1.population }) else { return nil }
            func sum(_ k: KeyPath<LeaderGainDto, Double>) -> Double { all.reduce(0) { $0 + $1.gain[keyPath: k] } }
            let gains = [(ColonyIcon.production, sum(\.production)), (ColonyIcon.research, sum(\.research)), (ColonyIcon.food, sum(\.food)), (ColonyIcon.credits, sum(\.credits))]
                .filter { $0.1 >= 0.5 }
            let people = all.reduce(0) { $0 + $1.population }
            return Post(id: star, target: seat.colonyId, name: seat.planetName, icon: nil, note: "\(Moo.plural(all.count, "colony", "colonies")) in \(seat.starName)",
                        gains: gains.isEmpty ? [(ColonyIcon.population, Double(people))] : gains,
                        rank: gains.isEmpty ? Double(people) / 1e6 : gains.reduce(0) { $0 + $1.1 })
        }
        .sorted { ($0.rank, $1.id) > ($1.rank, $0.id) }
    }

    @ViewBuilder private func bestPosts(_ l: LeaderDto) -> some View {
        if let t = targets, t.leaderId == l.id {
            let all = posts(t)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    MooLabel(l.isColony ? "Best systems" : "Best fleets")
                    Spacer(minLength: 0)
                    MooButton(l.isColony ? "All colonies" : "All fleets", size: .small) { openAssign(l) }
                }
                .padding(.horizontal, 16).padding(.bottom, 8)
                ForEach(all.prefix(4)) { row($0, selected: $0.id == (postId ?? all.first?.id)) }
                if all.isEmpty {
                    Text(l.isColony ? "Every star system already has a leader." : "No fleet can take a leader now.").font(Moo.body(13)).foregroundStyle(Moo.textSoft).padding(.horizontal, 16)
                } else if l.isColony {
                    Text(all[0].rank >= 0.5 ? "Estimated gain per turn across all colonies in the system." : "Population of the system.")
                        .font(Moo.body(12)).foregroundStyle(Moo.textDim).padding(.horizontal, 16).padding(.top, 10)
                }
            }
        }
    }

    private func row(_ p: Post, selected: Bool) -> some View {
        Button { postId = p.id } label: {
            HStack(spacing: 12) {
                if let icon = p.icon { LeaderShipIcon(path: icon) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.name).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(Moo.text)
                    Text(p.note).font(Moo.body(12)).foregroundStyle(Moo.textDim)
                }
                Spacer(minLength: 0)
                if p.gains.isEmpty {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(Moo.num(p.rank)).font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text)
                        Text("attack").font(Moo.body(12)).foregroundStyle(Moo.textDim)
                    }
                }
                ForEach(p.gains, id: \.icon) { g in
                    HStack(spacing: 5) {
                        ColonyResourceIcon(g.icon)
                        Text(g.icon == ColonyIcon.population ? Moo.num(g.value) : Moo.signed(g.value)).font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text)
                    }
                }
            }
            .lineLimit(1).padding(.horizontal, 16)
            .mooRow(selected: selected, height: 44)
        }
        .buttonStyle(.plain)
    }

    private func location(_ l: LeaderDto, _ ov: LeadersOverviewDto) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if l.assignmentKind == "ship" { LeaderShipIcon(path: l.assignmentIcon) }
                MooLabel(l.hasAssignment ? l.assignmentName : "Returning")
                Spacer(minLength: 0)
                Text(l.assignmentPlace).font(Moo.body(12)).foregroundStyle(Moo.textDim)
            }
            LeaderMinimapView(minimap: ov.minimap, mode: .overview, selectedStarId: l.assignmentStarId) { star in
                if let id = star.leaderId { selectedId = id }
            }
        }
        .padding(.horizontal, 16)
        .frame(maxHeight: 330)
    }

    @ViewBuilder private func orders(_ l: LeaderDto) -> some View {
        HStack(spacing: 8) {
            if !l.hired {
                MooButton("Hire for \(Moo.num(l.cost)) BC", .buy, size: .large, key: modal == nil ? .return : nil, expand: true) { modal = .hire }.disabled(!l.canHire)
            } else if l.isIdle {
                let all = targets.map { $0.leaderId == l.id ? posts($0) : [] } ?? []
                let p = all.first { $0.id == postId } ?? all.first
                MooButton(p == nil ? "Assign" : l.isColony ? "Assign to this system" : "Assign to \(p!.name)", .primary, size: .large, key: modal == nil ? .return : nil, expand: true) { assignChosen() }
                    .disabled(p == nil || busy)
            } else {
                MooButton("Move", size: .large, expand: true) { openAssign(l) }.disabled(!l.canAssign || busy)
                MooButton("Recall", size: .large) { run("COLONY_CLOSE_BUILDING") { try await store.leaderUnassign(l.id) } }
                    .disabled(!l.canRecall || busy)
                    .mooTip("RECALL", "Recalls the leader; ready for reassignment in \(Moo.plural(overview?.recallTurns ?? 0, "turn")).")
            }
            MooButton("Dismiss", .danger, size: .large) { modal = .dismiss }.disabled(!l.canDismiss || busy)
        }
    }

    /// La acción de Return guarda valores viejos en SwiftUI: el elegido se lee al apretar.
    private func assignChosen() {
        guard let l = selected, l.isIdle, let t = targets, t.leaderId == l.id else { return }
        let all = posts(t)
        guard let p = all.first(where: { $0.id == postId }) ?? all.first else { return }
        assign(l.id, to: p.target)
    }

    // MARK: - Ventanas

    @ViewBuilder private func popup(_ m: Modal, _ l: LeaderDto) -> some View {
        switch m {
        case .assign(let t):
            LeaderAssignPopup(leader: l, targets: t, onSelect: { modal = nil; assign(l.id, to: $0) }, onCancel: cancel)
        case .levelUp:
            LeaderLevelUpPopup(leader: l, onConfirm: { i in modal = nil; run("RESEARCH_UPGRADE") { try await store.leaderUpgradeBonus(leaderId: l.id, bonusIndex: i) } }, onCancel: cancel)
        case .hire:
            MooPopup(title: "Hire \(l.name.uppercased()) for \(Moo.num(l.cost)) BC?", onCancel: cancel) {
                LeaderQuestion(leader: l, text: "The salary is \(Moo.num(l.salary)) BC per turn. You have \(Moo.num(overview?.playerCredits ?? 0)) BC.")
            } buttons: {
                MooButton("Cancel", key: .escape, action: cancel)
                MooButton("Hire for \(Moo.num(l.cost)) BC", .buy) { modal = nil; run("BUTTON_SELECTION") { try await store.leaderHire(l.id) } }
            }
        case .dismiss:
            MooPopup(title: "Dismiss \(l.name.uppercased())?", onCancel: cancel) {
                LeaderQuestion(leader: l, text: "\(l.name.uppercased()) will not return and may offer services to another race.")
            } buttons: {
                MooButton("Cancel", key: .escape, action: cancel)
                MooButton("Dismiss", .confirmDanger) { modal = nil; run("NOTIFICATION_NEGATIVE") { try await store.leaderDismiss(l.id) } }
            }
        }
    }

    private func cancel() {
        AudioManager.shared.play("COLONY_CLOSE_BUILDING")
        modal = nil
    }

    // MARK: - Servidor

    private func load() async {
        do { overview = try await store.leadersList() } catch { store.errorMessage = error.localizedDescription }
        if selectedId == nil { selectedId = groups.first?.leaders.first?.id }
    }

    private func loadTargets() async {
        guard let l = selected, l.isIdle else { targets = nil; return }
        do {
            let t = try await store.leaderAssignTargets(l.id)
            if !Task.isCancelled { targets = t }
        } catch { if !Task.isCancelled { store.errorMessage = error.localizedDescription } }
    }

    private func openAssign(_ l: LeaderDto) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let t = try await store.leaderAssignTargets(l.id)
                AudioManager.shared.play("COLONY_OPEN_BUILDING")
                modal = .assign(t)
            } catch { store.errorMessage = error.localizedDescription }
        }
    }

    private func assign(_ id: Int, to target: Int) {
        run("BUTTON_SELECTION") { try await store.leaderAssign(leaderId: id, targetId: target) }
    }

    /// Una orden a la vez: un segundo clic antes de la respuesta se ignora.
    private func run(_ sound: String, _ order: @escaping () async throws -> LeadersOverviewDto) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                overview = try await order()
                AudioManager.shared.play(sound)
                postId = nil
            } catch { store.errorMessage = error.localizedDescription }
        }
    }
}

/// Retrato completo, sin marco ni recorte.
struct LeaderPortrait: View {
    let path: String
    let size: CGFloat
    var body: some View {
        GameAssetImage(AssetCatalog.shared.image(relativePath: path), fallback: "person.fill", color: Moo.textDim).frame(width: size, height: size)
    }
}

/// Ícono, valor y nombre de un bono en una línea.
struct LeaderBonusLine: View {
    let bonus: LeaderBonusDto
    var icon: CGFloat = 17
    var body: some View {
        HStack(spacing: 8) {
            GameAssetImage(AssetCatalog.shared.image(relativePath: bonus.icon), fallback: "sparkles", color: Moo.textSoft).frame(width: icon, height: icon)
            Text(bonus.formattedValue).font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text).frame(width: 40, alignment: .leading)
            Text(bonus.shortName).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
        }
        .lineLimit(1).frame(height: 20)
    }
}
