import SwiftUI

// MARK: - Asalto a una colonia (RPC de GameSession.Asalto.cs, pantalla en Screens/AssaultScreen.swift)

struct AssaultDto: Codable, Equatable, Identifiable {
    let fleetId: Int
    let planetId: Int
    let place: String
    let biomeKey: String
    let ownerCivId: Int
    let ownerName: String
    let ownerColorHex: String
    let ownerLogo: String
    let playerName: String
    let playerColorHex: String
    let playerLogo: String
    let canLand: Bool
    let canMind: Bool
    let canDestroy: Bool
    let landReason: String?
    /// Por qué no se puede hacer nada ahora.
    let reason: String?
    let war: CombatWarCheckDto?
    /// Aviso de las bombas biológicas y de destruir el planeta.
    let repulsive: CombatWarCheckDto?
    let citizens: [String]
    let isColony: Bool
    /// Base pirata: en el motor es una colonia, pero nadie vive ahí y solo se bombardea.
    let pirateBase: Bool?
    let shieldName: String
    let marinesIcon: String
    let attackerMarinesIcon: String
    let tanksIcon: String
    let attackerMarines: String?
    let defenderMarines: String?
    let defenderTanks: String?
    let state: AssaultStateDto
    /// Naves que se ven atacando y la imagen del transporte de tropas.
    let ships: [AssaultShipDto]
    let transport: String?
    var id: String { "assault:\(planetId)" }
}

struct AssaultShipDto: Codable, Hashable {
    let icon: String
    let flagType: String
}

/// La colonia y la flota tras la secuencia pedida.
struct AssaultStateDto: Codable, Equatable {
    var population: Int
    var marines: Int
    var tanks: Int
    var structures: Int
    var shield: Int
    let shieldTotal: Int
    var shieldBlocks: Bool
    var explosive: Int
    var biological: Int
    var transports: Int
    let troopsPerTransport: Int
    let captured: Bool
    let destroyed: Bool
    var lost: [String]
    let steps: [AssaultStepDto]
}

struct AssaultStepDto: Codable, Equatable {
    /// COMBAT_RESULT_SHIELD, _MISS, _POPULATION, _STRUCTURES, _MARINES o _ARMOR.
    let what: String
    let onAttacker: Bool
    let landing: Bool
}

extension GameStore {
    /// Lo que puede atacar la flota elegida, o la que esté en ese planeta. Nil si no hay colonia que asaltar.
    func assault(fleetId: Int? = nil, planetId: Int? = nil) async -> AssaultDto? {
        var params: [String: Any] = [:]
        if let fleetId { params["fleetId"] = fleetId }
        if let planetId { params["planetId"] = planetId }
        return try? await client.call("assault_open", params: params)
    }

    /// Batalla ganada sobre una colonia enemiga que quedó sin defensas: se puede bombardear o invadir de inmediato.
    func assault(after b: MpBattleDto) async -> AssaultDto? {
        guard b.playerInvolved, b.playerWon, b.kind == "fleet", let a = await assault(planetId: b.nodeId), a.reason == nil else { return nil }
        // Los independientes siempre traen un aviso, que ya se aceptó al atacar sus defensas
        if let w = a.war, w.blocked || w.declaresWar { return nil }
        return a
    }

    /// `after`: el resultado de batalla que lo ofrece, que se cierra. Con el turno suspendido, el asalto espera su lugar al final de la cola: el servidor no atiende órdenes antes.
    func openAssault(_ a: AssaultDto, after battle: MpBattleDto? = nil) {
        if let battle { postTurnQueue.removeAll { $0.id == PostTurnItem.battle(battle).id } }
        guard !postTurnQueue.contains(where: { $0.id == a.id }) else { return }
        postTurnQueue.insert(.assault(a), at: turnoEnPausa ? postTurnQueue.count : 0)
    }

    /// Manda lo que se mostró y deja a la vista el resultado. `destroy`: convertidor estelar.
    func finishAssault(_ a: AssaultDto, sequence: String, destroy: Bool = false) async {
        guard postTurnQueue.first?.id == a.id else { return }
        if !sequence.isEmpty || destroy {
            if destroy { AudioManager.shared.play("SFX_PLANET_EXPLODE_GALAXY_VIEW") }
            await runFleetOrder("combat_attack", ["fleetId": a.fleetId, "shipIds": [Int](), "kind": destroy ? "destroy" : "assault",
                                                  "sequence": sequence, "revealAll": revealAll], keepFleet: a.fleetId)
        }
        postTurnQueue.removeAll { $0.id == a.id }
        if let i = postTurnQueue.firstIndex(where: { if case .battle(let b) = $0 { return b.nodeId == a.planetId && b.kind == "colony" } else { return false } }), i > 0 {
            postTurnQueue.insert(postTurnQueue.remove(at: i), at: 0)
        }
    }
}
