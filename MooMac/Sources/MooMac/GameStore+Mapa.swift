import Foundation

// MARK: - Ronda de jugabilidad: combates, investigación terminada, avisos y diplomacia (RPC de GameSession.Mapa.cs)

extension GameStore {
    /// Combates de un turno u orden: filas de la franja y, si costaron algo, la pantalla del resultado (GameStore+Eventos.swift).
    func receiveBattles(_ battles: [MpBattleDto], turn: Int, replace: Bool) {
        let notices = battles.map { BattleNotice(turn: turn, battle: $0) }
        battleNotices = replace ? notices.reversed() : notices.reversed() + battleNotices
        for b in battles { enqueueEvent(.battle(b)) }
        MapFX.shared.battles(battles)
        // En el fin de turno la lista se abre con la batalla propia, tenga o no pantalla
        if !replace { announceBattle(battles) } else if battles.contains(where: \.playerInvolved) { NewsState.shared.open = .news }
    }

    /// Batalla que el jugador ordenó o contestó y que no abre pantalla: el resultado se ve en la franja.
    func announceBattle(_ battles: [MpBattleDto]) {
        guard postTurnQueue.isEmpty, let b = battles.last(where: \.playerInvolved) else { return }
        NewsState.shared.open = .news
        AudioManager.shared.play(b.playerWon || b.bombed ? "SOUND_COMBAT_VICTORY" : "SOUND_COMBAT_DEFEAT")
    }

    /// Cierra la pantalla actual de la cola (DONE/BACK). Al cerrar una investigación, su aviso desaparece como en el juego.
    /// `id` es el de la pantalla que pidió cerrarse: un segundo clic (o uno tardío) no retira la pantalla siguiente.
    func dismissPostTurn(_ id: String) async {
        guard let first = postTurnQueue.first, first.id == id else { return }
        postTurnQueue.removeFirst()
        if case .research(let r) = first { await dismissNotification(r.notificationId) }
    }

    /// Agrega una pantalla a la cola si no está ya (un resultado repetido del servidor no la duplica).
    func enqueuePostTurn(_ item: PostTurnItem) {
        guard !postTurnQueue.contains(where: { $0.id == item.id }) else { return }
        postTurnQueue.append(item)
    }

    /// Abre el resultado de una batalla desde su aviso.
    func openBattle(_ b: MpBattleDto) { openByHand(.battle(b)) }

    /// Abre la pantalla de investigación terminada de un aviso (o de la más reciente si nil).
    func openResearchCompleted(notificationId: Int? = nil) async {
        // El servidor devuelve null si el aviso ya no existe (ServerClient lo trata como error): no hay nada que abrir
        let session = sessionGeneration
        guard let r: MpResearchCompletedDto = try? await client.call("research_completed", params: ["notificationId": notificationId ?? -1]),
              session == sessionGeneration else { return }
        openByHand(.research(r))
    }

    /// Elige la rama de un nodo ramificado (SWFResearchSelectBranch.SelectBranch) y refresca la pantalla.
    func selectResearchBranch(techKey: String, branch: Int, notificationId: Int) async {
        let session = sessionGeneration
        var r: MpResearchCompletedDto?
        do {
            r = try await client.call("research_select_branch", params: [
                "technologyKey": techKey, "branch": branch, "notificationId": notificationId
            ])
        } catch {
            // Rechazo o null: se vuelve a consultar el aviso para reconciliar (nil = ya no existe)
            errorMessage = error.localizedDescription
            r = try? await client.call("research_completed", params: ["notificationId": notificationId])
        }
        guard session == sessionGeneration else { return }
        if let i = postTurnQueue.firstIndex(where: { $0.id == "research:\(notificationId)" }) {
            if let r { postTurnQueue[i] = .research(r) } else { postTurnQueue.remove(at: i) }
        }
        await refreshGalaxy()
    }

    /// Quita un aviso del juego de la columna (X o al abrirlo).
    func dismissNotification(_ id: Int) async {
        let session = sessionGeneration
        do {
            let list: [NotificationDto] = try await client.call("notification_dismiss", params: ["id": id])
            guard session == sessionGeneration else { return }
            snapshot?.notifications = list
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// «What do you want for this?»: la IA responde aceptando, rearmando la mesa o rechazando.
    /// offers/demands: [["typeKey": String, "param": Int]].
    func requestDealFeedback(targetCivId: Int, offers: [[String: Any]], demands: [[String: Any]]) async throws -> MpFeedbackResult {
        try await client.call("diplomacy_request_feedback", params: [
            "targetCivId": targetCivId, "offers": offers, "demands": demands
        ])
    }

    /// Desguaza una estructura de la Space Factory (NodeDevelopment) en el mapa galáctico (SWFPlanetBuildingInfo).
    func scrapDevelopment(_ dev: MpDevelopmentDto) async {
        let session = sessionGeneration
        do {
            let snap: GalaxySnapshot = try await client.call("development_scrap", params: [
                "developmentId": dev.id,
                "nodeId": dev.nodeId,
                "structureKey": dev.structureKey,
                "revealAll": revealAll
            ])
            guard session == sessionGeneration else { return }
            AudioManager.shared.play("SCRAP_STRUCTURE")
            applySnapshot(snap, fitCamera: false)
            if let sid = selectedStarId {
                selectedStarDetail = try? await client.call("get_star_detail", params: ["starId": sid, "revealAll": revealAll])
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Datos del mapa de un planeta o de un sistema.
    func mapPlanet(_ id: Int) -> MpPlanetDto? { snapshot?.map?.planets.first { $0.id == id } }
    func mapSystem(_ starId: Int) -> MpSystemDto? { snapshot?.map?.systems.first { $0.starId == starId } }
}
