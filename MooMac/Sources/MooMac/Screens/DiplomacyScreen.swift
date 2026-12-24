import SwiftUI

/// Pantalla Races: el líder elegido a la izquierda y una tarjeta por cada raza de la partida.
struct DiplomacyScreen: View {
    @ObservedObject var store: GameStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var overview: DiplomacyOverviewDto?
    @State private var selectedCivId: Int?
    @State private var isLoading = false
    /// Plazo más próximo por civilización.
    @State private var expiring: [Int: DiplomacyExpiringSummaryDto] = [:]
    /// Plazos, historial y razones de la disposición de la raza elegida.
    @State private var civDetails: DiplomacyCivDetailsDto?
    @State private var audience: AudienceRequest?
    @State private var popup: Popup?
    @State private var isSending = false
    /// Líderes 3D ya armados; se sueltan al salir de la pantalla.
    @State private var busts = CharacterBusts()
    /// Civilización elegida en la búsqueda (⌘F)
    @ObservedObject private var search = GalaxySearchState.shared

    /// Audiencia abierta desde aquí; con `response` es la reacción a la declaración de guerra (solo GOODBYE).
    private struct AudienceRequest {
        let id = UUID()   // pedida otra vez mientras la anterior sale: es otra vista, no la que se está cerrando
        let civId: Int
        var trading = false
        var response: String?
        var notice: String?
    }

