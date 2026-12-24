import SwiftUI

// MARK: - Franja de novedades: datos (GameSession.Novedades.cs), filas y a dónde lleva cada una

/// Destino de un aviso. `kind` = clase del juego sin «Notification»; `actions` = las de NotificationScripted.
struct NoticeTargetDto: Codable {
    let kind: String
    let removeOnClick: Bool
    let colonyId: Int?
    let planetId: Int?
    let starId: Int?
    let fleetId: Int?
    let selectFleetId: Int?
    let spyId: Int?
    let civName: String?
    let civColorHex: String?
    let subject: String?
    let actions: [String]?
}

struct NewsDto: Codable {
    let threats: [ThreatDto]
    let finished: [ColonyChangeDto]
    let grew: [ColonyChangeDto]
    let idleColonies: [Int]
    /// Rivales cerca de ganar (Screens/VictoryThreat.swift).
    var victory: [VictoryThreatDto]? = nil
    /// Pantallas que esperan en discoveries_pending (GameStore+Hallazgos.swift).
    var discoveries: Int? = nil
    /// Sonidos de los avisos del turno, de mayor a menor prioridad (AudioManager.snapshotChanged).
    var sounds: [String]? = nil
}

/// level 1: en un sistema con colonia propia; 2: en viaje a uno; 3: a una línea de distancia.
struct ThreatDto: Codable {
    let level: Int
    let civId: Int
    let civName: String
    let colorHex: String
    let starId: Int
    let starName: String
    let turns: Int
    let ships: Int
    let fleetIds: [Int]
    /// Colonia a la que va un ataque antarano.
    let colony: String?
}

struct ColonyChangeDto: Codable {
    let colonyId: Int
    let planetId: Int
    let starId: Int
    let name: String
    let detail: String
}

enum NewsSection: String { case alerts, news, fleets, colonies }

enum NewsDismiss { case notice(NotificationDto), battle(BattleNotice) }

struct NewsRow: Identifiable {
    let id: String
    let text: String
    /// Nombre propio: en mayúsculas con la letra de los títulos.
    var isName = false
    var swatch: String? = nil
    var sub: String? = nil
    /// Segunda línea, debajo del texto.
    var detail: String? = nil
    var value = ""
    var valueColor = Moo.textSoft
    var starId: Int? = nil
    /// Clave con que el jugador puede ocultar las filas de este tipo (nil = no se oculta).
    var hideKey: String? = nil
    /// Lo que quita «Dismiss» (clic derecho): solo esta fila, sin abrirla.
    var dismiss: NewsDismiss? = nil
    var children: [NewsRow] = []
    /// Última fila de una lista desplegada con más de 8 («All 23 in Empire»).
    var all: (label: String, open: @MainActor () -> Void)? = nil
    var action: @MainActor () -> Void = {}
}

/// Lo que la franja recuerda: sección abierta (entre sesiones), filas ya vistas del turno y tipos ocultos por partida.
@MainActor final class NewsState: ObservableObject {
    static let shared = NewsState()
    /// MOO_NEWS=<sección> la abre en las capturas.
    @Published var open: NewsSection? = NewsSection(rawValue: ProcessInfo.processInfo.environment["MOO_NEWS"] ?? UserDefaults.standard.string(forKey: "MooNewsOpen") ?? "alerts") {
        didSet { UserDefaults.standard.set((beforeAlerts ?? open)?.rawValue ?? "", forKey: "MooNewsOpen"); if let open { last = open } }
    }
    private var last = NewsSection.news
    /// Alertas del turno anterior, para saber cuáles son nuevas.
    var knownAlerts: Set<String> = []
    /// Lo que estaba abierto cuando las alertas se abrieron solas: vuelve al turno siguiente.
    private var beforeAlerts: NewsSection??

    func openForNewAlert() {
        guard open != .alerts else { return }
        beforeAlerts = .some(open)
        open = .alerts
    }
    @Published var expanded: Set<String> = []
    @Published private(set) var seen: Set<String> = []
    /// Estrella que se marca en el mapa mientras el mouse está sobre su fila.
    @Published var ringStarId: Int?
    /// Avisos de victoria rival cerrados este turno.
    @Published var closedVictory: Set<String> = []
    /// Alto de la ventana abierta, para que las tarjetas del mapa no queden debajo.
    var popupHeight: CGFloat = 0
    /// Alertas ya recorridas con la tecla N en este turno.
    var visitedAlerts: Set<String> = []
    /// Flotas ociosas ya mostradas por NEXT TURN en este turno.
    @Published var visitedFleets: Set<Int> = []
    @Published private var hidden: [String: [String: String]] = [:]
    private let hiddenURL: URL

