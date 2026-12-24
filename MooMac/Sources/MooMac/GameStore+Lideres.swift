import Foundation

// MARK: - Modelos y RPC de la pantalla de Líderes (GameSession.Lideres.cs)

struct LeaderBonusDto: Codable, Identifiable, Hashable {
    var id: String { key }
    let index: Int
    let key: String
    let name: String
    let icon: String
    let colorHex: String
    let currentLevel: Int
    let value: Double
    let formattedValue: String
    let tooltip: String
    let isApplicable: Bool
    let canUpgrade: Bool
    let nextValue: Double
    let nextFormattedValue: String
    let nextSalary: Double
}

extension LeaderBonusDto {
    /// Los nombres largos del juego, acortados a lo que cabe en una fila.
    var shortName: String {
        switch key {
        case "bonus_ship_beam_defense_antarans_monsters": "Beam defense vs Antarans and monsters"
        case "bonus_ship_missile_damage_antarans_monsters": "Missile attack vs Antarans and monsters"
        case "bonus_ship_ground_combat_rating": "Invading marines"
        default: name
        }
    }

    /// Vale en todo el imperio, esté donde esté el líder. Estos dos nombres engañan: no son ni de colonia ni de nave.
    var empireWide: Bool {
        key.hasPrefix("bonus_general_") && key != "bonus_general_system_ground_combat_rating"
            || key == "bonus_ship_command_points" || key == "bonus_colony_leaders_experience_rate"
    }

    /// Lo que hace de verdad según el motor (Civilization, Colony, FleetHelper, Battlefield): los textos del juego vienen vacíos.
    var effect: String {
        switch key {
        case "bonus_general_research": "More research in the whole empire"
        case "bonus_general_credits": "More income in the whole empire"
        case "bonus_general_security": "Higher security across the whole empire"
        case "bonus_general_salary_reduction": "Lower salaries for all your leaders"
        case "bonus_general_leaders_hiring_cost": "New leaders cost less to hire"
        case "bonus_general_leaders_appearance_chance": "New leaders offer their services sooner"
        case "bonus_general_disposition": "Improves diplomatic gains and softens penalties"
        case "bonus_general_trade_treaties_income": "More credits from every trade treaty"
        case "bonus_general_spies_experience_rate": "All your spies learn faster"
        case "bonus_general_assassination_immunity": "Chance to survive an assassination"
        case "bonus_general_mind_control_resistance": "Your colonies cannot be mind controlled"
        case "bonus_general_discovers_tech_app": "Brings a technology when hired"
        case "bonus_general_system_ground_combat_rating": "Your invading marines in this star system"
        case "bonus_colony_leaders_experience_rate": "All your leaders learn faster"
        case "bonus_ship_command_points": "More command points for the whole empire"
        case "bonus_colony_research", "bonus_colony_production", "bonus_colony_food", "bonus_colony_credits", "bonus_colony_morale",
             "bonus_colony_population_growth", "bonus_colony_pollution_cleanup": "Every colony in the star system"
        case "bonus_colony_buyout_cost_reduction": "Buyouts cost less in this star system"
        case "bonus_colony_ground_combat_rating": "Marines who defend colonies in the star system"
        case "bonus_colony_beam_damage_orbiting_ships": "Your ships that fight in the star system"
        case "bonus_ship_travel_speed": "The fleet travels faster"
        case "bonus_ship_fleet_maintenance_cost_reduction": "The fleet costs less to maintain"
        case "bonus_ship_ground_combat_rating": "Marines who invade from the fleet"
        case "bonus_ship_ship_repair_per_turn": "Every ship in the fleet, each turn"
        // Las claves de estos bonos no coinciden con las que lee el código, o nada las lee: en este juego no hacen nada
        case "bonus_ship_full_auto_repair", "bonus_ship_visibility_all_planets", "bonus_general_chance_to_kill_spies": "No effect in this version"
        default: key.hasPrefix("bonus_ship_") ? "Every ship in the fleet" : ""
        }
    }
}

struct LeaderDto: Codable, Identifiable, Hashable {
    let id: Int
    let name: String
    let title: String
    let lore: String
    let portraitPath: String
    let raceName: String
    let disposition: String
    /// "colony" | "ship"
    let postType: String
    let level: Int
    let maxLevel: Int
    let experience: Double
    let currentRankMinXp: Int
    let nextRankMinXp: Int
    let levelProgress: Double
    let rankName: String
    let rankIcon: String
    let hired: Bool
    let onHold: Bool
    let isContacted: Bool
    let turnsLeftToLeave: Int
    let cost: Double
    let salary: Double
    let bonusPoints: Int
    let bonuses: [LeaderBonusDto]
    let hasAssignment: Bool
    let isTravelling: Bool
    let turnsToArrive: Int
    /// "hire" | "colony" | "ship" | "unassigned"
    let assignmentKind: String
    let assignmentId: Int?
    let assignmentName: String
    let assignmentIcon: String
    let assignmentStarId: Int?
    let assignmentStarName: String
    let canHire: Bool
    let hireTooltip: String
    let canAssign: Bool
    let assignTooltip: String
    let canRecall: Bool
    let recallTooltip: String
    let canDismiss: Bool
    let dismissTooltip: String
}

extension LeaderDto {
    var isColony: Bool { postType == "colony" }
    /// Contratado, sin puesto y sin viajar: sus bonos no valen.
    var isIdle: Bool { hired && !hasAssignment && !isTravelling }
    /// El sistema de su puesto; en una nave, dónde está la flota.
    var assignmentPlace: String {
        assignmentKind != "ship" ? assignmentStarName : assignmentStarName.isEmpty ? "Fleet in transit" : "Fleet at \(assignmentStarName)"
    }
}

