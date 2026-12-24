import SwiftUI

// Lo que la pantalla de planeta agrega sobre una colonia ajena: cifras y edificios con flota en órbita o un espía
// infiltrado (SWFPlanet), y el protector y la inversión de un mundo independiente (SWFIndependentPlanet).

struct PlanetIntelDto: Codable {
    /// "fleet" | "spy" | "all"
    let source: String
    let population: Int
    let maxPopulation: Int
    let netCredits: Int
    let marinesCount: Int
    let marinesCapacity: Int
    let securityLevel: Int
    let moralePercent: Int
    let pollution: Int
    let pollutionCapacity: Int
    let pollutionNetPerTurn: Int
    let pollutionCleaned: Int?
    let researchPoints: Int
    let researchName: String
    let researchTurns: Int
    let researchProgress: Float
    let researchProjectedProgress: Float
    let foodNetDelta: Int
    let foodGrowthTurns: Int
    let foodGrowthProgress: Float
    let foodGrowthProjectedProgress: Float
    let productionPoints: Int
    let structures: [ColonyStructureDto]
    let events: [ColonyEventDto]
}

struct PlanetMinorDto: Codable {
    struct Influence: Codable, Identifiable {
        var id: String { name }
        let name: String
        let yours: Bool
        let protectors: Bool
    }
    let className: String
    let protector: PlanetViewOwnerDto?
    let isProtector: Bool
    /// Atacaste este mundo: ya no acepta tu protección.
    let refuses: Bool
    let blockaded: Bool
    let influence: [Influence]
    let level: Int
    let maxLevel: Int
    let bonusKind: String
    let bonus: Float
    let nextBonus: Float
    let investCost: Int
    let canInvest: Bool
    let canAfford: Bool
}

extension GameStore {
    /// INVEST (SWFIndependentPlanet.OnInvestClicked): sube un nivel y devuelve la vista actualizada.
    func investInMinor(_ planetId: Int) async throws -> PlanetViewDto {
        let v: PlanetViewDto = try await client.call("minor_invest", params: ["planetId": planetId])
        await refreshGalaxy()   // los créditos de la barra superior
        return v
    }
}

/// Cifras de la cabecera con inteligencia, en el orden de la colonia propia.
struct PlanetIntelMetrics: View {
    let intel: PlanetIntelDto

    var body: some View {
        ColonyMetric(icon: ColonyIcon.image(ColonyIcon.population), value: "\(intel.population) / \(intel.maxPopulation)", caption: intel.population >= intel.maxPopulation ? "full" : "population")
        ColonyMetric(icon: ColonyIcon.image(ColonyIcon.credits), value: Moo.signed(intel.netCredits), caption: "credits", color: intel.netCredits < 0 ? Moo.danger : Moo.text)
        ColonyMetric(icon: ColonyIcon.image(ColonyIcon.marines), value: "\(intel.marinesCount) / \(intel.marinesCapacity)", caption: "marines")
        ColonyMetric(icon: ColonyIcon.image(ColonyIcon.security), value: "Level \(intel.securityLevel)", caption: "security")
        ColonyMetric(icon: ColonyIcon.image(ColonyIcon.morale), value: "\(intel.moralePercent)%", caption: "morale", color: intel.moralePercent < 0 ? Moo.danger : Moo.text)
        ColonyMetric(icon: ColonyIcon.image(ColonyIcon.pollution), value: "\(Moo.num(intel.pollution)) / \(Moo.num(intel.pollutionCapacity))",
                     caption: ColonyText.pollution(net: intel.pollutionNetPerTurn, cleaned: intel.pollutionCleaned),
                     captionColor: intel.pollutionNetPerTurn > 0 ? Moo.warning : Moo.textDim)
        ForEach(intel.events) { ColonyEventBadge(event: $0) }
    }
}

struct PlanetOutputPanel: View {
    let intel: PlanetIntelDto

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            MooLabel("Output")
            row(ColonyJob.all[0], intel.researchPoints,
                intel.researchName.isEmpty ? "No research" : intel.researchName + (intel.researchTurns > 0 ? ", \(ColonyText.turns(intel.researchTurns))" : ""),
                intel.researchProgress, intel.researchProjectedProgress)
            row(ColonyJob.all[1], intel.foodNetDelta, ColonyText.growth(turns: intel.foodGrowthTurns, full: intel.population >= intel.maxPopulation),
                intel.foodGrowthProgress, intel.foodGrowthProjectedProgress)
            row(ColonyJob.all[2], intel.productionPoints)
        }
        .padding(14)
        .frame(width: 276, alignment: .leading)
        .mooPanel(overArt: true)
    }

    private func row(_ job: ColonyJob, _ total: Int, _ line: String? = nil, _ now: Float = 0, _ next: Float = 0) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                ColonyResourceIcon(job.icon, size: 24)
                Text(Moo.signed(total)).font(Moo.body(20, weight: .bold)).foregroundStyle(total < 0 ? Moo.danger : job.color)
                MooLabel(job.name)
            }
            if let line {
                Text(line).font(Moo.body(13)).foregroundStyle(Moo.textSoft).fixedSize(horizontal: false, vertical: true)
                ColonyBar(value: now, next: next, color: job.color)
            }
        }
    }
}

