import Foundation

// MARK: - Modelos y RPC de la pantalla de Diseño de Naves (GameSession.Disenos.cs)

struct ShipDesignFacingFactorsDto: Codable, Hashable {
    let anyCostMod: Double
    let anySizeMod: Double
    let frontRearCostMod: Double
    let frontRearSizeMod: Double
    let sidesCostMod: Double
    let sidesSizeMod: Double
}

struct ShipDesignOptionItemDto: Codable, Identifiable, Hashable {
    var id: Int { index }
    let index: Int
    let key: String
    let name: String
    let icon: String?
}

struct ShipDesignHullDto: Codable, Identifiable, Hashable {
    var id: String { key }
    let key: String
    let name: String
    let flagType: String
    let hullClass: Int
    let space: Double
    let hp: Double
    let specialSlots: Int
    let weaponSlots: Int
    let supportCost: Double
    let icon: String
    let defaultBlueprintId: Int
    let models: [ShipDesignOptionItemDto]
}

struct ShipDesignEquippedModuleDto: Codable, Identifiable, Hashable {
    var id: String { "\(slotIndex):\(key)" }
    let slotIndex: Int
    let key: String
    let name: String
    let description: String
    let icon: String
    let slotKey: String
    let subType: String
    let category: String
    let size: Double
    let cost: Double
    let isUnique: Bool
    let tacticalStats: [[MpRunDto]]
}

struct ShipDesignEquippedWeaponDto: Codable, Identifiable, Hashable {
    var id: String { "\(slotIndex):\(moduleKey):\(count):\(facing)" }
    let slotIndex: Int
    let moduleKey: String
    let name: String
    let description: String
    let icon: String
    let subType: String
    let count: Int
    let facing: Int
    let facingLabel: String
    let hasFacing: Bool
    let enabledMods: [String]
    let enabledModNames: [String]
    let dps: Double
    let range: Double
    let cost: Double
    let size: Double
    let tacticalStats: [[MpRunDto]]
}

struct ShipDesignUpgradePreviewDto: Codable, Hashable {
    let upgradedName: String
    let productionCost: Double
    let maintenanceCost: Double
    let totalSpace: Double
    let usedSpace: Double
    let attackRating: Double
    let defenseRating: Double
    let totalHull: Double
    let armorResilience: Double
    let shieldStrength: Double
    let shieldAbsorption: Double
    let travelSpeed: Double
    let combatSpeed: Double
    let averageWeaponDamage: Double
    let beamAttack: Double
    let beamDefense: Double
    let missileDefense: Double
    let pointDefenseEffectiveness: Double
    let payloadValue: Double
    let maxWeaponRange: Double
    let engine: ShipDesignEquippedModuleDto?
    let armor: ShipDesignEquippedModuleDto?
    let computer: ShipDesignEquippedModuleDto?
    let shield: ShipDesignEquippedModuleDto?
    let specials: [ShipDesignEquippedModuleDto]
    let weapons: [ShipDesignEquippedWeaponDto]
}

struct ShipDesignDto: Codable, Identifiable, Hashable {
    let id: Int
    let name: String
    let baseName: String
    let upgradedName: String
    let progressId: Int
    let hullKey: String
    let hullName: String
    let hullFlagType: String
    let hullClass: Int
    let icon: String
    let model: String
    let modelIdx: Int
    let decalIdx: Int
    let profile: Int
    let profileKey: String
    let profileName: String
    let profileIcon: String
    let useTemplate: Bool
    let isObsolete: Bool
    let isNew: Bool
    let fleetCount: Int
    let totalScrapValue: Double
    let canScrap: Bool
    let specialSlotsMax: Int
    let weaponSlotsMax: Int
    let productionCost: Double
    let maintenanceCost: Double
    let supportCost: Double
    let totalSpace: Double
    let usedSpace: Double
    let availableSpace: Double
    let attackRating: Double
    let defenseRating: Double
    let totalHull: Double
    let armorResilience: Double
    let shieldStrength: Double
    let shieldAbsorption: Double
    let travelSpeed: Double
    let combatSpeed: Double
    let averageWeaponDamage: Double
    let beamAttack: Double
    let beamDefense: Double
    let missileDefense: Double
    let pointDefenseEffectiveness: Double
    let payloadValue: Double
    let maxWeaponRange: Double
    let engine: ShipDesignEquippedModuleDto?
    let armor: ShipDesignEquippedModuleDto?
    let computer: ShipDesignEquippedModuleDto?
    let shield: ShipDesignEquippedModuleDto?
    let specials: [ShipDesignEquippedModuleDto]
    let weapons: [ShipDesignEquippedWeaponDto]
    let hasUpgrade: Bool
    let suggestedUpgrade: ShipDesignUpgradePreviewDto?
}

