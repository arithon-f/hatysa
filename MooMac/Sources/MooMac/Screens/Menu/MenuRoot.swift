import SwiftUI

/// Pantallas de menú (fuera de la partida o sobre ella). nil en `GameStore.menuRoute` = se está jugando.
enum MenuRoute: Equatable {
    case main             // CONTINUE, NEW GAME, QUICK MATCH, LOAD GAME, MODS, OPTIONS, CREDITS, QUIT
    case hallOfFame(EndGameDto?)   // MainMenu ▸ HALL OF FAME (abajo a la derecha); con partida, al terminarla
    case credits          // MainMenu ▸ CREDITS
    case mods             // Mods: enable/disable and order installed mods
    case options          // Options: audio and gameplay settings
    case loadGame         // SaveLoad en modo carga
    case saveGame         // InGameSave: guardar la partida en curso
    case inGame           // InGameOptions: menú de pausa sobre el mapa (Esc)
    case raceSelection    // RaceSelection
    case customRace       // CustomRacePopup
    case matchSetup       // MatchSetup: galaxia, rivales y opciones avanzadas

    /// Rutas que se muestran sobre una partida cargada (las demás tapan todo).
    var overlaysGame: Bool { self == .inGame || self == .saveGame || self == .options }

    /// `MOO_MENU=<nombre>` para pruebas con el arnés (main, hof, credits, mods, options, load, save, ingame, race, custom, setup).
    init?(debugName: String) {
        switch debugName.lowercased() {
        case "main": self = .main
        case "hof", "halloffame", "hall_of_fame": self = .hallOfFame(nil)
        case "credits": self = .credits
        case "mods": self = .mods
        case "options", "settings": self = .options
        case "load", "loadgame": self = .loadGame
        case "save", "savegame": self = .saveGame
        case "ingame", "pausa": self = .inGame
        case "race", "races", "raceselection": self = .raceSelection
        case "custom", "customrace": self = .customRace
        case "setup", "matchsetup": self = .matchSetup
        default: return nil
        }
    }
}

/// Raíz de los menús: elige la vista de cada ruta. Cada vista vive en su propio archivo.
struct MenuRoot: View {
    @ObservedObject var store: GameStore
    let route: MenuRoute

    var body: some View {
        ZStack {
            // Cada pantalla se funde sobre la anterior y su contenido corre hacia el lado que corresponde (`mooMenuCard`)
            Group { pantalla }.mooTransition(MooAnim.fadeTransition()).disabled(store.loadingOverlay != nil || store.modsAsk != nil)   // tapado por la carga o el aviso: sus teclas no se escuchan
            if let ask = store.modsAsk { modsPopup(ask).mooDesignScreen() }
        }
        .reportsMenuConfirmation(store.modsAsk != nil, store: store)
    }

    /// Como el original (SWFSaveLoad): cargar un save hecho con otros mods se confirma.
    private func modsPopup(_ ask: SaveModsAsk) -> some View {
        let cancel = { store.modsAsk = nil }
        return MooPopup(title: "This save was made with other mods", onCancel: cancel) {
            VStack(alignment: .leading, spacing: 10) {
                if !ask.missing.isEmpty { Text("Inactive mods in this save: \(ask.missing.joined(separator: ", ")).") }
                if !ask.added.isEmpty { Text("Active mods not in this save: \(ask.added.joined(separator: ", ")).") }
                if ask.missing.isEmpty && ask.added.isEmpty { Text("Same mods, different load order.") }
                Text("It may not load, or it may play differently.")
            }
            .fixedSize(horizontal: false, vertical: true)
        } buttons: {
            MooButton("Cancel", key: .escape, action: cancel)
            MooButton("Load anyway", .primary, key: .return) { cancel(); Task { await store.loadSaveFromMenu(ask.save, anyMods: true) } }
        }
    }

    @ViewBuilder private var pantalla: some View {
        switch route {
        // El principal se ancla al escenario completo (fondo adaptable, logo y botones a la izquierda como el original);
        // el resto son pantallas de diseño 1440×900 centradas, con el fondo cubriendo todo el escenario.
        case .main: MainMenuView(store: store)
        case .hallOfFame(let game): HallOfFameView(store: store, game: game).mooDesignScreen()
        case .credits: CreditsView(store: store).mooDesignScreen()
        case .mods: ModsView(store: store).mooDesignScreen()
        case .options: OptionsView(store: store).mooDesignScreen()
        case .loadGame: SavesView(store: store, saving: false).mooDesignScreen()
        case .saveGame: SavesView(store: store, saving: true).mooDesignScreen()
        case .inGame: InGameMenuView(store: store).mooDesignScreen()
        case .raceSelection: RaceSelectionView(store: store).mooDesignScreen()
        case .customRace: CustomRaceView(store: store).mooDesignScreen()
        case .matchSetup: MatchSetupView(store: store).mooDesignScreen()
        }
    }
}
