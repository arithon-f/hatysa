import Foundation

// Colony y Empire: datos de GameSession.Colonia.cs, refresco liviano tras cada cambio y lista de origen de las flechas.

/// Desglose de cada cifra de la colonia (cuentas de TooltipGenerator del juego).
struct ColonyTipsDto: Codable {
    let credits, research, food, production, morale, marines, population, security, pollution: [BarraLineaDto]
}

struct ColonyGainDto: Codable, Hashable {
    /// food, research, production, credits, population, morale, pollution, security, marines o command.
    let kind: String
    let amount: Float
}

/// Efecto real de un edificio en esta colonia, textos del juego y consejeros que lo recomiendan.
struct ColonyItemInfoDto: Codable {
    struct Weapon: Codable, Hashable { let name: String; let icon: String; let count: Int }
    let key: String
    let gains: [ColonyGainDto]
    let effects: [[MpRunDto]]
    let description: [MpRunDto]
    let advisors: [String]
    let attack: Int
    let defense: Int
    let weapons: [Weapon]?
}

struct ColonyTemplateDto: Codable, Identifiable {
    struct Item: Codable { let name: String; let icon: String; let built: Bool; let note: String? }
    let id: Int
    let name: String
    let description: String
    let items: [Item]
    /// Solo «Adaptive»: lo que pesa hoy en el imperio. Sus items vienen en el orden en que los construiría, con el porqué en `note`.
    let notes: [String]?
    /// Solo «Adaptive»: lo que hoy deja fuera, con el motivo en `note`.
    let skipped: [Item]?
}

/// Totales de la colonia si se soltara el trabajador en esa fila.
struct ColonyMovePreviewDto: Codable {
    let researchPoints, foodNetDelta, foodGrowthTurns, productionPoints, currentProductionTurns, netCredits: Int
}

private struct PlayerSummaryDto: Codable {
    let player: PlayerSummary
    let pending: [PendingDecisionDto]
}

/// Lista desde la que se abrió la colonia: las flechas la siguen y DONE vuelve a ella.
struct ColonyTrail {
    let ids: [Int]
    /// Filtro o búsqueda activos en la lista; vacío = todas.
    let label: String
}

@MainActor private var trail: ColonyTrail?
/// Algo cambió en una colonia y el mapa todavía no lo sabe: se recarga una sola vez, al volver a él.
@MainActor private var mapStale = false
@MainActor private var cachedOverview: (session: Int, value: EmpireOverviewDto)?

private extension MooScreen {
    var isColonial: Bool { if case .colony = self { return true }; return self == .empire }
}

extension GameStore {
    func colonyTooltips(_ id: Int) async throws -> ColonyTipsDto {
        try await client.call("colony_tooltips", params: ["colonyId": id])
    }

    func colonyItemsInfo(_ id: Int) async throws -> [String: ColonyItemInfoDto] {
        let list: [ColonyItemInfoDto] = try await client.call("colony_items_info", params: ["colonyId": id])
        return Dictionary(list.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
    }

    func colonyTemplates(_ id: Int) async throws -> [ColonyTemplateDto] {
        try await client.call("colony_templates", params: ["colonyId": id])
    }

    /// La plantilla en todas las colonias, sin encender el autobuild de ninguna.
    func colonySetTemplateEverywhere(colonyId: Int, buildKey: Int) async throws -> ColonyViewDto {
        _ = try await empireCall("empire_set_all_build_templates", ["buildKey": buildKey])
        return try await colonyGetView(colonyId)
    }

    func colonyMovePreview(_ id: Int, from: Int, tile: Int, to: Int, bulk: Bool) async throws -> ColonyMovePreviewDto {
        try await client.call("colony_move_preview", params: ["colonyId": id, "fromWorkType": from, "tileIndex": tile, "toWorkType": to, "moveInBulk": bulk])
    }

    func colonyRepeat(_ id: Int, item: ColonyQueueItemDto, on: Bool) async throws -> ColonyViewDto {
        try await client.call("colony_repeat_item", params: ["colonyId": id, "queueIndex": item.index, "repeat": on, "expectedKey": item.key])
    }

    // MARK: Refresco liviano

    /// Tras cambiar una colonia: la barra superior y NEXT TURN al momento; el mapa, al volver a él.
    func coloniesChanged() async {
        mapStale = true
        let session = sessionGeneration
        guard let r: PlayerSummaryDto = try? await client.call("player_summary"), session == sessionGeneration, var s = snapshot else { return }
        s.player = r.player
        s.pending = r.pending
        snapshot = s
    }

    /// Lo llama `screen`: al salir de Empire o Colony hacia otra pantalla el mapa se pone al día, solo si algo cambió.
    func coloniesScreenChanged(from old: MooScreen) {
        guard old.isColonial else { return }
        if !screen.isColonial || screen == .empire {
            trail = nil
            lists["colony"] = nil
        }
        guard !screen.isColonial, mapStale, !suppressColonyExitRefresh else { return }
        mapStale = false
        let session = sessionGeneration
        Task { [weak self] in
            guard let self, session == self.sessionGeneration, self.snapshot != nil else { return }
            await self.refreshGalaxy()
        }
    }

    // MARK: Empire

    /// Última vista del imperio de esta partida: Empire abre con ella y la actualiza por detrás.
    var empireOverview: EmpireOverviewDto? {
        get { cachedOverview.flatMap { $0.session == sessionGeneration ? $0.value : nil } }
        set { cachedOverview = newValue.map { (sessionGeneration, $0) } }
    }

    // MARK: Navegación entre colonias

    var colonyTrail: ColonyTrail? { trail }

    /// Abre una colonia recordando la lista de la que se viene (Empire).
    func openColony(_ id: Int, from list: ColonyTrail) {
        trail = list
        open(.colony(id))
    }

    /// DONE de Colony: vuelve a la lista de origen o al mapa.
    func closeColony() {
        if trail != nil { open(.empire) } else { closeScreen() }
    }
}
