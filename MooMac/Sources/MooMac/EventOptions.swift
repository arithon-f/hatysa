import SwiftUI

// MARK: - Options ▸ EVENTS: cómo se presenta cada cosa que pasa en el turno

/// `full` = pantalla completa, `panel` = ventana sobre el mapa, `notice` = solo una fila en la franja de novedades.
enum EventStyle: String { case full, panel, notice }

enum EventKind: String, CaseIterable, Identifiable {
    case battles, lostColonies, bombardment, research, council, gnnStories, gnnRankings, leaders, colonization, war, antarans
    var id: String { rawValue }

    var label: String {
        switch self {
        case .battles: return "Battles"
        case .lostColonies: return "Lost colonies"
        case .bombardment: return "Bombardment"
        case .research: return "Research"
        case .council: return "Galactic Council"
        case .gnnStories: return "GNN stories"
        case .gnnRankings: return "GNN rankings"
        case .leaders: return "Leaders"
        case .colonization: return "Colonization"
        case .war: return "War declared on you"
        case .antarans: return "Antaran messages"
        }
    }

    /// Una decisión o una colonia perdida no puede quedar solo en la franja. Los líderes no tienen escena de pantalla completa.
    var styles: Set<EventStyle> {
        switch self {
        case .lostColonies, .council, .war: return [.full, .panel]
        case .leaders: return [.panel, .notice]
        default: return [.full, .panel, .notice]
        }
    }
}

enum EventPace: String, CaseIterable {
    case cinematic, balanced, fast

    func style(_ kind: EventKind) -> EventStyle {
        switch (self, kind) {
        case (_, .leaders): return .panel
        case (_, .lostColonies), (_, .antarans), (_, .council): return .full   // tan raros como un primer contacto, que siempre abre su escena
        case (.cinematic, _): return .full
        case (.balanced, .colonization), (.balanced, .war): return .full
        case (.balanced, .gnnRankings): return .notice
        case (.balanced, _): return .panel
        case (.fast, .battles), (.fast, .bombardment), (.fast, .war): return .panel
        case (.fast, _): return .notice
        }
    }

    var summary: String {
        switch self {
        case .cinematic: return "Full scenes for all events."
        case .balanced: return "Full scene for major events, panel for others."
        case .fast: return "Stops for battles, decisions and losses."
        }
    }
}

extension MooPrefs {
    static func eventKey(_ kind: EventKind) -> String { "MooEvent." + kind.rawValue }

    /// MOO_EVENTS=cinematic|balanced|fast (ritmo) o full|panel|notice (todo igual, donde se pueda): solo pruebas, sin tocar las preferencias.
    private static let forced = ProcessInfo.processInfo.environment["MOO_EVENTS"]

    static func event(_ kind: EventKind) -> EventStyle {
        if let pace = forced.flatMap(EventPace.init) { return pace.style(kind) }
        if let style = forced.flatMap(EventStyle.init) { return kind.styles.contains(style) ? style : .panel }
        let saved = UserDefaults.standard.string(forKey: eventKey(kind)).flatMap(EventStyle.init)
        return saved.flatMap { kind.styles.contains($0) ? $0 : nil } ?? EventPace.fast.style(kind)
    }
}

/// Contenido de la pestaña EVENTS de Options (maqueta `events`).
struct EventOptionsTab: View {
    @ObservedObject private var prefs = GamePrefs.shared

    private var pace: EventPace? {
        EventPace.allCases.first { p in EventKind.allCases.allSatisfy { prefs.events[$0] == p.style($0) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                MooLabel("Pace")
                MooSegments(items: EventPace.allCases.map { .init(id: Optional($0), label: $0.rawValue) },
                            selection: Binding(get: { pace }, set: { p in if let p { prefs.setPace(p) } }), height: 32, padding: 20)
                Text(pace?.summary ?? "Custom.").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
            }
            .padding(.bottom, 14)
            ForEach(EventKind.allCases) { kind in
                HStack {
                    Text(kind.label).font(Moo.body(13)).foregroundStyle(Moo.text)
                    Spacer()
                    MooSegments(items: [(EventStyle.full, "Full screen"), (.panel, "Panel"), (.notice, "Notice")].map {
                                    .init(id: $0.0, label: $0.1, enabled: kind.styles.contains($0.0))
                                },
                                selection: Binding(get: { prefs.events[kind] ?? .panel }, set: { prefs.events[kind] = $0 }), expand: true)
                        .frame(width: 330)
                }
                .mooRow(height: 42, hoverable: false)
            }
        }
    }
}
