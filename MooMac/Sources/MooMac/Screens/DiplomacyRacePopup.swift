import SwiftUI

/// Todo lo que se sabe de una raza: razones de su opinión, tratados con su plazo, historial y datos generales.
struct DiplomacyRacePopup: View {
    let race: DiplomacyRaceDto
    let details: DiplomacyCivDetailsDto?   // nil = cargando
    let onClose: () -> Void

    private enum Tab: Hashable { case reasons, treaties, history, about }
    @State private var tab: Tab

    init(race: DiplomacyRaceDto, details: DiplomacyCivDetailsDto?, onClose: @escaping () -> Void) {
        self.race = race; self.details = details; self.onClose = onClose
        _tab = State(initialValue: race.isAlive ? .reasons : .history)
    }

    var body: some View {
        MooPopup(title: race.name.uppercased(), width: 640,
                 icon: AssetCatalog.shared.image(relativePath: race.logoPath) ?? AssetCatalog.shared.raceLogo(folder: race.raceAssetFolder),
                 onCancel: onClose) {
            VStack(alignment: .leading, spacing: 12) {
                MooTabs(items: (race.isAlive ? [(.reasons, "Reasons"), (.treaties, "Treaties")] : []) + [(.history, "History"), (.about, "About")], selection: $tab)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) { content }.frame(maxWidth: .infinity, alignment: .leading)
                        .id(tab)   // sin esto las guerras del historial reutilizan las filas de Reasons (mismo id numérico)
                }
                .frame(height: 380)
            }
        } buttons: {
            MooButton("Close", key: .escape, action: onClose)
        }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .about: about
        case .reasons: if let details { reasons(details) }
        case .treaties: if let details { treaties(details) }
        case .history: if let details { history(details) }
        }
    }

    @ViewBuilder private func reasons(_ d: DiplomacyCivDetailsDto) -> some View {
        if d.dispositionReasons.isEmpty { Text("No diplomatic modifiers yet.") }
        ForEach(Array(d.dispositionReasons.sorted { abs($0.value) > abs($1.value) }.enumerated()), id: \.offset) { _, r in
            DiplomacyReasonRow(reason: r, weighted: true).padding(.trailing, 14)
        }
    }

    @ViewBuilder private func treaties(_ d: DiplomacyCivDetailsDto) -> some View {
        if race.activeTreaties.isEmpty { Text("You have no treaties with them.") }
        ForEach(race.activeTreaties) { t in
            let timer = d.timer(for: t)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text([t.shortName, t.parameterLegend].filter { !$0.isEmpty }.joined(separator: ": ")).font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text)
                    Spacer()
                    if let timer, timer.isTimed {
                        Text(timer.expiryText).foregroundStyle(timer.expiringSoon ? Moo.warning : Moo.textSoft)
                    }
                }
                Text(t.description).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 8).padding(.trailing, 14)
            .overlay(alignment: .bottom) { Rectangle().fill(Moo.lineRow).frame(height: 1) }
        }
    }

    @ViewBuilder private func history(_ d: DiplomacyCivDetailsDto) -> some View {
        MooCaps("Deals").padding(.bottom, 4)
        if d.dealHistory.isEmpty { Text("No deals signed.") }
        ForEach(d.dealHistory) { h in
            VStack(alignment: .leading, spacing: 2) {
                entry(h.turnCreated, h.summary, h.status == "broken" ? Moo.danger : h.isActive ? Moo.text : Moo.textSoft,
                      trailing: h.turnExpired >= 0 ? "ended turn \(Moo.num(h.turnExpired))" : nil)
                let rejected = h.status == "rejected"
                items(rejected ? "You would give" : "You gave", h.offeredByPlayer)
                items(rejected ? "They would give" : "They gave", h.offeredByOther)
                items(rejected ? "Both would sign" : "Both signed", h.mutual ?? [])
            }
            .padding(.vertical, 5).padding(.trailing, 14)
            .overlay(alignment: .bottom) { Rectangle().fill(Moo.lineRow).frame(height: 1) }
        }
        MooCaps("Wars").padding(.top, 18).padding(.bottom, 4)
        if d.warLog.isEmpty { Text("No past wars.") }
        ForEach(Array(d.warLog.enumerated()), id: \.offset) { _, w in
            entry(w.turn, w.event, w.isDeclaration ? Moo.danger : Moo.textSoft).padding(.vertical, 4).padding(.trailing, 14)
        }
    }

    private func entry(_ turn: Int, _ text: String, _ color: Color, trailing: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(turn >= 0 ? "Turn \(Moo.num(turn))" : "").foregroundStyle(Moo.textDim).frame(width: 64, alignment: .leading)
            Text(text).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let trailing { Text(trailing).foregroundStyle(Moo.textDim).fixedSize() }
        }
    }

    @ViewBuilder private func items(_ label: String, _ list: [String]) -> some View {
        if !list.isEmpty {
            Text("\(label) \(list.joined(separator: ", "))").fixedSize(horizontal: false, vertical: true).padding(.leading, 72)
        }
    }

    @ViewBuilder private var about: some View {
        row("Leader", race.leaderName.uppercased())
        row("Capital", race.capitalName.uppercased())
        if race.isAlive {
            row("Known colonies", Moo.num(race.knownColoniesCount))
            row("Known fleets", Moo.num(race.knownFleetsCount))
            if race.hasClassifiedInfo {
                row("Population", Moo.num(race.totalPopulation))
                row("Marines", Moo.num(race.totalMarines))
                row("Credits", "\(Moo.num(race.credits)) BC")
            } else {
                Text("Open an embassy or send a spy to learn their population, marines and credits.")
                    .fixedSize(horizontal: false, vertical: true).padding(.vertical, 8)
            }
        }
        DiplomacyTraitList(traits: race.racialTraits).padding(.top, 14)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack { Text(label); Spacer(); Text(value).font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text) }
            .frame(height: 30).padding(.trailing, 14)
            .overlay(alignment: .bottom) { Rectangle().fill(Moo.lineRow).frame(height: 1) }
    }
}

/// Rasgos raciales con su ícono del juego, en dos columnas; la descripción va en el tooltip.
struct DiplomacyTraitList: View {
    let traits: [DiplomacyRacialTraitDto]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MooLabel("Racial traits")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 6) {
                ForEach(traits) { t in
                    HStack(spacing: 8) {
                        GameAssetImage(AssetCatalog.shared.image(relativePath: t.icon), fallback: "sparkle").frame(width: 22, height: 22)
                        // El nombre de algunos rasgos es solo «+50%»: ahí la frase es la descripción
                        Text(t.name.hasSuffix("%") ? t.description : t.name)
                            .font(Moo.body(13)).foregroundStyle(Moo.text).lineLimit(2)
                    }
                    .mooTip(t.name, t.description)
                }
            }
        }
    }
}
