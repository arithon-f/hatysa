import SwiftUI

struct TroopScopeDto: Codable {
    let colonies: Int
    let transports: Int
    let firstTurn: Int
    let lastTurn: Int
}

struct TroopShipDto: Codable, Identifiable {
    var id: Int { blueprintId }
    let blueprintId: Int
    let name: String
    let troops: Int
    let commandPoints: Double
    let all: TroopScopeDto       // toda colonia con tropas
    let trading: TroopScopeDto   // solo las que están en Trade Goods o Export
}

struct TroopPlanDto: Codable {
    let ships: [TroopShipDto]    // el más liviano primero
    let commandUsed: Double
    let commandMax: Double
    let creditsPerPoint: Double
}

/// Encargar en muchas colonias todos los transportes que sus tropas permitan.
struct EmpireTransportsPopup: View {
    let plan: TroopPlanDto
    let onCancel: () -> Void
    let onBuild: (_ blueprintId: Int, _ tradingOnly: Bool) -> Void

    @State private var shipId: Int?
    /// Sin elegir: las que comercian, salvo que ninguna pueda.
    @State private var picked: Bool?

    private var ship: TroopShipDto? { plan.ships.first { $0.id == shipId } ?? plan.ships.first }
    private var trading: Bool { picked ?? (plan.ships.contains { $0.trading.transports > 0 } || !plan.ships.contains { $0.all.transports > 0 }) }
    private func scope(_ s: TroopShipDto) -> TroopScopeDto { trading ? s.trading : s.all }

    var body: some View {
        let n = ship.map { scope($0).transports } ?? 0
        MooPopup(title: "Build troop transports", width: 520, onCancel: onCancel) {
            if let ship {
                VStack(alignment: .leading, spacing: 14) {
                    if plan.ships.count > 1 {
                        MooSegments(items: plan.ships.map { .init(id: $0.id, label: $0.name) }, selection: Binding(get: { ship.id }, set: { shipId = $0 }), expand: true)
                    }
                    VStack(spacing: 0) {
                        row("Planets on Trade Goods or Export", ship.trading, selected: trading) { picked = true }
                        row("All planets with troops", ship.all, selected: !trading) { picked = false }
                    }
                    .background(Moo.well).mooClip()
                    command(ship, n)
                    Text("Each planet builds as many as its troops can fill, \(ship.troops) per transport, and is left almost undefended until it trains more. Transports go ahead of anything else in the queue.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("You have no troop transport design yet.")
            }
        } buttons: {
            MooButton("Cancel", key: .escape, action: onCancel)
            MooButton(n == 0 ? "Build" : "Build \(Moo.plural(n, "transport"))", .primary, key: .return) { if let ship { onBuild(ship.id, trading) } }.disabled(n == 0)
        }
    }

    private func row(_ title: String, _ s: TroopScopeDto, selected: Bool, pick: @escaping () -> Void) -> some View {
        Button { AudioManager.shared.click(); pick() } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(s.transports == 0 ? Moo.textDim : Moo.text)
                    Text(s.transports == 0 ? "None can build one now" : "\(Moo.plural(s.colonies, "planet")) · \(when(s))").font(Moo.body(11)).foregroundStyle(Moo.textDim)
                }
                Spacer(minLength: 8)
                if s.transports > 0 { Text(Moo.plural(s.transports, "transport")).font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text) }
            }
            .padding(.horizontal, 12)
            .mooRow(selected: selected, height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func when(_ s: TroopScopeDto) -> String {
        s.lastTurn == 0 ? "no production" : s.firstTurn == s.lastTurn ? "ready in \(Moo.plural(s.lastTurn, "turn"))" : "ready in \(s.firstTurn) to \(s.lastTurn) turns"
    }

    /// Los puntos de mando con los transportes ya construidos y lo que cobra el juego por pasarse.
    private func command(_ ship: TroopShipDto, _ n: Int) -> some View {
        let after = plan.commandUsed + Double(n) * ship.commandPoints
        let over = max(0, after - plan.commandMax)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Command points once built")
                Spacer(minLength: 8)
                Text(Moo.num(after.rounded())).font(Moo.body(13, weight: .bold)).foregroundStyle(over > 0 ? Moo.danger : Moo.command)
                Text("/ \(Moo.num(plan.commandMax.rounded()))").foregroundStyle(Moo.command)
            }
            if over > 0 {
                HStack {
                    Text("Penalty for going over")
                    Spacer(minLength: 8)
                    Text("\(Moo.num(-(over * plan.creditsPerPoint).rounded())) BC per turn").foregroundStyle(Moo.danger)
                }
            }
        }
    }
}
