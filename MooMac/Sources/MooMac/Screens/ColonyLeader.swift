import SwiftUI

/// En Colony: el líder que gobierna el sistema. Al pasar el mouse, los bonos que valen aquí; un clic abre Leaders.
/// Sin líder no se dibuja nada.
struct ColonyLeaderView: View {
    @ObservedObject var store: GameStore
    let colonyId: Int
    @State private var leader: LeaderDto?

    var body: some View {
        HStack(spacing: 0) {
            if let l = leader {
                Button { store.open(.leaders) } label: {
                    HStack(spacing: 8) {
                        LeaderPortrait(path: l.portraitPath, size: 32)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(l.name).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(1)
                            Text(l.isTravelling ? "Arrives in \(Moo.plural(l.turnsToArrive, "turn"))" : "System governor")
                                .font(Moo.body(11)).foregroundStyle(Moo.textDim)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mooTip { tip(l) }
            }
        }
        .frame(width: 300, height: 32, alignment: .trailing)
        .task(id: "\(colonyId)-\(store.snapshot?.turn ?? 0)") {
            struct Answer: Decodable { let leader: LeaderDto? }
            leader = (try? await store.client.call("colony_leader", params: ["colonyId": colonyId], as: Answer.self))?.leader
        }
    }

    private func tip(_ l: LeaderDto) -> MooTipData {
        let here = l.bonuses.filter(\.isApplicable)
        return MooTipData(title: l.name.uppercased(), lines: here.map { b in
            // Un tramo con ícono no muestra su texto: el nombre va aparte
            BarraLineaDto(indent: 0, left: [MpRunDto(text: "", color: nil, icon: b.icon), MpRunDto(text: " " + b.name, color: nil, icon: nil)], center: [],
                          right: [MpRunDto(text: b.formattedValue, color: nil, icon: nil)], separator: false)
        }, text: here.isEmpty ? (l.isTravelling ? "Bonuses start when the leader arrives." : "No bonuses apply here.") : nil, width: 320)
    }
}
