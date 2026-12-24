import SwiftUI

// MARK: - Lo nuevo de una colonia desde la última vez que se miró: el edificio terminado aparece sobre el planeta y los colonos
// nuevos entran a su puesto. Solo la primera vez que se abre; ordenar algo en la colonia no lo repite.

@MainActor
final class ColonyArrivals: ObservableObject {
    private struct Seen { let structures: Set<String>; let slots: Set<String>; let population: Int }
    private static var session = -1
    private static var seen: [Int: Seen] = [:]

    @Published private(set) var buildings: [ColonyStructureDto] = []
    @Published private(set) var slots: Set<String> = []
    @Published private(set) var grew = false
    private var serial = 0
    static let duration: TimeInterval = 3.2

    private static func filled(_ v: ColonyViewDto) -> [ColonyWorkerSlotDto] { ColonyJob.all.flatMap { $0.slots(v) }.filter(\.hasWorker) }

    /// La colonia se acaba de abrir o empezó otro turno con ella abierta.
    func opened(_ v: ColonyViewDto, store: GameStore) {
        if Self.session != store.sessionGeneration { Self.session = store.sessionGeneration; Self.seen = [:] }
        let old = Self.seen[v.id], news = store.snapshot?.news
        serial += 1
        buildings = []; slots = []; grew = false
        note(v)
        guard v.isPlayerOwned, !MooAnim.disabled() else { return }
        if let old {
            buildings = v.structures.filter { !old.structures.contains($0.key) }.suffix(3)
            slots = Set(Self.filled(v).map(\.id).filter { !old.slots.contains($0) }.suffix(max(0, v.population - old.population)))
            grew = v.population > old.population
        } else {
            // No se ha mirado en esta sesión: vale lo que el turno contó
            let done = Set((news?.finished ?? []).filter { $0.colonyId == v.id }.map(\.detail))
            buildings = v.structures.filter { done.contains($0.name) }
            grew = news?.grew.contains { $0.colonyId == v.id } == true
        }
        if ProcessInfo.processInfo.environment["MOO_DEMO_COLONIA"] != nil {   // capturas
            buildings = Array(v.structures.suffix(2)); slots = Set(Self.filled(v).suffix(2).map(\.id)); grew = true
        }
        guard !buildings.isEmpty || !slots.isEmpty || grew else { return }
        fputs("[colonia] \(v.name): nuevo \(buildings.map(\.name)), colonos \(slots.sorted()), creció \(grew)\n", stderr)
        let mine = serial
        Task {
            try? await Task.sleep(for: .seconds(Self.duration + 0.35 * Double(buildings.count)))
            guard mine == serial else { return }
            buildings = []; slots = []; grew = false
        }
    }

    /// Lo que queda a la vista después de una orden: no es una novedad la próxima vez.
    func note(_ v: ColonyViewDto) {
        Self.seen[v.id] = Seen(structures: Set(v.structures.map(\.key)), slots: Set(Self.filled(v).map(\.id)), population: v.population)
    }
}

/// Los edificios terminados, sobre el planeta: se arman con un destello y se van solos.
struct ColonyNewBuildings: View {
    let items: [ColonyStructureDto]

    var body: some View {
        ZStack {
            ForEach(Array(items.enumerated()), id: \.element.key) { i, s in
                ColonyNewBuilding(structure: s, delay: Double(i) * 0.35)
                    .position(x: 1236, y: items.count == 1 ? 560 : 420 + CGFloat(i) * (items.count == 2 ? 230 : 160))
            }
        }
        .frame(width: Moo.design.width, height: Moo.design.height)
        .allowsHitTesting(false)
    }
}

private struct ColonyNewBuilding: View {
    let structure: ColonyStructureDto
    let delay: Double
    @State private var start = ProcessInfo.processInfo.systemUptime
    private static let demo = ProcessInfo.processInfo.environment["MOO_DEMO_COLONIA"].flatMap(Double.init)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60)) { _ in
            let t = Self.demo ?? ProcessInfo.processInfo.systemUptime - start - delay
            let rise = CGFloat(1 - pow(1 - min(1, max(0, t / 0.55)), 3)), leave = min(1, max(0, (t - (ColonyArrivals.duration - 0.5)) / 0.5))
            let flash = t < 0.35 ? max(0, t / 0.35) : max(0, 1 - (t - 0.35) / 0.7)
            VStack(spacing: 6) {
                GameAssetImage(AssetCatalog.shared.image(relativePath: structure.icon), fallback: "building.2.fill")
                    .frame(width: 128, height: 112)
                    .brightness(flash * 0.6)
                    .scaleEffect(0.7 + 0.3 * rise)
                    .shadow(color: .black.opacity(0.6), radius: 10, y: 6)
                    .background {
                        Canvas { ctx, size in
                            ctx.blendMode = .plusLighter
                            let c = CGPoint(x: size.width / 2, y: size.height / 2), k = min(1, max(0, t / 0.9))
                            BattleStage.glow(at: c, radius: 120, color: Moo.accent, opacity: 0.8 * flash, &ctx)
                            let r = 40 + 80 * CGFloat(1 - pow(1 - k, 3))
                            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(Moo.accent.opacity(0.9 * (1 - k))), lineWidth: 2.5)
                        }
                        .frame(width: 280, height: 280)
                    }
                VStack(spacing: 1) {
                    Text(structure.name.uppercased()).font(Moo.title(16)).foregroundStyle(Moo.text).lineLimit(1)
                    Text("New building").font(Moo.body(13)).foregroundStyle(Moo.accent)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Moo.space.opacity(0.78), in: MooStyle.tile)
                .opacity(Double(rise))
            }
            .fixedSize()
            .opacity((t > 0 ? min(1, t / 0.15) : 0) * (1 - leave))
        }
    }
}

/// Un colono nuevo entra a su puesto desde arriba, con un destello de su color.
struct ColonyNewWorker: ViewModifier {
    let active: Bool
    let color: Color
    @State private var landed = false
    @State private var lit = false

    func body(content: Content) -> some View {
        content
            .offset(y: active && !landed ? -26 : 0)
            .opacity(active && !landed ? 0 : 1)
            .brightness(active && lit ? 0.45 : 0)
            .shadow(color: active && lit ? color : .clear, radius: 9)
            .onChange(of: active, initial: true) { _, on in
                landed = false; lit = false
                guard on else { return }
                withAnimation(.spring(duration: 0.5, bounce: 0.35).delay(0.25)) { landed = true }
                withAnimation(.easeOut(duration: 0.2).delay(0.3)) { lit = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { withAnimation(.easeOut(duration: 1.1)) { lit = false } }
            }
    }
}

/// La cifra de población late una vez cuando la colonia creció.
struct ColonyGrowthGlow: ViewModifier {
    let active: Bool
    @State private var lit = false

    func body(content: Content) -> some View {
        content
            .brightness(lit ? 0.3 : 0)
            .shadow(color: lit ? Moo.positive : .clear, radius: 10)
            .onChange(of: active, initial: true) { _, on in
                guard on else { lit = false; return }
                withAnimation(.easeOut(duration: 0.3).delay(0.2)) { lit = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { withAnimation(.easeOut(duration: 1.4)) { lit = false } }
            }
    }
}
