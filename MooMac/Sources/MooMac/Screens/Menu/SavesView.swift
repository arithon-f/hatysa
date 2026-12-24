import AppKit
import SwiftUI

// MARK: - Partidas guardadas: cargar y guardar en la misma pantalla, con los saves agrupados por partida

struct SavesView: View {
    @ObservedObject var store: GameStore
    let saving: Bool

    private enum Ask {
        case delete(SaveFileInfo), load(SaveFileInfo)
        /// Archivo exacto que se pidió sobrescribir: es el único que se escribe, diga lo que diga después el campo.
        case overwrite(String)
    }

    @State private var search = ""
    @State private var selectedId: String?
    @State private var ask: Ask?
    @State private var name = ""
    @State private var nameError: String?
    @State private var loaded = false
    @FocusState private var nameFocused: Bool

    // MARK: Datos

    private var groups: [SaveGroup] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        // Al guardar no se ofrecen los autoguardados: el juego los vuelve a escribir
        return SaveGroup.from(store.sortedSaves.filter { save in
            if saving && save.isAutosave { return false }
            if q.isEmpty { return true }
            return [save.listName, save.name, save.resolvedRaceName, save.leaderName, save.shortTitle, save.galaxyText, save.difficultyName, save.when]
                .contains { $0?.lowercased().contains(q) == true }
        })
    }

    private var selected: SaveFileInfo? {
        let all = groups.flatMap(\.saves)
        if saving { return target.flatMap { t in all.first { $0.name.lowercased() == t.lowercased() } } }
        return all.first { $0.id == selectedId } ?? all.first
    }

    /// Nombre de archivo normalizado (recorte + `.save` si falta); nil si no queda nombre.
    private var target: String? {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = (t.lowercased().hasSuffix(".save") ? String(t.dropLast(5)) : t).trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? nil : base + ".save"
    }

    private var canSave: Bool { target != nil && store.canOpenSaveGame }
    private var canLoad: Bool { selected?.isReadable == true && !store.isBusy }

    // MARK: Pantalla

    var body: some View {
        ZStack {
            MenuPage(title: saving ? "Save game" : "Saved games", keysOff: ask != nil) {
                listPanel.offset(x: 28, y: 96)
                detailPanel.offset(x: 868, y: 96)
            } leading: {
                MooButton("Back", size: .large, key: .escape, action: back)
            } trailing: {
                MooButton("Delete", .danger, size: .large) { if let s = selected { ask = .delete(s) } }.disabled(selected == nil || store.isBusy)
                if saving {
                    MooButton("Save game", .primary, size: .large, key: .return) { submit() }.disabled(!canSave)
                } else {
                    MooButton("Load", .primary, size: .large, key: .return) { requestLoad() }.disabled(!canLoad)
                }
            }
            .menuKey(.upArrow) { move(-1) }
            .menuKey(.downArrow) { move(1) }
            .mooKeys(off: ask != nil)

            if let ask { popup(ask) }
        }
        .reportsMenuConfirmation(ask != nil, store: store)
        .task {
            if saving, name.isEmpty { name = store.suggestedSaveName; nameFocused = true }
            await store.refreshSaves()
            loaded = true
        }
    }

    private func back() {
        if saving { store.menuRoute = .inGame } else { store.closeLoadGame() }
    }

    // MARK: Lista

    private var listPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if saving {
                    TextField("", text: $name, prompt: Text("Name of the save").foregroundStyle(Moo.textDim))
                        .textFieldStyle(.plain).font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.text)
                        .focused($nameFocused)
                        .onSubmit { submit() }
                        .onExitCommand(perform: back)
                        .padding(.horizontal, 10).frame(height: 28).mooField(focused: nameFocused)
                        .onChange(of: name) { nameError = nil; if name.count > 100 { name = String(name.prefix(100)) } }
                } else {
                    Text(Moo.plural(store.saves.count, "save") + " in " + Moo.plural(SaveGroup.from(store.sortedSaves).filter { $0.id != "unreadable" }.count, "game"))
                        .font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                    Spacer()
                }
                MooSearchField(placeholder: "Search race, turn or name", text: $search, width: 230)
                    .onSubmit { if saving { submit() } else { requestLoad() } }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                    .onKeyPress(.downArrow) { move(1); return .handled }
            }
            if saving, let text = store.turnoEnPausa ? "Answer the pending vote, proposal or attack before saving." : nameError {
                Text(text).font(Moo.body(13)).foregroundStyle(Moo.danger)
            }
            if groups.isEmpty {
                if !search.isEmpty {
                    MooEmptyState(title: "No match for “\(search)”", button: "Clear search") { search = "" }
                } else if loaded {
                    MooEmptyState(title: "No saved games yet")
                } else {
                    Spacer()
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(groups) { group in
                                groupHeader(group)
                                ForEach(group.saves) { row($0) }
                                Color.clear.frame(height: 14)
                            }
                        }
                    }
                    .onChange(of: selected?.id) { _, id in if let id { proxy.scrollTo(id) } }
                }
            }
        }
        .padding(14)
        .frame(width: 820, height: 720, alignment: .topLeading)
        .mooPanel()
    }

    private func groupHeader(_ g: SaveGroup) -> some View {
        let s = g.saves[0], bad = g.id == "unreadable"
        return HStack(spacing: 14) {
            GameAssetImage(bad ? nil : AssetCatalog.shared.raceLogo(folder: s.resolvedRaceAssetFolder), fallback: bad ? "questionmark" : "shield.fill").frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(bad ? "DAMAGED FILES" : s.resolvedRaceName.uppercased()).font(Moo.title(16)).raceText(bad ? Moo.textSoft : Moo.race(s.resolvedColorHex))
                if !bad { Text(Moo.plural(g.saves.count, "save") + ", last " + Self.lowerFirst(s.when)).font(Moo.body(13)).foregroundStyle(Moo.textSoft) }
            }
            Spacer()
            if let t = s.lastTurn, !bad { Text(verbatim: "Turn \(t)").font(Moo.body(13)).foregroundStyle(Moo.textSoft) }
        }
        .padding(.horizontal, 16)
        .frame(height: 64)
        .background(Moo.raised, in: MooStyle.tile)
    }

    private static func lowerFirst(_ s: String) -> String { s.hasPrefix("Today") || s.hasPrefix("Yesterday") ? s.prefix(1).lowercased() + s.dropFirst() : s }

    private func row(_ s: SaveFileInfo) -> some View {
        Button {
            let e = NSApp.currentEvent
            pick(s)
            if !saving, let e, e.type == .leftMouseUp || e.type == .leftMouseDown, e.clickCount >= 2 { requestLoad() }   // clickCount falla en eventos que no son del ratón
        } label: {
            HStack(spacing: 0) {
                Text(verbatim: s.lastTurn.map { "Turn \($0)" } ?? "–").font(Moo.body(13, weight: .bold)).foregroundStyle(s.lastTurn == nil ? Moo.textDim : Moo.text).frame(width: 110, alignment: .leading)
                Text(s.listName).font(Moo.body(13)).foregroundStyle(s.isAutosave ? Moo.textDim : Moo.textSoft).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 12)
                Text(s.when).font(Moo.body(13)).foregroundStyle(Moo.textSoft).monospacedDigit()
            }
            .padding(.horizontal, 16)
            .mooRow(selected: selected?.id == s.id, height: 42)
        }
        .buttonStyle(.plain)
        .id(s.id)
    }

    private func pick(_ s: SaveFileInfo) {
        if saving { name = s.displayName } else { selectedId = s.id }
    }

    private func move(_ step: Int) {
        let all = groups.flatMap(\.saves)
        guard !all.isEmpty else { return }
        let i = all.firstIndex { $0.id == selected?.id }.map { $0 + step } ?? 0
        if all.indices.contains(i) { pick(all[i]) }
    }

    // MARK: Detalle

    @ViewBuilder private var detailPanel: some View {
        if saving, let snap = store.snapshot {
            let me = snap.civilizations.first(where: \.isLocal)
            detail(folder: snap.player.raceAssetFolder, title: snap.player.name, colorHex: snap.player.colorHex, leader: "", facts: [
                ("Turn", "\(snap.turn)"),
                ("Colonies", Moo.num(snap.player.coloniesCount)),
                ("Population", Moo.num(snap.player.population)),
                ("Credits", Moo.num(Double(snap.player.credits).rounded(.down))),
                ("Score", Moo.num(Int(me?.score ?? 0))),
                ("At war with", Moo.plural(snap.civilizations.filter { $0.atWarWithLocal && $0.isAlive && $0.isMajor && $0.hasContactWithLocal }.count, "empire")),
                ("Races met", Moo.num(snap.civilizations.filter { !$0.isLocal && $0.isMajor && $0.hasContactWithLocal }.count))
            ], footer: nil)
        } else if let s = selected {
            detail(folder: s.resolvedRaceAssetFolder, title: s.isReadable ? s.resolvedRaceName : "Damaged file", colorHex: s.resolvedColorHex, leader: s.leaderName ?? "", facts: [
                ("Turn", s.lastTurn.map { "\($0)" }),
                ("Colonies", s.colonies.map { Moo.num($0) }),
                ("Score", s.score.map { Moo.num($0) }),
                ("Galaxy", s.galaxyText),
                ("Difficulty", s.difficultyName),
                ("Time played", s.playTimeText),
                ("Saved", s.when)
            ].compactMap { label, value in value.map { (label, $0) } },
            footer: "\(s.name) · \(s.formattedSize)" + (s.modCount.map { $0 > 0 ? " · " + Moo.plural($0, "mod") : "" } ?? ""))
        } else {
            Color.clear.frame(width: 544, height: 720).mooPanel()
        }
    }

    private func detail(folder: String, title: String, colorHex: String, leader: String, facts: [(String, String)], footer: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title.uppercased()).font(Moo.title(26)).raceText(Moo.race(colorHex)).lineLimit(1)
            if !leader.isEmpty { Text(leader).font(Moo.body(13)).foregroundStyle(Moo.textSoft) }
            VStack(alignment: .leading, spacing: 12) { ForEach(facts, id: \.0) { MenuFact($0.0, $0.1) } }.padding(.top, 22)
            Spacer(minLength: 0)
            if let footer { Text(footer).font(Moo.body(11)).foregroundStyle(Moo.textSoft).lineLimit(1).truncationMode(.middle) }
        }
        .padding(.horizontal, 24).padding(.vertical, 20)
        .frame(width: 544, height: 720, alignment: .topLeading)
        .background(alignment: .topTrailing) {
            if let img = AssetCatalog.shared.racePortrait(folder: folder) {
                Image(nsImage: img).resizable().interpolation(.high).scaledToFit().frame(height: 760)
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.4)], startPoint: .leading, endPoint: .trailing))
                    .offset(x: 30, y: 20)
                    .frame(width: 544, height: 720, alignment: .topTrailing)
                    .clipped()
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .clear, location: 0.94)], startPoint: .top, endPoint: .bottom))
            }
        }
        .mooPanel()
    }

    // MARK: Órdenes

    private func requestLoad() {
        guard ask == nil, canLoad, let s = selected else { return }
        if store.snapshot == nil { Task { await store.loadSaveFromMenu(s) } } else { ask = .load(s) }
    }

    private func submit(_ file: String? = nil, overwrite: Bool = false) {
        guard ask == nil, let file = file ?? target, store.canOpenSaveGame else { return }
        nameError = nil
        Task {
            switch await store.saveGameFromMenu(name: file, overwrite: overwrite) {
            case .saved: store.menuRoute = nil
            case .exists: nameFocused = false; ask = .overwrite(file)
            case .failed(let msg): nameError = msg
            }
        }
    }

    @ViewBuilder private func popup(_ ask: Ask) -> some View {
        let cancel = { self.ask = nil }
        switch ask {
        case .delete(let s):
            MooPopup(title: "Delete this save?", onCancel: cancel) {
                Text("\(s.resolvedRaceName), \(s.shortTitle), saved \(Self.lowerFirst(s.when)). \(s.name) will be permanently deleted.").fixedSize(horizontal: false, vertical: true)
            } buttons: {
                MooButton("Cancel", key: .escape, action: cancel)
                MooButton("Delete", .confirmDanger) {
                    cancel()
                    let all = groups.flatMap(\.saves), i = all.firstIndex { $0.id == s.id }
                    let next = i.flatMap { all.indices.contains($0 + 1) ? all[$0 + 1] : ($0 > 0 ? all[$0 - 1] : nil) }
                    Task { if await store.deleteSave(s), !saving { selectedId = next?.id } }
                }
            }
        case .load(let s):
            MooPopup(title: "Load \(s.shortTitle)?", onCancel: cancel) {
                Text("Your current game will close. Unsaved progress will be lost.").fixedSize(horizontal: false, vertical: true)
            } buttons: {
                MooButton("Cancel", key: .escape, action: cancel)
                MooButton("Load", .confirmDanger) { cancel(); Task { await store.loadSaveFromMenu(s) } }
            }
        case .overwrite(let file):
            MooPopup(title: "Overwrite this save?", onCancel: cancel) {
                Text("\(file) will be replaced with your current game.").fixedSize(horizontal: false, vertical: true)
            } buttons: {
                MooButton("Cancel", key: .escape, action: cancel)
                MooButton("Overwrite", .confirmDanger) { cancel(); submit(file, overwrite: true) }
            }
        }
    }
}
