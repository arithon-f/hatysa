import AppKit
import SwiftUI

// MARK: - Mods instalados: encender, apagar y ordenar. Los cambios valen al aplicar, que reinicia el motor.

struct ModsView: View {
    @ObservedObject var store: GameStore
    @ObservedObject private var state: ModsManagerState
    @State private var leaving = false

    init(store: GameStore) {
        self.store = store
        self._state = ObservedObject(wrappedValue: store.modsState)
    }

    private var idle: Bool { !state.isApplying && !store.isBusy }

    var body: some View {
        ZStack {
            MenuPage(title: "Mods", keysOff: leaving || state.isApplying) {
                Group {
                    if state.mods.isEmpty, let error = state.loadError {
                        MooEmptyState(title: "The mods could not be loaded", text: error, button: "Try again") { Task { await store.loadMods() } }.mooPanel()
                    } else if state.mods.isEmpty {
                        Group {
                            if state.isLoading { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
                            else { MooEmptyState(title: "No mods installed") }
                        }.mooPanel()
                    } else {
                        HStack(spacing: 16) { list; detail }.disabled(!idle)
                    }
                }
                .frame(width: 1384, height: 720)
                .offset(x: 28, y: 96)
            } leading: {
                MooButton("Back", size: .large, key: .escape) { if state.hasUnsavedChanges { leaving = true } else { store.menuRoute = .main } }.disabled(!idle)
            } trailing: {
                if state.isApplying {
                    ProgressView().controlSize(.small)
                    note("Restarting the game engine with your mods…", Moo.textSoft)
                } else if let error = state.errorMessage { note(error, Moo.danger) }
                else if state.missingPatch { note("Unofficial Code Patch is required.", Moo.warning) }
                else if state.hasUnsavedChanges { note("Apply to activate your changes.", Moo.warning) }
                else if let status = state.statusMessage { note(status, Moo.textSoft) }
                MooButton("Apply", .primary, size: .large) { Task { await store.applyModsAndReload() } }.disabled(!state.hasUnsavedChanges || state.missingPatch || !idle)
            }
            .menuKey(.upArrow) { move(-1) }
            .menuKey(.downArrow) { move(1) }
            .menuKey(.space) { if idle, let mod = state.selectedMod { state.toggleMod(id: mod.id) } }
            .mooKeys(off: leaving || state.isApplying)

            if leaving {
                MooPopup(title: "Leave without applying?", onCancel: { leaving = false }) {
                    Text("Your changes to the mods will be lost.")
                } buttons: {
                    MooButton("Cancel", key: .escape) { leaving = false }
                    MooButton("Leave", .confirmDanger) { store.menuRoute = .main }
                }
            }
        }
        .task {
            state.statusMessage = nil
            state.errorMessage = nil
            await store.loadMods()
        }
    }

    private func note(_ text: String, _ color: Color) -> some View {
        Text(text).font(Moo.body(13)).foregroundStyle(color).lineLimit(2).padding(.trailing, 12)
    }

    private func move(_ step: Int) {
        let i = (state.mods.firstIndex { $0.id == state.selectedMod?.id } ?? 0) + step
        if state.mods.indices.contains(i) { state.selectedModId = state.mods[i].id }
    }

    private var list: some View {
        VStack(spacing: 0) {
            HStack {
                MooLabel("\(state.activeCount) of \(state.mods.count) on")
                Spacer()
                Text("Loaded from top to bottom. A later mod overrides an earlier one.").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
            }
            .padding(.horizontal, 16).frame(height: 40).mooHeaderBand()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(state.mods.enumerated()), id: \.element.id) { i, mod in row(i, mod) }
                }
            }
        }
        .frame(width: 780, height: 720)
        .mooPanel()
    }

    private func row(_ i: Int, _ mod: ModEntryDto) -> some View {
        Button { state.selectedModId = mod.id } label: {
            HStack(spacing: 12) {
                Text("\(i + 1)").font(Moo.body(13)).foregroundStyle(Moo.textSoft).monospacedDigit().frame(width: 20, alignment: .trailing)
                MooCheckbox(isOn: mod.active) { state.toggleMod(id: mod.id) }
                Text(mod.title).font(Moo.body(13, weight: .medium)).foregroundStyle(mod.active ? Moo.text : Moo.textDim).lineLimit(1)
                Spacer(minLength: 12)
                arrow("chevron.up", "Load earlier", i > 0) { state.moveMod(id: mod.id, offset: -1) }
                arrow("chevron.down", "Load later", i < state.mods.count - 1) { state.moveMod(id: mod.id, offset: 1) }
            }
            .padding(.horizontal, 16)
            .mooRow(selected: state.selectedMod?.id == mod.id, height: 44)
        }
        .buttonStyle(.plain)
    }

    private func arrow(_ symbol: String, _ tip: String, _ enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 10, weight: .bold)) }
            .buttonStyle(.moo(.secondary, .small)).disabled(!enabled).help(tip)
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let mod = state.selectedMod {
                HStack(spacing: 12) {
                    Text(mod.title).font(Moo.title(20)).foregroundStyle(Moo.text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    MooButton(mod.active ? "Turn off" : "Turn on", key: .space) { state.toggleMod(id: mod.id) }
                }
                .padding(.horizontal, 20).padding(.vertical, 14).background(Moo.raised)
                ScrollView {
                    let text = mod.description.trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(text.isEmpty ? "This mod has no description." : text)
                        .font(Moo.body(13)).lineSpacing(4).foregroundStyle(Moo.textSoft)
                        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        .padding(20)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Races added by a mod can only be chosen while it is on.")
                    Text(mod.folder).font(Moo.body(11)).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
                .font(Moo.body(13)).foregroundStyle(Moo.textSoft).padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Rectangle().fill(Moo.line).frame(height: 1) }
            }
        }
        .frame(width: 588, height: 720, alignment: .topLeading)
        .mooPanel()
    }
}
