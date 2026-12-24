import Foundation

// MARK: - Diplomacia que inicia la IA (GameSession.DiploIA.cs)
// El fin de turno se pausa cuando una IA le propone algo al jugador; la audiencia se encola en postTurnQueue y la
// respuesta (ai_diplomacy_respond) reanuda la etapa IA y devuelve el fin de turno completo.

/// Ítem del trato propuesto por la IA. side: "offer" (lo que entrega la IA) o "demand" (lo que pide al jugador).
struct AiDiplomacyItemDto: Codable, Hashable {
    let side: String
    let typeKey: String
    let param: Int
    let label: String
    let legend: String
    let description: String
    let icon: String
    /// Tratado que firman ambos.
    let symmetric: Bool?
}

/// Audiencia que inicia la IA. kind: "proposal" (espera respuesta), "war_declaration" o "simple" (solo GOODBYE).
struct AiDiplomacyDto: Codable, Identifiable, Hashable {
    let id: Int
    let kind: String
    let civId: Int
    let civName: String
    let leaderName: String
    let proposalType: String
    let eventKey: String
    let dialogText: String
    let description: String
    let needsResponse: Bool
    let offer: [AiDiplomacyItemDto]
    let demand: [AiDiplomacyItemDto]
    /// El jugador puede responder con otro trato (ai_diplomacy_counter).
    let canCounter: Bool?
}

/// Respuesta de ai_diplomacy_respond: reacción del líder, audiencia al día y el fin de turno.
struct AiDiplomacyAnswerDto: Decodable {
    let id: Int
    let accepted: Bool
    let reactionText: String
    let audience: DiplomacyAudienceStateDto?
    let result: EndTurnResult
}

/// Respuesta en curso: un doble clic no responde dos veces ni aplica dos veces el resultado.
@MainActor private var aiDiplomacyAnswerInFlight = false

extension GameStore {
    /// Acepta o rechaza la propuesta de la IA y aplica el fin de turno que devuelve el servidor.
    /// Si la respuesta se pierde, repetirla es seguro: el servidor devuelve el mismo resultado (GameSession.DiploIA.cs).
    func answerAiDiplomacy(_ diplo: AiDiplomacyDto, accept: Bool) async -> AiDiplomacyAnswerDto? {
        await resolveAiDiplomacy("ai_diplomacy_respond", ["id": diplo.id, "accept": accept])
    }

    /// Contraoferta: si la aceptan, su propuesta queda retirada; si no, cuenta como rechazada.
    func counterAiDiplomacy(_ diplo: AiDiplomacyDto, draft: TradeDraft) async -> AiDiplomacyAnswerDto? {
        await resolveAiDiplomacy("ai_diplomacy_counter", ["id": diplo.id, "offers": TradeDraft.payload(draft.give), "demands": TradeDraft.payload(draft.get)])
    }

    /// La respuesta llegó, pero el resto del turno falló (GameSession.Fallos.cs): la ventana se cierra para poder pulsar Next Turn.
    func turnDidNotFinish(_ error: Error) -> Bool { error.localizedDescription.hasPrefix("The last turn did not finish.") }

    private func resolveAiDiplomacy(_ method: String, _ params: [String: Any]) async -> AiDiplomacyAnswerDto? {
        guard !aiDiplomacyAnswerInFlight else { return nil }
        aiDiplomacyAnswerInFlight = true
        defer { aiDiplomacyAnswerInFlight = false }
        let session = sessionGeneration
        do {
            let res: AiDiplomacyAnswerDto = try await client.call(method, params: params.merging(["revealAll": revealAll]) { $1 })
            guard session == sessionGeneration else { return nil }
            await applyAiDiplomacyTurn(res.result)
            return res
        } catch {
            errorMessage = error.localizedDescription
            if session == sessionGeneration, turnDidNotFinish(error) {
                postTurnQueue.removeAll { if case .aiDiplomacy(let d) = $0 { d.id == params["id"] as? Int } else { false } }
            }
            return nil
        }
    }

    /// Cierra la audiencia. Una propuesta sin responder no se cierra: nada equivale a rechazarla por descuido.
    func finishAiDiplomacy(_ diplo: AiDiplomacyDto, answered: Bool) async {
        guard answered || !diplo.needsResponse else { return }
        postTurnQueue.removeAll {
            if case .aiDiplomacy(let d) = $0 { return d.id == diplo.id }
            return false
        }
        await revisarColonizaciones()   // el servidor las retenía durante la propuesta (GameStore+Colonizar.swift)
    }

    /// Igual que endTurn al recibir el resultado: las pantallas nuevas van detrás de la audiencia actual.
    func applyAiDiplomacyTurn(_ res: EndTurnResult) async {
        lastTurnElapsedMs = res.elapsedMs
        applySnapshot(res.snapshot, fitCamera: false)
        lastCombats = res.combats
        if let events = res.galaxyEvents, !events.isEmpty {
            galaxyEvents = events
            galaxyEventsToken += 1
        }
        queueTurnEvents(res)   // GameStore+Eventos.swift
        receiveEndGame(res.endGame, destroyed: res.civsDestroyed)   // GameStore+FinPartida.swift
        if let sid = selectedStarId {
            selectedStarDetail = try? await client.call("get_star_detail", params: ["starId": sid, "revealAll": revealAll])
        }
        if let cid = selectedColonyDetail?.id {
            selectedColonyDetail = try? await client.call("get_colony_detail", params: ["colonyId": cid])
        }
    }
}
