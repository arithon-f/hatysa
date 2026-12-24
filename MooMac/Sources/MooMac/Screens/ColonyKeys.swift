import AppKit
import SwiftUI

/// Atajos de UCP en la pantalla de colonia (SWFPlanet.OnUpdate): Control más una letra o un número.
struct ColonyKeys: View {
    let colony: ColonyViewDto
    let onFocus: (Int) -> Void
    let onTemplate: (Int) -> Void
    let onAutobuild: () -> Void
    let onCleanup: () -> Void
    let onAdd: (ColonyBuildableDto) -> Void
    let onRemove: (ColonyQueueItemDto) -> Void

    static let tradeGoods = "colonyproject_trade_goods"
    /// Tecla → enfoque del juego.
    private static let focus: [(key: String, id: Int)] = [("P", 0), ("F", 1), ("R", 2), ("B", 3), ("C", 10), ("G", 7)]

    static func focusHelp(_ options: [ColonyOptionDto]) -> String {
        focus.compactMap { f in options.first { $0.id == f.id }.map { "⌃\(f.key)  \($0.label)" } }.joined(separator: "\n")
    }
    static func templateHelp(_ options: [ColonyOptionDto]) -> String {
        options.filter { (0...9).contains($0.id) }.map { "⌃\($0.id)  \($0.label)" }.joined(separator: "\n")
    }

    var body: some View {
        ZStack {
            ForEach(Self.focus, id: \.key) { f in
                key(f.key) { if f.id != colony.focus, colony.focusOptions.contains(where: { $0.id == f.id }) { onFocus(f.id) } }
            }
            ForEach(0..<10, id: \.self) { t in
                key("\(t)") { if t != colony.autobuildTemplateIndex, colony.autobuildTemplates.contains(where: { $0.id == t }) { onTemplate(t) } }
            }
            key("A", onAutobuild)
            key("U", onCleanup)
            key("T") {
                if !colony.queue.contains(where: { $0.key == Self.tradeGoods }), let item = colony.availableProjects.first(where: { $0.key == Self.tradeGoods }) { onAdd(item) }
            }
            key("I") { if let item = colony.queue.first(where: { $0.key == Self.tradeGoods }) { onRemove(item) } }
        }
        .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }

    /// En la búsqueda, Control con una letra es del campo de texto (⌃A, ⌃F… mueven el cursor).
    private func key(_ k: String, _ action: @escaping () -> Void) -> some View {
        Button("") { if !(NSApp.keyWindow?.firstResponder is NSText) { action() } }
            .keyboardShortcut(KeyEquivalent(Character(k.lowercased())), modifiers: .control)
    }
}
