import Foundation

// Cola de producción de la pantalla de colonia (RPC de GameSession.Cola.cs). Devuelven la vista de colonia ya actualizada.

/// Última orden de cola de cada colonia.
@MainActor private var ultimaEnCola: [Int: Task<Void, Never>] = [:]

extension GameStore {
    /// Una orden de cola a la vez por colonia: la siguiente espera su turno. El servidor descarta la que ya no calza con lo que el jugador vio.
    private func enCola(_ colonyId: Int, _ method: String, _ params: [String: Any]) async throws -> ColonyViewDto {
        let previous = ultimaEnCola[colonyId]
        let order = Task {
            await previous?.value
            return try await client.call(method, params: params) as ColonyViewDto
        }
        ultimaEnCola[colonyId] = Task { _ = try? await order.value }
        return try await order.value
    }

    /// Agrega un elemento como el BuildPopup original: con la cola llena (10) reemplaza al último y sin cola visible reemplaza al actual.
    func colonyQueueAdd(colonyId: Int, item: ColonyBuildableDto, quantity: Int = 1) async throws -> ColonyViewDto {
        var params: [String: Any] = ["colonyId": colonyId, "itemType": item.itemType, "key": item.key]
        if let bpId = item.blueprintId { params["blueprintId"] = bpId }
        if quantity > 1 { params["quantity"] = quantity }
        if let race = item.race { params["race"] = race }
        if item.isGroup { params["group"] = true }
        return try await enCola(colonyId, "colony_queue_item", params)
    }

    /// El elemento que el jugador ve en ese lugar; si ya es otro, el servidor no hace nada.
    private func visto(_ colonyId: Int, _ item: ColonyQueueItemDto) -> [String: Any] {
        var params: [String: Any] = ["colonyId": colonyId, "expectedKey": item.key]
        if let bpId = item.blueprintId { params["blueprintId"] = bpId }
        if let race = item.race { params["race"] = race }
        return params
    }

    /// Mueve el elemento a `toIndex` (0 = producción actual), con la acción ReorderProduction del juego.
    func colonyQueueMove(colonyId: Int, item: ColonyQueueItemDto, toIndex: Int) async throws -> ColonyViewDto {
        try await enCola(colonyId, "colony_reorder_item", visto(colonyId, item).merging(["fromIndex": item.index, "toIndex": toIndex]) { $1 })
    }

    /// Cambia cuántas naves lleva un elemento de la cola; lo ya producido se conserva. `from`: las que lleva ahora.
    func colonyQueueSetQuantity(colonyId: Int, item: ColonyQueueItemDto, from: Int, to: Int) async throws -> ColonyViewDto {
        try await enCola(colonyId, "colony_set_quantity", visto(colonyId, item).merging(["queueIndex": item.index, "expectedQuantity": from, "quantity": to]) { $1 })
    }

    func colonyQueueRemove(colonyId: Int, item: ColonyQueueItemDto) async throws -> ColonyViewDto {
        try await enCola(colonyId, "colony_cancel_item", visto(colonyId, item).merging(["queueIndex": item.index]) { $1 })
    }
}
