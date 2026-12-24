import SwiftUI

/// Naves en servicio de un diseño antiguo y cuántas pasar al nuevo. Parte con todas las que alcanzan los créditos.
struct ShipDesignRefitPanel: View {
    /// Diseños antiguos que terminan en el mismo (o el antiguo elegido).
    let refits: [ShipRefitDto]
    let overview: ShipDesignsOverviewDto
    /// Con el aviso de tecnología nueva encima queda menos alto.
    let short: Bool
    let busy: Bool
    let onRefit: (ShipRefitDto, [Int]) -> Void

    @State private var sourceId: Int?
    @State private var counts: [String: Int] = [:]

    /// Flotas en el mismo lugar van juntas.
    private struct Place: Identifiable {
        let name: String
        let ready: Bool
        var ships: [Int]
        var id: String { "\(name)|\(ready)" }
    }

    private var refit: ShipRefitDto { refits.first { $0.blueprintId == sourceId } ?? refits[0] }

    private static func places(_ r: ShipRefitDto) -> [Place] {
        r.places.reduce(into: []) { res, p in
            if let i = res.firstIndex(where: { $0.name == p.place && $0.ready == p.ready }) { res[i].ships += p.shipIds }
            else { res.append(Place(name: p.place, ready: p.ready, ships: p.shipIds)) }
        }
    }

    private static let rowHeight: CGFloat = 34
    private static func rows(_ r: ShipRefitDto, _ short: Bool) -> Int { let n = places(r).count; return n > 1 ? min(short ? 2 : 3, n) : 0 }
    static func height(_ refits: [ShipRefitDto], short: Bool) -> CGFloat {
        let n = refits.map { rows($0, short) }.max() ?? 0
        return 160 + (n > 0 ? CGFloat(n) * rowHeight + 10 : 0)
    }

    var body: some View {
        let r = refit, places = Self.places(r), ready = places.filter(\.ready), total = ready.reduce(0) { $0 + $1.ships.count }
        let affordable = r.costEach > 0 ? min(total, Int(overview.credits / r.costEach)) : total
        let chosen = ready.reduce(0) { $0 + (counts[$1.id] ?? 0) }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("\(Moo.plural(r.shipCount, "ship")) still \(r.shipCount == 1 ? "uses" : "use")" + (refits.count > 1 ? "" : " \(r.name)"))
                    .font(Moo.title(16)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(1)
                Spacer(minLength: 8)
                if refits.count > 1 {
                    MooDropdown(title: "Old design", options: refits.map { ($0.blueprintId, $0.name) }, selection: Binding(get: { r.blueprintId }, set: { sourceId = $0 })).frame(width: 170)
                }
            }
            .frame(height: 28)
            Text((places.count == 1 ? "\(r.shipCount == 1 ? "At" : "All at") \(places[0].name). " : "") + "Each refit to \(r.targetName.uppercased()) costs \(Moo.num(r.costEach)) BC."
                 + (total == 0 ? "" : affordable == total ? (total == 1 ? "" : " You can afford all \(Moo.num(total)).") : " You can afford \(Moo.num(affordable)) of \(Moo.num(total))."))
                .font(Moo.body(13)).foregroundStyle(Moo.textSoft).lineLimit(2).frame(height: 34, alignment: .topLeading).padding(.top, 4)
            if places.count > 1 {
                ScrollView {
                    LazyVStack(spacing: 0) { ForEach(places) { row($0, left: affordable - chosen) } }
                }
                .frame(height: CGFloat(Self.rows(r, short)) * Self.rowHeight).background(Moo.well).mooClip().padding(.top, 10)
            }
            HStack(spacing: 14) {
                if places.count == 1, let p = ready.first { stepper(p, left: affordable - chosen) }
                MooButton(chosen > 0 ? "Refit \(Moo.num(chosen)) for \(Moo.num(Double(chosen) * r.costEach)) BC" : "Refit", .buy) {
                    onRefit(r, ready.flatMap { $0.ships.prefix(counts[$0.id] ?? 0) })
                }
                .disabled(chosen == 0 || busy)
            }
            .padding(.top, 14)
            if let old = overview.obsoleteBlueprints.first(where: { $0.id == r.blueprintId }), let new = overview.blueprints.first(where: { $0.id == r.targetId }) {
                HStack(spacing: 18) {
                    compare("Attack", old.attackRating, new.attackRating)
                    compare("Defense", old.defenseRating, new.defenseRating)
                }
                .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.top, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .leading) { Rectangle().fill(Moo.warning).frame(width: 3) }
        .mooPanel()
        .onChange(of: r, initial: true) {
            var left = affordable
            counts = Dictionary(uniqueKeysWithValues: ready.map { p in
                let n = min(left, p.ships.count); left -= n
                return (p.id, n)
            })
        }
    }

    /// Por nave: el valor de hoy, el nuevo y la diferencia en su color.
    private func compare(_ label: String, _ old: Double, _ new: Double) -> some View {
        HStack(spacing: 6) {
            Text("\(label) \(Moo.num(old)) → \(Moo.num(new))").foregroundStyle(Moo.textSoft)
            if Int(old.rounded()) != Int(new.rounded()) { Text(Moo.signed(new.rounded() - old.rounded())).foregroundStyle(new < old ? Moo.danger : Moo.positive) }
        }
        .font(Moo.body(13))
    }

    private func row(_ p: Place, left: Int) -> some View {
        HStack(spacing: 12) {
            Text(p.name).font(Moo.body(13)).foregroundStyle(p.ready ? Moo.text : Moo.textDim).lineLimit(1)
            Spacer(minLength: 8)
            Text(Moo.plural(p.ships.count, "ship")).font(Moo.body(13)).foregroundStyle(p.ready ? Moo.textSoft : Moo.textDim)
            Group { if p.ready { stepper(p, left: left) } }.frame(width: 164, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .mooRow(height: Self.rowHeight, hoverable: false)
    }

    private func stepper(_ p: Place, left: Int) -> some View {
        let n = counts[p.id] ?? 0
        return ShipDesignStepper(value: n, range: 0...max(n, min(p.ships.count, n + left)), big: p.ships.count > 10) { counts[p.id] = $0 }
    }
}