    private enum Popup: Equatable {
        case details, war
        case refused(title: String, message: String)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let a = audience {
                DiplomacyAudienceView(store: store, targetCivId: a.civId, onClose: {
                    audience = nil
                    Task { await loadOverview() }
                }, initialDialog: a.response, notice: a.notice, exitOnly: a.response != nil, startTrading: a.trading)
                .id(a.id)
                .mooTransition(MooAnim.fadeTransition())
            } else {
                mainBody
                    .mooTransition(MooAnim.fadeTransition())
            }
        }
        .mooWhileShown(audience != nil) { store.audienceOpen = $0 }
        .mooOnLeave { store.audienceOpen = false }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await loadOverview() }
        .onChange(of: store.snapshot?.turn) { _, _ in Task { await loadOverview() } }
        .onChange(of: search.focusCivId, initial: true) { _, id in
            guard let id else { return }
            selectedCivId = id
            search.focusCivId = nil
        }
        .mooWhileShown(popup != nil) { store.modalPopupOpen = $0 }
        .onChange(of: store.modalPopupOpen) { _, open in if !open { popup = nil } }
        .mooOnLeave { store.modalPopupOpen = false }
    }

    // MARK: - Datos

    private var selected: DiplomacyRaceDto? { overview?.races.first { $0.civId == selectedCivId } }

    /// En guerra contigo primero, después de peor a mejor disposición; eliminadas y sin contacto al final.
    private static func sorted(_ races: [DiplomacyRaceDto]) -> [DiplomacyRaceDto] {
        func group(_ r: DiplomacyRaceDto) -> Int {
            !r.hasContact ? 3 : !r.isAlive ? 2 : r.diplomaticStatus == "ATWAR" ? 0 : 1
        }
        return races.filter { !$0.isLocal }.sorted {
            let (a, b) = (group($0), group($1))
            return a != b ? a < b : $0.disposition != $1.disposition ? $0.disposition < $1.disposition : $0.civId < $1.civId
        }
    }

    // MARK: - Pantalla

    private var mainBody: some View {
        ZStack(alignment: .topLeading) {
            (MooStyle.glass ? .clear : Moo.space).mooStageFill()
            if let ov = overview {
                let rivals = Self.sorted(ov.races)
                if let race = selected {
                    leaderPanel(race, rivals: rivals)
                }
                grid(rivals, repulsive: ov.localRepulsive == true).mooEnter(1)
                if let me = ov.races.first(where: \.isLocal), rivals.contains(where: \.hasContact) {
                    Button(selectedCivId == me.civId ? "Back to rivals" : "Your race") {
                        selectedCivId = selectedCivId == me.civId ? rivals.first?.civId : me.civId
                    }
                    .buttonStyle(.moo(.secondary, .medium))
                    .frame(width: 832, alignment: .trailing)
                    .offset(x: 584, y: 58)
                }
                keys(rivals)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            MooHeader(text: "Races").offset(x: 24, y: 58)

            MooDoneButton(escape: popup == nil && store.postTurnQueue.isEmpty) { store.closeScreen() }
                .frame(width: 1416, alignment: .trailing)
                .offset(y: 826)

            if let popup { popupView(popup) }
        }
        .task(id: "\(selectedCivId ?? -1):\(store.snapshot?.turn ?? -1):\(overview == nil)") {   // con ⌘F la elección llega antes que la lista
            await loadCivDetails()
        }
    }

    /// Flechas para cambiar de raza, Return propone un trato y T conversa.
    private func keys(_ rivals: [DiplomacyRaceDto]) -> some View {
        let known = rivals.filter(\.hasContact)
        func step(_ d: Int) {
            guard let i = known.firstIndex(where: { $0.civId == selectedCivId }) else { selectedCivId = known.first?.civId; return }
            if known.indices.contains(i + d) { selectedCivId = known[i + d].civId }
        }
        return Group {
            Button("") { step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("") { step(-2) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("") { step(2) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("") { talk(trading: true) }.keyboardShortcut(.return, modifiers: [])
            Button("") { talk(trading: false) }.keyboardShortcut("t", modifiers: [])
        }
        .opacity(0)
        .allowsHitTesting(false)
        .disabled(popup != nil || !store.postTurnQueue.isEmpty)
    }

    // MARK: - Líder elegido

    private func leaderPanel(_ race: DiplomacyRaceDto, rivals: [DiplomacyRaceDto]) -> some View {
        ZStack(alignment: .topLeading) {
            DiplomacyBust(race: race, busts: busts, nearby: Self.nearby(race, rivals: rivals))
                .frame(width: 560, height: 854)
                .modifier(LeaderFade())
                .offset(y: 46)

            HStack(spacing: 14) {
                logo(race.logoPath, race.raceAssetFolder, 52)
                VStack(alignment: .leading, spacing: 1) {
                    Text(race.name.uppercased()).font(Moo.title(26)).raceText(Moo.race(race.colorHex))
                    Text(subtitle(race)).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                }
            }
            .offset(x: 24, y: 570)

            Group {
                if race.isLocal { DiplomacyTraitList(traits: race.racialTraits) } else { reasons(race) }
            }
            .frame(width: 510, alignment: .leading)
            .offset(x: 24, y: 644)

            if !race.isLocal, race.isAlive {
                HStack(spacing: 8) {
                    Button("Propose deal") { talk(trading: true) }.buttonStyle(.moo(.primary, .large)).disabled(!race.canAudience || isSending)
                    Button("Talk") { talk(trading: false) }.buttonStyle(.moo(.secondary, .large)).disabled(!race.canAudience || isSending)
                    Spacer(minLength: 0)
                    if race.canDeclareWar {
                        Button("Declare war") { popup = .war }.buttonStyle(.moo(.danger, .large)).disabled(!race.canAudience || isSending)
                    }
                }
                .frame(width: 510)
                .offset(x: 24, y: 826)
            }
        }
    }

    /// Razas conocidas con modelo, de la más cercana a la elegida a la más lejana.
    private static func nearby(_ race: DiplomacyRaceDto, rivals: [DiplomacyRaceDto]) -> [String] {
        let at = rivals.firstIndex { $0.civId == race.civId } ?? 0
        let known = rivals.enumerated().filter { $1.hasContact && $1.isAlive && DiplomacyCharacter3D.available($1.raceAssetFolder) }
            .sorted { (abs($0.offset - at), $0.offset) < (abs($1.offset - at), $1.offset) }.map { $0.element.raceAssetFolder.lowercased() }
        let own = race.raceAssetFolder.lowercased()
        return [own] + known.filter { $0 != own }
    }

    private func subtitle(_ race: DiplomacyRaceDto) -> String {
        if race.isLocal { return "\(race.leaderName) · You · Capital \(race.capitalName.uppercased())" }
        guard race.isAlive else { return "\(race.leaderName) · Eliminated" }
        return "\(race.leaderName) · \(Moo.plural(race.knownColoniesCount, "known colony", "known colonies")) · \(Moo.plural(race.knownFleetsCount, "known fleet"))"
    }

    private func reasons(_ race: DiplomacyRaceDto) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if race.isAlive {
                MooLabel("Disposition").padding(.bottom, 6)
                if let det = civDetails, det.civId == race.civId {
                    let top = det.dispositionReasons.sorted { abs($0.value) > abs($1.value) }.prefix(3)
                    if top.isEmpty { Text("No diplomatic modifiers yet.").font(Moo.body(13)).foregroundStyle(Moo.textSoft).frame(height: 26) }
                    ForEach(Array(top.enumerated()), id: \.offset) { DiplomacyReasonRow(reason: $1) }
                }
            }
            Button { popup = .details } label: {
                Text(race.isAlive ? "See all reasons" : "Show history").font(Moo.body(13)).foregroundStyle(Moo.accent).frame(height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
    }

    // MARK: - Tarjetas

    private func grid(_ rivals: [DiplomacyRaceDto], repulsive: Bool) -> some View {
        let rows = max(1, (rivals.count + 1) / 2)
        let area: CGFloat = 680
        let height = max(126, min(172, (area - 12 * CGFloat(rows - 1)) / CGFloat(rows)))
        let used = height * CGFloat(rows) + 12 * CGFloat(rows - 1)
        return VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.fixed(410), spacing: 12), GridItem(.fixed(410))], alignment: .leading, spacing: 12) {
                    ForEach(rivals) { r in
                        if r.hasContact {
                            DiplomacyRaceCard(race: r, localCiv: overview?.localCivId ?? -1, height: height, selected: r.civId == selectedCivId, expiring: expiring[r.civId]) {
                                selectedCivId = r.civId
                            }
                        } else {
                            Text("Not met yet").font(Moo.body(13)).foregroundStyle(Moo.textOff)
                                .frame(maxWidth: .infinity).frame(height: height)
                                .overlay(MooStyle.tile(MooStyle.panel).strokeBorder(Moo.line, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            .scrollDisabled(used <= area)
            .frame(width: 832, height: min(area, used))
            if repulsive {
                Text("Your race is Repulsive: some treaties are unavailable.").font(Moo.body(13)).foregroundStyle(Moo.textDim)
            }
        }
        .offset(x: 584, y: 104)
    }

    private func logo(_ path: String, _ folder: String, _ size: CGFloat) -> some View {
        GameAssetImage(AssetCatalog.shared.image(relativePath: path) ?? AssetCatalog.shared.raceLogo(folder: folder), fallback: "hexagon")
            .frame(width: size, height: size)
    }

    // MARK: - Popups

    @ViewBuilder private func popupView(_ p: Popup) -> some View {
        switch p {
        case .refused(let title, let message):
            MooPopup(title: title, onCancel: { popup = nil }) {
                Text(message).fixedSize(horizontal: false, vertical: true)
            } buttons: {
                MooButton("Close", key: .escape) { popup = nil }
            }
        case .war:
            if let race = selected {
                DiplomacyWarPopup(raceName: race.name, treaties: race.activeTreaties) { yes in
                    popup = nil
                    if yes { declareWar(race) }
                }
            }
        case .details:
            if let race = selected {
                DiplomacyRacePopup(race: race, details: civDetails?.civId == race.civId ? civDetails : nil) { popup = nil }
            }
        }
    }

    // MARK: - Órdenes

    private func send(_ op: @escaping () async throws -> Void) {
        guard !isSending else { return }
        isSending = true
        Task {
            defer { isSending = false }
            do { try await op() } catch { store.errorMessage = error.localizedDescription }
        }
    }

    /// Pide la audiencia: una IA cansada puede negarse, como en el original.
    private func talk(trading: Bool) {
        guard let race = selected, race.canAudience, !race.isLocal else { return }
        send {
            struct Answer: Decodable { let accepted: Bool; let title: String; let message: String }
            let a: Answer = try await store.client.call("diplomacy_request_audience", params: ["targetCivId": race.civId])
            if a.accepted { audience = AudienceRequest(civId: race.civId, trading: trading) } else { popup = .refused(title: a.title, message: a.message) }
        }
    }

    private func declareWar(_ race: DiplomacyRaceDto) {
        send {
            let res: DiplomacyAudienceActionResultDto = try await store.client.call("diplomacy_declare_war", params: ["targetCivId": race.civId])
            await store.refreshGalaxy()
            audience = AudienceRequest(civId: race.civId, response: res.responseText, notice: "You are now at war with the \(race.name.uppercased()).")
        }
    }

    // MARK: - Carga

    private func loadOverview() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let res: DiplomacyOverviewDto = try await store.client.call("diplomacy_get_overview")
            overview = res
            if let sums = try? await store.fetchDiplomacyExpiringSummary() {
                expiring = Dictionary(sums.map { ($0.civId, $0) }, uniquingKeysWith: { a, _ in a })
            }
            if selected == nil { selectedCivId = Self.sorted(res.races).first(where: \.hasContact)?.civId ?? res.localCivId }

            // Capturas: MOO_DIPLO_SELECT=<id> elige una raza y MOO_DIPLO_AUDIENCE=<id|any> abre su audiencia
            let env = ProcessInfo.processInfo.environment
            if let id = env["MOO_DIPLO_SELECT"].flatMap(Int.init) { selectedCivId = id }
            if audience == nil, let aud = env["MOO_DIPLO_AUDIENCE"], !aud.isEmpty,
               let id = Int(aud) ?? res.races.first(where: { !$0.isLocal && $0.canAudience })?.civId {
                audience = AudienceRequest(civId: id)
            }
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func loadCivDetails() async {
        guard let race = selected, !race.isLocal, race.hasContact else { return }
        let det = try? await store.fetchDiplomacyCivDetails(civId: race.civId)
        guard !Task.isCancelled, selectedCivId == race.civId else { return }
        civDetails = det
    }
}

// MARK: - Busto del líder

/// El líder 3D: si su busto ya está armado (CharacterBusts) aparece al instante; si no, sobre el resplandor de su color con un
/// fundido, y al recorrer razas con las flechas se pide recién al detenerse. El retrato 2D es solo para quien no tiene modelo.
/// Apaga el busto hacia los textos: contra el fondo oscuro de la pantalla, o en «Glass» contra el mapa desenfocado.
private struct LeaderFade: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if MooStyle.glass {
            content
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.14)], startPoint: .trailing, endPoint: .leading))
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0.26), .init(color: .black.opacity(0.18), location: 0.38), .init(color: .black, location: 0.54)],
                                     startPoint: .bottom, endPoint: .top))
        } else {
            content.overlay {
                ZStack {
                    LinearGradient(stops: [.init(color: Moo.space, location: 0), .init(color: .clear, location: 0.14)], startPoint: .trailing, endPoint: .leading)
                    LinearGradient(stops: [.init(color: Moo.space, location: 0.26), .init(color: Moo.space.opacity(0.82), location: 0.38),
                                           .init(color: .clear, location: 0.54)], startPoint: .bottom, endPoint: .top)
                    LinearGradient(stops: [.init(color: Moo.space.opacity(0.75), location: 0), .init(color: .clear, location: 0.12)], startPoint: .top, endPoint: .bottom)
                }
                .allowsHitTesting(false)
            }
        }
    }
}