struct ShipDesignsOverviewDto: Codable {
    let blueprints: [ShipDesignDto]
    let obsoleteBlueprints: [ShipDesignDto]
    let activeCount: Int
    let maxDesigns: Int
    let canCreateNew: Bool
    let upgradeableCount: Int
    let upgradeableTemplateCount: Int
    let upgradeableCustomCount: Int
    let hulls: [ShipDesignHullDto]
    let facingFactors: ShipDesignFacingFactorsDto
    let profiles: [ShipDesignOptionItemDto]
    let decals: [ShipDesignOptionItemDto]
    let raceAssetFolder: String
    let refits: [ShipRefitDto]
    /// También las naves que no se diseñan aquí (exploradores, transportes…): para mejorar todas.
    let allRefits: [ShipRefitDto]
    let credits: Double
    /// Diseños antiguos conocidos: `obsoleteBlueprints` trae los que siguen en servicio y los más recientes.
    let obsoleteTotal: Int
    let upgradeTexts: ShipUpgradeTextsDto
}

/// Las preguntas del juego antes de mejorar diseños propios.
struct ShipUpgradeTextsDto: Codable, Hashable {
    let singleTitle, single, customTitle, custom, bothTitle, both: String
}

/// Naves en servicio de un diseño antiguo (GameSession.Refit.cs): la mejora es inmediata y siempre al último diseño de la serie.
struct ShipRefitDto: Codable, Hashable {
    struct Place: Codable, Hashable {
        let fleetId: Int
        let place: String
        let ready: Bool
        let shipIds: [Int]
    }
    let blueprintId: Int
    let name: String
    let targetId: Int
    let targetName: String
    let costEach: Double
    let places: [Place]
    var shipCount: Int { places.reduce(0) { $0 + $1.shipIds.count } }
    var readyCount: Int { places.reduce(0) { $0 + ($1.ready ? $1.shipIds.count : 0) } }
}

private struct ShipRefitResultDto: Codable {
    let snapshot: GalaxySnapshot
    let overview: ShipDesignsOverviewDto
}

struct ShipDesignModOptionDto: Codable, Identifiable, Hashable {
    var id: String { key }
    let key: String
    let name: String
    let shortHand: String
    let description: String
    let costFactor: Double
    let sizeFactor: Double
    let excludedMods: [String]
    let isPointDefense: Bool
}

struct ShipDesignModuleOptionDto: Codable, Identifiable, Hashable {
    var id: String { key }
    let key: String
    let name: String
    let description: String
    let icon: String
    let slotKey: String
    let subType: String
    let category: String
    let isUnique: Bool
    let isNew: Bool
    let size: Double
    let cost: Double
    let dps: Double
    let range: Double
    let hasFacing: Bool
    let minDamage: Double
    let maxDamage: Double
    let cooldown: Double
    let tacticalStats: [[MpRunDto]]
    let acceptedModifiers: [ShipDesignModOptionDto]
}

