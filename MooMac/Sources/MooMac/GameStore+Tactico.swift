import Foundation

// MARK: - Batalla dirigida por el jugador (RPC tactical_* de GameSession.Tactico.cs)
// Antes de cada batalla se ofrece dirigirla; el resultado entra por el mismo camino que `combat_attack` y `battle_retreat_answer`.

struct TacticalCheckDto: Decodable {
    let canCommand: Bool
    let reason: String?
    let battle: MpBattleDto?
    let odds: String?
}

/// Ataque del jugador que espera la elección: dirigir, resolver solo o desistir.
struct TacticalChoice {
    let params: [String: Any]
    let keepFleet: Int
    let battle: MpBattleDto?
    let odds: String?
    var antares: Bool { params["kind"] as? String == "antares" }
}

private struct TacticalStart: Decodable { let setup: TacticalSetup?; let outcome: TacticalOutcome? }

extension GameStore {
    /// Preguntar antes de cada batalla: hay con qué dibujarla y el jugador no eligió resolverlas siempre solas.
    var tacticalOffered: Bool { TacticalAssets.available && !MooPrefs.autoResolveBattles }

    /// El turno también se detiene por ataques a colonias con defensas, de los que no hay retirada.
    func syncTacticalConfig() async {
        struct Ack: Decodable { let offerDefenses: Bool }
        _ = try? await client.call("tactical_config", params: ["offerDefenses": tacticalOffered], as: Ack.self)
    }

    func canCommand(_ params: [String: Any]) async -> TacticalCheckDto? {
        guard tacticalOffered, let r: TacticalCheckDto = try? await client.call("tactical_check", params: params), r.canCommand else { return nil }
        return r
    }

    /// true = se abrió la elección y la orden espera la respuesta.
    func offerTactical(_ params: [String: Any], keepFleet: Int) async -> Bool {
        guard ["fleet", "defenses", "antares"].contains(params["kind"] as? String ?? ""), let r = await canCommand(params) else { return false }
        tacticalChoice = TacticalChoice(params: params, keepFleet: keepFleet, battle: r.battle, odds: r.odds)
        return true
    }

    func answerTactical(_ choice: TacticalChoice, command: Bool) async {
        tacticalChoice = nil
        if command { await startTactical(choice.params, source: .attack(params: choice.params, keepFleet: choice.keepFleet)) }
        else { await runCombatAttack(choice.params, keepFleet: choice.keepFleet) }
    }

    func startTactical(_ params: [String: Any], source: TacticalBattle.Source) async {
        guard tactical == nil, !tacticalStarting, !isBusy, !fleetOrderInFlight else { return }
        tacticalStarting = true
        defer { tacticalStarting = false }
        let session = sessionGeneration
        do {
            var all = params
            all["revealAll"] = revealAll
            all["admiralAi"] = true
            let r: TacticalStart = try await client.call("tactical_start", params: all)
            guard session == sessionGeneration else { return }
            if let o = r.outcome { await applyTactical(o, source: source); return }
            guard let setup = r.setup else { return }
            openTactical(TacticalBattle(setup: setup, feed: TacticalServerFeed(client: client, battleId: setup.battleId), source: source, captains: setup.frame.admiralAi))
        } catch {
            guard session == sessionGeneration else { return }
            errorMessage = error.localizedDescription
            releaseTurn(error, source)
        }
    }

    /// El turno falló al reanudarse: el ataque ya se peleó y su ventana no puede volver a preguntar.
    @discardableResult
    private func releaseTurn(_ error: Error, _ source: TacticalBattle.Source) -> Bool {
        guard turnDidNotFinish(error) else { return false }
        if case .retreat(let offer) = source { postTurnQueue.removeAll { $0.id == PostTurnItem.retreat(offer).id } }
        return true
    }

    private func openTactical(_ b: TacticalBattle) {
        b.onOutcome = { [weak self, weak b] o in Task { if let self, let b, self.tactical === b, !b.closing { b.closing = true; await self.applyTactical(o, source: b.source) } } }
        // El reloj no puede seguir: que el motor termine la batalla; si tampoco puede, se cierra y queda el aviso
        b.onFailure = { [weak self, weak b] e in Task {
            guard let self, let b, self.tactical === b else { return }
            self.errorMessage = e.localizedDescription
            if self.releaseTurn(e, b.source) { self.dropTactical() } else { await self.closeTactical(auto: true) }
        } }
        tacticalChoice = nil
        tactical = b
        b.opened()
    }

    /// «Let the captains finish» (`auto`) o Continue tras el final.
    func closeTactical(auto: Bool) async {
        guard let b = tactical, !b.closing else { return }
        guard case .recording = b.source else {
            b.closing = true
            do {
                let o: TacticalOutcome = try await client.call(auto ? "tactical_auto" : "tactical_finish", params: ["battleId": b.field.setup.battleId])
                guard tactical === b else { return }
                await applyTactical(o, source: b.source)
            } catch {
                guard tactical === b else { return }
                errorMessage = error.localizedDescription
                releaseTurn(error, b.source)
                dropTactical()
            }
            return
        }
        dropTactical()
    }

    /// Cierra la batalla sin resultado (otra partida, motor caído).
    func dropTactical() {
        tacticalChoice = nil
        tactical?.closed()
        tactical = nil
    }

    private func applyTactical(_ o: TacticalOutcome, source: TacticalBattle.Source) async {
        let b = tactical
        switch source {
        case .attack(let params, let keep):
            if let r = o.order { await applyFleetOrder(r, method: "combat_attack", params: params, fleetBefore: selectedFleetId, keepFleet: keep) }
        case .retreat(let offer):
            if let r = o.turn { await applyRetreatAnswer(offer, r) }
        case .recording: break
        }
        if tactical === b { dropTactical() }
        if o.aborted { statusBanner = "The battle could not go on, so your captains fought it for you." }
    }

    /// MOO_TACTICAL_RECORDING=<archivo>: abre una batalla grabada sobre la partida cargada (pruebas de dibujo).
    func openTacticalRecording() async {
        guard let path = ProcessInfo.processInfo.environment["MOO_TACTICAL_RECORDING"], tactical == nil else { return }
        do {
            let feed = try TacticalRecording(path: path)
            openTactical(TacticalBattle(setup: try await feed.setup(), feed: feed, source: .recording, captains: true))
        } catch { errorMessage = error.localizedDescription }
    }
}