struct LeaderMinimapStarDto: Codable, Identifiable, Hashable {
    let id: Int
    let name: String
    let x: Double
    let y: Double
    let known: Bool
    let hasColonies: Bool
    let hasColonyLeader: Bool
    let hasShips: Bool
    let hasShipLeader: Bool
    let leaderId: Int?
}

struct LeaderMinimapLaneDto: Codable, Hashable {
    let x1: Double
    let y1: Double
    let x2: Double
    let y2: Double
}

struct LeaderMinimapDto: Codable, Hashable {
    let sizeX: Double
    let sizeY: Double
    let stars: [LeaderMinimapStarDto]
    let lanes: [LeaderMinimapLaneDto]
}

struct LeadersOverviewDto: Codable {
    let leadersCount: Int
    let leadersMax: Int
    let playerCredits: Double
    let totalUpkeep: Double
    let travelTurns: Int
    let recallTurns: Int
    let title: String
    let description: String
    let noLeadersText: String
    let dismissWarnTitle: String
    let dismissWarnDesc: String
    let leaders: [LeaderDto]
    let minimap: LeaderMinimapDto
}

struct LeaderColonyTargetDto: Codable, Identifiable, Hashable {
    var id: Int { colonyId }
    let colonyId: Int
    let planetId: Int
    let starId: Int
    let starName: String
    let planetName: String
    let biomeIcon: String
    let biomeKey: String
    let travelTurns: Int
    let netCredits: Int
    let marinesText: String
    let marinesCount: Int
    let marinesCapacity: Int
    let securityLevel: Int
    let securityRating: Double
    let moralePercent: Int
    let strikers: Int
    let pollutionPercent: Int
    let foodNet: Int
    let research: Int
    let production: Int
    let population: Int
    let canAssign: Bool
    let hasLeader: Bool
    let assignedLeaderName: String?
    let isBlockaded: Bool
    let reason: String?
    let gain: LeaderGainDto
}

/// Lo que el líder agregaría por turno a la colonia si gobernara su sistema.
struct LeaderGainDto: Codable, Hashable {
    let production: Double
    let research: Double
    let food: Double
    let credits: Double
    var total: Double { production + research + food + credits }
}

struct LeaderShipTargetDto: Codable, Identifiable, Hashable {
    var id: Int { shipId }
    let shipId: Int
    let name: String
    let icon: String
    let hullClass: String
    let flagType: String
    let hullIntegrity: Double
    let hasMovesLeft: Bool
    let hasLeader: Bool
    let assignedLeaderName: String?
    let canAssign: Bool
}

struct LeaderFleetTargetDto: Codable, Identifiable, Hashable {
    var id: Int { fleetId }
    let fleetId: Int
    let locationName: String
    let locationIcon: String
    let starId: Int?
    let travelTurns: Int
    let attackRating: Int
    let defenseRating: Int
    let isOrbiting: Bool
    let isAtAnomaly: Bool
    let canAssignAny: Bool
    let ships: [LeaderShipTargetDto]

    var place: String { "Fleet \(isOrbiting ? "at" : "to") \(locationName)" }
    /// «2 Doom Star, 14 Avenger», de mayor a menor casco, como llegan.
    var composition: String {
        var names: [(name: String, n: Int)] = []
        for s in ships {
            if let i = names.firstIndex(where: { $0.name == s.name }) { names[i].n += 1 } else { names.append((s.name, 1)) }
        }
        return names.map { "\($0.n) \($0.name)" }.joined(separator: ", ")
    }
}

struct LeaderAssignTargetsDto: Codable {
    let leaderId: Int
    let postType: String
    let popupTitle: String
    let popupSubtitle: String
    let colonies: [LeaderColonyTargetDto]
    let assignableStarIds: [Int]
    let fleets: [LeaderFleetTargetDto]
    let minimap: LeaderMinimapDto
}

// MARK: - Llamadas JSON-RPC en GameStore

extension GameStore {
    func leadersList() async throws -> LeadersOverviewDto {
        try await client.call("leaders_list")
    }

    func leaderHire(_ leaderId: Int) async throws -> LeadersOverviewDto {
        let ov: LeadersOverviewDto = try await client.call("leader_hire", params: ["leaderId": leaderId])
        await refreshGalaxy()
        return ov
    }

    func leaderDismiss(_ leaderId: Int) async throws -> LeadersOverviewDto {
        let ov: LeadersOverviewDto = try await client.call("leader_dismiss", params: ["leaderId": leaderId])
        await refreshGalaxy()
        return ov
    }

    func leaderAssignTargets(_ leaderId: Int) async throws -> LeaderAssignTargetsDto {
        try await client.call("leader_assign_targets", params: ["leaderId": leaderId])
    }

    func leaderAssign(leaderId: Int, targetId: Int) async throws -> LeadersOverviewDto {
        let ov: LeadersOverviewDto = try await client.call("leader_assign", params: [
            "leaderId": leaderId,
            "targetId": targetId
        ])
        await refreshGalaxy()
        return ov
    }

    func leaderUnassign(_ leaderId: Int) async throws -> LeadersOverviewDto {
        let ov: LeadersOverviewDto = try await client.call("leader_unassign", params: ["leaderId": leaderId])
        await refreshGalaxy()
        return ov
    }

    func leaderUpgradeBonus(leaderId: Int, bonusIndex: Int) async throws -> LeadersOverviewDto {
        let ov: LeadersOverviewDto = try await client.call("leader_upgrade_bonus", params: [
            "leaderId": leaderId,
            "bonusIndex": bonusIndex
        ])
        await refreshGalaxy()
        return ov
    }
}