struct ShipDesignOptionsDto: Codable {
    let hullKey: String
    let hullName: String
    let hullSpace: Double
    let specialSlotsMax: Int
    let weaponSlotsMax: Int
    let drives: [ShipDesignModuleOptionDto]
    let armors: [ShipDesignModuleOptionDto]
    let shields: [ShipDesignModuleOptionDto]
    let computers: [ShipDesignModuleOptionDto]
    let specials: [ShipDesignModuleOptionDto]
    let weapons: [ShipDesignModuleOptionDto]
    let defaultDraft: ShipDesignDto
}

struct ShipDesignPreviewDto: Codable {
    let design: ShipDesignDto
    let canSave: Bool
    let isOverweight: Bool
    let missingRequiredCore: Bool
    let validationMessage: String?
}

struct ShipDesignSaveResultDto: Codable {
    let blueprintId: Int
    let message: String
    let overview: ShipDesignsOverviewDto
}

struct ShipDesignDeleteResultDto: Codable {
    let deletedBlueprintId: Int
    let message: String
    let overview: ShipDesignsOverviewDto
}

struct ShipDesignUpgradeResultDto: Codable {
    let upgradedCount: Int
    let blueprintId: Int?
    let upgradedNames: [String]
    let message: String
    let overview: ShipDesignsOverviewDto
}

// MARK: - Borrador local del editor

struct ShipDesignWeaponDraft: Equatable {
    var moduleKey: String
    var count: Int
    var facing: Int
    var enabledMods: [String]

    func toParam() -> [String: Any] {
        [
            "moduleKey": moduleKey,
            "count": count,
            "facing": facing,
            "enabledMods": enabledMods
        ]
    }
}

struct ShipDesignDraft: Equatable {
    enum Mode: String { case create, edit }
    /// Letras que caben junto a los botones del diseño.
    static let nameLimit = 30

    var mode: Mode
    var blueprintId: Int?
    var hullKey: String
    var name: String
    var modelIdx: Int
    var decalIdx: Int
    var profile: Int
    var engineKey: String?
    var armorKey: String?
    var computerKey: String?
    var shieldKey: String?
    var specialKeys: [String]
    var weapons: [ShipDesignWeaponDraft]

    static func from(_ bp: ShipDesignDto, mode: Mode, defaultName: String? = nil) -> ShipDesignDraft {
        ShipDesignDraft(
            mode: mode,
            blueprintId: mode == .edit ? bp.id : nil,
            hullKey: bp.hullKey,
            name: defaultName ?? bp.baseName,
            modelIdx: bp.modelIdx,
            decalIdx: bp.decalIdx,
            profile: bp.profile,
            engineKey: bp.engine?.key,
            armorKey: bp.armor?.key,
            computerKey: bp.computer?.key,
            shieldKey: bp.shield?.key,
            specialKeys: bp.specials.map(\.key),
            weapons: bp.weapons.map {
                ShipDesignWeaponDraft(
                    moduleKey: $0.moduleKey,
                    count: $0.count,
                    facing: $0.facing,
                    enabledMods: $0.enabledMods
                )
            }
        )
    }

    /// Pone (o quita, con nil) el módulo de un espacio.
    mutating func set(_ key: String?, at slot: ShipDesignSlotTarget) {
        switch slot {
        case .drive: engineKey = key
        case .armor: armorKey = key
        case .computer: computerKey = key
        case .shield: shieldKey = key
        case .special(let i): Self.put(key, in: &specialKeys, at: i)
        case .weapon(let i): if key == nil { Self.put(nil, in: &weapons, at: i) }
        }
    }

    mutating func set(_ weapon: ShipDesignWeaponDraft, at index: Int) { Self.put(weapon, in: &weapons, at: index) }

    private static func put<T>(_ value: T?, in list: inout [T], at i: Int) {
        if i >= list.count { if let value { list.append(value) } } else if let value { list[i] = value } else { list.remove(at: i) }
    }

