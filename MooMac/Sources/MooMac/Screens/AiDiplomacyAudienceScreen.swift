import SwiftUI

// MARK: - Audiencia que inicia la IA después del turno (GameStore+DiploIA.swift)
// Propuesta: qué dan, qué piden y qué significa, con DECLINE / COUNTER / ACCEPT; luego la reacción del líder y GOODBYE.
// Declaración de guerra y audiencias simples: el diálogo del líder y solo GOODBYE.

struct AiDiplomacyAudienceScreen: View {
    @ObservedObject var store: GameStore
    let diplo: AiDiplomacyDto
    @State private var answered = false
    /// GOODBYE en curso: el bloqueo se toma antes de crear la Task para que un doble clic no cierre dos veces.
    @State private var closing = false

    var body: some View {
        DiplomacyAudienceView(
            store: store,
            targetCivId: diplo.civId,
            onClose: {
                guard !closing else { return }
                closing = true
                Task {
                    defer { closing = false }
                    await store.finishAiDiplomacy(diplo, answered: answered)
                }
            },
            initialDialog: diplo.dialogText,
            notice: diplo.needsResponse || diplo.description.isEmpty ? nil : diplo.description,
            exitOnly: !diplo.needsResponse,
            aiProposal: diplo.needsResponse ? diplo : nil,
            onAiAnswer: { mark(await store.answerAiDiplomacy(diplo, accept: $0)) },
            onAiCounter: { mark(await store.counterAiDiplomacy(diplo, draft: $0)) }
        )
        .background(Color.black)
    }

    private func mark(_ res: AiDiplomacyAnswerDto?) -> AiDiplomacyAnswerDto? {
        if res != nil { answered = true }
        return res
    }
}

// MARK: - La propuesta en palabras

extension AiDiplomacyDto {
    /// «We offer FUSION DRIVE for 200 BC.» Lo que no es una cosa que se entrega (embajadas, guerras, avisos) va en su propia frase.
    func sentences(_ aud: DiplomacyAudienceStateDto?) -> [String] {
        let options = (aud?.offerOptions ?? []) + (aud?.demandOptions ?? [])
        func title(_ i: AiDiplomacyItemDto) -> String {
            let choice = options.lazy.filter { $0.typeKey == i.typeKey }.flatMap(\.choices).first { $0.id == i.param }?.label
            let legend = i.legend.components(separatedBy: " : ").first ?? ""   // «Class I Shield : TL3»
            return (choice ?? (legend.isEmpty || Int(legend) != nil ? i.label : legend)).uppercased()
        }
        let verbs: Set<String> = ["accept_embassy", "offensive_pact", "settlement_warning", "espionage_warning"]
        func signed(_ i: AiDiplomacyItemDto) -> Bool { i.symmetric == true }
        func nouns(_ list: [AiDiplomacyItemDto]) -> String {
            TradeSpeech.join(list.filter { !verbs.contains($0.typeKey) && !signed($0) }.map { TradeSpeech.noun(TradePick(typeKey: $0.typeKey, param: $0.param), title($0)) })
        }
        var out: [String] = []
        let both = (offer + demand).filter(signed).map { TradeSpeech.article(title($0)) }
        if !both.isEmpty { out.append("We propose \(TradeSpeech.join(both)).") }
        switch (nouns(offer), nouns(demand)) {
        case ("", ""): break
        case (let a, ""): out.append(proposalType == "GIFT" ? "We give you \(a)." : "We offer \(a).")
        case ("", let b): out.append("We want \(b).")
        case (let a, let b): out.append("We offer \(a) for \(b).")
        }
        for i in offer {
            if i.typeKey == "accept_embassy" { out.append("We accept your embassy.") }
            if i.typeKey == "offensive_pact" { out.append("We will declare war on \(title(i)).") }
        }
        for i in demand {
            switch i.typeKey {
            case "accept_embassy": out.append("Accept our embassy.")
            case "offensive_pact": out.append("We want you to declare war on \(title(i)).")
            case "settlement_warning": out.append("Stop colonizing close to us.")
            case "espionage_warning": out.append("Stop spying on us.")
            default: break
            }
        }
        return out
    }

    /// Lo que cambia para el jugador: qué hace lo que ofrecen y cuánto tiene de lo que piden.
    func meaning(_ aud: DiplomacyAudienceStateDto) -> String {
        let plain: Set<String> = ["credits_payment", "long_term_payment", "settlement_warning", "espionage_warning", "offensive_pact"]
        var out = (offer + demand.filter { $0.typeKey != "tech_app_trade" }).filter { !plain.contains($0.typeKey) && !$0.description.isEmpty }.map(\.description)
        if demand.contains(where: { $0.typeKey == "credits_payment" || $0.typeKey == "long_term_payment" }) { out.append("You have \(Moo.num(aud.localCredits)) BC.") }
        if demand.contains(where: { $0.typeKey.hasSuffix("_warning") }) { out.append("Declining will hurt relations with them.") }
        return out.map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " ")
    }
}
