import Foundation
import SwiftUI

// MARK: - Mod manager state and RPC actions (`mods_list`, `mods_apply`, engine reload)

@MainActor
final class ModsManagerState: ObservableObject {
    @Published var mods: [ModEntryDto] = []
    @Published var savedSnapshot: [ModEntryDto] = []
    @Published var configPath: String = ""
    @Published var selectedModId: String? = nil

    @Published var isLoading = false
    @Published var isApplying = false
    @Published var loadError: String? = nil
    @Published var statusMessage: String? = nil
    @Published var errorMessage: String? = nil

    var selectedMod: ModEntryDto? {
        if let id = selectedModId, let match = mods.first(where: { $0.id == id }) {
            return match
        }
        return mods.first
    }

    var activeCount: Int {
        mods.filter(\.active).count
    }

    var hasUnsavedChanges: Bool {
        guard mods.count == savedSnapshot.count else { return true }
        for (current, saved) in zip(mods, savedSnapshot) {
            if current.id != saved.id || current.active != saved.active {
                return true
            }
        }
        return false
    }

    /// Sin el Unofficial Code Patch las partidas se crean pero ningún turno termina.
    var missingPatch: Bool { mods.contains { $0.id == "Unofficial Code Patch" && !$0.active } }

    func toggleMod(id: String) {
        guard let idx = mods.firstIndex(where: { $0.id == id }) else { return }
        mods[idx].active.toggle()
        statusMessage = nil
        errorMessage = nil
    }

    func moveMod(id: String, offset: Int) {
        guard let from = mods.firstIndex(where: { $0.id == id }) else { return }
        let to = from + offset
        guard mods.indices.contains(to) else { return }
        let entry = mods.remove(at: from)
        mods.insert(entry, at: to)
        reindexPriorities()
        statusMessage = nil
        errorMessage = nil
    }

    private func reindexPriorities() {
        for idx in mods.indices {
            mods[idx].priority = idx
        }
    }
}

extension GameStore {
    func loadMods() async {
        let state = modsState
        guard !state.isLoading else { return }
        state.isLoading = true
        state.loadError = nil
        do {
            let dto: ModsListDto = try await client.call("mods_list")
            state.mods = dto.mods
            state.savedSnapshot = dto.mods
            state.configPath = dto.configPath
            if let sel = state.selectedModId, dto.mods.contains(where: { $0.id == sel }) {
                // Keep existing selection
            } else {
                state.selectedModId = dto.mods.first?.id
            }
        } catch {
            state.loadError = error.localizedDescription
        }
        state.isLoading = false
    }

    func applyModsAndReload() async {
        let state = modsState
        guard !state.isApplying, !isBusy else { return }

        state.isApplying = true
        state.errorMessage = nil
        state.statusMessage = nil
        isBusy = true
        errorMessage = nil

        defer {
            isBusy = false
            state.isApplying = false
        }

        let payload: [[String: Any]] = state.mods.enumerated().map { idx, mod in
            [
                "id": mod.id,
                "active": mod.active,
                "priority": idx
            ]
        }

        do {
            let _: ModsApplyResultDto = try await client.call("mods_apply", params: ["mods": payload])

            client.stop()
            try await client.start()

            let ping: PingResult = try await client.call("ping")
            serverInfo = ping
            AssetCatalog.shared.setModAssetRoots(ping.modFolders ?? [])
            await syncAutosaveConfig()
            await syncTacticalConfig()

            if snapshot != nil {
                resetSessionState()
                snapshot = nil
                selectedStarId = nil
                selectedStarDetail = nil
                selectedColonyDetail = nil
                selectedFleetId = nil
                fleetControl = nil
                fleetShipSelection = []
            }

            newGameFlow.invalidateCatalogForModChange()
            await refreshSaves()
            await loadMods()

            let message = "Mods reloaded (\(ping.mods.count) active)."
            state.statusMessage = message
            statusBanner = message
        } catch {
            let text = error.localizedDescription
            state.errorMessage = text
            errorMessage = text
        }
    }
}
