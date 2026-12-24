import SwiftUI

// MARK: - Lo que deja un turno: qué se abre, cómo y qué queda como fila de la franja (Options ▸ EVENTS, EventOptions.swift)

/// Suceso que quedó solo en la franja de novedades; un clic abre su pantalla.
struct TurnNotice: Identifiable {
    let id: String
    let text: String
    var isName = false
    var sub: String? = nil
    var value = ""
    var valueColor = Moo.textSoft
    var starId: Int? = nil
    let open: @MainActor (GameStore) -> Void
}

/// Pantalla abierta por el jugador desde la franja o un botón: va en su versión directa, sin mirar las opciones.
@MainActor private var openedByHand: String?
/// Mejoras de líder que el jugador dejó para después: no vuelven a abrirse solas (el servidor las repite cada turno).
@MainActor private var postponedLeaders: Set<String> = []
/// Desde cuándo se ve la pantalla actual de la cola.
@MainActor private var frontShownAt: TimeInterval = 0

extension MpBattleDto {
    var mine: MpBattleSideDto { playerInvolved && !playerIsAttacker ? defender : attacker }
    var theirs: MpBattleSideDto { playerInvolved && !playerIsAttacker ? attacker : defender }
    /// Asalto a una colonia del jugador.
    var isRaidOnPlayer: Bool { kind == "colony" && playerInvolved && !playerIsAttacker }
    var colonyLost: Bool { colony.map { $0.colonyDestroyed || $0.colonyInvaded || $0.planetDestroyed } ?? false }
    /// Bombardeo propio: no toma la colonia, pero tampoco es una derrota.
    var bombed: Bool { playerIsAttacker && !playerWon && colony?.invasion == false }
    /// Contra quién y qué perdió cada lado, para su fila en la franja.
    var summary: String {
        func lost(_ s: MpBattleSideDto) -> String {
            s.shipsLost == 0 ? "no ships" : s.shipsLost == s.shipCount && s.shipCount > 1 ? "all \(Moo.num(s.shipCount)) ships" : "\(Moo.num(s.shipsLost)) of \(Moo.plural(s.shipCount, "ship"))"
        }
        var parts: [String] = []
        if mine.shipCount > 0 { parts.append("You lost \(lost(mine)).") }
        if theirs.shipCount > 0 { parts.append("They lost \(lost(theirs)).") }
        if let c = colony {
            if c.planetDestroyed { parts.append("The planet was destroyed.") }
            else if c.colonyDestroyed { parts.append("The \(c.pirateBase == true ? "pirate base" : lostStructure ?? "colony") was destroyed.") }
            else if c.colonyInvaded { parts.append("The colony was captured.") }
            else if c.populationRemaining == 0 || c.pirateBase == true { parts.append("It survived.") }   // una estructura no tiene población
            else { parts.append("\(Moo.num(c.populationRemaining)) population left.") }
        }
        return (["Against the \(theirs.name)."] + parts).joined(separator: " ")
    }
}

extension GnnBroadcastDto {
    var isOnlyRankings: Bool { news.allSatisfy { $0.category == "ranking" } }
}

extension PostTurnItem {
    var eventKind: EventKind? {
        switch self {
        case .battle(let b): return !b.isRaidOnPlayer ? .battles : b.colonyLost ? .lostColonies : .bombardment
        case .research: return .research
        case .council: return .council
        case .gnn(let g): return g.isOnlyRankings ? .gnnRankings : .gnnStories
        case .leader: return .leaders
        case .aiDiplomacy(let d): return d.kind == "war_declaration" ? .war : d.kind == "antaran" ? .antarans : nil
        case .retreat, .assault, .discovery, .victoryThreat: return nil
        }
    }
    /// Investigación con una rama por elegir: es una decisión, se abre siempre.
    var isResearchChoice: Bool {
        if case .research(let r) = self { return r.needsBranchSelection && !r.branchChoices.isEmpty }
        return false
    }
    /// Hito de Orion o tecnología obtenida sin investigar (GameStore+Hallazgos.swift): se ve completa, sin mirar las opciones.
    var isMilestone: Bool {
        switch self {
        case .gnn(let g): return g.milestone == true
        case .research(let r): return r.obtained == true
        default: return false
        }
    }
}

extension GameStore {
    // MARK: Presentación

    func eventStyle(_ item: PostTurnItem) -> EventStyle {
        if item.id == openedByHand {
            switch item { case .battle, .leader: return .panel; default: return .full }
        }
        guard let kind = item.eventKind, !item.isResearchChoice, !item.isMilestone else { return .full }
        let style = MooPrefs.event(kind)
        return style == .notice ? .panel : style
    }

    /// La pantalla de adelante tapa la barra superior.
    var frontCoversTopBar: Bool {
        guard let front = postTurnQueue.first else { return false }
        switch front {
        case .battle, .council: return fullScreenItem == front.id
        case .gnn, .aiDiplomacy: return eventStyle(front) == .full
        case .assault: return true
        case .research, .leader, .retreat, .discovery, .victoryThreat: return false
        }
    }

    /// La pantalla de adelante es una ventana sobre el mapa: la barra superior queda atenuada y sin responder.
    var frontIsPanel: Bool {
        guard let front = postTurnQueue.first, !frontCoversTopBar else { return false }
        if case .research = front { return eventStyle(front) == .panel }
        return true
    }

