import SwiftUI

@MainActor private var cachedOverview: (session: Int, value: ResearchOverviewDto)?

extension GameStore {
    /// Última vista de Research de esta partida: la pantalla abre con ella y la actualiza por detrás.
    var researchOverview: ResearchOverviewDto? {
        get { cachedOverview.flatMap { $0.session == sessionGeneration ? $0.value : nil } }
        set { cachedOverview = newValue.map { (sessionGeneration, $0) } }
    }

    /// La rama por elegir; si el servidor ya no la tiene, el árbol.
    func openPendingBranch() {
        let session = sessionGeneration
        Task {
            await openResearchCompleted()
            if !branchPending, session == sessionGeneration { rightPanel = .none; screen = .research }
        }
    }
}

struct ResearchOverviewDto: Codable {
    let currentResearchKey: String?
    let researchOutput: Float
    let advisorPortraitPath: String
    /// Orden en que el motor investigará: la actual y luego los pasos de cada objetivo.
    let queueKeys: [String]
    let nodes: [ResearchTechNodeDto]
    /// Cuántas posiciones iniciales de `queueKeys` están garantizadas; el resto se muestra sin número.
    let queueExact: Int
    /// Por tecnología quitable: los objetivos que desaparecen si se quita (ella misma si es objetivo y los que la necesitan).
    let removalImpact: [String: [String]]
    let plan: [ResearchGoalDto]
    /// Qué recibe la raza de una tecnología con ramas: "all", "one" (elige) o "random".
    let branchRule: String

    var planned: Set<String> { Set(queueKeys) }
    var planOrder: [String: Int] { Dictionary(uniqueKeysWithValues: queueKeys.prefix(queueExact).enumerated().map { ($1, $0 + 1) }) }

    func node(_ key: String?) -> ResearchTechNodeDto? { nodes.first { $0.key == key } }

    /// Los otros objetivos que se irían al quitar esa tecnología del plan; nil si no hay.
    func alsoRemoves(_ key: String) -> String? {
        let others = (removalImpact[key] ?? []).filter { $0 != key }.compactMap { node($0)?.name }
        return others.first.map { "Also removes \($0)" + (others.count > 1 ? " and \(others.count - 1) more" : "") }
    }

    /// Filas del plan que se irían al quitar esa tecnología: los objetivos y sus pasos, salvo los pasos que necesita otro objetivo que queda.
    func removedWith(_ key: String) -> Set<String> {
        guard let goals = removalImpact[key] else { return [] }
        var kept: Set<String> = [], pending = plan.map(\.key).filter { !goals.contains($0) }
        if pending.isEmpty, let currentResearchKey { pending = [currentResearchKey] }   // sin otra detrás, la actual sigue
        while let k = pending.popLast() { if kept.insert(k).inserted { pending += node(k)?.requires ?? [] } }
        return Set(plan.filter { goals.contains($0.key) }.flatMap { [$0.key] + $0.steps.map(\.key) }).subtracting(kept)
    }

    /// Estado y turnos de una tecnología, con las cuentas del servidor.
    func status(_ n: ResearchTechNodeDto) -> String {
        if n.state == "completed" { return "Known" }
        if n.isFutureTech { return "Repeatable technology" }
        let steps = plan.flatMap(\.steps)
        if let s = steps.first(where: { $0.key == n.key }), s.turns > 0 {
            if n.key == currentResearchKey { return "\(Moo.plural(s.turns, "turn")) left" }
            return "In the plan · done in \(Moo.plural(s.doneIn, "turn"))"
        }
        let turns = n.pathTurns > 0 ? " · \(Moo.plural(n.pathTurns, "turn"))" : ""
        return n.state == "locked" ? "Needs \(n.pathSteps - 1) more first\(turns.isEmpty ? "" : turns + " in all")" : "Available\(turns)"
    }

    /// Coincidencias del filtro y la búsqueda (nombre de la tecnología o de lo que da); nil si no hay ninguno puesto.
    func matches(_ highlight: ResearchHighlightFilter, _ query: String) -> Set<String>? {
        let q = query.trimmingCharacters(in: .whitespaces)
        if highlight == .all && q.isEmpty { return nil }
        return Set(nodes.filter { n in
            highlight.matches(n) && (q.isEmpty || n.name.localizedCaseInsensitiveContains(q) || n.unlocks.contains { $0.app.name.localizedCaseInsensitiveContains(q) })
        }.map(\.key))
    }
}

/// Objetivo del plan con sus pasos en orden. Turnos en cero: el motor no llega a terminarlo (va detrás de una tecnología sin fin).
struct ResearchGoalDto: Codable {
    struct Step: Codable { let key: String, turns: Int, doneIn: Int }
    let key: String
    let steps: [Step]
}

struct ResearchTechNodeDto: Codable, Identifiable {
    var id: String { key }
    let key: String
    let name: String
    let description: String
    let icon: String
    let x: Int
    let y: Int
    let cost: UInt32
    let state: String
    let progress: Float
    let projectedProgress: Float
    let turnsLeft: Int
    let isBranched: Bool
    let selectedBranch: Int
    let isFutureTech: Bool
    let requires: [String]
    let children: [String]
    let recommendations: [String]
    let baseUnlocks: [ResearchTechAppDto]
    let branches: [ResearchTechBranchDto]
    /// Pasos y turnos para llegar a ella desde ahora, con los requisitos que faltan.
    let pathSteps: Int
    let pathTurns: Int

