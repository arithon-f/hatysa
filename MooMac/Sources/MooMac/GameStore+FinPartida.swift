import Foundation

// MARK: - Fin de partida: victoria, derrota y «seguir jugando» (GameSession.FinPartida.cs)

/// Popup de victoria o derrota (UIStateEndGamePopup): textos y rutas ya resueltos por el servidor.
struct EndGameDto: Codable, Hashable, Identifiable {
    var id: String { "\(kind):\(victoryType):\(winnerCivId):\(turn)" }
    let kind: String             // "victory" | "defeat"
    let victoryType: String      // Excellence | Military | Scientific | Diplomatic | Economic | Antarans ("" en la derrota)
    let winnerCivId: Int
    let localWon: Bool
    let localAlive: Bool
    let canContinue: Bool
    let cinematic: Bool
    let title: String
    let description: String
    let bannerPath: String
    let audioKey: String
    let raceKey: String
    let raceAssetFolder: String
    let raceName: String
    let colorHex: String
    let logoBigPath: String
    let thumbnailPath: String
    let continueLabel: String
    let historyLabel: String
    let backLabel: String
    let continueNoticeTitle: String
    let continueNoticeText: String
    let okLabel: String
    let turn: Int
    let year: Int
    let victoryCinematic: VictoryCinematicDto?
    let voicePath: String?       // narrador, relativo a extracted/audio
    let emperorName: String      // el jugador y su puntaje, para encontrarlo en el Salón de la Fama
    let score: Int

    var isDefeat: Bool { kind == "defeat" }
}

/// Cinemática 3D del ganador (Screens/VictoryCinematicView.swift).
struct VictoryCinematicDto: Codable, Hashable {
    let type: String             // economic | military | scientific
    let race: String             // raza base: escena, gestos y voz
    let model: String            // carpeta del modelo 3D del emperador
    let raceName: String
    let voicePath: String?
    let narration: [Linea]?
    let skipLabel: String

    struct Linea: Codable, Hashable { let text: String; let start: Double; let end: Double }
}

/// Civilización mayor destruida en el turno (la del jugador local es la derrota).
struct CivDestroyedDto: Codable, Hashable {
    let civId: Int
    let name: String
    let raceKey: String
    let raceAssetFolder: String
    let colorHex: String
    let logoPath: String
    let killerCivId: Int
    let killerName: String
    let isLocal: Bool
    let turn: Int
}

extension PostTurnItem {
    /// Pantalla que no se puede resolver con el fin de partida pendiente porque su botón manda una orden que el servidor
    /// rechaza: elegir la rama de una investigación y HIRE/HOLD/DISMISS o subir el bono de un líder.
    var requiresOrders: Bool {
        switch self {
        case .research(let r): return r.needsBranchSelection && !r.branchChoices.isEmpty
        case .leader: return true
        default: return false
        }
    }
}

extension GameStore {
    /// Guarda el popup que devolvió el servidor al cerrar un turno (o la votación del Consejo o la respuesta de la IA).
    /// EndGamePopupOverlay lo muestra cuando ya no quedan pantallas del turno por ver; un mismo fin de partida no vuelve a abrirse
    /// tras resolverse. Las pantallas informativas (combate, Consejo, audiencia de la IA, GNN) se ven antes; las decisiones que
    /// exigen órdenes esperan aparte hasta «seguir jugando» (o se descartan en la derrota y al salir).
    func receiveEndGame(_ game: EndGameDto?, destroyed: [CivDestroyedDto]?) {
        if let destroyed, destroyed.contains(where: { !$0.isLocal }) { AudioManager.shared.play("NOTIFICATION_CIVILIZATION_DEFEATED") }
        guard let game, !endGameResolved.contains(game.id) else { return }
        if endGame?.id != game.id { endGame = game }
        let decisions = postTurnQueue.filter { $0.requiresOrders }
        guard !decisions.isEmpty else { return }
        postTurnQueue.removeAll { $0.requiresOrders }
        guard !game.isDefeat else { return }   // en la derrota no hay cómo reanudarlas
        for item in decisions where !endGameDeferred.contains(where: { $0.id == item.id }) { endGameDeferred.append(item) }
    }

    /// «Continue playing»: el servidor confirma el modo sandbox y suelta el bloqueo de órdenes (RPC endgame_continue).
    func endGameContinue() async {
        guard let game = endGame, game.canContinue else { return }
        let session = sessionGeneration
        do {
            let _: EndGameStatusDto = try await client.call("endgame_continue", params: nil)
            guard session == sessionGeneration else { return }
            endGameResolved.insert(game.id)
            endGame = nil
            AudioManager.shared.setMusicOverride(nil)
            // Ya con las órdenes abiertas: vuelven las decisiones que el fin había dejado esperando
            for item in endGameDeferred where !postTurnQueue.contains(where: { $0.id == item.id }) { postTurnQueue.append(item) }
            endGameDeferred = []
            await refreshGalaxy()
            await revisarColonizaciones()   // el servidor las retenía durante el fin de partida (GameStore+Colonizar.swift)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// «Finish game»: del fin de la partida al Salón de la Fama, con el puntaje recién hecho a la vista.
    func endGameToHallOfFame(_ game: EndGameDto) {
        endGameBackToMenu()
        menuRoute = .hallOfFame(game)
    }

    /// «Back to Main Menu»: descarta la partida terminada (si no, el servidor sigue bloqueando las órdenes de ese universo).
    func endGameBackToMenu() {
        endGame = nil
        endGameDeferred = []
        AudioManager.shared.setMusicOverride(nil)
        returnToMainMenu()
    }

    /// «Match History»: abre Path to Victory; al cerrarla vuelve el popup (UIStatePathToVictory.SetEndGameMode).
    func endGameOpenHistory() {
        open(.pathToVictory)
    }
}

/// Respuesta de endgame_status / endgame_continue.
struct EndGameStatusDto: Codable {
    let endGame: EndGameDto?
    let pending: Bool
    let sandbox: Bool
    let civsDestroyed: [CivDestroyedDto]
}
