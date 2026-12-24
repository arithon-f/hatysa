import Foundation

// MARK: - Modelos y acciones del Consejo Galáctico (RPC council_vote en GameSession.Consejo.cs)

struct CouncilCandidateDto: Codable, Identifiable, Hashable {
    var id: Int { civId }
    let civId: Int
    let name: String
    let emperorName: String
    let raceKey: String
    let raceAssetFolder: String
    let colorHex: String
    let logoPath: String
    let bigPortraitPath: String
    let population: Int
    let votes: Int
    /// El jugador le prometió su voto: votar otra cosa rompe el pacto.
    let pledged: Bool
}

struct CouncilVoterDto: Codable, Identifiable, Hashable {
    var id: Int { civId }
    let civId: Int
    let name: String
    let emperorName: String
    let raceKey: String
    let raceAssetFolder: String
    let colorHex: String
    let logoPath: String
    let bigPortraitPath: String
    let isMajor: Bool
    let isLocal: Bool
    let population: Int
    let votes: Int
    let hasVoted: Bool
    let choiceCivId: Int?
    /// Raza cuyos gestos y voz usa (la de origen en una raza de un mod).
    let gestureRace: String
    let speech: CouncilSpeechDto?
}

/// Cómo emite su voto un emperador: gesto (self, generic, abstain), voz con su retardo, y la frase.
struct CouncilSpeechDto: Codable, Hashable {
    let gesture: String
    let clip: String
    let delay: Double
    let text: String
}

struct CouncilElectionDto: Codable, Identifiable, Hashable {
    var id: String { "\(councilId):\(turn)" }
    let councilId: Int
    let turn: Int
    let isFirstElection: Bool
    let title: String
    let description: String
    let candidateA: CouncilCandidateDto
    let candidateB: CouncilCandidateDto
    let totalVotes: Int
    let votesNeeded: Int
    let localCivId: Int
    let localVotes: Int
    let localName: String
    let localEmperorName: String
    let localRaceAssetFolder: String
    let localColorHex: String
    let localBigPortraitPath: String
    let independentVotesA: Int
    let independentVotesB: Int
    let independentVotesAbstain: Int
    let aiVoters: [CouncilVoterDto]
    let members: [CouncilVoterDto]
}

struct CouncilVoteResultDto: Codable {
    let councilId: Int
    let localChoiceCivId: Int?
    let totalVotes: Int
    let votesNeeded: Int
    let candidateAVotes: Int
    let candidateBVotes: Int
    let abstainVotes: Int
    let winner: CouncilCandidateDto?
    let victoryAchieved: Bool
    let playerWonGame: Bool
    let resultTitle: String
    let resultSubtitle: String
    let victoryTitle: String?
    let victoryDescription: String?
    let victoryBanner: String?
    let votersForA: [CouncilVoterDto]
    let votersForB: [CouncilVoterDto]
    let abstainers: [CouncilVoterDto]
    let turn: Int
    let year: Int
    let combats: [CombatReportDto]
    let notifications: [NotificationDto]
    let snapshot: GalaxySnapshot
    let battles: [MpBattleDto]?
    let galaxyEvents: [MpGalaxyEventDto]?
    let researchCompleted: MpResearchCompletedDto?
    let gnn: GnnBroadcastDto?   // emisión GNN del turno que cerró el voto
    let leaderPopups: [LeaderPopupDto]?
    let aiDiplomacy: [AiDiplomacyDto]?   // audiencias informativas de la IA del cierre (GameSession.Consejo.cs)
    let endGame: EndGameDto?   // victoria diplomática: el popup sale al cerrar la pantalla del Consejo (GameStore+FinPartida.swift)
    let civsDestroyed: [CivDestroyedDto]?
}

/// Voto en curso: un doble clic no manda dos votos ni aplica dos veces el resultado.
@MainActor private var councilVoteInFlight = false

extension GameStore {
    /// Registra el voto del jugador local en el Consejo Galáctico y aplica el avance del turno devuelto por el servidor.
    func submitCouncilVote(candidateCivId: Int?, abstain: Bool = false, fallback: Bool = false) async -> CouncilVoteResultDto? {
        guard !councilVoteInFlight else { return nil }
        councilVoteInFlight = true
        defer { councilVoteInFlight = false }
        let session = sessionGeneration
        var params: [String: Any] = [
            "abstain": abstain,
            "fallback": fallback,
            "revealAll": revealAll
        ]
        if let cid = candidateCivId {
            params["candidateCivId"] = cid
        }
        // La elección que se está votando: el servidor repite el resultado si este voto ya quedó registrado
        for case .council(let c) in postTurnQueue { params["councilId"] = c.councilId; break }

        do {
            let res: CouncilVoteResultDto = try await client.call("council_vote", params: params)
            guard session == sessionGeneration else { return nil }
            applySnapshot(res.snapshot, fitCamera: false)
            lastCombats = res.combats

            // Agregar batallas nuevas sin duplicar las que ya llegaron antes de la pausa del Consejo
            if let newBattles = res.battles, !newBattles.isEmpty {
                let existingIds = Set(battleNotices.map { $0.battle.id })
                let unseen = newBattles.filter { !existingIds.contains($0.id) }
                if !unseen.isEmpty {
                    receiveBattles(unseen, turn: res.turn, replace: false)
                }
            }
            if let events = res.galaxyEvents, !events.isEmpty {
                galaxyEvents = events
                galaxyEventsToken += 1
            }
            for d in res.aiDiplomacy ?? [] { enqueueEvent(.aiDiplomacy(d)) }
            queueTurnNews(gnn: res.gnn, research: res.researchCompleted, leaders: res.leaderPopups)
            receiveEndGame(res.endGame, destroyed: res.civsDestroyed)   // GameStore+FinPartida.swift
            if let sid = selectedStarId {
                selectedStarDetail = try? await client.call("get_star_detail", params: ["starId": sid, "revealAll": revealAll])
            }
            if let cid = selectedColonyDetail?.id {
                selectedColonyDetail = try? await client.call("get_colony_detail", params: ["colonyId": cid])
            }
            return res
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Cierra la pantalla del Consejo; si todavía no se registró un voto, aplica el respaldo automático en el servidor.
    func finishCouncilScreen(voted: Bool) async {
        if !voted {
            _ = await submitCouncilVote(candidateCivId: nil, abstain: false, fallback: true)
        }
        if case .council = postTurnQueue.first {
            postTurnQueue.removeFirst()
        } else {
            postTurnQueue.removeAll {
                if case .council = $0 { return true }
                return false
            }
        }
        await revisarColonizaciones()   // el servidor las retenía durante la pausa del Consejo (GameStore+Colonizar.swift)
    }
}
