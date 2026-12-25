import AppKit
import SwiftUI

// MARK: - Menú principal (escena original del planeta; tarjeta CONTINUE con la última partida)

struct MainMenuView: View {
    @ObservedObject var store: GameStore
    @ObservedObject private var updates = UpdateCheck.shared
    /// 0 = CONTINUE; las órdenes de la lista siguen desde 1.
    @State private var cursor = 0
    /// Las órdenes entran una tras otra cuando el motor está listo; mientras tanto solo se ve el título.
    @State private var shown: Bool

    init(store: GameStore) {
        self.store = store
        _shown = State(initialValue: !store.isBooting)
    }

    private var ready: Bool { !store.isBusy && !store.isBooting }
    private var latest: SaveFileInfo? { store.mostRecentSave }

    private var items: [MenuItem] {
        [MenuItem(title: "NEW GAME", enabled: ready) { store.menuRoute = .raceSelection },
         MenuItem(title: "QUICK MATCH", enabled: ready) { Task { await store.quickMatch() } },
         MenuItem(title: "LOAD GAME", enabled: ready) { store.openLoadGame(returnTo: .main) },
         MenuItem(title: "MODS", enabled: ready) { store.menuRoute = .mods },
         MenuItem(title: "OPTIONS", enabled: ready) { store.openOptions(returnTo: .main) },
         MenuItem(title: "CREDITS", enabled: ready) { store.menuRoute = .credits },
         MenuItem(title: "QUIT") { NSApp.terminate(nil) }]
    }

    var body: some View {
        let firstRow = latest == nil ? 1 : 0
        // Sin partidas guardadas la lista sube al lugar de la tarjeta (durante el arranque aún no se sabe)
        let listTop: CGFloat = latest == nil && !store.isBooting ? 330 : 490

        ZStack(alignment: .topLeading) {
            MenuSpaceBackdrop(camera: .main)

            MenuTitle().offset(x: 58, y: 104).mooMenuCard()

            if let save = latest {
                Button { load(save) } label: {
                    MenuGameCard(folder: save.resolvedRaceAssetFolder, raceName: save.resolvedRaceName, turn: save.lastTurn, colonies: save.colonies,
                                 lines: [[save.galaxySizeName, save.difficultyName].compactMap { $0 }.joined(separator: " · "), save.when].filter { !$0.isEmpty },
                                 caption: "Continue", marked: cursor == 0)
                }
                .buttonStyle(.plain)
                .disabled(!ready)
                .onHover { if $0 { cursor = 0 } }
                .offset(x: 76, y: 318)
                .menuEntrance(shown, 0)
                .mooMenuCard()
            }

            MenuList(items: items, cursor: $cursor, first: 1, shown: shown)
                .frame(width: 300)
                .offset(x: 76, y: listTop)
                .mooMenuCard()

            Text("An unofficial Mac client for Master of Orion (2016). Not affiliated with or endorsed by Wargaming.")
                .font(Moo.body(11)).foregroundStyle(Moo.textSoft)
                .padding(.leading, 76).padding(.bottom, 22)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)

            VStack(alignment: .trailing, spacing: 10) {
                Text(versionLabel).font(Moo.body(11)).foregroundStyle(Moo.textSoft)
                if let v = updates.newVersion {
                    MooButton("Hatysa \(v) is available", .primary, size: .small) { UpdateCheck.openPage() }
                        .help("Opens the download page on GitHub.")
                }
            }
                .padding(.top, 12).padding(.trailing, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)

            MooButton("Hall of Fame", .plain, size: .small) { store.menuRoute = .hallOfFame(nil) }
                .disabled(!ready)
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .menuEntrance(shown, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .menuKey(.upArrow) { cursor = max(firstRow, cursor - 1) }
        .menuKey(.downArrow) { cursor = min(items.count, max(firstRow, cursor) + 1) }
        .menuKey(.return) { run(max(latest == nil ? 1 : 0, cursor)) }
        .onChange(of: store.isBooting, initial: true) { _, booting in if !booting { shown = true } }
        .task { if !store.isBooting, store.bootError == nil { await store.refreshSaves() } }
        .task { await updates.checkOnLaunch() }
    }

    private func run(_ i: Int) {
        guard store.bootError == nil else { return }
        if i == 0, let save = latest { if ready { load(save) } } else if items.indices.contains(i - 1), items[i - 1].enabled { items[i - 1].action() }
    }

    private func load(_ save: SaveFileInfo) { Task { await store.loadSaveFromMenu(save) } }

    private var versionLabel: String {
        guard let info = store.serverInfo else { return "Hatysa" }
        return "Hatysa \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")" + (info.mods.isEmpty ? "" : " · " + Moo.plural(info.mods.count, "mod"))
    }
}