    private init() {
        hiddenURL = ProcessInfo.processInfo.environment["MOO_MUTED_NOTIFS_FILE"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Hatysa/muted_notifications.json")
        if let data = try? Data(contentsOf: hiddenURL) { hidden = (try? JSONDecoder().decode([String: [String: String]].self, from: data)) ?? [:] }
    }

    func toggle(_ section: NewsSection? = nil, available: [NewsSection]) {
        beforeAlerts = nil   // desde aquí manda lo que eligió el jugador
        if let section { open = open == section ? nil : section; return }
        if let o = open, available.contains(o) { open = nil } else { open = available.contains(last) ? last : available.first }
    }

    func newTurn() {
        if let before = beforeAlerts, open == .alerts { open = before }
        beforeAlerts = nil
        expanded = []; seen = []; visitedAlerts = []; visitedFleets = []; closedVictory = []; ringStarId = nil
    }
    func markSeen(_ id: String) { seen.insert(id); ringStarId = nil }

    func isHidden(_ key: String?, game: String) -> Bool { key.map { hidden[game]?[$0] != nil } ?? false }
    func hiddenCount(game: String) -> Int { hidden[game]?.count ?? 0 }
    func hide(_ key: String, label: String, game: String) { hidden[game, default: [:]][key] = label; save() }
    func showAll(game: String) { hidden[game] = nil; save() }
    private func save() {
        try? FileManager.default.createDirectory(at: hiddenURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(hidden).write(to: hiddenURL, options: .atomic)
    }
}

extension GameStore {
    // MARK: Filas

    func newsRows(_ section: NewsSection) -> [NewsRow] {
        guard let snap = snapshot else { return [] }
        let rows: [NewsRow]
        switch section {
        case .alerts: rows = alertRows(snap)
        case .news: rows = reportRows(snap)
        case .fleets: rows = idleFleetRows(snap)
        case .colonies: rows = idleColonyRows(snap)
        }
        return rows.filter { !NewsState.shared.isHidden($0.hideKey, game: snap.gameId) }
    }

    /// Una clave por alerta que no cambia de un turno a otro. Lo urgente lleva también la clave de lo que no lo es: calmarse no es una alerta nueva.
    /// Lo que ronda cerca de la frontera no cuenta: casi siempre hay algo.
    func alertKeys(_ snap: GalaxySnapshot) -> Set<String> {
        let state = NewsState.shared
        var keys = Set((snap.news?.victory ?? []).filter { $0.urgent || !state.isHidden($0.hideKey, game: snap.gameId) }.flatMap { $0.urgent ? ["\($0.hideKey):false", "\($0.hideKey):true"] : ["\($0.hideKey):false"] })
        for t in snap.news?.threats ?? [] where t.level < 3 { keys.insert("threat:\(t.starId):\(t.civId)") }
        for c in (snap.map?.planets ?? []).compactMap(\.colony) where c.isOwn {
            if c.icons.contains("assets/icons/revolt.png") { keys.insert("revolt:\(c.colonyId)") }
            if c.blockaded { keys.insert("blockade:\(c.colonyId)") }
        }
        return keys
    }

    /// Fin de turno: una alerta que no estaba abre la lista; las que siguen de antes, no.
    func openNewAlerts() {
        guard let snap = snapshot else { return }
        if snap.news?.victory?.contains(where: { $0.isNew && !NewsState.shared.isHidden($0.hideKey, game: snap.gameId) }) == true
            || !alertKeys(snap).isSubset(of: NewsState.shared.knownAlerts) { NewsState.shared.openForNewAlert() }
    }

    private func alertRows(_ snap: GalaxySnapshot) -> [NewsRow] {
        let threats = snap.news?.threats ?? []
        func row(_ t: ThreatDto) -> NewsRow {
            let ships = Moo.plural(t.ships, "ship")
            let value = t.level == 1 ? "\(ships) in orbit" : t.level == 2 ? "\(ships), \(Moo.plural(t.turns, "turn")) away" : ships
            return NewsRow(id: "threat:\(t.level):\(t.starId):\(t.civId):\(t.turns)", text: t.colony ?? t.starName, isName: true, swatch: t.colorHex, sub: t.civName,
                           value: value, valueColor: t.level < 3 ? Moo.danger : Moo.textSoft, starId: t.starId) { self.showThreat(t) }
        }
        var rows = (snap.news?.victory ?? []).map { v in
            NewsRow(id: "victory:\(v.id)", text: v.name, isName: true, swatch: v.colorHex, detail: v.victoryName, value: v.value, valueColor: v.urgent ? Moo.danger : Moo.warning,
                    starId: v.starId, hideKey: v.urgent ? nil : v.hideKey) { self.openByHand(.victoryThreat(v)) }
        }
        rows += threats.filter { $0.level < 3 }.map(row)
        for c in (snap.map?.planets ?? []).compactMap(\.colony) where c.isOwn {
            let revolt = c.icons.contains("assets/icons/revolt.png")
            guard revolt || c.blockaded else { continue }
            rows.append(NewsRow(id: "colony:\(c.colonyId)", text: c.name, isName: true, value: revolt ? "in revolt" : "blockaded",
                                valueColor: revolt ? Moo.danger : Moo.warning,
                                starId: snap.map?.planets.first { $0.colony?.colonyId == c.colonyId }?.starId) {
                self.dismissNotices { $0.colonyId == c.colonyId && ["ColonyRevolt", "ColonyBlockaded"].contains($0.kind) }
                self.open(.colony(c.colonyId))
            })
        }
        let near = threats.filter { $0.level == 3 }
        if !near.isEmpty {
            let fleets = near.reduce(0) { $0 + $1.fleetIds.count }, ships = near.reduce(0) { $0 + $1.ships }
            rows.append(NewsRow(id: "border", text: "Near your border", value: "\(Moo.plural(fleets, "fleet")), \(Moo.plural(ships, "ship"))",
                                hideKey: "fleet_detected", children: near.map(row)))
        }
        return rows
    }

    private func reportRows(_ snap: GalaxySnapshot) -> [NewsRow] {
        let state = NewsState.shared
        let toEmpire: (Int) -> (String, @MainActor () -> Void) = { n in ("All \(Moo.num(n)) in Empire", { self.open(.empire) }) }
        /// Tres o más iguales son una fila con su cuenta; una o dos van con su nombre.
        func grouped(_ id: String, _ title: String, key: String, _ list: [NewsRow], all: ((Int) -> (String, @MainActor () -> Void))? = nil) -> [NewsRow] {
            let left = list.filter { !state.seen.contains($0.id) }
            guard left.count >= 3 else { return left }
            return [NewsRow(id: id, text: title, value: Moo.num(left.count), hideKey: key, children: left, all: all.map { $0(left.count) })]
        }

        // Lo que cubren las alertas, las colonias y las decisiones de NEXT TURN no se repite aquí
        let covered: Set = ["ThreateningFleetDetected", "ColonyRevolt", "ColonyBlockaded", "ProductionFinished", "ColonyGrowth", "ColonyMaxed", "ColonyIsIdle"]
        let pendingIds = Set(pendingDecisions.map(\.id))
        // Un rival cerca de ganar ya está en las alertas, con más detalle que los avisos del motor
        let rivals = (snap.news?.victory ?? []).filter { $0.urgent || !state.isHidden($0.hideKey, game: snap.gameId) }
        func threatCovers(_ n: NotificationDto) -> Bool {
            let covers: (VictoryThreatDto) -> Bool
            switch n.target?.kind {
            case "HeavyInvestmentDone": covers = { $0.kind == "economic" }
            case "ExcellenceVictorySoon": covers = { $0.kind == "excellence" }
            // Los del motor sobre la cuenta regresiva; el que dice que se cortó queda, porque ya no hay nada urgente
            default:
                guard n.target?.actions?.contains("PATH_TO_VICTORY_VIEW") == true else { return false }
                covers = { $0.urgent }
            }
            return rivals.contains { covers($0) && (n.description.contains($0.name) || n.title.contains($0.name)) }
        }
        let notices = snap.notifications.filter { !covered.contains($0.target?.kind ?? "") && !pendingIds.contains($0.id) && !threatCovers($0) }
        var order: [String] = [], byKind: [String: [NotificationDto]] = [:]
        for n in notices.sorted(by: { ($0.rank, $1.id) > ($1.rank, $0.id) }) {
            let k = n.iconKey + "|" + (n.target?.kind ?? n.topic)
            if byKind[k] == nil { order.append(k) }
            byKind[k, default: []].append(n)
        }
        // Las batallas propias van primero
        var rows = battleNotices.filter { $0.battle.playerInvolved }.map(battleRow)
        rows += order.flatMap { k -> [NewsRow] in
            let list = byKind[k]!
            return grouped("kind:" + k, groupTitle(list), key: list[0].iconKey, list.map(noticeRow))
        }

        func changes(_ prefix: String, _ list: [ColonyChangeDto], key: String, value: (ColonyChangeDto) -> String, kinds: [String]) -> [NewsRow] {
            list.map { c in
                let id = "\(prefix):\(c.colonyId)"
                return NewsRow(id: id, text: c.name, isName: true, value: value(c), starId: c.starId, hideKey: key) {
                    state.markSeen(id)
                    self.dismissNotices { $0.colonyId == c.colonyId && kinds.contains($0.kind) }
                    self.open(.colony(c.colonyId))
                }
            }
        }
        /// Recién cargada la partida no hay comparación del turno: valen los avisos guardados.
        func fromNotices(_ kind: String) -> [ColonyChangeDto] {
            snap.notifications.compactMap { n in
                guard let t = n.target, t.kind == kind, let c = t.colonyId, let p = t.planetId, let s = t.starId else { return nil }
                return ColonyChangeDto(colonyId: c, planetId: p, starId: s, name: mapPlanet(p)?.name ?? n.title, detail: "")
            }
        }
        let news = snap.news
        let full = fromNotices("ColonyMaxed")
        let finished = (news?.finished).flatMap { $0.isEmpty ? nil : $0 } ?? fromNotices("ProductionFinished")
        let grew = ((news?.grew).flatMap { $0.isEmpty ? nil : $0 } ?? fromNotices("ColonyGrowth")).filter { g in !full.contains { $0.colonyId == g.colonyId } }
        rows += grouped("finished", "Colonies finished an item", key: "production_complete",
                        changes("finished", finished, key: "production_complete", value: { $0.detail.isEmpty ? "finished an item" : $0.detail }, kinds: ["ProductionFinished"]), all: toEmpire)
        rows += grouped("grew", "Colonies grew", key: "population_grow",
                        changes("grew", grew, key: "population_grow", value: { $0.detail.isEmpty ? "grew" : $0.detail }, kinds: ["ColonyGrowth"]), all: toEmpire)
        rows += grouped("full", "Colonies at max population", key: "population_full",
                        changes("full", full, key: "population_full", value: { _ in "max population" }, kinds: ["ColonyMaxed"]), all: toEmpire)

        rows += turnNotices.map { t in
            NewsRow(id: t.id, text: t.text, isName: t.isName, sub: t.sub, value: t.value, valueColor: t.valueColor, starId: t.starId) { t.open(self) }
        }
        rows += grouped("battles", "Foreign battles", key: "battles", battleNotices.filter { !$0.battle.playerInvolved }.map(battleRow))
        return rows
    }

    /// El título del aviso sirve para el grupo solo si es el mismo en todos y no trae un nombre por completar («Leader {0}…»).
    private func groupTitle(_ list: [NotificationDto]) -> String {
        let title = list[0].title
        if title.hasPrefix("Leader {") { return "Leaders about to leave" }
        if !title.contains("{"), list.allSatisfy({ $0.title == title }) { return title }
        switch list[0].iconKey {
        case "star_discovered": return "Anomalies explored"
        case "pirates_found": return "Pirate bases destroyed"
        case "research_completed": return "Technologies gained"
        case "sabotaje_report": return "Enemy spies"
        case "audience_decline": return list.allSatisfy { $0.title.hasPrefix("You are now at war") } ? "New wars" : "Notices"
        default: return "Notices"
        }
    }

    private func noticeRow(_ n: NotificationDto) -> NewsRow {
        let t = n.target
        let research = t?.kind == "ResearchCompleted" ? t?.subject : nil
        // Terminada, pero con una rama por elegir
        let waiting = research != nil && research == snapshot?.player.currentResearchName && pendingDecisions.contains { $0.techKey != nil }
        // Qué fue del agente de una misión fallida
        let fate = t?.kind == "MissionFoiled" ? t?.subject.map { " " + $0 } ?? "" : ""
        // Diseños que una tecnología permite mejorar (GameSession.Novedades.cs): van abajo, en su propia línea
        if n.iconKey == "ship_upgraded", !n.description.isEmpty {
            return NewsRow(id: "notice:\(n.id)", text: n.title, detail: n.description, hideKey: n.iconKey,
                           dismiss: .notice(n)) { self.openNotice(n) }
        }
        // «Space Factory X finished…» no dice cuál: va su sistema
        let place = t?.kind == "DevelopmentProductionFinished" ? t?.starId.flatMap { id in snapshot?.stars.first { $0.id == id }?.name } : nil
        return NewsRow(id: "notice:\(n.id)", text: research ?? (n.description.isEmpty ? n.title : n.description) + fate, isName: research != nil,
                       swatch: t?.civColorHex, value: research == nil ? place ?? "" : waiting ? "choose" : "known", valueColor: research == nil ? Moo.textSoft : Moo.research, starId: t?.starId,
                       hideKey: n.priority == "MustResolve" ? nil : n.iconKey,
                       dismiss: n.priority == "MustResolve" ? nil : .notice(n)) { self.openNotice(n) }
    }

    private func battleRow(_ b: BattleNotice) -> NewsRow {
        let x = b.battle
        let value: String, color: Color
        if x.isRaidOnPlayer && !x.colonyLost { (value, color) = ("attacked", Moo.warning) }
        else if x.retreated == true { (value, color) = ("retreated", Moo.warning) }
        else if x.bombed { (value, color) = ("bombarded", Moo.positive) }
        else if x.playerInvolved { (value, color) = x.playerWon ? ("won", Moo.positive) : ("lost", Moo.danger) }
        else if let c = x.colony { (value, color) = (c.planetDestroyed || c.colonyDestroyed ? "destroyed" : c.colonyInvaded ? "captured" : "bombarded", Moo.textSoft) }
        else { (value, color) = (x.attackerWon ? "attacker won" : "defender won", Moo.textSoft) }
        // La propia queda todo el turno aunque se abra su informe: es el resumen de lo que pasó
        if x.playerInvolved {
            return NewsRow(id: "battle:\(b.id)", text: x.locationName, isName: true, detail: x.summary, value: value, valueColor: color, starId: x.starId,
                           dismiss: .battle(b)) { self.openBattle(x) }
        }
        return NewsRow(id: "battle:\(b.id)", text: x.locationName, isName: true, swatch: x.attacker.colorHex, sub: "\(x.attacker.name) against \(x.defender.name)",
                       value: value, valueColor: color, starId: x.starId, hideKey: "battles", dismiss: .battle(b)) {
            self.dismissRow(.battle(b))
            if let s = x.starId { self.centerOnStar(s) }
        }
    }

    private func idleFleetRows(_ snap: GalaxySnapshot) -> [NewsRow] {
        snap.fleets.filter { $0.isIdle }.map { f in   // en el orden en que las recorre Return
            let star = f.orbitingStarId.flatMap { id in snap.stars.first { $0.id == id } }
            return NewsRow(id: "fleet:\(f.id)", text: star?.name ?? "Between systems", isName: star != nil,
                           value: f.ships.count == 1 ? f.ships[0].name : Moo.plural(f.shipCount, "ship"), starId: f.orbitingStarId) { self.focusFleet(f) }
        }
    }

    private func idleColonyRows(_ snap: GalaxySnapshot) -> [NewsRow] {
        let idle = Set(snap.news?.idleColonies ?? [])
        return (snap.map?.planets ?? []).filter { $0.colony.map { idle.contains($0.colonyId) } ?? false }.map { p in
            NewsRow(id: "idle:\(p.id)", text: p.name, isName: true, value: "no project", valueColor: Moo.warning, starId: p.starId) {
                self.openColonyBuild(p.colony!.colonyId)
            }
        }
    }

    // MARK: Clics

    /// Lleva a donde el aviso apunta y lo borra como el juego (removeOnClick). Los que no tienen destino solo se borran.
    func openNotice(_ n: NotificationDto) {
        let t = n.target
        NewsState.shared.ringStarId = nil
        if let d = pendingDecisions.first(where: { $0.id == n.id }) { Task { await resolvePending(d) }; return }
        // Su pantalla borra el aviso al cerrarse (dismissPostTurn)
        if t?.kind == "ResearchCompleted" { Task { await openResearchCompleted(notificationId: n.id); if postTurnQueue.isEmpty { await clearNotice(n) } }; return }
        let actions = t?.actions ?? []
        switch t?.kind ?? "" {
        case "ResearchAgreement", "ResearchRequired": open(.research)
        case "NewShipsAvailable", "ShipsUpgraded": open(.shipDesign)
        case "ISEOpen", "ExcellenceVictorySoon", "InvestmentMilestoneAchieved": open(.pathToVictory)
        case "HeavyInvestmentDone", "EmpireDeficit": open(.empire)
        case "EspionageReport", "EnemyAgentCaptive", "SpyLost": openEspionage()
        case "DealExpired", "DiplomacyChanged", "ResourceShareExpired", "PlayerDeal", "CivilizationDefeated": open(.diplomacy)
        case "IndependentPlanetBlocked", "IndependentStatusChange", "IndependentAllyChanged", "IndependentPlanetDiscovered":
            if let s = t?.starId { centerOnStar(s) }
            if let p = t?.planetId, t?.kind != "IndependentPlanetDiscovered" { Task { await openPlanetInfo(p) } }
        default:
            if actions.contains("RESEARCH_VIEW") || actions.contains("SHOW_TECH_UNLOCKED") { open(.research) }
            else if actions.contains("PATH_TO_VICTORY_VIEW") { open(.pathToVictory) }
            else if actions.contains("AUDIENCE_VIEW") { open(.diplomacy) }
            else if let s = t?.spyId { openEspionage(focusSpyId: s) }
            else if let c = t?.colonyId { open(.colony(c)) }
            else if let id = t?.fleetId, let f = snapshot?.fleets.first(where: { $0.id == id }) { focusFleet(f, select: t?.selectFleetId) }
            else if let s = t?.starId { centerOnStar(s) }
            // Los que agrega el servidor (NovSuceso) no tienen clase propia: su destino sale del ícono
            else if n.iconKey == "research_completed" { open(.research) }
            else if n.iconKey == "audience_decline" { open(.diplomacy) }
            else if n.iconKey == "sabotaje_report" { openEspionage() }
        }
        if t?.removeOnClick ?? true { Task { await clearNotice(n) } }
    }

    private func clearNotice(_ n: NotificationDto) async { await dismissNotification(n.id) }

    func dismissRow(_ d: NewsDismiss) {
        switch d {
        case .notice(let n): Task { await clearNotice(n) }
        case .battle(let b): battleNotices.removeAll { $0.id == b.id }
        }
    }

    /// Borra los avisos del juego que una fila de la franja ya resumía.
    private func dismissNotices(where match: (NoticeTargetDto) -> Bool) {
        let ids = (snapshot?.notifications ?? []).filter { $0.priority != "MustResolve" && ($0.target.map(match) ?? false) }.map(\.id)
        Task { for id in ids { await dismissNotification(id) } }
    }

    private func showThreat(_ t: ThreatDto) {
        dismissNotices { $0.kind == "ThreateningFleetDetected" && t.fleetIds.contains($0.fleetId ?? -1) }
        // En viaje: la flota misma; en órbita: su sistema
        if t.level == 2, let f = snapshot?.fleets.first(where: { $0.id == t.fleetIds.first }) { focusFleet(f, select: nil) } else { centerOnStar(t.starId) }
    }

    func centerOnStar(_ id: Int) {
        centerTargetStarId = id
        Task { await selectStar(id) }
    }

    /// Centra la cámara en una flota y la deja elegida (StageGalaxyView.FocusCameraOnFleetAndSelect).
    func focusFleet(_ f: FleetSummary) { focusFleet(f, select: f.id) }

    private func focusFleet(_ f: FleetSummary, select: Int?) {
        if let s = f.orbitingStarId, !f.inTransit { centerTargetFleetId = f.id; Task { await selectStar(s); await selectFleet(select) } }
        else { centerTargetPoint = SIMD2<Float>(f.x, f.y); Task { await selectFleet(select) } }
    }

    /// Tecla N: la alerta siguiente, de la más grave a la menos.
    func nextAlert() {
        let rows = newsRows(.alerts).flatMap { $0.children.isEmpty ? [$0] : $0.children }
        guard !rows.isEmpty else { return }
        let state = NewsState.shared
        if rows.allSatisfy({ state.visitedAlerts.contains($0.id) }) { state.visitedAlerts = [] }
        guard let next = rows.first(where: { !state.visitedAlerts.contains($0.id) }) else { return }
        state.visitedAlerts.insert(next.id)
        next.action()
    }
}

extension NotificationDto {
    /// Ícono sin el sufijo de color de algunos (`fleet_detected&14448383`).
    var iconKey: String { icon.split(separator: "&").first.map(String.init) ?? icon }
    /// Notification.Priority del motor: mayor, más urgente.
    var rank: Int { ["Low": 1, "Moderate": 2, "High": 3, "MustResolve": 4][priority] ?? 0 }
}