private struct DiplomacyBust: View {
    let race: DiplomacyRaceDto
    let busts: CharacterBusts
    let nearby: [String]
    @State private var folder: String?
    @State private var ready: String?
    @State private var failed: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var uses3D: Bool {
        race.isAlive && DiplomacyCharacter3D.enabled && !failed.contains(race.raceAssetFolder) && DiplomacyCharacter3D.available(race.raceAssetFolder)
    }

    var body: some View {
        let cached = uses3D && busts.has(race.raceAssetFolder)
        let live = uses3D && (cached || ready == race.raceAssetFolder)
        ZStack(alignment: .top) {
            RadialGradient(colors: [Color(hex: race.colorHex).opacity(0.16), .clear], center: UnitPoint(x: 0.5, y: 0.4), startRadius: 20, endRadius: 430)
            if !uses3D, let img = AssetCatalog.shared.image(relativePath: race.bigPortraitPath) ?? AssetCatalog.shared.racePortrait(folder: race.raceAssetFolder) {
                Image(nsImage: img).resizable().interpolation(.high).scaledToFit().frame(height: 956)
                    .saturation(race.isAlive ? 1 : 0).opacity(race.isAlive ? 1 : 0.4)
                    .offset(y: 14)
            }
            if let folder = cached ? race.raceAssetFolder : folder {
                DiplomacyCharacter3D(raceFolder: folder,
                                     tone: race.isLocal ? "friendly" : DiplomacyCharacter3D.tone(label: race.dispositionToneLabel, atWar: race.diplomaticStatus == "ATWAR"),
                                     onFailure: { failed.insert(folder) },
                                     bust: true,
                                     busts: busts,
                                     onReady: { withAnimation(MooAnim.state(reduceMotion)) { ready = folder } })
                    .opacity(live ? 1 : 0)
            }
        }
        .frame(width: 560, height: 854, alignment: .top)
        .clipped()
        .allowsHitTesting(false)
        .task(id: race.raceAssetFolder) {
            guard uses3D else { return }
            busts.wanted = nearby
            if !busts.has(race.raceAssetFolder) {
                ready = nil
                if folder != nil { try? await Task.sleep(for: .milliseconds(150)) }
            }
            if !Task.isCancelled { folder = race.raceAssetFolder }
        }
    }
}