// MARK: - Menú de pausa sobre el mapa (Esc o el engranaje)

struct InGameMenuView: View {
    @ObservedObject var store: GameStore
    private enum Leaving { case menu, quit }
    @State private var leaving: Leaving?
    @State private var cursor = 0

    private var items: [MenuItem] {
        [MenuItem(title: "RESUME", key: "esc") { store.menuRoute = nil },
         MenuItem(title: "SAVE GAME", enabled: store.canOpenSaveGame) { store.openSaveGame() },
         MenuItem(title: "LOAD GAME", enabled: !store.isBusy) { store.openLoadGame(returnTo: .inGame) },
         MenuItem(title: "OPTIONS", enabled: !store.isBusy) { store.openOptions(returnTo: .inGame) },
         MenuItem(title: "MAIN MENU", enabled: !store.isBusy) { leaving = .menu },
         MenuItem(title: "QUIT") { leaving = .quit }]
    }

    var body: some View {
        ZStack {
            Moo.scrim.mooStageScrim { store.menuRoute = nil }

            VStack(alignment: .leading, spacing: 0) {
                if let snap = store.snapshot {
                    MenuGameCard(folder: snap.player.raceAssetFolder, raceName: snap.player.name, turn: snap.turn, colonies: snap.player.coloniesCount,
                                 lines: ["\(snap.year) U.C.P."])
                }
                MenuList(items: items, cursor: $cursor)
                    .padding(.leading, 32).padding(.vertical, 12)
            }
            .frame(width: 400)
            .mooPanel(floating: true)
            .contentShape(Rectangle())
            .onTapGesture { }
            .menuKey(.escape) { store.menuRoute = nil }
            .menuKey(.upArrow) { move(-1) }
            .menuKey(.downArrow) { move(1) }
            .menuKey(.return) { if items[cursor].enabled { items[cursor].action() } }
            .mooCard()
            .mooKeys(off: leaving != nil)

            if let leaving {
                MooPopup(title: leaving == .menu ? "Leave this game?" : "Quit Hatysa?", onCancel: cancelLeaving) {
                    Text("Unsaved progress will be lost.")
                } buttons: {
                    MooButton("Cancel", key: .escape, action: cancelLeaving)
                    MooButton(leaving == .menu ? "Leave game" : "Quit", .confirmDanger) {
                        self.leaving = nil
                        if leaving == .menu { store.returnToMainMenu() } else { store.quitConfirmed = true; NSApp.terminate(nil) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .reportsMenuConfirmation(leaving != nil, store: store)
        // File ▸ Return to Main Menu abre la misma confirmación
        .onChange(of: store.mainMenuConfirmRequest, initial: true) { _, wanted in
            if wanted { leaving = .menu; store.mainMenuConfirmRequest = false }
        }
        // ⌘Q o cerrar la ventana, la de salir
        .onChange(of: store.quitRequest, initial: true) { _, wanted in
            if wanted { leaving = .quit; store.quitRequest = false }
        }
    }

    private func cancelLeaving() {
        leaving = nil
        store.quitCancel?()
        store.quitCancel = nil
    }

    /// Salta las órdenes apagadas.
    private func move(_ step: Int) {
        var i = cursor + step
        while items.indices.contains(i), !items[i].enabled { i += step }
        if items.indices.contains(i) { cursor = i }
    }
}