struct PlanetBuildingsPanel: View {
    let structures: [ColonyStructureDto]
    static let columns = 3, columnWidth: CGFloat = 257

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                MooLabel("Buildings")
                Spacer()
                Text(Moo.num(structures.count)).font(Moo.body(13)).foregroundStyle(Moo.textDim)
            }
            if structures.isEmpty {
                Text("No buildings").font(Moo.body(13)).foregroundStyle(Moo.textDim)
            } else {
                // Por columnas, para leer la lista de arriba abajo
                let rows = (structures.count + Self.columns - 1) / Self.columns
                HStack(alignment: .top, spacing: 0) {
                    ForEach(0..<Self.columns, id: \.self) { c in
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(structures.dropFirst(c * rows).prefix(rows)) { building($0) }
                        }
                        .frame(width: Self.columnWidth, alignment: .leading)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: Self.columnWidth * CGFloat(Self.columns) + 28, alignment: .leading)
        .mooPanel(overArt: true)
    }

    private func building(_ s: ColonyStructureDto) -> some View {
        HStack(spacing: 8) {
            GameAssetImage(AssetCatalog.shared.image(relativePath: s.icon), fallback: "building.2").frame(width: 26, height: 22)
            Text(s.name).font(Moo.body(13)).foregroundStyle(Moo.text).lineLimit(1).minimumScaleFactor(0.85)
        }
        .frame(width: Self.columnWidth - 8, height: 28, alignment: .leading)
        .contentShape(Rectangle())
        .mooTip {
            MooTipData(title: s.name, lines: [BarraLineaDto(indent: 0, left: [MpRunDto(text: s.description, color: nil, icon: nil)], center: [], right: [], separator: false)], width: 320)
        }
    }
}

struct PlanetMinorPanel: View {
    let minor: PlanetMinorDto
    let sending: Bool
    let onInvest: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                MooLabel("Minor civilization").padding(.bottom, 2)
                row("Class", minor.className)
                row("Protector", minor.isProtector ? "You" : minor.protector?.raceName ?? "None", color: minor.protector.map { Moo.race($0.colorHex) } ?? Moo.text)
                row("Investment level", "\(minor.level) of \(minor.maxLevel)")
            }
            note("Each protector colony in this system gains \(amount(minor.bonus)) per turn"
                 + (minor.blockaded ? ", suspended during a blockade." : "."), minor.blockaded ? Moo.warning : Moo.textSoft)
            Rectangle().fill(Moo.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 0) {
                    MooCaps("Influence in this system")
                    Spacer()
                    MooCaps("You").frame(width: 70)
                    if other { MooCaps(minor.protector!.raceName).frame(width: 90) }
                }
                ForEach(minor.influence) { i in
                    HStack(spacing: 0) {
                        Text(i.name).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                        Spacer()
                        mark(i.yours).frame(width: 70)
                        if other { mark(i.protectors).frame(width: 90) }
                    }
                }
            }
            note(minor.refuses ? "You attacked this planet. It will never accept your protection."
                               : "The empire with the most influence and a colony here is the protector. Ties have no protector.",
                 minor.refuses ? Moo.danger : Moo.textSoft)
            Rectangle().fill(Moo.line).frame(height: 1)
            if minor.level >= minor.maxLevel {
                note("Maximum investment level reached.")
            } else {
                HStack(spacing: 12) {
                    note("Level \(minor.level + 1) raises it to \(amount(minor.nextBonus)).\(reason.map { " " + $0 } ?? "")")
                    Spacer(minLength: 0)
                    MooButton("Invest \(Moo.num(minor.investCost)) BC", .buy, action: onInvest)
                        .disabled(sending || !minor.canInvest || !minor.canAfford)
                        .fixedSize()
                }
            }
        }
        .padding(14)
        .frame(width: 440, alignment: .leading)
        .mooPanel(overArt: true)
    }

    private var other: Bool { minor.protector != nil && !minor.isProtector }

    /// Por qué INVEST está apagado.
    private var reason: String? {
        if !minor.isProtector { return "Only the protector can invest." }
        if minor.blockaded { return "You cannot invest during a blockade." }
        return minor.canAfford ? nil : "You do not have enough credits."
    }

    private func amount(_ v: Float) -> String { "\(Moo.signed(Double(v), decimals: 1)) \(minor.bonusKind)" }

    private func note(_ text: String, _ color: Color = Moo.textSoft) -> some View {
        Text(text).font(Moo.body(13)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    private func mark(_ on: Bool) -> some View {
        Image(systemName: on ? "checkmark" : "minus").font(.system(size: 11, weight: .bold)).foregroundStyle(on ? Moo.accent : Moo.textOff)
    }

    private func row(_ label: String, _ value: String, color: Color = Moo.text) -> some View {
        HStack {
            Text(label).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
            Spacer()
            Text(value).font(Moo.body(13)).foregroundStyle(color)
        }
    }
}