    /// Lo que da siempre y luego lo de cada rama.
    var unlocks: [ResearchUnlock] {
        baseUnlocks.map { ResearchUnlock(app: $0, choice: false, missed: false, known: false) }
            + branches.flatMap { b in b.apps.map { ResearchUnlock(app: $0, choice: true, missed: state == "completed" && !b.isKnown, known: state != "completed" && b.isKnown) } }
    }
    var advisorPicks: [String] { ["scientific", "production", "social", "military"].filter(recommendations.contains) }
}

/// Aplicación de una tecnología. `choice`: es de una rama; `missed`: la rama que no tocó; `known`: la rama que ya se tiene (canje,
/// espionaje) antes de investigar la tecnología.
struct ResearchUnlock: Identifiable {
    var id: String { app.key }
    let app: ResearchTechAppDto
    let choice: Bool
    let missed: Bool
    let known: Bool
}

struct ResearchTechBranchDto: Codable, Identifiable {
    var id: Int { branchIndex }
    let branchIndex: Int
    let isKnown: Bool
    let apps: [ResearchTechAppDto]
}

struct ResearchTechAppDto: Codable, Identifiable {
    var id: String { key }
    let key: String
    let name: String
    let description: String
    let icon: String
    let detailIcon: String
    let appType: String
    let category: String
    let tags: [String]
    /// Descripción con color e íconos en línea, para el tooltip de cada ícono.
    let descriptionRuns: [MpRunDto]
    /// Efectos y costos de los datos del juego, como los muestra la pantalla de investigación terminada.
    let positiveRuns: [[MpRunDto]]
    let negativeRuns: [[MpRunDto]]

    var upkeep: [MpRunDto]? { negativeRuns.first { $0.contains { $0.text.contains("Maintenance") } }?.asUpkeep }
    /// Efectos en una línea: sin el costo de producción que el juego lista entre los de cada arma, y al final las restricciones.
    var effects: [MpRunDto] { Self.effects(positiveRuns) }
    static func effects(_ positiveRuns: [[MpRunDto]]) -> [MpRunDto] {
        let all = positiveRuns.filter { !($0.map(\.text).joined().trimmingCharacters(in: .whitespaces).hasPrefix("Cost:")) }
        func limit(_ runs: [MpRunDto]) -> Bool { runs.contains { ["icon_unique.png", "icon_restricted.png"].contains(($0.icon as NSString?)?.lastPathComponent) } }
        return Array((all.filter { !limit($0) } + all.filter(limit)).joined(separator: [MpRunDto(text: "  ·  ", color: nil, icon: nil)]))
    }
    var plainDescription: String {
        description.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).replacingOccurrences(of: "\n", with: " ")
    }
    var tip: MooTipData {
        let kind = ["structure": "Building", "ship": "Ship", "module": "Ship module", "project": "Project", "achievement": "Achievement",
                    "space_factory": "Space Factory"][category]
        func line(_ runs: [MpRunDto], separator: Bool = false) -> BarraLineaDto { BarraLineaDto(indent: 0, left: runs, center: [], right: [], separator: separator) }
        let stats = (positiveRuns + negativeRuns.map(\.asUpkeep)).map { line($0) }
        return MooTipData(title: name.uppercased(), lines: stats + (stats.isEmpty ? [] : [line([], separator: true)]) + [line(descriptionRuns)],
                          text: kind, width: 330)
    }
}

private struct ResearchHover: ViewModifier {
    let action: (Bool) -> Void
    @State private var frame = CGRect.zero
    @State private var simulated = false

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MooKit.stage)) } action: { frame = $0 }
            .onHover(perform: action)
            .onReceive(ClickHarness.hoverPoint) { p in
                guard frame.contains(p) != simulated else { return }
                simulated.toggle()
                action(simulated)
            }
    }
}

extension View {
    /// `onHover` que también recibe el puntero del arnés, que SwiftUI no entrega.
    func researchHover(_ action: @escaping (Bool) -> Void) -> some View { modifier(ResearchHover(action: action)) }
}

extension [MpRunDto] {
    /// El juego dice «Maintenance» solo en estos datos; en el resto de la interfaz es «Upkeep».
    var asUpkeep: [MpRunDto] { map { .init(text: $0.text.replacingOccurrences(of: "Maintenance", with: "Upkeep"), color: $0.color, icon: $0.icon) } }
}

/// Tipo de aplicación que se destaca en el árbol (la clave es la categoría del servidor).
enum ResearchHighlightFilter: String, CaseIterable, Hashable {
    case all, structure, ship, module, project, achievement, spaceFactory = "space_factory"

    var label: String {
        switch self {
        case .all: "All"
        case .structure: "Buildings"
        case .ship: "Ships"
        case .module: "Ship modules"
        case .project: "Projects"
        case .achievement: "Achievements"
        case .spaceFactory: "Space Factory"
        }
    }
    func matches(_ node: ResearchTechNodeDto) -> Bool { self == .all || node.unlocks.contains { $0.app.category == rawValue } }
}
