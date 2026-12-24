import AppKit
import SwiftUI

/// Aviso sobre el menú principal mientras arranca el motor (MooServer); si falla o se detiene, permite reintentar o salir.
struct EngineStartupDialog: View {
    @ObservedObject var store: GameStore
    /// La entrada del título cubre un arranque normal: el aviso sale solo si tarda más.
    @State private var slow = !Self.first
    private static var first = true

    var body: some View {
        if let error = store.bootError, !store.isBooting {
            let stopped = store.engineStopped
            MooPopup(title: stopped ? "The game engine stopped" : "The game engine could not start", width: 640, onCancel: {}) {
                Text(error).lineLimit(8).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } buttons: {
                MooButton("Quit") { NSApp.terminate(nil) }
                MooButton(stopped ? "Restart" : "Try again", .primary, key: .return) {
                    Task {
                        await store.boot()
                        if stopped, store.bootError == nil { store.openLoadGame(returnTo: .main) }
                    }
                }
            }
        } else {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    MooLabel("Starting the game")
                    Text("Loading the game data and your mods.").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                }
            }
            .padding(.horizontal, 18)
            .frame(height: 60)
            .mooPanel(floating: true)
            .padding(.bottom, 64)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .opacity(slow ? 1 : 0)
            .animation(.easeOut(duration: 0.4), value: slow)
            .task { try? await Task.sleep(for: .seconds(5)); slow = true }
            .onDisappear { Self.first = false }   // al reiniciar el motor sale enseguida
        }
    }
}
