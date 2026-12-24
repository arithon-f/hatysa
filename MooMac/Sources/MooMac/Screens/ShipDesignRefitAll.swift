import SwiftUI

/// Mejorar todas las naves que se pueda: las que están donde la orden vale, de la más barata a la más cara, hasta donde alcanzan los créditos.
struct ShipRefitPlan {
    struct Line: Identifiable {
        let refit: ShipRefitDto
        let ships: [Int]
        let ready: Int
        var id: Int { refit.blueprintId }
        var cost: Double { Double(ships.count) * refit.costEach }
    }

    let lines: [Line]
    /// Naves con un diseño más nuevo que no están donde se pueden mejorar.
    let away: Int
    var ready: Int { lines.reduce(0) { $0 + $1.ready } }
    var count: Int { lines.reduce(0) { $0 + $1.ships.count } }
    var cost: Double { lines.reduce(0) { $0 + $1.cost } }
    var cheapest: Double { lines.first?.refit.costEach ?? 0 }

    init(_ ov: ShipDesignsOverviewDto) {
        var left = ov.credits
        lines = ov.allRefits.filter { $0.readyCount > 0 }.sorted { ($0.costEach, $0.blueprintId) < ($1.costEach, $1.blueprintId) }.map { r in
            let ships = r.places.filter(\.ready).flatMap(\.shipIds)
            let n = r.costEach > 0 ? max(0, min(ships.count, Int(left / r.costEach))) : ships.count
            left -= Double(n) * r.costEach
            return Line(refit: r, ships: Array(ships.prefix(n)), ready: ships.count)
        }
        away = ov.allRefits.reduce(0) { $0 + $1.shipCount - $1.readyCount }
    }
}

struct ShipRefitAllPopup: View {
    let plan: ShipRefitPlan
    let credits: Double
    let onCancel: () -> Void
    let onRefit: ([Int]) -> Void

    var body: some View {
        MooPopup(title: "Refit your ships to their newest designs", width: 640, onCancel: onCancel) {
            VStack(alignment: .leading, spacing: 14) {
                ScrollView { VStack(spacing: 0) { ForEach(plan.lines) { row($0) } } }
                    .frame(height: CGFloat(min(plan.lines.count, 8)) * 34).background(Moo.well).mooClip()
                VStack(alignment: .leading, spacing: 4) {
                    Text("You have \(Moo.num(credits.rounded(.down))) BC." + (plan.count < plan.ready ? " It covers \(Moo.num(plan.count)) of \(Moo.num(plan.ready)) ships, starting with the cheapest." : ""))
                    if plan.away > 0 {
                        Text("\(Moo.plural(plan.away, "other ship")) \(plan.away == 1 ? "has" : "have") to return to one of your colonies or stations first.").foregroundStyle(Moo.textDim)
                    }
                }
            }
        } buttons: {
            MooButton("Cancel", key: .escape, action: onCancel)
            MooButton("Refit \(Moo.num(plan.count)) for \(Moo.num(plan.cost.rounded(.up))) BC", .buy, key: .return) { onRefit(plan.lines.flatMap(\.ships)) }
                .disabled(plan.count == 0)
        }
    }

    private func row(_ l: ShipRefitPlan.Line) -> some View {
        HStack(spacing: 6) {
            Text(l.refit.name).foregroundStyle(l.ships.isEmpty ? Moo.textDim : Moo.text)
            Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Moo.textDim)
            Text(l.refit.targetName).foregroundStyle(l.ships.isEmpty ? Moo.textDim : Moo.positive)
            Spacer(minLength: 8)
            Text(l.ships.count == l.ready ? Moo.plural(l.ready, "ship") : "\(Moo.num(l.ships.count)) of \(Moo.plural(l.ready, "ship"))")
                .font(Moo.body(13)).foregroundStyle(Moo.textSoft).textCase(nil)
            Text(l.ships.isEmpty ? "\(Moo.num(l.refit.costEach.rounded(.up))) BC each" : "\(Moo.num(l.cost.rounded(.up))) BC")
                .font(Moo.body(13, weight: .medium)).foregroundStyle(l.ships.isEmpty ? Moo.textDim : Moo.credits).textCase(nil)
                .frame(width: 100, alignment: .trailing)
        }
        .font(Moo.title(13)).textCase(.uppercase).lineLimit(1)
        .padding(.horizontal, 12)
        .mooRow(height: 34, hoverable: false)
    }
}
