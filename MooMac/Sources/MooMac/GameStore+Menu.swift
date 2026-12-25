import Foundation
import SwiftUI

// MARK: - Menú principal, cargar, guardar, pausa y pantalla de carga (Screens/Menu/)

/// Estado de la pantalla de carga mientras corre `load_save` o `new_game`.
struct MenuLoadingInfo: Equatable {
    let title: String
    let subtitle: String
    var raceFolder: String? = nil
}

/// Resultado de `delete_save`.
struct DeleteSaveResult: Decodable {
    let ok: Bool
    let path: String
}

/// Entrada del Salón de la Fama (`hall_of_fame`, formato `HallOfFame.ucp` del juego original).
struct HallOfFameEntryDto: Decodable, Identifiable, Equatable {
    let rank: Int
    let emperorName: String
    let raceKey: String
    let raceName: String
    let raceAssetFolder: String
    let colorHex: String
    let difficultyKey: String
    let difficultyName: String
    let score: Int
    let isDefault: Bool?
    let victoryType: String?
    let galaxySize: String?
    let turns: Int?
    let date: String?

    var id: String { "\(rank)-\(emperorName)-\(raceKey)-\(score)" }
    var isClassicDefault: Bool { isDefault ?? false }
}

/// Respuesta de `hall_of_fame`.
struct HallOfFameDto: Decodable, Equatable {
    let entries: [HallOfFameEntryDto]
    let sourcePath: String
    let hasFile: Bool
}

/// Línea de créditos del juego (`credits_data`, tipos de `SWFCredits.Types`).
struct CreditsLineDto: Decodable, Equatable {
    let type: Int   // 0=title, 1=subtitle, 2=person, 3=center_person
    let text: String
}

/// Respuesta de `credits_data`.
struct CreditsDataDto: Decodable, Equatable {
    let lines: [CreditsLineDto]
    let sourcePath: String
}

/// Resultado de intentar guardar desde `SavesView` (distingue archivo existente para pedir confirmación).
enum SaveGameOutcome {
    case saved(SaveGameResult)
    case exists
    case failed(String)
}

/// Un save hecho con otros mods (código «mods» de `load_save`): los que faltan y los que sobran; sin ninguno, solo cambió el orden.
struct SaveModsAsk {
    let save: SaveFileInfo
    let missing: [String]
    let added: [String]
}

extension GameStore {
    // MARK: Salir y caída del motor

    /// Con el motor caído o mientras se carga otra partida no hay nada que perder.
    var mustAskToQuit: Bool {
        snapshot != nil && !quitConfirmed && bootError == nil && !isBooting && loadingOverlay == nil
    }

    func askQuit() {
        if let g = VictoryCinema.shared.pending(self) { VictoryCinema.shared.replay(self, g) }   // si cancela, la cinemática vuelve a empezar con su voz
        modsAsk = nil   // taparía la pregunta
        if menuRoute != .inGame {
            let back = menuRoute
            quitCancel = { [weak self] in self?.menuRoute = back }
            NewGamePickerCoordinator.shared.cancel()
            menuRoute = .inGame
        }
        quitRequest = true
    }

    /// El motor se detuvo solo: la partida abierta vivía en él. EngineStartupDialog ofrece reiniciarlo.
    func engineDied() {
        guard !isBooting, bootError == nil else { return }
        let playing = snapshot != nil
        returnToMainMenu()
        engineStopped = true
        bootError = playing ? "Progress since the last save or autosave was lost. Restart the engine to reload." : "Restart it to keep playing."
    }

