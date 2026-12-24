import Foundation

// MARK: - Barra superior: tooltips del original, clic a su pantalla y turno automático
// (RPC topbar_tooltips y autoturn_check de GameSession.Barra.cs)

/// Línea de un tooltip de la barra: izquierda, centro y derecha con su sangría (TooltipData.PushLine/PushFullLine).
struct BarraLineaDto: Codable, Hashable {
    let indent: Int
    let left: [MpRunDto]
    let center: [MpRunDto]
    let right: [MpRunDto]
    let separator: Bool
}

private struct AutoTurnCheckDto: Decodable {
    let stop: Bool
    let reason: String?
}

/// A qué pantalla lleva cada dato de la barra (el original no lo hace; es una mejora).
enum BarraDato: String {
    case economy        // créditos → Empire (finanzas)
    case commandPoints  // puntos de mando → panel de flotas
    case security       // nivel de seguridad → Espionage
    case research       // investigación → Research
}

extension GameStore {
    /// RESEARCH COMPLETE con una rama por elegir.
    var branchPending: Bool {
        if case .research(let r)? = postTurnQueue.first { return r.needsBranchSelection && !r.branchChoices.isEmpty }
        return false
    }

    /// La barra queda visible sobre RESEARCH COMPLETE: abrir algo desde ella cierra primero esa pantalla.
    func fromTopBar(_ action: @escaping (GameStore) -> Void) {
        guard !branchPending else { return }
        GalaxySearchState.shared.close()
        guard let front = postTurnQueue.first else { return action(self) }
        Task { await dismissPostTurn(front.id); if postTurnQueue.isEmpty { action(self) } }   // si queda otra delante, se muestra esa
    }

    static let autoTurnKey = "MooAutoTurn"

    /// Pide los tooltips al servidor (cálculo del juego, como TooltipGenerator) justo antes de mostrarlos.
    func loadBarTips() async {
        let session = sessionGeneration
        guard snapshot != nil,
              let tips: [String: [BarraLineaDto]] = try? await client.call("topbar_tooltips"),
              session == sessionGeneration else { return }
        barTips = tips
    }

    /// Clic en un dato de la barra: abre su pantalla, o la cierra si ya es la que se ve (como los botones de la derecha).
    func openFromBar(_ dato: BarraDato) {
        switch dato {
        case .economy: screen == .empire ? closeScreen() : open(.empire)
        case .commandPoints: toggle(.fleets)
        case .security: screen == .espionage ? closeScreen() : open(.espionage)
        case .research: screen == .research ? closeScreen() : open(.research)
        }
    }

    // MARK: Turno automático (HerefordGame.DoChangeTurn / CheckTurnSkipping)

    /// Alterna el interruptor (SWFAutoTurn.OnAutoTurnClicked): al apagarlo también detiene el turno automático en curso.
    func toggleAutoTurn() {
        autoTurnOn.toggle()
        if !autoTurnOn { autoTurnRunning = false }
    }

    /// Un NEXT TURN pulsado a mano arma el turno automático si el interruptor está encendido (DoChangeTurn).
    func armAutoTurn() {
        autoTurnRunning = autoTurnOn
        if autoTurnRunning { autoTurnLog("armado por NEXT TURN manual") }
    }

    /// Cambia cuando algo que puede detener o reanudar el turno automático cambia de estado (.task(id:) del panel de turno).
    var autoTurnSignature: String {
        "\(sessionGeneration)|\(autoTurnRunning)|\(isBusy)|\(snapshot?.turn ?? -1)|\(postTurnQueue.count)|\(screen)|\(menuRoute != nil)|\(modalPopupOpen)"
            + "|\(endGame != nil)|\(colonizacion != nil)|\(combat.targets != nil)|\(combat.confirm != nil)|\(combat.audience != nil)|\(fleetOrderPopup != nil)"
            + "|\(snapshot?.pending?.count ?? 0)|\(errorMessage != nil)"
    }

    /// Qué exige atención ahora mismo (nil = el turno puede seguir solo). Cubre lo que el original detiene (flotas ociosas,
    /// decisiones obligatorias, avisos fuera de AutoTurnIgnore) y lo que el original resuelve con sus propias etapas
    /// (pantallas post-turno, Consejo, propuestas de la IA, colonización, fin de partida y menús).
    private var autoTurnBlocker: String? {
        guard let snap = snapshot else { return "sin partida" }
        if menuRoute != nil { return "menú abierto" }
        if screen != .galaxy { return "pantalla abierta (\(screen))" }
        if !postTurnQueue.isEmpty { return "pantalla post-turno (\(postTurnQueue[0].id))" }
        if endGame != nil { return "fin de partida" }
        if colonizacion != nil { return "colonización" }
        if modalPopupOpen || fleetOrderPopup != nil { return "popup abierto" }
        if combat.targets != nil { return "elección de blanco de combate" }
        if combat.confirm != nil || combat.audience != nil { return "decisión de combate o audiencia" }
        if errorMessage != nil { return "error" }
        if battleOfTurn != nil { return "batalla del jugador" }
        if let d = snap.pending?.first { return "decisión obligatoria (\(d.title))" }
        if snap.fleets.contains(where: { $0.isIdle }) { return "flota ociosa" }
        return nil
    }

    /// Un paso del turno automático: si nada exige atención, termina el turno; si no, se detiene hasta el próximo NEXT TURN manual.
    func autoTurnStep() async {
        guard autoTurnRunning, !isBusy else { return }
        if let motivo = autoTurnBlocker { autoTurnStop(motivo); return }
        let session = sessionGeneration
        let check: AutoTurnCheckDto
        do {
            check = try await client.call("autoturn_check")
        } catch {
            guard !Task.isCancelled, autoTurnRunning, session == sessionGeneration else { return }
            let reason = error.localizedDescription
            errorMessage = reason
            autoTurnStop("error en autoturn_check: \(reason)")
            return
        }
        guard !Task.isCancelled, autoTurnRunning, session == sessionGeneration else { return }
        if check.stop {
            autoTurnStop("aviso \(check.reason ?? "?")")
            return
        }
        // Pausa breve: se ve el mapa del turno que acaba de empezar y SwiftUI asienta el estado antes de decidir
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled, autoTurnRunning, session == sessionGeneration else { return }
        if let motivo = autoTurnBlocker { autoTurnStop(motivo); return }
        let turn = snapshot?.turn
        autoTurnLog("turno \(turn ?? -1): sigue solo")
        // Tarea aparte: un cambio de estado que reinicia este .task no debe cancelar la llamada al servidor
        await Task { @MainActor in
            guard self.autoTurnRunning, session == self.sessionGeneration, !self.isBusy else { return }
            if let motivo = self.autoTurnBlocker { self.autoTurnStop(motivo); return }
            await self.endTurn()
        }.value
        guard session == sessionGeneration else { return }
        if autoTurnRunning, snapshot?.turn == turn { autoTurnStop("el turno no avanzó") }
    }

    /// Batalla o bombardeo del jugador en este turno, ganado o perdido.
    private var battleOfTurn: MpBattleDto? { battleNotices.first { $0.battle.playerInvolved }?.battle }

    private func autoTurnStop(_ motivo: String) {
        autoTurnRunning = false
        if let b = battleOfTurn, postTurnQueue.isEmpty {
            NewsState.shared.open = .news
            statusBanner = "Auto-turn stopped: battle at \(b.locationName)."
        }
        autoTurnLog("detenido: \(motivo)")
    }

    private func autoTurnLog(_ s: String) { fputs("[autoturno] \(s)\n", stderr) }
}
