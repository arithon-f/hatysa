import SwiftUI

struct DiplomacyOverviewDto: Codable {
    let localCivId: Int
    let races: [DiplomacyRaceDto]
    let localRepulsive: Bool?
}

struct DiplomacyRaceDto: Codable, Identifiable {
    var id: Int { civId }
    let civId: Int
    let name: String
    let raceKey: String
    let raceAssetFolder: String
    let colorHex: String
    let logoPath: String
    let thumbnailPath: String
    let bigPortraitPath: String
    let isLocal: Bool
    let isAlive: Bool
    let hasContact: Bool
    let canAudience: Bool
    let leaderName: String
    let capitalName: String
    let diplomaticStatus: String
    let diplomaticStatusLabel: String
    let disposition: Float
    let dispositionToneLabel: String
    let knownColoniesCount: Int
    let knownFleetsCount: Int
    let hasClassifiedInfo: Bool
    let totalPopulation: Int
    let totalMarines: Int
    let credits: Int
    let treatiesSummary: String
    let activeTreaties: [DiplomacyActiveTreatyDto]
    let racialTraits: [DiplomacyRacialTraitDto]
    let relations: [DiplomacyRelationEdgeDto]
    let canDeclareWar: Bool   // no durante una tregua
}

struct DiplomacyRacialTraitDto: Codable, Identifiable {
    var id: String { icon + name }
    let icon: String
    let name: String
    let description: String
}

struct DiplomacyActiveTreatyDto: Codable, Identifiable {
    var id: String { "\(dealId):\(typeKey):\(direction):\(parameterLegend)" }
    let dealId: Int
    let typeKey: String
    let name: String
    let description: String
    let icon: String
    let parameterLegend: String
    let isBreakable: Bool
    let breakLabel: String
    let direction: String
}

struct DiplomacyRelationEdgeDto: Codable, Identifiable {
    var id: Int { otherCivId }
    let otherCivId: Int
    let otherName: String
    let otherRaceFolder: String
    let otherColorHex: String
    let otherLogoPath: String
    let isKnownByLocal: Bool
    let relationCode: Int   // 0=none/unknown, 1=allied, 2=neutral, 3=war
}

struct DiplomacyAudienceStateDto: Codable {
    let targetCivId: Int
    let targetName: String
    let targetRaceFolder: String
    let targetColorHex: String
    let targetLogoPath: String
    let targetBigPortraitPath: String
    let leaderName: String
    let capitalName: String
    let knownColoniesCount: Int
    let knownFleetsCount: Int
    let hasClassifiedInfo: Bool
    let totalPopulation: Int
    let totalMarines: Int
    let targetCredits: Int
    let localCredits: Int
    let localName: String
    let localRaceFolder: String
    let localColorHex: String
    let localLogoPath: String
    let diplomaticStatus: String
    let diplomaticStatusLabel: String
    let disposition: Float
    let dispositionToneLabel: String
    let isAtWar: Bool
    let canDeclareWar: Bool
    let greetingText: String
    let activeTreaties: [DiplomacyActiveTreatyDto]
    let breakableTreaties: [DiplomacyActiveTreatyDto]
    let declarations: [DiplomacyDeclarationOptionDto]
    let offerOptions: [DiplomacyNegotiationOptionDto]
    let demandOptions: [DiplomacyNegotiationOptionDto]
    /// «Your race is Repulsive»: por qué faltan tratados en la mesa; vacío si no faltan.
    let repulsiveReason: String?
}

struct DiplomacyDeclarationOptionDto: Codable, Identifiable {
    var id: String { key }
    let key: String
    let label: String
    let description: String
    let available: Bool
    let unavailableReason: String
}

struct DiplomacyNegotiationOptionDto: Codable, Identifiable {
    var id: String { typeKey }
    let typeKey: String
    let label: String
    let description: String
    let icon: String
    let available: Bool
    let unavailableReason: String
    let isSymmetric: Bool
    let paramKind: String
    let maxAmount: Int
    let choices: [DiplomacyChoiceDto]
    let isUniqueInDeal: Bool?
}

struct DiplomacyChoiceDto: Codable, Identifiable, Hashable {
    let id: Int
    let label: String
    let caption: String?
    let kind: String?
}

struct DiplomacyAudienceActionResultDto: Codable {
    let accepted: Bool
    let responseText: String
    let audience: DiplomacyAudienceStateDto
    /// La IA cerró la audiencia (AUDIENCE_END_SESSION): solo queda despedirse.
    let hangUp: Bool?
}

// MARK: - Plazos, historial y razones de la disposición (diplomacy_civ_details / diplomacy_expiring_summary)

struct DiplomacyCivDetailsDto: Codable {
    let civId: Int
    let currentTurn: Int
    let activeTimers: [DiplomacyTimerDto]
    let dealHistory: [DiplomacyHistoryItemDto]
    let warLog: [DiplomacyWarLogDto]
    let dispositionReasons: [DispositionReasonDto]

    /// Plazo del tratado activo que corresponde a una fila de ActiveTreaties (mismo id que arma el servidor).
    func timer(for treaty: DiplomacyActiveTreatyDto) -> DiplomacyTimerDto? {
        activeTimers.first { $0.id.hasPrefix("\(treaty.dealId):\(treaty.typeKey):") }
    }
}

/// remainingTurns y expiresTurn valen -1 en los tratados indefinidos (no agresión, pacto defensivo, embajada...).
struct DiplomacyTimerDto: Codable, Identifiable {
    let id: String
    let label: String
    let category: String   // treaty | pact | ceasefire | tribute | deal
    let remainingTurns: Int
    let expiresTurn: Int
    let expiringSoon: Bool