    /// Carpeta alternativa de saves para pruebas (`MOO_SAVES_DIR`), así nunca se escribe ni borra en `~/Master of Orion/Saves`.
    var savesDirectoryOverride: String? {
        guard let raw = ProcessInfo.processInfo.environment["MOO_SAVES_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    /// Parámetros opcionales de carpeta para `list_saves`.
    func listSavesParams() -> [String: Any]? {
        savesDirectoryOverride.map { ["directory": $0] }
    }

    /// true si hay partida cargada y se puede guardar (fuera de pausas de turno como Consejo o audiencia de la IA y del fin de partida pendiente).
    var canOpenSaveGame: Bool {
        snapshot != nil && tactical == nil && !turnoEnPausa && !isBusy && !isBooting && loadingOverlay == nil && endGame == nil   // con el fin pendiente el servidor no guarda
    }

    // MARK: Permisos de navegación (⌘O, ⌘S, ⌘T y los botones de los menús pasan por aquí)

    /// Nada cambia de pantalla detrás de una confirmación abierta ni durante un arranque, una carga o una orden en curso.
    private var navegacionLibre: Bool {
        !isBooting && !isBusy && loadingOverlay == nil && !menuConfirmationOpen && VictoryCinema.shared.pending(self) == nil
    }

    /// Cargar se abre desde el mapa, el menú principal y la pausa; si ya está abierto, Guardar, o la partida nueva, no.
    var canOpenLoadGame: Bool {
        guard navegacionLibre else { return false }
        switch menuRoute {
        case nil: return snapshot != nil
        case .main?, .inGame?: return true
        default: return false
        }
    }

    /// Guardar se abre desde el mapa o la pausa, con una partida activa y fuera de una pausa del turno.
    var canShowSaveGame: Bool {
        guard canOpenSaveGame, navegacionLibre else { return false }
        return menuRoute == nil || menuRoute == .inGame
    }

    /// Investigación (⌘T) solo con partida y sin ningún menú, carga ni confirmación encima.
    var canOpenTechTree: Bool {
        // Investigación o el buscador taparían el popup, el aviso o la audiencia, y sus órdenes fallan
        snapshot != nil && menuRoute == nil && navegacionLibre && endGame == nil
            && !modalPopupOpen && postTurnQueue.isEmpty && combat.audience == nil && tactical == nil
    }

    /// El mapa (Metal y globos de planetas) queda tapado por completo: arranque o menú opaco (principal, Cargar, partida nueva).
    /// Guardar y Pausa dejan ver el mapa detrás, así que ahí sigue dibujándose.
    var mapaTapado: Bool {
        isBooting || tactical != nil || (menuRoute.map { !$0.overlaysGame } ?? false)
    }

    /// Tapado también por una pantalla del turno a ventana completa (Consejo, GNN, audiencia, batalla, asalto) o la cinemática del fin:
    /// las capas del mapa dejan de dibujar. Los globos (PlanetSpin) no la usan: algunas de esas pantallas muestran uno.
    var mapaOculto: Bool { mapaTapado || frontCoversTopBar || VictoryCinema.shared.pending(self) != nil }

    /// Saves ordenados del más reciente al más antiguo (por `lastTimePlayed` si viene, o `modifiedUtc`).
    var sortedSaves: [SaveFileInfo] {
        saves.sorted { $0.sortDate > $1.sortDate }
    }

    /// Save más reciente para la tarjeta CONTINUE del menú principal (ignora las entradas ilegibles, que siguen en la lista).
    var mostRecentSave: SaveFileInfo? {
        sortedSaves.first { $0.isReadable }
    }

    /// Nombre sugerido como en SWFInGameSave.FillScreen: `<Imperio>-<yyyyMMdd>-<turno>`.
    var suggestedSaveName: String {
        guard let snap = snapshot else { return "Save" }
        let rawEmpire = snap.player.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let empire = rawEmpire.isEmpty ? "Empire" : rawEmpire
        let cleanEmpire = empire
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd"
        return "\(cleanEmpire)-\(df.string(from: Date()))-\(snap.turn)"
    }

    /// Abre la pantalla de cargar partida recordando a dónde volver con BACK.
    /// La lista de saves la lee la propia vista al aparecer (una sola lectura por entrada).
    func openLoadGame(returnTo: MenuRoute? = nil) {
        guard canOpenLoadGame else { return }
        NewGamePickerCoordinator.shared.cancel()
        if let returnTo {
            loadReturnRoute = returnTo
        } else if let current = menuRoute {
            loadReturnRoute = current
        } else {
            loadReturnRoute = snapshot != nil ? nil : .main
        }
        menuRoute = .loadGame
    }

    /// BACK de Cargar: vuelve a la ruta desde la que se abrió (si no hay partida, nunca al mapa vacío).
    func closeLoadGame() {
        guard menuRoute == .loadGame else { return }
        menuRoute = loadReturnRoute ?? (snapshot == nil ? .main : nil)
    }

    /// Opciones se abre desde el menú principal, la pausa o el mapa (⌘,).
    var canOpenOptions: Bool {
        guard navegacionLibre else { return false }
        switch menuRoute {
        case nil: return snapshot != nil
        case .main?, .inGame?: return true
        default: return false
        }
    }

    /// Abre la pantalla de opciones recordando a dónde volver con DONE / Esc.
    func openOptions(returnTo: MenuRoute? = nil) {
        guard canOpenOptions else { return }
        NewGamePickerCoordinator.shared.cancel()
        if let returnTo {
            optionsReturnRoute = returnTo
        } else if let current = menuRoute {
            optionsReturnRoute = current
        } else {
            optionsReturnRoute = snapshot != nil ? nil : .main
        }
        menuRoute = .options
    }

    /// Cierra OptionsView y vuelve a la ruta previa.
    func closeOptions() {
        guard menuRoute == .options else { return }
        menuRoute = optionsReturnRoute ?? (snapshot == nil ? .main : nil)
    }

    /// Abre la pantalla de guardar partida (solo con partida activa, fuera de una pausa del turno y sin menú ni confirmación encima).
    func openSaveGame() {
        guard canShowSaveGame else { return }
        NewGamePickerCoordinator.shared.cancel()
        menuRoute = .saveGame
    }

    /// Abre o cierra el menú de pausa sobre la partida (botón de engranaje o Esc en el mapa).
    func openInGameMenu() {
        guard !isBooting, snapshot != nil else { return }
        if menuRoute == .inGame {
            menuRoute = nil
        } else {
            NewGamePickerCoordinator.shared.cancel()
            menuRoute = .inGame
        }
    }

    /// Vuelve al menú principal descartando la partida actual en la interfaz.
    func returnToMainMenu() {
        NewGamePickerCoordinator.shared.cancel()
        resetSessionState()
        snapshot = nil
        selectedStarId = nil
        selectedStarDetail = nil
        selectedColonyDetail = nil
        selectedFleetId = nil
        fleetControl = nil
        fleetShipSelection = []
        hideTopBar = false
        modalPopupOpen = false
        quitCancel = nil
        menuRoute = .main
    }

    /// Carga un save desde el menú con pantalla de carga y cierra el menú si tuvo éxito.
    @discardableResult
    func loadSaveFromMenu(_ save: SaveFileInfo, anyMods: Bool = false) async -> Bool {
        NewGamePickerCoordinator.shared.cancel()
        loadingOverlay = MenuLoadingInfo(title: save.resolvedRaceName, subtitle: "Loading \(save.shortTitle)…", raceFolder: save.resolvedRaceAssetFolder)
        defer { loadingOverlay = nil }
        let prevGen = sessionGeneration
        await loadSave(save.path, checkMods: !anyMods)
        if let lines = errorMessage?.split(separator: "\n"), lines.first == "mods" {
            errorMessage = nil
            let names = { (sign: Character) in lines.filter { $0.first == sign }.map { String($0.dropFirst()) } }
            modsAsk = SaveModsAsk(save: save, missing: names("-"), added: names("+"))
            return false
        }
        if sessionGeneration != prevGen && snapshot != nil {
            menuRoute = nil
            return true
        }
        return false
    }

    /// Partida rápida (QUICK MATCH): invoca `new_game` sin parámetros para usar todos los valores por defecto del original.
    @discardableResult
    func quickMatch() async -> Bool {
        NewGamePickerCoordinator.shared.cancel()
        loadingOverlay = MenuLoadingInfo(title: "Quick match", subtitle: "Creating the galaxy…")
        defer { loadingOverlay = nil }
        let prevGen = sessionGeneration
        await runBusy("Generating galaxy…") {
            let params: [String: Any]? = self.revealAll ? ["revealAll": true] : nil
            let snap = try await self.callNewGameAnySeed(params)
            self.resetSessionState()
            self.applySnapshot(snap, fitCamera: true)
            self.selectedColonyDetail = nil
            await self.selectFleet(nil)
            if let cap = snap.stars.first(where: { $0.hasPlayerColony }) {
                await self.selectStar(cap.id)
            }
        }
        if sessionGeneration != prevGen && snapshot != nil {
            menuRoute = nil
            return true
        }
        return false
    }

    /// Guarda la partida usando `save_game {name, overwrite, directory?}`.
    /// Si el archivo existe y `overwrite == false`, devuelve `.exists` para mostrar la confirmación.
    func saveGameFromMenu(name: String, overwrite: Bool = false) async -> SaveGameOutcome {
        guard canOpenSaveGame else {
            return .failed("Cannot save while a turn decision or council vote is in progress.")
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failed("Enter a name for the saved game.")
        }
        var params: [String: Any] = ["name": trimmed, "overwrite": overwrite]
        if let dir = savesDirectoryOverride {
            params["directory"] = dir
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let res: SaveGameResult = try await client.call("save_game", params: params)
            statusBanner = "Saved game to \(URL(fileURLWithPath: res.path).lastPathComponent)."
            await refreshSaves()
            return .saved(res)
        } catch let err as ServerClientError {
            if case .rpcError(let msg) = err, msg.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "exists" {
                return .exists
            }
            // El servidor reserva «default» y los que empiezan con «autosave»
            if case .rpcError(let msg) = err, msg.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "reserved" {
                return .failed("That name is reserved for the autosaves. Choose another name.")
            }
            return .failed(err.localizedDescription)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Borra un save usando `delete_save {path, directory?}` y refresca la lista.
    @discardableResult
    func deleteSave(_ save: SaveFileInfo) async -> Bool {
        var params: [String: Any] = ["path": save.path]
        if let dir = savesDirectoryOverride {
            params["directory"] = dir
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let _: DeleteSaveResult = try await client.call("delete_save", params: params)
            await refreshSaves()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// Lee el Salón de la Fama desde el servidor (`hall_of_fame`, respetando `MOO_SAVES_DIR` en pruebas).
    func loadHallOfFame() async throws -> HallOfFameDto {
        try await client.call("hall_of_fame", params: listSavesParams())
    }

    /// Lee los créditos oficiales desde el servidor (`credits_data`).
    func loadCredits() async throws -> CreditsDataDto {
        try await client.call("credits_data")
    }

    /// Esc en el mapa galáctico cuando no hay pantallas ni popups encima:
    /// primero cancela una orden de movimiento o cierra un panel flotante; si no hay nada que cerrar, abre el menú de pausa.
    func handleMapEscape() {
        guard !isBooting, !isBusy, snapshot != nil, menuRoute == nil, screen == .galaxy,
              postTurnQueue.isEmpty, !modalPopupOpen,
              combat.confirm == nil, combat.audience == nil else { return }
        if pendingMoveFleetId != nil {
            cancelMoveFleet()
        } else if rightPanel != .none {
            rightPanel = .none
        } else if selectedFleetId != nil {
            Task { await selectFleet(nil) }
        } else {
            menuRoute = .inGame
        }
    }
}

// MARK: - Utilidades de fecha y presentación para SaveFileInfo

extension SaveFileInfo {
    /// Nombre sin extensión `.save` para mostrar en listas.
    var displayName: String {
        name.lowercased().hasSuffix(".save") ? String(name.dropLast(5)) : name
    }

    /// true si lo escribió el autoguardado (`default.save` del original o `autosave_*`).
    var isAutosave: Bool {
        displayName.lowercased() == "default" || displayName.lowercased().hasPrefix("autosave")
    }

    /// Nombre en la lista: los autoguardados no muestran el del archivo.
    var listName: String {
        guard isAutosave else { return displayName }
        return displayName.lowercased() == "autosave_turnstart" ? "Autosave, start of turn" : "Autosave"
    }

    /// "turn 77" para frases y popups; el nombre del archivo si no se pudo leer.
    var shortTitle: String { lastTurn.map { "turn \($0)" } ?? displayName }

    var galaxyText: String? {
        let parts = [galaxyModelName, galaxySizeName].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var playTimeText: String? {
        guard let s = playTimeSeconds, s >= 60 else { return nil }
        return s >= 3600 ? "\(s / 3600) h \(s % 3600 / 60) min" : "\(s / 60) min"
    }

    /// Fecha para ordenar (prioriza `lastTimePlayed` del encabezado del save sobre `modifiedUtc`).
    var sortDate: Date {
        Self.parseISO(lastTimePlayed) ?? Self.parseISO(modifiedUtc) ?? .distantPast
    }

    /// "Today, 21:25", "Yesterday, 21:25", "23 Jun, 22:50" o "23 Jun 2025".
    var when: String {
        let d = sortDate, cal = Calendar.current
        if d == .distantPast { return "" }
        if cal.isDateInToday(d) { return "Today, " + Self.time.string(from: d) }
        if cal.isDateInYesterday(d) { return "Yesterday, " + Self.time.string(from: d) }
        return cal.isDate(d, equalTo: Date(), toGranularity: .year) ? Self.day.string(from: d) : Self.dayYear.string(from: d)
    }

    /// Carpeta de assets de la raza (`assets/races/<folder>/...`), con respaldo si el servidor aún no la devuelve.
    var resolvedRaceAssetFolder: String {
        if let f = raceAssetFolder, !f.isEmpty { return f }
        return Self.fallbackRaceMeta(for: localRaceKey).folder
    }

    /// Nombre legible de la raza, con respaldo desde `localRaceKey`.
    var resolvedRaceName: String {
        if let r = raceName, !r.isEmpty { return r }
        return Self.fallbackRaceMeta(for: localRaceKey).name
    }

    /// Color de la raza en hex, con respaldo desde `localRaceKey`.
    var resolvedColorHex: String {
        if let c = colorHex, !c.isEmpty { return c }
        return Self.fallbackRaceMeta(for: localRaceKey).color
    }

    /// Tamaño legible en KB / MB.
    var formattedSize: String {
        if sizeBytes >= 1024 * 1024 {
            return String(format: "%.1f MB", Double(sizeBytes) / (1024.0 * 1024.0))
        }
        return "\(max(1, sizeBytes / 1024)) KB"
    }

    private static let isoWithFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }
    private static let time = formatter("HH:mm"), day = formatter("d MMM, HH:mm"), dayYear = formatter("d MMM yyyy")

    private static func parseISO(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return isoWithFrac.date(from: raw) ?? isoPlain.date(from: raw)
    }

    private static func fallbackRaceMeta(for key: String?) -> (name: String, folder: String, color: String) {
        let k = (key ?? "").lowercased()
        if k.contains("human") { return ("Humans", "human", "#4A90E2") }
        if k.contains("psilon") { return ("Psilons", "psilon", "#32D4FF") }
        if k.contains("meklar") { return ("Meklar", "meklar", "#A8B5C4") }
        if k.contains("alkari") { return ("Alkari", "alkari", "#F2C94C") }
        if k.contains("bulrathi") { return ("Bulrathi", "bulrathi", "#D47A3A") }
        if k.contains("klackon") { return ("Klackon", "klackon", "#E8B923") }
        if k.contains("sakkra") { return ("Sakkra", "sakkra", "#48C774") }
        if k.contains("darlok") { return ("Darlok", "darlok", "#9B59B6") }
        if k.contains("mrrshan") { return ("Mrrshan", "mrrshan", "#E0565B") }
        if k.contains("silicoid") { return ("Silicoids", "silicoid", "#C08A5A") }
        if k.contains("terran") { return ("Terran Khanate", "terran", "#D94343") }
        if k.contains("gnolam") { return ("Gnolam", "gnolam", "#D4AF37") }
        if k.contains("elerian") { return ("Elerians", "elerian", "#5DADE2") }
        if k.contains("trilarian") { return ("Trilarians", "trilarian", "#2ECC71") }
        return ("Unknown", "UNKNOWN", "#14D5BC")
    }
}

/// Saves de una misma partida, del más nuevo al más antiguo.
struct SaveGroup: Identifiable {
    let id: String
    var saves: [SaveFileInfo]

    static func from(_ sorted: [SaveFileInfo]) -> [SaveGroup] {
        var groups: [SaveGroup] = [], index: [String: Int] = [:]
        for save in sorted {
            // Sin fecha de inicio (saves muy antiguos), la raza y la galaxia; los ilegibles van juntos
            let key = !save.isReadable ? "unreadable" : (save.firstTimePlayed ?? "\(save.localRaceKey ?? "")|\(save.galaxyText ?? "")")
            if let i = index[key] { groups[i].saves.append(save) } else { index[key] = groups.count; groups.append(SaveGroup(id: key, saves: [save])) }
        }
        return groups.filter { $0.id != "unreadable" } + groups.filter { $0.id == "unreadable" }
    }
}
