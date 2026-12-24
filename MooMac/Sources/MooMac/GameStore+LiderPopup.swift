import Foundation

// MARK: - Popup de líderes después del turno (UIStateLeaderPopup, GameSession.Lideres.cs → LdPopupsDelTurno)
// «new»: líder ofrecido (HIRE / HOLD / DISMISS). «level»: subió de nivel, hay que elegir el bono a mejorar.
// El original no muestra popup cuando un líder muere o se va, así que tampoco existe aquí.

struct LeaderPopupDto: Codable, Identifiable, Hashable {
    let kind: String
    let title: String
    let leader: LeaderDto

    var id: String { "\(kind):\(leader.id):\(leader.level):\(leader.bonusPoints)" }
}

enum LeaderPopupAnswer {
    case hire, hold, dismiss
    case upgrade(bonusIndex: Int)
    case later   // subida de nivel sin elegir: los puntos siguen y el popup vuelve el turno siguiente
}

extension GameStore {
    /// Responde el popup con la misma acción que UIStateLeaderPopup y lo saca de la cola.
    /// Si la acción falla (#18), el popup sigue en la cola para volver a decidir y devuelve false.
    @discardableResult
    func answerLeaderPopup(_ popup: LeaderPopupDto, _ answer: LeaderPopupAnswer) async -> Bool {
        let session = sessionGeneration
        let id = popup.leader.id
        var hired = false
        do {
            switch answer {
            case .hire:
                _ = try await leaderHire(id)
                hired = true
            case .hold:
                let _: LeadersOverviewDto = try await client.call("leader_hold", params: ["leaderId": id])
            case .dismiss:
                _ = try await leaderDismiss(id)
            case .upgrade(let idx):
                _ = try await leaderUpgradeBonus(leaderId: id, bonusIndex: idx)
            case .later:
                break
            }
        } catch {
            if session == sessionGeneration { errorMessage = error.localizedDescription }
            return false
        }
        guard session == sessionGeneration else { return false }
        postTurnQueue.removeAll {
            if case .leader(let p) = $0 { return p.id == popup.id }
            return false
        }
        if case .later = answer { postponeLeader(popup) }
        // Como UIStateGalaxy.WaitForHiredleader: tras contratar se abre la pantalla de Líderes (si no queda nada por ver)
        if hired, postTurnQueue.isEmpty { open(.leaders) }
        return true
    }
}
