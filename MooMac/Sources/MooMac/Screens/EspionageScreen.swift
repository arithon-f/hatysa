import SwiftUI

/// Espionage: agentes a la izquierda, misiones con su probabilidad real al centro, y a la derecha
/// la seguridad del imperio con su explicación, los informes y los espías capturados.
struct EspionageScreen: View {
    @ObservedObject var store: GameStore

    private enum Side { case reports, captured }
    private enum Modal {
        case leave(Leave)
        case refused(title: String, message: String)
        case dismiss(EspionageAgentDto)
        case prisoners([EspionageCapturedSpyDto], execute: Bool)
    }

    @State private var data: EspionageOverviewDto?
    @State private var agentId: Int?
    @State private var empireId: Int?
    @State private var planetId: Int?
    @State private var missionKey: String?
    @State private var onColony = false
    @State private var side = Side.reports
    @State private var modal: Modal?
    @State private var negotiating: (civId: Int, give: Bool, agentId: Int)?
    @State private var busy = false
    // Número de la última consulta (agente+imperio+planeta) pedida: solo se aplica la respuesta vigente
    @State private var loadSeq = 0
    @State private var loading = false

    private var agent: EspionageAgentDto? { data?.agents.first { $0.id == agentId } ?? data?.agents.first }
    private var empire: EspionageTargetEmpireDto? { data?.eligibleEmpires.first { $0.civId == empireId } ?? data?.eligibleEmpires.first }
    private var colony: EspionageTargetColonyDto? { empire?.colonies.first { $0.planetId == planetId } ?? empire?.colonies.first }
    private var missions: [EspionageMissionDto] { (onColony ? data?.colonyMissions : data?.empireMissions) ?? [] }
    private var mission: EspionageMissionDto? {
        missions.first { $0.key == missionKey } ?? missions.first(where: \.isCurrentMission) ?? missions.first(where: \.canStartNow) ?? missions.first
    }

    /// El riesgo y `canStartNow` corresponden a lo elegido en pantalla: no hay consulta pendiente.
    private var isCurrent: Bool {
        guard let d = data, !loading else { return false }
        return d.selectedAgentId == agentId && d.selectedEmpireId == empireId && d.selectedPlanetId == planetId
    }

    var body: some View {
        if let n = negotiating {
            // La audiencia se abre aquí mismo y al cerrarla se vuelve a Espionage
            // Al volver, `screen` reaparece y vuelve a consultar
            DiplomacyAudienceView(store: store, targetCivId: n.civId, onClose: { negotiating = nil },
                                  startTrading: true, startPrisoner: (n.give, n.agentId))
        } else {
            screen
        }
    }