// MARK: - Tarjeta de una raza

private struct DiplomacyRaceCard: View {
    let race: DiplomacyRaceDto
    let localCiv: Int
    let height: CGFloat
    let selected: Bool
    let expiring: DiplomacyExpiringSummaryDto?
    let onSelect: () -> Void
    @State private var hovered = false

    private var compact: Bool { height < 160 }
    private var atWar: Bool { race.diplomaticStatus == "ATWAR" }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    emblem(race.logoPath, race.raceAssetFolder, 24)
                    Text(race.name.uppercased()).font(Moo.title(16)).raceText(Moo.race(race.colorHex)).lineLimit(1)
                }
                status.font(Moo.body(13)).lineLimit(1).truncationMode(.tail).padding(.top, 4)
                if race.isAlive {
                    if compact {
                        HStack(spacing: 10) { DiplomacyMoodBar(disposition: race.disposition, width: 120); tone }.padding(.top, 5)
                    } else {
                        tone.padding(.top, 8)
                        DiplomacyMoodBar(disposition: race.disposition).padding(.vertical, 2)
                    }
                    relations.padding(.top, compact ? 5 : 8)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 16).padding(.top, 12)
            .frame(width: 262, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height)
            .background(alignment: .topTrailing) { portrait }
            .background(selected ? Moo.selected : hovered ? Moo.raised : Moo.panel)
            .clipShape(MooStyle.tile(MooStyle.panel))
            .overlay { if selected { MooStyle.tile(MooStyle.panel).strokeBorder(Moo.accent, lineWidth: 2) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .mooTip { tip }
    }

    private var portrait: some View {
        GameAssetImage(AssetCatalog.shared.image(relativePath: race.bigPortraitPath) ?? AssetCatalog.shared.racePortrait(folder: race.raceAssetFolder), fallback: "person.fill")
            .saturation(race.isAlive ? 1 : 0).opacity(race.isAlive ? 1 : 0.4)
            .frame(height: 270)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.45)], startPoint: .leading, endPoint: .trailing))
            .offset(x: 6, y: 6)
            .frame(height: height, alignment: .top)
    }

    /// «Peace · Non-aggression pact»; un plazo de 5 turnos o menos va primero y en ámbar.
    private var status: Text {
        let label = Text(race.isAlive ? race.diplomaticStatusLabel : "Eliminated").foregroundStyle(atWar ? Moo.danger : Moo.textSoft)
        guard race.isAlive else { return label }
        if let e = expiring, e.expiringSoon {
            let what = Text("\(DiplomacyActiveTreatyDto.sentence(e.soonestLabel)), \(Moo.plural(e.soonestRemainingTurns, "turn")) left").foregroundStyle(Moo.warning)
            return Text("\(label) · \(what)").foregroundStyle(Moo.textSoft)
        }
        let all = DiplomacyActiveTreatyDto.summary(race.activeTreaties)
        guard let first = all.first else { return label }
        let more = all.dropFirst().filter { $0 != "Embassies open" }.count
        return Text("\(label) · \(first)\(more > 0 ? " +\(more)" : "")").foregroundStyle(Moo.textSoft)
    }

    private var tone: some View {
        Text(race.dispositionToneLabel).font(Moo.body(13, weight: .bold)).foregroundStyle(DiplomacyMoodBar.tone(race.disposition)).lineLimit(1)
    }

    /// Guerras y alianzas con las demás razas, solo las que el juego le muestra al jugador. Contigo ya está en el estado.
    @ViewBuilder private var relations: some View {
        let others = race.relations.filter(\.isKnownByLocal)
        let wars = others.filter { $0.relationCode == 3 && !isLocal($0) }
        let allies = others.filter { $0.relationCode == 1 && !isLocal($0) }
        if compact {
            HStack(spacing: 14) { group("At war with", wars, names: allies.isEmpty); group("Allied with", allies, names: wars.isEmpty) }
        } else {
            VStack(alignment: .leading, spacing: 4) { group("At war with", wars, names: true); group("Allied with", allies, names: true) }
        }
    }

    private func isLocal(_ e: DiplomacyRelationEdgeDto) -> Bool { e.otherCivId == localCiv }

    @ViewBuilder private func group(_ title: String, _ list: [DiplomacyRelationEdgeDto], names: Bool) -> some View {
        if !list.isEmpty {
            HStack(spacing: 7) {
                Text(title).font(Moo.body(11)).foregroundStyle(Moo.textDim).fixedSize()
                ForEach(list) { e in
                    emblem(e.otherLogoPath, e.otherRaceFolder, 20)
                    if names, list.count == 1 { Text(e.otherName.uppercased()).font(Moo.title(13)).foregroundStyle(Moo.text).lineLimit(1) }
                }
            }
            .frame(height: 22)
        }
    }

    private func emblem(_ path: String, _ folder: String, _ size: CGFloat) -> some View {
        GameAssetImage(AssetCatalog.shared.image(relativePath: path) ?? AssetCatalog.shared.raceLogo(folder: folder), fallback: "hexagon")
            .frame(width: size, height: size)
    }

    private var tip: MooTipData {
        guard race.isAlive else { return MooTipData() }
        func names(_ code: Int) -> String {
            race.relations.filter { $0.isKnownByLocal && $0.relationCode == code && !isLocal($0) }.map { $0.otherName.uppercased() }.joined(separator: ", ")
        }
        var lines = DiplomacyActiveTreatyDto.summary(race.activeTreaties)
        if lines.isEmpty { lines = ["No treaties with you"] }
        if !names(3).isEmpty { lines.append("At war with \(names(3))") }
        if !names(1).isEmpty { lines.append("Allied with \(names(1))") }
        return MooTipData(title: race.name.uppercased(), text: lines.joined(separator: "\n"))
    }
}