    func toParams() -> [String: Any] {
        var dict: [String: Any] = [
            "mode": mode.rawValue,
            "hullKey": hullKey,
            "name": name,
            "modelIdx": modelIdx,
            "decalIdx": decalIdx,
            "profile": profile,
            "engineKey": engineKey ?? NSNull(),
            "armorKey": armorKey ?? NSNull(),
            "computerKey": computerKey ?? NSNull(),
            "shieldKey": shieldKey ?? NSNull(),
            "specialKeys": specialKeys,
            "weapons": weapons.map { $0.toParam() }
        ]
        if let blueprintId { dict["blueprintId"] = blueprintId }
        return dict
    }
}

// MARK: - Llamadas JSON-RPC en GameStore

extension GameStore {
    func shipDesignsOverview(includeObsolete: Bool = true) async throws -> ShipDesignsOverviewDto {
        try await client.call("ship_designs", params: ["includeObsolete": includeObsolete])
    }

    func shipDesignOptions(hullKey: String? = nil, blueprintId: Int? = nil) async throws -> ShipDesignOptionsDto {
        var params: [String: Any] = [:]
        if let hullKey { params["hullKey"] = hullKey }
        if let blueprintId { params["blueprintId"] = blueprintId }
        return try await client.call("ship_design_options", params: params)
    }

    func shipDesignPreview(_ draft: ShipDesignDraft) async throws -> ShipDesignPreviewDto {
        try await client.call("ship_design_preview", params: draft.toParams())
    }

    func shipDesignAuto(hullKey: String?, blueprintId: Int?, name: String?, mode: ShipDesignDraft.Mode) async throws -> ShipDesignPreviewDto {
        var params: [String: Any] = ["mode": mode.rawValue]
        if let hullKey { params["hullKey"] = hullKey }
        if let blueprintId { params["blueprintId"] = blueprintId }
        if let name, !name.isEmpty { params["name"] = name }
        return try await client.call("ship_design_auto", params: params)
    }

    func shipDesignSave(_ draft: ShipDesignDraft) async throws -> ShipDesignSaveResultDto {
        let res: ShipDesignSaveResultDto = try await client.call("ship_design_save", params: draft.toParams())
        await refreshGalaxy()
        return res
    }

    func shipDesignRename(blueprintId: Int, name: String) async throws -> ShipDesignSaveResultDto {
        let res: ShipDesignSaveResultDto = try await client.call("ship_design_rename", params: [
            "blueprintId": blueprintId,
            "name": name
        ])
        await refreshGalaxy()
        return res
    }

    func shipDesignDelete(blueprintId: Int) async throws -> ShipDesignDeleteResultDto {
        let res: ShipDesignDeleteResultDto = try await client.call("ship_design_delete", params: [
            "blueprintId": blueprintId
        ])
        await refreshGalaxy()
        return res
    }

    func shipDesignUpgrade(blueprintId: Int) async throws -> ShipDesignUpgradeResultDto {
        let res: ShipDesignUpgradeResultDto = try await client.call("ship_design_upgrade", params: [
            "blueprintId": blueprintId
        ])
        await refreshGalaxy()
        return res
    }

    func shipDesignUpdateAll(scope: String = "all") async throws -> ShipDesignUpgradeResultDto {
        let res: ShipDesignUpgradeResultDto = try await client.call("ship_design_update_all", params: [
            "scope": scope
        ])
        await refreshGalaxy()
        return res
    }

    /// Mejora las naves elegidas de un diseño antiguo, o de varios si no se indica cuál (la misma orden del panel de flota).
    func shipRefit(blueprintId: Int?, shipIds: [Int]) async throws -> ShipDesignsOverviewDto {
        var params: [String: Any] = ["shipIds": shipIds, "revealAll": revealAll]
        if let blueprintId { params["blueprintId"] = blueprintId }
        let res: ShipRefitResultDto = try await client.call("ship_refit", params: params)
        applySnapshot(res.snapshot, fitCamera: false)
        if selectedFleetId != nil { await refreshFleetControl() }
        return res.overview
    }
}