    private var screen: some View {
        ZStack(alignment: .topLeading) {
            MooScreenBackdrop()
            if let bg = AssetCatalog.shared.swf("Espionage", 548) {
                Image(nsImage: bg).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).clipped().opacity(0.35).mooStageFill()
            }
            if let d = data { content(d) }
            if let modal { popup(modal) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { await load(agent: store.consumeEspionageFocusSpyId() ?? agentId, empire: empireId, planet: planetId, first: data == nil) }
        .onChange(of: store.snapshot?.turn) { _, _ in Task { await load(agent: agentId, empire: empireId, planet: planetId) } }
        .mooWhileShown(modal != nil) { store.modalPopupOpen = $0 }
        // Un clic en la barra superior atenuada pide cerrar el popup
        .onChange(of: store.modalPopupOpen) { _, open in if !open { modal = nil } }
        .mooOnLeave { store.modalPopupOpen = false }
    }

    private func content(_ d: EspionageOverviewDto) -> some View {
        ZStack(alignment: .topLeading) {
            MooHeader(text: "Espionage").offset(x: 24, y: 58)
            HStack(spacing: 24) {
                if let hq = d.spyCenterColonyName {
                    HStack(spacing: 6) { Text("Spy Center in"); Text(hq).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(Moo.text) }
                }
                Text("\(d.agentCount) of \(d.maxAgentCount) agents")
            }
            .font(Moo.body(13)).foregroundStyle(Moo.textSoft)
            .frame(width: 1392, height: 32, alignment: .trailing).offset(x: 24, y: 58)
            if let msg = d.unavailableMessage, d.agents.isEmpty, !d.training.isTraining {
                MooEmptyState(title: "No Spy Center yet", text: d.hasSpyCenter ? msg : "Build a Spy Center in any colony to train agents.")
                    .frame(width: 928, height: 712).mooPanel().offset(x: 24, y: 104)
            } else {
                agents(d).frame(width: 372, height: 712, alignment: .top).mooPanel().mooEnter(0).offset(x: 24, y: 104)
                missionsPanel(d).mooSwap(on: agent?.id).frame(width: 540, height: 712, alignment: .top).mooPanel().mooEnter(1).offset(x: 412, y: 104)
            }
            VStack(spacing: 0) {
                security(d)
                Rectangle().fill(Moo.line).frame(height: 1)
                results(d)
            }
            .frame(width: 448, height: 712, alignment: .top).mooPanel().mooEnter(2).offset(x: 968, y: 104)
            MooDoneButton(escape: modal == nil && store.postTurnQueue.isEmpty) { store.closeScreen() }
                .frame(width: 1392, height: 40, alignment: .trailing).offset(x: 24, y: 832)
        }
        .frame(width: Moo.design.width, height: Moo.design.height, alignment: .topLeading)
    }

    // MARK: - Agentes

    private func agents(_ d: EspionageOverviewDto) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            training(d.training, first: d.agents.isEmpty).padding(16)
            HStack {
                MooCaps("Agents")
                Spacer(minLength: 0)
                Text("\(d.agentCount) of \(d.maxAgentCount)").font(Moo.body(11)).foregroundStyle(Moo.textDim)
            }
            .padding(.horizontal, 16).frame(height: 28).background(Moo.raised)
            if d.agents.isEmpty {
                MooEmptyState(title: "No agents yet", text: d.training.isTraining ? "Your first agent will be ready on turn \(d.turn + d.training.eta)." : nil)
            } else {
                ScrollView { LazyVStack(spacing: 0) { ForEach(d.agents) { row($0) } } }
                if let a = agent { orders(a) }
            }
        }
    }

    private func training(_ t: EspionageTrainingDto, first: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            MooLabel(t.isTraining ? "Training an agent" : "Train an agent")
            HStack(spacing: 12) {
                portrait(t.traineePortraitPath, 46, ring: t.isTraining ? Moo.accent : Moo.lineControl)
                VStack(alignment: .leading, spacing: 4) {
                    Text(t.traineeName).font(Moo.title(14)).textCase(.uppercase).foregroundStyle(Moo.text)
                    if t.isTraining {
                        Text("Ready in \(Moo.plural(t.eta, "turn")) at level \(t.startingLevel)").foregroundStyle(Moo.textSoft)
                        MooProgressBar(value: t.progress, color: Moo.accent)
                    } else {
                        HStack(spacing: 10) {
                            Text("\(Moo.num(t.cost)) BC").fontWeight(.bold).foregroundStyle(t.canAfford ? Moo.credits : Moo.danger)
                            if t.eta > 0 { Text(Moo.plural(t.eta, "turn")) }
                            Text("Starts at level \(t.startingLevel)")
                        }
                    }
                }
                .font(Moo.body(13)).foregroundStyle(Moo.textSoft).lineLimit(1)
            }
            if t.isTraining {
                MooButton("Cancel training", expand: true) { run("NOTIFICATION_SPY_NEGATIVE") { try await store.espionageCancelTrain() } }.disabled(busy)
            } else {
                MooButton(t.canTrain ? "Train agent" : t.buttonText, .primary, key: first && modal == nil && t.canTrain ? .return : nil, expand: true) {
                    run { try await store.espionageTrain() }
                }
                .disabled(!t.canTrain || busy)
                .help("An agent costs \(Moo.num(t.maintenanceCost)) BC per turn once trained")
            }
        }
    }

    private func row(_ a: EspionageAgentDto) -> some View {
        Button { AudioManager.shared.play("SPY_ACTION"); select(a) } label: {
            HStack(spacing: 12) {
                portrait(a.portraitPath, 44, ring: Color(hex: a.localAuthorityColorHex), captive: a.isCaptive)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(a.name).font(Moo.title(14)).textCase(.uppercase).foregroundStyle(Moo.text)
                        Spacer(minLength: 4)
                        Text("Level \(a.level)").font(Moo.body(12)).foregroundStyle(Moo.textDim)
                    }
                    HStack(spacing: 5) {
                        Text(a.locationName).font(Moo.title(12)).textCase(.uppercase).raceText(Moo.race(a.localAuthorityColorHex))
                        Text(a.stateLabel).font(Moo.body(12)).foregroundStyle(a.isCaptive ? Moo.danger : needsOrders(a) ? Moo.warning : Moo.textSoft)
                        Spacer(minLength: 4)
                        if a.eta > 0, !a.isCaptive { Text(Moo.plural(a.eta, "turn")).font(Moo.body(12)).foregroundStyle(Moo.textSoft) }
                    }
                    if a.eta > 0, !a.isCaptive { MooProgressBar(value: a.progress, color: a.inTransit ? Moo.research : Moo.accent) }
                }
                .lineLimit(1)
            }
            .padding(.horizontal, 16)
            .mooRow(selected: a.id == agent?.id, height: 64)
        }
        .buttonStyle(.plain)
    }

    private func needsOrders(_ a: EspionageAgentDto) -> Bool { a.state.lowercased() == "unassigned" }

    private func orders(_ a: EspionageAgentDto) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(a.name).font(Moo.title(16)).textCase(.uppercase).foregroundStyle(Moo.text)
                Spacer(minLength: 0)
                Text("\(Moo.num(a.maintenanceCost)) BC per turn").foregroundStyle(Moo.credits)
            }
            HStack(spacing: 8) {
                Text("Level \(a.level)").foregroundStyle(Moo.textSoft)
                MooProgressBar(value: a.levelProgress, color: Moo.command)
            }
            .help("Experience for the next level")
            HStack(alignment: .top, spacing: 10) {
                GameAssetImage(AssetCatalog.shared.image(relativePath: a.stateIconPath), fallback: "eye", color: Moo.textSoft).frame(width: 28, height: 28)
                Text(Self.clean(a.stateDescription.isEmpty ? a.stateLabel : a.stateDescription)).foregroundStyle(Moo.textSoft).fixedSize(horizontal: false, vertical: true)
            }
            if a.isInfiltrated {
                Text(a.infiltratedColonyPlanetId > 0 ? "Has infiltrated this colony." : "Has infiltrated this empire.").foregroundStyle(Moo.positive)
            }
            HStack(spacing: 8) {
                if a.isCaptive, a.canNegotiate, let civ = a.locationOwnerCivId {
                    MooButton("Negotiate") { negotiate(civ, give: false, agentId: a.id) }.disabled(busy)
                        .help("Open a prisoner exchange on the Trade Table")
                } else if a.isAtHome {
                    MooButton("Counter-espionage") { run { try await store.espionageCounterEspionage(agentId: a.id) } }
                        .disabled(!a.canCounterEspionage || busy)
                        .help("Defends your empire and raises security")
                } else {
                    MooButton("Recall") { leave(a, "Recall") { try await store.espionageRecall(agentId: a.id) } }
                        .disabled(!a.canRecall || busy)
                        .help("Returns home in \(Moo.plural(a.retreatEta, "turn"))")
                    // Ocultarse en el mismo sitio conserva la infiltración
                    MooButton("Hold") { leave(a, "Hold", keepsInfiltration: true) { try await store.espionageHold(agentId: a.id) } }
                        .disabled(!a.canHold || busy)
                        .help("Waits with a lower risk of detection")
                }
                Spacer(minLength: 0)
                MooButton("Dismiss", .danger) { AudioManager.shared.play("COLONY_OPEN_BUILDING"); modal = .dismiss(a) }.disabled(!a.canDismiss || busy)
            }
        }
        .font(Moo.body(13)).lineLimit(4)
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Moo.raised)
    }

    // MARK: - Misiones

    private func missionsPanel(_ d: EspionageOverviewDto) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                MooLabel("Missions")
                if d.agents.isEmpty, !d.training.isTraining { Text("Train an agent to run missions.").font(Moo.body(13)).foregroundStyle(Moo.warning) }
            }
            if d.eligibleEmpires.isEmpty {
                MooEmptyState(title: "No empires to spy on", text: "Meet another race first.")
            } else {
                HStack(spacing: 10) {
                    MooSegments(items: [.init(id: false, label: "Empire"), .init(id: true, label: "Colony")], selection: Binding(get: { onColony }, set: { onColony = $0; missionKey = nil }))
                    if let e = empire {
                        GameAssetImage(AssetCatalog.shared.image(relativePath: e.logoPath) ?? AssetCatalog.shared.raceLogo(folder: e.raceAssetFolder), fallback: "shield", color: Moo.race(e.colorHex))
                            .frame(width: 24, height: 24)
                    }
                    MooDropdown(title: "Empire", options: d.eligibleEmpires.map { ($0.civId, $0.name.uppercased()) }, selection: Binding(get: { empire?.civId ?? 0 }, set: { id in
                        let first = d.eligibleEmpires.first { $0.civId == id }?.colonies.first?.planetId
                        Task { await load(agent: agentId, empire: id, planet: first) }
                    }))
                    .frame(width: 150)
                    if onColony, let e = empire, !e.colonies.isEmpty {
                        MooDropdown(title: "Colony", options: e.colonies.map { ($0.planetId, "\($0.name.uppercased()) (\($0.population))") }, selection: Binding(get: { colony?.planetId ?? 0 }, set: { id in
                            Task { await load(agent: agentId, empire: empireId, planet: id) }
                        }))
                    }
                    Spacer(minLength: 0)
                }
                targetLine
                LazyVGrid(columns: [GridItem(.fixed(249), spacing: 10), GridItem(.fixed(249))], alignment: .leading, spacing: 8) {
                    ForEach(missions) { card($0) }
                }
                if let m = mission { brief(m) }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
    }

    private var targetLine: some View {
        HStack(spacing: 5) {
            if onColony, empire?.colonies.isEmpty != false {
                Text("You do not know any colony of this empire yet.")
            } else if onColony, let c = colony {
                Text("Population \(c.population) · security level \(c.securityLevel) of 5")
                if c.inRevolt { Text("· in revolt").foregroundStyle(Moo.warning) }
            } else if let e = empire {
                Text("Security level \(e.securityLevel) of 5")
            }
            if empire?.hasNoSpiesAgreement == true { Text("· Non-Espionage Treaty in force").foregroundStyle(Moo.warning) }
        }
        .font(Moo.body(13)).foregroundStyle(Moo.textSoft)
    }

    /// Al partir la misión el juego sortea una sola vez contra este riesgo: lo que queda es la probabilidad de éxito.
    private func chance(_ m: EspionageMissionDto) -> Int { Int(((1 - max(0, min(1, m.riskFactor))) * 100).rounded()) }

    private func risk(_ m: EspionageMissionDto) -> (label: String, color: Color) {
        switch m.riskLevel {
        case ...0: ("Very low risk", Moo.positive)
        case 1: ("Low risk", Moo.positive)
        case 2: ("Medium risk", Moo.credits)
        case 3: ("High risk", Moo.warning)
        default: ("Very high risk", Moo.danger)
        }
    }

    private func card(_ m: EspionageMissionDto) -> some View {
        let chosen = m.key == mission?.key
        return Button { AudioManager.shared.play("SPY_ACTION"); missionKey = m.key } label: {
            HStack(spacing: 10) {
                GameAssetImage(AssetCatalog.shared.image(relativePath: m.thumbnailPath) ?? AssetCatalog.shared.image(relativePath: m.iconPath), fallback: "scope", color: Moo.textSoft)
                    .frame(width: 48, height: 48).mooClip(MooStyle.tile(6))
                VStack(alignment: .leading, spacing: 3) {
                    Text(m.name).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(Moo.text)
                    HStack(spacing: 8) {
                        Text(Moo.plural(m.length, "turn"))
                        MooSegmentBar(filled: min(4, max(0, m.riskLevel)) + 1, color: risk(m).color)
                        if agent != nil { Text("\(chance(m))%").fontWeight(.bold).foregroundStyle(risk(m).color) }
                    }
                    .foregroundStyle(Moo.textSoft)
                    if m.isCurrentMission {
                        Text("Current mission").foregroundStyle(Moo.accent)
                    } else if needsInfiltration(m) {
                        Text("Needs infiltration").foregroundStyle(Moo.textDim)
                    }
                }
                .font(Moo.body(12)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(width: 249, height: 64)
            .background(RoundedRectangle(cornerRadius: MooStyle.card).fill(chosen ? Moo.selected : Moo.raised))
            .overlay(RoundedRectangle(cornerRadius: MooStyle.card).strokeBorder(chosen ? Moo.accent : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(agent == nil ? risk(m).label : "\(chance(m))% chance of success with this agent. If it fails, the agent is captured and usually executed.")
    }

    /// Las misiones que no abren camino piden que el agente ya esté infiltrado en ese imperio o colonia.
    private func needsInfiltration(_ m: EspionageMissionDto) -> Bool {
        if onColony, agent?.infiltratedEmpireId != empire?.civId || empire == nil { return true }
        guard !m.providesInfiltration else { return false }
        return onColony ? agent?.infiltratedColonyPlanetId != colony?.planetId : agent?.infiltratedEmpireId != empire?.civId
    }

    private func brief(_ m: EspionageMissionDto) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(Moo.line).frame(height: 1)
            HStack(spacing: 6) {
                Text(m.name).font(Moo.title(18)).foregroundStyle(Moo.text)
                Text("on").font(Moo.body(13)).foregroundStyle(Moo.textDim)
                Text(onColony ? colony?.name ?? "" : empire?.name ?? "").font(Moo.title(14)).raceText(Moo.race(empire?.colorHex ?? ""))
                Spacer(minLength: 0)
            }
            .textCase(.uppercase)
            Text(Self.clean(m.description)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 24) {
                if agent != nil { fact("\(chance(m))%", "chance of success", risk(m).color) } else { fact(risk(m).label, nil, risk(m).color) }
                fact("\(m.length)", m.length == 1 ? "turn" : "turns", Moo.text)
                fact("+\(Moo.num(m.experienceReward))", "experience per turn", Moo.command)
            }
            if agent != nil { Text("If it fails, the agent is captured and usually executed.").foregroundStyle(Moo.textDim) }
            if empire?.hasNoSpiesAgreement == true {
                Text("You have a Non-Espionage Treaty with \(empire?.name.uppercased() ?? ""). This mission breaks it.").foregroundStyle(Moo.warning)
            }
            if let a = agent {
                if let why = missing(a, m) { Text(why).foregroundStyle(Moo.warning).fixedSize(horizontal: false, vertical: true) }
                // Romper un tratado no se hace con Return
                MooButton(m.isCurrentMission ? "Mission in progress" : "Start mission", .primary, size: .large,
                          key: modal == nil && m.canStartNow && empire?.hasNoSpiesAgreement != true ? .return : nil, expand: true) { start() }
                    .disabled(!m.canStartNow || busy || !isCurrent)
            }
        }
        .font(Moo.body(13)).foregroundStyle(Moo.textSoft)
        .padding(.top, 4)
    }

    private func fact(_ value: String, _ label: String?, _ color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(value).font(Moo.title(18)).foregroundStyle(color)
            if let label { Text(label).font(Moo.body(12)).foregroundStyle(Moo.textDim) }
        }
    }

    /// Lo que falta para que este agente pueda partir.
    private func missing(_ a: EspionageAgentDto, _ m: EspionageMissionDto) -> String? {
        guard !m.canStartNow, !m.isCurrentMission, let e = empire?.name.uppercased() else { return nil }
        if a.isCaptive { return "This agent is a prisoner." }
        if a.inTransit { return "This agent is traveling for \(Moo.plural(a.eta, "more turn"))." }
        let inside = a.infiltratedEmpireId == empire?.civId
        if !onColony { return inside ? (m.providesInfiltration ? "This agent is already inside \(e)." : nil) : m.providesInfiltration ? nil : "First infiltrate \(e) with this agent." }
        if !inside { return "First infiltrate \(e) with this agent." }
        guard let c = colony else { return nil }
        let there = a.infiltratedColonyPlanetId == c.planetId
        return there == m.providesInfiltration ? (there ? "This agent is already inside \(c.name.uppercased())." : "First infiltrate \(c.name.uppercased()) with this agent.") : nil
    }

    // MARK: - Seguridad del imperio

    private func security(_ d: EspionageOverviewDto) -> some View {
        let lines = store.barTips["security"] ?? []
        let rating = Int((d.empireSecurityRating * 100).rounded())
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                MooLabel("Empire security")
                Spacer(minLength: 0)
                MooSegmentBar(filled: d.securityLevel, color: Moo.command)
                Text("Level \(d.securityLevel) of 5").font(Moo.title(14)).textCase(.uppercase).foregroundStyle(Moo.command)
            }
            Text("Catches enemy spies and disrupts missions. Raised by counter-espionage and colony security.")
                .font(Moo.body(13)).foregroundStyle(Moo.textSoft).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 4) {
                // Solo el desglose: la primera línea del tooltip es la explicación larga del juego
                ForEach(lines.filter { $0.indent > 0 }, id: \.self) { l in
                    HStack {
                        Text(l.left.map(\.text).joined())
                        Spacer(minLength: 8)
                        Text(Moo.minus(l.right.map(\.text).joined())).foregroundStyle(Moo.text)
                    }
                }
                Rectangle().fill(Moo.lineRow).frame(height: 1)
                HStack {
                    Text("Total").foregroundStyle(Moo.text)
                    if (1..<5).contains(d.securityLevel) { Text("Level \(d.securityLevel + 1) at +\(d.securityLevel * 20)%").foregroundStyle(Moo.textDim) }
                    Spacer(minLength: 8)
                    Text("\(rating >= 0 ? "+" : "")\(rating)%").fontWeight(.bold).foregroundStyle(Moo.command)
                }
            }
            .font(Moo.body(13)).foregroundStyle(Moo.textSoft)
        }
        .padding(16)
    }

    // MARK: - Informes y prisioneros

    private func results(_ d: EspionageOverviewDto) -> some View {
        VStack(spacing: 0) {
            MooSegments(items: [.init(id: Side.reports, label: "Reports", count: d.reports.count), .init(id: .captured, label: "Captured spies", count: d.capturedSpies.count)],
                        selection: $side, expand: true)
                .padding(16)
            if side == .reports { reports(d.reports) } else { captured(d.capturedSpies) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private func reports(_ all: [EspionageReportDto]) -> some View {
        if all.isEmpty {
            MooEmptyState(title: "No reports yet")
        } else {
            let groups = all.reduce(into: [(report: EspionageReportDto, count: Int)]()) { out, r in
                if let i = out.firstIndex(where: { $0.report.title == r.title && $0.report.description == r.description }) { out[i].count += 1 } else { out.append((r, 1)) }
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(groups, id: \.report.id) { g in
                        HStack(alignment: .top, spacing: 10) {
                            Circle().fill(color(g.report.kind)).frame(width: 8, height: 8).padding(.top, 5)
                            VStack(alignment: .leading, spacing: 2) {
                                if g.report.kind != "info" { Text(g.report.title).font(Moo.title(13)).foregroundStyle(color(g.report.kind)) }
                                if g.report.kind == "info" || g.report.description != g.report.title { Text(Self.clean(g.report.description)).foregroundStyle(Moo.textSoft).fixedSize(horizontal: false, vertical: true) }
                            }
                            Spacer(minLength: 0)
                            if g.count > 1 { Text("×\(g.count)").fontWeight(.bold).foregroundStyle(Moo.text) }
                        }
                        .font(Moo.body(13)).padding(.horizontal, 16).padding(.vertical, 9)
                        .overlay(alignment: .bottom) { Rectangle().fill(Moo.lineRow).frame(height: 1) }
                    }
                }
            }
        }
    }

    private func color(_ kind: String) -> Color {
        switch kind {
        case "success": Moo.positive
        case "foiled", "lost": Moo.danger
        case "recruited", "arrived": Moo.research
        case "idle": Moo.warning
        default: Moo.textDim
        }
    }

    @ViewBuilder private func captured(_ all: [EspionageCapturedSpyDto]) -> some View {
        if all.isEmpty {
            MooEmptyState(title: "No captured spies")
        } else {
            let owners = Dictionary(grouping: all, by: \.ownerCivId).values.sorted { ($0.count, $1[0].ownerName) > ($1.count, $0[0].ownerName) }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(owners, id: \.[0].ownerCivId) { spies in
                        owner(spies)
                        ForEach(spies) { prisoner($0) }
                    }
                }
                .frame(width: 431, alignment: .leading)   // deja libre la barra de desplazamiento
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func owner(_ spies: [EspionageCapturedSpyDto]) -> some View {
        HStack(spacing: 8) {
            GameAssetImage(AssetCatalog.shared.image(relativePath: spies[0].ownerLogoPath) ?? AssetCatalog.shared.raceLogo(folder: spies[0].ownerRaceAssetFolder), fallback: "shield", color: Moo.race(spies[0].ownerColorHex))
                .frame(width: 20, height: 20)
            Text(spies[0].ownerName).font(Moo.title(14)).textCase(.uppercase).raceText(Moo.race(spies[0].ownerColorHex)).lineLimit(1)
            Text("\(spies.count)").font(Moo.body(12)).foregroundStyle(Moo.textDim)
            Spacer(minLength: 0)
            if spies.count > 1 {
                MooButton("Release all", size: .small) { ask(spies.filter(\.canRelease), execute: false) }
                MooButton("Execute all", .danger, size: .small) { ask(spies.filter(\.canKill), execute: true) }
            }
        }
        .disabled(busy)
        .padding(.horizontal, 16).frame(height: 36).mooHeaderBand()
    }

    private func prisoner(_ s: EspionageCapturedSpyDto) -> some View {
        // Con «Negotiate» los tres botones no caben junto al nombre: pasan a una segunda línea
        let buttons = HStack(spacing: 10) {
            if s.canNegotiate { MooButton("Negotiate", size: .small) { negotiate(s.ownerCivId, give: true, agentId: s.agentId) } }
            if s.canRelease { MooButton("Release", size: .small) { release([s]) } }
            if s.canKill { MooButton("Execute", .danger, size: .small) { ask([s], execute: true) } }
        }
        return HStack(spacing: 10) {
            portrait(s.portraitPath, 36, ring: Color(hex: s.ownerColorHex), captive: true)
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.name).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(Moo.text)
                    HStack(spacing: 4) {
                        Text("Level \(s.level) · held in").font(Moo.body(12))
                        Text(s.locationName).font(Moo.title(11)).textCase(.uppercase)
                    }
                    .foregroundStyle(Moo.textDim)
                }
                .lineLimit(1)
                if s.canNegotiate { buttons }
            }
            Spacer(minLength: 0)
            if !s.canNegotiate { buttons }
        }
        .disabled(busy)
        .padding(.horizontal, 16)
        .mooRow(height: s.canNegotiate ? 78 : 48, hoverable: false)
    }

    // MARK: - Ventanas

    private func ask(_ spies: [EspionageCapturedSpyDto], execute: Bool) {
        AudioManager.shared.play("COLONY_OPEN_BUILDING")
        modal = .prisoners(spies, execute: execute)
    }

    private func cancel() {
        AudioManager.shared.play("COLONY_CLOSE_BUILDING")
        modal = nil
    }

    @ViewBuilder private func popup(_ m: Modal) -> some View {
        switch m {
        case .leave(let l):
            MooPopup(title: l.title, onCancel: cancel) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(l.lost, id: \.self) { Text($0).foregroundStyle(Moo.text).fixedSize(horizontal: false, vertical: true) }
                    if let note = l.note { Text(note).fixedSize(horizontal: false, vertical: true) }
                }
                .font(Moo.body(14))
            } buttons: {
                MooButton("Cancel", key: .escape, action: cancel)
                MooButton(l.action, .confirmDanger) { modal = nil; run("BUTTON_SELECTION", l.order) }
            }
        case .refused(let title, let message):
            MooPopup(title: title, onCancel: cancel) {
                Text(message).font(Moo.body(14)).fixedSize(horizontal: false, vertical: true)
            } buttons: {
                MooButton("OK", .primary, key: .return, action: cancel)
            }
        case .dismiss(let a):
            MooPopup(title: "Dismiss \(a.name.uppercased())?", onCancel: cancel) {
                HStack(spacing: 16) {
                    portrait(a.portraitPath, 64, ring: Color(hex: a.localAuthorityColorHex), captive: a.isCaptive)
                    Text("The agent leaves permanently. Saves \(Moo.num(a.maintenanceCost)) BC per turn.").font(Moo.body(14))
                }
            } buttons: {
                MooButton("Cancel", key: .escape, action: cancel)
                MooButton("Dismiss", .confirmDanger) { modal = nil; run("NOTIFICATION_SPY_NEGATIVE") { try await store.espionageDismiss(agentId: a.id) } }
            }
        case .prisoners(let spies, let execute):
            let who = spies.count == 1 ? spies[0].name.uppercased() : "all \(spies.count) \(spies.first?.ownerName.uppercased() ?? "") spies"
            MooPopup(title: "\(execute ? "Execute" : "Release") \(who)?", onCancel: cancel) {
                Text(execute ? "This cannot be undone." : "Returns them to \(spies.first?.ownerName.uppercased() ?? "their empire").").font(Moo.body(14))
            } buttons: {
                MooButton("Cancel", key: .escape, action: cancel)
                if execute {
                    MooButton(spies.count == 1 ? "Execute" : "Execute all", .confirmDanger) {
                        modal = nil
                        run("NOTIFICATION_SPY_NEGATIVE", spies) { try await store.espionageKillPrisoner(missionId: $0.missionId) }
                    }
                } else {
                    MooButton("Release all", .primary, key: .return) { modal = nil; release(spies) }
                }
            }
        }
    }

    // MARK: - Piezas

    private func portrait(_ path: String, _ size: CGFloat, ring: Color, captive: Bool = false) -> some View {
        ZStack {
            Circle().fill(Moo.well)
            GameAssetImage(AssetCatalog.shared.image(relativePath: path), fallback: "person.fill", color: Moo.textDim).clipShape(Circle()).padding(2)
            if captive, let bars = AssetCatalog.shared.swf("Espionage", 28) { Image(nsImage: bars).resizable().interpolation(.high).clipShape(Circle()) }
            Circle().strokeBorder(ring, lineWidth: 1.5)
        }
        .frame(width: size, height: size)
    }

    /// Los textos del juego traen restos (« alt») y líneas en blanco.
    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s+alt$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\n\s*"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Servidor

    private func select(_ a: EspionageAgentDto) {
        agentId = a.id
        missionKey = nil
        onColony = a.targetColonyPlanetId != nil
        Task { await load(agent: a.id, empire: a.targetEmpireId ?? empireId, planet: a.targetColonyPlanetId) }
    }

    /// La acción de Return guarda valores viejos en SwiftUI: lo elegido se lee al apretar.
    private func start() {
        guard let a = agent, let m = mission, m.canStartNow, isCurrent, let target = onColony ? colony?.planetId : empire?.civId else { return }
        let order = { try await store.espionageAssignMission(agentId: a.id, targetId: target, missionKey: m.key) }
        // La infiltración sigue solo si el blanco nuevo está en el mismo sitio
        let keepsColony = a.infiltratedColonyPlanetId <= 0 || target == a.infiltratedColonyPlanetId
        let keepsEmpire = a.infiltratedEmpireId <= 0 || empire?.civId == a.infiltratedEmpireId
        leave(a, "Start mission", title: "New mission for \(a.name.uppercased())?", keepsInfiltration: keepsColony && keepsEmpire, order)
    }

    /// Antes de una orden que bota trabajo se pregunta, diciendo qué se pierde; si no se pierde nada, va de inmediato.
    private func leave(_ a: EspionageAgentDto, _ action: String, title: String? = nil, keepsInfiltration: Bool = false,
                       _ order: @escaping () async throws -> EspionageOverviewDto) {
        var lost: [String] = []
        if a.missionTurnsDone > 0, let name = a.currentMissionName {
            lost.append("\(name.uppercased()) will be aborted (\(a.missionTurnsDone) of \(Moo.plural(a.missionTurns, "turn")) spent). Progress is lost.")
        }
        if !keepsInfiltration, a.infiltratedColonyPlanetId > 0 || a.infiltratedEmpireId > 0 {
            let place = a.infiltratedColonyPlanetId > 0 ? a.locationName
                : data?.eligibleEmpires.first { $0.civId == a.infiltratedEmpireId }?.name ?? a.locationName
            lost.append("The infiltration of \(place.uppercased()) is lost.")
        }
        guard !lost.isEmpty else { run("BUTTON_SELECTION", order); return }
        AudioManager.shared.play("COLONY_OPEN_BUILDING")
        modal = .leave(Leave(title: title ?? "\(action) \(a.name.uppercased())?", action: action, lost: lost,
                             note: action == "Recall" ? "It takes \(Moo.plural(a.retreatEta, "turn")) to come home." : nil,
                             order: order))
    }

    private struct Leave {
        let title, action: String
        let lost: [String]
        let note: String?
        let order: () async throws -> EspionageOverviewDto
    }

    /// Como el original: una IA cansada puede negarse a recibirte.
    private func negotiate(_ civId: Int, give: Bool, agentId: Int) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            struct Answer: Decodable { let accepted: Bool; let title: String; let message: String }
            do {
                let a: Answer = try await store.client.call("diplomacy_request_audience", params: ["targetCivId": civId])
                if a.accepted { negotiating = (civId, give, agentId) } else { modal = .refused(title: a.title, message: a.message) }
            } catch { store.errorMessage = error.localizedDescription }
        }
    }

    private func release(_ spies: [EspionageCapturedSpyDto]) {
        run("NOTIFICATION_SPY_POSITIVE", spies) { try await store.espionageReleasePrisoner(missionId: $0.missionId) }
    }

    /// Una respuesta tardía de una selección anterior se descarta.
    private func load(agent: Int?, empire: Int?, planet: Int?, first: Bool = false) async {
        loadSeq += 1
        let seq = loadSeq
        loading = true
        let session = store.sessionGeneration
        do {
            let res = try await store.fetchEspionageOverview(agentId: agent, targetEmpireId: empire, targetPlanetId: planet)
            guard session == store.sessionGeneration, seq == loadSeq else { return }
            apply(res)
            if first {
                onColony = self.agent?.targetColonyPlanetId != nil
                if res.reports.isEmpty, !res.capturedSpies.isEmpty { side = .captured }
            }
        } catch {
            guard seq == loadSeq else { return }
            loading = false
            if session == store.sessionGeneration { store.errorMessage = error.localizedDescription }
        }
        await store.loadBarTips()
    }

    private func run(_ sound: String = "BUTTON_SELECTION", _ op: @escaping () async throws -> EspionageOverviewDto) {
        run(sound, [()]) { _ in try await op() }
    }

    /// Una orden a la vez; con varios elementos se detiene en el primer error.
    private func run<T>(_ sound: String, _ items: [T], _ op: @escaping (T) async throws -> EspionageOverviewDto) {
        guard !busy, !items.isEmpty else { return }
        busy = true
        let session = store.sessionGeneration
        Task {
            defer { busy = false }
            do {
                for i in items {
                    let res = try await op(i)
                    guard session == store.sessionGeneration else { return }
                    loadSeq += 1   // invalida cualquier consulta anterior aún pendiente
                    apply(res)
                }
                AudioManager.shared.play(sound)
            } catch { if session == store.sessionGeneration { store.errorMessage = error.localizedDescription } }
            await store.loadBarTips()
        }
    }

    private func apply(_ res: EspionageOverviewDto) {
        loading = false
        data = res
        agentId = res.selectedAgentId
        empireId = res.selectedEmpireId
        planetId = res.selectedPlanetId
    }
}