    var isTimed: Bool { remainingTurns >= 0 && expiresTurn >= 0 }

    var expiryText: String {
        guard isTimed else { return "Permanent" }
        if remainingTurns <= 0 { return "Expires this turn (Turn \(expiresTurn))" }
        return "Expires in \(remainingTurns) turn\(remainingTurns == 1 ? "" : "s") (Turn \(expiresTurn))"
    }
}

struct DiplomacyHistoryItemDto: Codable, Identifiable {
    var id: String { "\(turnCreated):\(turnExpired):\(summary)" }
    let turnCreated: Int
    let turnExpired: Int
    let isActive: Bool
    let status: String?   // active | partial | completed | expired | broken | rejected | ended
    let summary: String
    let offeredByPlayer: [String]
    let offeredByOther: [String]
    let mutual: [String]?
}

struct DiplomacyWarLogDto: Codable {
    let turn: Int
    let event: String
    let isDeclaration: Bool
}

struct DispositionReasonDto: Codable {
    let label: String
    let value: Float
    let isPositive: Bool
}

struct DiplomacyExpiringSummaryDto: Codable, Identifiable {
    var id: Int { civId }
    let civId: Int
    let civName: String
    let soonestLabel: String
    let soonestRemainingTurns: Int
    let activeTimerCount: Int

    var expiringSoon: Bool { soonestRemainingTurns > 0 && soonestRemainingTurns <= 5 }
}

extension GameStore {
    func fetchDiplomacyCivDetails(civId: Int) async throws -> DiplomacyCivDetailsDto {
        try await client.call("diplomacy_civ_details", params: ["civId": civId])
    }

    func fetchDiplomacyExpiringSummary() async throws -> [DiplomacyExpiringSummaryDto] {
        try await client.call("diplomacy_expiring_summary")
    }
}

// MARK: - Piezas visuales compartidas de Diplomacia

extension DiplomacyActiveTreatyDto {
    /// Nombre para leer en una frase: «Non-aggression pact», «Their embassy». El juego llama «Accept X Embassy» a las embajadas.
    var shortName: String {
        guard typeKey != "accept_embassy" else { return direction == "giving" ? "Their embassy here" : "Your embassy there" }
        return Self.sentence(name)
    }

    static func sentence(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst().lowercased() }

    /// Tratados de una raza en pocas palabras: las dos embajadas son una sola cosa.
    static func summary(_ all: [DiplomacyActiveTreatyDto]) -> [String] {
        let embassies = all.filter { $0.typeKey == "accept_embassy" }
        let rest = all.filter { $0.typeKey != "accept_embassy" }.map(\.shortName)
        return rest + (embassies.count > 1 ? ["Embassies open"] : embassies.map(\.shortName))
    }
}

/// Barra de disposición, rojo a verde, con la marca blanca en el valor actual.
struct DiplomacyMoodBar: View {
    let disposition: Float   // 0...1
    var width: CGFloat = 170

    static let gradient = LinearGradient(colors: [Color(hex: "#DC1E1E"), Color(hex: "#E3D200"), Color(hex: "#3FC04C")],
                                         startPoint: .leading, endPoint: .trailing)

    static func tone(_ d: Float) -> Color { d < 0.4 ? Moo.warning : d < 0.6 ? Moo.textSoft : Moo.positive }

    var body: some View {
        MooStyle.bar.fill(Self.gradient)
            .frame(width: width, height: 6)
            .overlay(alignment: .leading) {
                MooStyle.bar.fill(.white).frame(width: 4, height: 14)
                    .overlay(MooStyle.bar.stroke(Moo.space, lineWidth: 1))
                    .offset(x: min(width - 4, max(0, CGFloat(disposition) * width - 2)))
            }
            .frame(height: 14)
    }
}

extension DispositionReasonDto {
    var text: String { label.hasSuffix(".") ? String(label.dropLast()) : label }
    /// Peso en palabras: el juego suma estas razones a una disposición de -1 a 1.
    var weight: String {
        let a = abs(value), word = isPositive ? "better" : "worse"
        return a < 0.05 ? "slightly " + word : (a < 0.2 ? word : "much " + word)
    }
}

/// Una razón de la disposición y hacia dónde la mueve.
struct DiplomacyReasonRow: View {
    let reason: DispositionReasonDto
    var weighted = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(reason.text).font(Moo.body(13)).foregroundStyle(Moo.text).lineLimit(weighted ? 2 : 1)
            Spacer(minLength: 0)
            Text(weighted ? reason.weight : (reason.isPositive ? "better" : "worse"))
                .font(Moo.body(13, weight: .bold)).foregroundStyle(reason.isPositive ? Moo.positive : Moo.danger).fixedSize()
        }
        .frame(minHeight: 26)
    }
}

/// Confirmación de guerra desde Races y desde la audiencia: qué tratados se acaban.
struct DiplomacyWarPopup: View {
    let raceName: String
    let treaties: [DiplomacyActiveTreatyDto]
    let onAnswer: (Bool) -> Void

    var body: some View {
        MooPopup(title: "Declare war on \(raceName.uppercased())?", headerFill: Moo.dangerWell, onCancel: { onAnswer(false) }) {
            if treaties.isEmpty {
                Text("You have no treaties with them.")
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("These treaties end:")
                    ForEach(DiplomacyActiveTreatyDto.summary(treaties), id: \.self) { Text($0 == "Embassies open" ? "Embassies" : $0).foregroundStyle(Moo.text) }
                }
            }
        } buttons: {
            MooButton("Cancel", key: .escape) { onAnswer(false) }
            MooButton("Declare war", .confirmDanger) { onAnswer(true) }
        }
    }
}
