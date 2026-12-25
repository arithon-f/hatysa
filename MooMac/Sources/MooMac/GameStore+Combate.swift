import Foundation

// MARK: - Combate: elección de blanco, aviso de guerra, audiencia de reacción y probabilidad de victoria
// (RPC de GameSession.Combate.cs). El combate sigue resolviéndose en automático en el servidor.

extension GameStore {
    /// Botón ATTACK: pide los blancos del lugar y abre la ventana de ataque, también con uno solo. Si solo queda la colonia y no hay
    /// nada que avisar, va directo al asalto. antares: la batalla del portal.
    func openCombatTargets(fleetId: Int, antares: Bool = false) async {
        do {
            var dto: CombatTargetsDto = try await client.call("combat_targets", params: [
                "fleetId": fleetId, "shipIds": fleetShipSelection, "antares": antares
            ])
            guard selectedFleetId == fleetId else { return }
            let colony = dto.targets.filter { ["bombard", "invade", "mind", "destroy"].contains($0.kind) }
            if let t = colony.first(where: \.enabled) ?? colony.first {
                // Una mina, un portal de salto o una base no tienen a quién invadir
                let dev = snapshot?.map?.developments?.first { $0.nodeId == t.planetId }
                let label = t.ownerRaceFolder == "SPACE_PIRATE" ? "Bombard the pirate base" : dev.map { "Bombard the \($0.name)" } ?? "Bombard or invade \(mapPlanet(t.planetId ?? -1)?.name ?? "the colony")"
                let one = CombatTargetDto(kind: "assault", targetFleetId: nil, planetId: t.planetId, targetCivId: t.targetCivId, label: label, ownerName: t.ownerName, ownerColorHex: t.ownerColorHex,
                                          ownerRaceFolder: t.ownerRaceFolder, enabled: t.enabled, reason: t.reason, victoryChances: -1, war: t.war, assault: t.assault, detail: nil)
                // Lo del planeta va antes que las naves (el servidor ya pone primero las defensas)
                let rest = dto.targets.filter { !colony.contains($0) }
                dto = CombatTargetsDto(fleetId: dto.fleetId, title: dto.title, targets: one.enabled ? [one] + rest : rest + [one], ships: dto.ships)
                if dto.targets.count == 1, one.enabled, one.war == nil, let a = await assault(fleetId: fleetId) { openAssault(a); return }
            }
            if dto.targets.isEmpty {
                errorMessage = "There is nothing to attack here."
            } else {
                combat.targets = dto
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Botón de la ventana de ataque, que ya mostró el aviso que corresponde (war).
    func chooseCombatTarget(_ target: CombatTargetDto, fleetId: Int) {
        combat.targets = nil
        let order = CombatOrder(fleetId: fleetId, shipIds: fleetShipSelection, targetCivId: target.targetCivId, kind: target.kind,
                                targetFleetId: target.targetFleetId, war: target.war)
        Task { await confirmCombatOrder(order) }
    }

    /// Respuesta al popup de bloquear a un imperio en paz.
    func answerCombatConfirm(_ accepted: Bool) async {
        guard let order = combat.confirm else { return }
        combat.confirm = nil
        if accepted { await confirmCombatOrder(order) }
    }

    /// Con guerra: se declara, aparece la audiencia y la orden sigue al cerrarla.
    private func confirmCombatOrder(_ order: CombatOrder) async {
        guard let war = order.war, war.declaresWar else {
            await executeCombatOrder(order)
            return
        }
        do {
            let res: CombatWarResult = try await client.call("combat_declare_war", params: ["targetCivId": order.targetCivId])
            combat.audience = CombatAudienceRequest(civId: res.civId, responseText: res.responseText,
                                                    notice: res.notice.isEmpty ? war.notice : res.notice,
                                                    order: order)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Muestra el diálogo modal en juego cuando una ruta está bloqueada (wormhole inestable, bloqueo, etc.).
    func showBlockedTravelDialog(_ dialog: TravelBlockedDialogDto) {
        combat.blockedTravel = dialog
        AudioManager.shared.play("NOTIFICATION_NEGATIVE")
    }

    func closeBlockedTravelDialog() {
        combat.blockedTravel = nil
    }

    /// GOODBYE en la audiencia de reacción: ahora sí se cumple la orden.
    func closeCombatAudience() async {
        guard let req = combat.audience else { return }
        combat.audience = nil
        await executeCombatOrder(req.order)
    }

    private func executeCombatOrder(_ order: CombatOrder) async {
        combat.compare = nil
        if ["blockade", "block", "guard"].contains(order.kind) {
            await runFleetOrder("fleet_action", ["fleetId": order.fleetId, "action": order.kind, "shipIds": order.shipIds, "revealAll": revealAll])
            return
        }
        if order.kind == "assault" {
            if let a = await assault(fleetId: order.fleetId) { openAssault(a) } else { errorMessage = "This fleet can't attack here right now." }
            return
        }
        var params: [String: Any] = ["fleetId": order.fleetId, "shipIds": order.shipIds, "kind": order.kind, "revealAll": revealAll]
        if let tf = order.targetFleetId { params["targetFleetId"] = tf }
        if await offerTactical(params, keepFleet: order.fleetId) { return }   // dirigirla o resolverla sola (GameStore+Tactico.swift)
        await runCombatAttack(params, keepFleet: order.fleetId)
    }

    /// El motor pelea la batalla en automático.
    func runCombatAttack(_ params: [String: Any], keepFleet: Int) async {
        if params["kind"] as? String == "antares" { statusBanner = "The battle at Antares has begun." }   // la simulación tarda unos segundos
        await runFleetOrder("combat_attack", params, keepFleet: keepFleet)
    }

    /// Hover sobre una flota o un planeta (GalaxyMetalView): con una flota propia elegida, compara fuerzas (SWFFleetCompare).
    func updateCombatHover(fleetId: Int?, planetId: Int?) async {
        guard let fc = fleetControl, fc.isPlayerOwned, let fid = selectedFleetId, fc.fleetId == fid, combat.audience == nil else {
            if combat.compare != nil || combat.hoverFleetId != nil || combat.hoverPlanetId != nil {
                combat.compare = nil; combat.hoverFleetId = nil; combat.hoverPlanetId = nil
            }
            return
        }
        // Solo flotas ajenas y colonias ajenas
        let enemyFleet = fleetId.flatMap { id in snapshot?.fleets.first { $0.id == id && !$0.isPlayerOwned } }?.id
        let enemyPlanet = enemyFleet == nil ? planetId.flatMap { id -> Int? in
            guard let col = mapPlanet(id)?.colony, !col.isOwn else { return nil }
            return id
        } : nil
        guard enemyFleet != combat.hoverFleetId || enemyPlanet != combat.hoverPlanetId else { return }
        combat.hoverFleetId = enemyFleet
        combat.hoverPlanetId = enemyPlanet
        guard enemyFleet != nil || enemyPlanet != nil else {
            combat.compare = nil
            return
        }
        var params: [String: Any] = ["fleetId": fid, "shipIds": fleetShipSelection]
        if let f = enemyFleet { params["targetFleetId"] = f }
        if let p = enemyPlanet { params["planetId"] = p }
        do {
            let dto: VictoryChanceDto = try await client.call("combat_compare", params: params)
            guard combat.hoverFleetId == enemyFleet, combat.hoverPlanetId == enemyPlanet, selectedFleetId == fid else { return }
            combat.compare = dto
        } catch {
            if combat.hoverFleetId == enemyFleet, combat.hoverPlanetId == enemyPlanet { combat.compare = nil }
        }
    }
}
