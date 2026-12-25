import Foundation

// MARK: - Ataque de la IA a una flota propia que puede retirarse (GameSession.Retirada.cs)
// El fin de turno queda en pausa; battle_retreat_answer pelea la batalla (con retirada o sin ella) y devuelve el resto del turno.

struct RetreatOfferDto: Codable, Identifiable {
    let id: Int
    let battle: MpBattleDto
    /// Palabra del juego para la probabilidad («Bad», «Balanced», «Excellent»…).
    let odds: String
    /// nil: hay varias salidas y el juego elige una al azar.
    let destination: String?
    let turns: Int
    /// false: ataque a una colonia con defensas, del que no hay retirada (solo si se ofrece dirigirlo).
    let canRetreat: Bool?
    /// La colonia atacada tiene defensas en órbita.
    let defenses: Bool?
}

@MainActor private var retreatAnswerInFlight = false

extension GameStore {
    /// Si la respuesta se pierde, repetirla es seguro: el servidor devuelve el mismo resultado.
    func answerRetreat(_ offer: RetreatOfferDto, retreat: Bool) async {
        guard !retreatAnswerInFlight else { return }
        retreatAnswerInFlight = true
        defer { retreatAnswerInFlight = false }
        let session = sessionGeneration
        do {
            let res: EndTurnResult = try await client.call("battle_retreat_answer", params: ["id": offer.id, "retreat": retreat, "revealAll": revealAll])
            guard session == sessionGeneration else { return }
            await applyRetreatAnswer(offer, res)
        } catch {
            guard session == sessionGeneration else { return }
            errorMessage = error.localizedDescription
            if turnDidNotFinish(error) { postTurnQueue.removeAll { $0.id == PostTurnItem.retreat(offer).id } }
        }
    }

    /// El resto del turno tras la batalla, automática o dirigida.
    func applyRetreatAnswer(_ offer: RetreatOfferDto, _ res: EndTurnResult) async {
        await applyAiDiplomacyTurn(res)
        postTurnQueue.removeAll { $0.id == PostTurnItem.retreat(offer).id }
        announceBattle(res.battles ?? [])
        await revisarColonizaciones()
    }
}
