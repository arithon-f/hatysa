import Foundation

// MARK: - Decisiones obligatorias del turno (MustResolve, RPC de GameSession.Pendientes.cs)

/// Notificación MustResolve todavía válida. `kind` es el modo de la barra NEXT TURN del SWF
/// (research, build, espionage, new_agent, upgrade, ship_upgrade); `label` ya viene localizado en mayúsculas.
struct PendingDecisionDto: Codable, Equatable, Identifiable {
    let id: Int
    let kind: String
    let label: String
    let title: String
    let description: String
    let priorityNumber: Int
    /// false para las que el original no pone en la barra (naves mejoradas), aunque bloqueen el turno.
    let button: Bool
    let colonyId: Int?
    let planetId: Int?
    let starId: Int?
    let spyId: Int?
    /// Investigación terminada con la rama sin elegir.
    let techKey: String?
}

/// turn_end: con decisiones pendientes el turno no avanza y `result` es nulo.
struct TurnEndDto: Decodable {
    let blocked: Bool
    let pending: [PendingDecisionDto]
    let result: EndTurnResult?
}

/// Modo de la barra NEXT TURN (SWFEmpireBottomBar.RefreshNextTurnButton, sin los estados de espera).
enum NextTurnMode: Equatable {
    case turn
    case idleFleet
    case decision(PendingDecisionDto)
}

/// Colonia que debe abrirse con el panel de construcción ya abierto (barra en «CHOOSE PRODUCTION»).
@MainActor private var colonyBuildRequest: Int?

extension GameStore {
    var pendingDecisions: [PendingDecisionDto] { snapshot?.pending ?? [] }

    /// Prioridad del original: flota ociosa en el turno 0, luego la primera decisión por priorityNumber
    /// (investigación 3, colonia 4, espía 5, desguace 10/11), luego flotas ociosas y al final NEXT TURN.
    /// Una flota ya mostrada en este turno no insiste: el motor permite terminar el turno con flotas ociosas.
    var nextTurnMode: NextTurnMode {
        let idle = !idleFleetsLeft.isEmpty
        if snapshot?.turn == 0 && idle { return .idleFleet }
        if let d = pendingDecisions.first(where: { $0.button }) { return .decision(d) }
        if idle { return .idleFleet }
        // Naves mejoradas: el original deja la barra en PLEASE WAIT; aquí la barra lleva a resolverla
        if let d = pendingDecisions.first { return .decision(d) }
        return .turn
    }

    /// Hay una ventana encima del mapa o el mapa no está: ni el bloque NEXT TURN ni Return terminan el turno.
    var turnBlocked: Bool {
        snapshot == nil || screen != .galaxy || menuRoute != nil || loadingOverlay != nil || !postTurnQueue.isEmpty
            || tactical != nil || tacticalChoice != nil || modalPopupOpen || fleetOrderPopup != nil || endGame != nil || colonizacion != nil
            || combat.targets != nil || combat.confirm != nil || combat.audience != nil || combat.blockedTravel != nil
            || GalaxySearchState.shared.isOpen || NewGamePickerCoordinator.shared.active != nil
    }

    /// Lo que dice el bloque NEXT TURN: la decisión obligatoria, la flota ociosa siguiente o el fin del turno.
    func nextThing() {
        guard !isBusy, !turnBlocked else { return }
        switch nextTurnMode {
        case .decision(let d): Task { await resolvePending(d) }
        case .idleFleet:
            AudioManager.shared.play("FLEET_ORDER")   // SWFEmpireBottomBar: «next unit»
            focusNextIdleFleet()
        case .turn: endTurnNow()
        }
    }

    /// ⇧Return: termina el turno aunque queden flotas ociosas (nunca salta una decisión obligatoria: turn_end la devuelve).
    func endTurnNow() {
        guard !isBusy, !turnBlocked else { return }
        if let d = pendingDecisions.first { Task { await resolvePending(d) }; return }
        armAutoTurn()
        Task { await endTurn() }
    }

    /// Las flotas ociosas que no se han mostrado en este turno, en el orden en que las recorre Return.
    var idleFleetsLeft: [FleetSummary] { (snapshot?.fleets ?? []).filter { $0.isIdle && !NewsState.shared.visitedFleets.contains($0.id) } }

    /// La siguiente flota ociosa: la elige y centra la cámara en ella.
    private func focusNextIdleFleet() {
        guard let fleet = idleFleetsLeft.first else { return }
        NewsState.shared.visitedFleets.insert(fleet.id)
        focusFleet(fleet)
    }

    /// Estrella de la capital; sin capital, la primera con colonia propia.
    var capitalStarId: Int? {
        snapshot?.map?.planets.first { $0.colony.map { $0.isOwn && $0.isCapital } ?? false }?.starId
            ?? snapshot?.stars.first { $0.hasPlayerColony }?.id
    }

    /// Abre la colonia con el panel de construcción ya abierto.
    func openColonyBuild(_ colonyId: Int) {
        colonyBuildRequest = colonyId
        open(.colony(colonyId))
    }

    /// Vuelve a pedir la lista (p. ej. al volver al mapa tras cambiar la cola de una colonia).
    func refreshPending() async {
        guard snapshot != nil else { return }
        let session = sessionGeneration
        guard let list: [PendingDecisionDto] = try? await client.call("turn_pending"),
              session == sessionGeneration else { return }
        snapshot?.pending = list
    }

    /// Clic en la barra con una decisión pendiente (SWFEmpireBottomBar.OnBtnNextTurnClick → NotificationClick).
    func resolvePending(_ d: PendingDecisionDto) async {
        switch d.kind {
        case "research":
            // Rama sin elegir: la pantalla de investigación terminada trae la selección de rama
            if d.techKey != nil { await openResearchCompleted() } else { open(.research) }
        case "build":
            if let cid = d.colonyId { openColonyBuild(cid) }
        case "espionage", "new_agent":
            openEspionage(focusSpyId: d.spyId)
        default:
            // Desguace y naves mejoradas se resuelven al verlos (los espías se resuelven en la pantalla de Espionaje)
            let session = sessionGeneration
            do {
                let list: [PendingDecisionDto] = try await client.call("pending_resolve", params: ["id": d.id])
                guard session == sessionGeneration else { return }
                snapshot?.pending = list
                statusBanner = d.description
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// La pantalla de colonia lo consulta al aparecer: true si debe abrir el panel de construcción.
    func consumeColonyBuildRequest(_ colonyId: Int) -> Bool {
        guard colonyBuildRequest == colonyId else { return false }
        colonyBuildRequest = nil
        return true
    }

    /// Fin de turno que respeta las decisiones pendientes (turn_end). nil = bloqueado; la barra ya muestra la primera.
    /// `force` usa end_turn, que no las mira (arnés endturn:N y herramientas).
    func requestEndTurn(force: Bool) async throws -> EndTurnResult? {
        if force {
            return try await client.call("end_turn", params: ["revealAll": revealAll])
        }
        let session = sessionGeneration
        let r: TurnEndDto = try await client.call("turn_end", params: ["revealAll": revealAll])
        if r.blocked, session == sessionGeneration {
            snapshot?.pending = r.pending
            statusBanner = r.pending.first.map { "\($0.title): \($0.description)" }
        }
        return r.result
    }
}