    func frontChanged() { frontShownAt = ProcessInfo.processInfo.systemUptime }
    /// Los primeros 0,4 s de una pantalla no aceptan respuesta: un clic o una tecla del turno no la contesta por accidente.
    var frontAcceptsInput: Bool { ProcessInfo.processInfo.systemUptime - frontShownAt > 0.4 }

    // MARK: Cola

    func openByHand(_ item: PostTurnItem) {
        turnNotices.removeAll { $0.id == item.id }
        postTurnQueue.removeAll { $0.id == item.id }
        openedByHand = item.id
        postTurnQueue.insert(item, at: 0)
    }

    /// Pantallas del turno, en su orden: la declaración de guerra va antes que las batallas que explica.
    func queueTurnEvents(_ res: EndTurnResult) {
        let diplomacy = res.aiDiplomacy ?? []
        for d in diplomacy where d.kind == "war_declaration" { enqueueEvent(.aiDiplomacy(d)) }
        receiveBattles(res.battles ?? [], turn: res.turn, replace: true)
        for d in diplomacy where d.kind != "war_declaration" { enqueueEvent(.aiDiplomacy(d)) }
        if let r = res.retreat { enqueueEvent(.retreat(r)) }
        if let c = res.council { enqueueEvent(.council(c)) }
        queueTurnNews(gnn: res.gnn, research: res.researchCompleted, leaders: res.leaderPopups)
    }

    /// Audiencias antaranas que dejó una orden del jugador: destruir la flota que atacaba o la batalla de Antares.
    func showAntaranAudiences() async {
        let session = sessionGeneration
        guard let list: [AiDiplomacyDto] = try? await client.call("antaran_audiences"), session == sessionGeneration, !list.isEmpty else { return }
        for d in list { enqueueEvent(.aiDiplomacy(d)) }
        await refreshGalaxy()   // el aviso de cómo terminó el ataque
    }

    func queueTurnNews(gnn: GnnBroadcastDto?, research: MpResearchCompletedDto?, leaders: [LeaderPopupDto]?) {
        queueVictoryThreats()   // Screens/VictoryThreat.swift
        openNewAlerts()   // GameStore+Avisos.swift
        if let gnn { for part in gnnParts(gnn) { enqueueEvent(.gnn(part)) } }
        if let research { enqueueEvent(.research(research)) }
        for l in leaders ?? [] { enqueueEvent(.leader(l)) }
    }

    /// Abre la pantalla o deja su fila en la franja. Las batallas y la investigación ya tienen fila propia (GameStore+Avisos.swift).
    func enqueueEvent(_ item: PostTurnItem) {
        let notice = item.eventKind.map { MooPrefs.event($0) == .notice } ?? false
        let opens: Bool
        switch item {
        case .battle(let b):
            // MOO_BATTLE_ALL=1 (solo pruebas): abre todas las batallas visibles
            opens = ProcessInfo.processInfo.environment["MOO_BATTLE_ALL"] == "1"
                || (b.playerInvolved && !notice)
        case .research: opens = !notice || item.isResearchChoice
        case .leader: opens = !notice && !postponedLeaders.contains(item.id)
        case .gnn, .aiDiplomacy: opens = !notice
        case .council, .retreat, .assault, .discovery, .victoryThreat: opens = true
        }
        if opens { enqueuePostTurn(item); return }
        guard let row = turnNotice(item), !turnNotices.contains(where: { $0.id == row.id }) else { return }
        turnNotices.append(row)
    }

    func postponeLeader(_ popup: LeaderPopupDto) {
        let item = PostTurnItem.leader(popup)
        postponedLeaders.insert(item.id)
        if let row = turnNotice(item) { turnNotices.append(row) }
    }

    private func turnNotice(_ item: PostTurnItem) -> TurnNotice? {
        let open: @MainActor (GameStore) -> Void = { $0.openByHand(item) }
        switch item {
        case .gnn(let g):
            guard g.isOnlyRankings else {
                guard let story = g.news.first(where: { $0.category != "ranking" }) else { return nil }
                return TurnNotice(id: item.id, text: story.headline, sub: "GNN", open: open)
            }
            return TurnNotice(id: item.id, text: "New galactic rankings", sub: "GNN", open: open)
        case .leader(let p):
            return TurnNotice(id: item.id, text: p.leader.name, isName: true, value: p.kind == "level" ? "can improve a skill" : "offers to join",
                              valueColor: Moo.warning, open: open)
        case .aiDiplomacy:
            return TurnNotice(id: item.id, text: "Message from the Antarans", value: "listen", valueColor: Moo.accent, open: open)
        default: return nil
        }
    }

    /// Las noticias y los rankings de una emisión van separados cuando sus opciones difieren.
    private func gnnParts(_ g: GnnBroadcastDto) -> [GnnBroadcastDto] {
        guard !g.isOnlyRankings, let rankings = g.rankings, MooPrefs.event(.gnnStories) != MooPrefs.event(.gnnRankings) else { return [g] }
        func part(_ news: [GnnNewsItemDto], _ r: GnnRankingsDto?) -> GnnBroadcastDto {
            GnnBroadcastDto(turn: g.turn, year: g.year, news: news, rankings: r, tickerJokes: g.tickerJokes)
        }
        return [part(g.news.filter { $0.category != "ranking" }, nil), part(g.news.filter { $0.category == "ranking" }, rankings)]
    }
}
