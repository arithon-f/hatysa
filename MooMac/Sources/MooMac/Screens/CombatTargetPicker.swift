import SwiftUI

// MARK: - Ventana de ataque
// Junta la elección de blanco del original (StageGalaxyView, PickToAttack) y el aviso de guerra (SWFCombat.CheckAttackPopup).
// Lo primero es la colonia (sus defensas si las tiene) y después las naves. La colonia es una sola fila, que lleva a la pantalla de asalto (AssaultScreen.swift).

struct CombatTargetPicker: View {
    let targets: CombatTargetsDto
    let chosen: Int
    let fleetShips: Int
    let onAttack: (CombatTargetDto) -> Void
    let onClose: () -> Void

    @State private var selectedId: String?

    init(targets: CombatTargetsDto, chosen: Int, fleetShips: Int,
         onAttack: @escaping (CombatTargetDto) -> Void, onClose: @escaping () -> Void) {
        self.targets = targets; self.chosen = chosen; self.fleetShips = fleetShips; self.onAttack = onAttack; self.onClose = onClose
        _selectedId = State(initialValue: targets.targets.first { $0.enabled }?.id)
    }

    private var target: CombatTargetDto? { targets.targets.first { $0.id == selectedId } }

    var body: some View {
        let war = target?.war
        MooPopup(title: title, width: 640, headerFill: war == nil ? Moo.raised : Moo.dangerWell, onCancel: onClose) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(spacing: 0) { ForEach(targets.targets) { row($0) } }
                if let t = target {
                    if let a = t.assault { assault(a) } else {
                        let ships = "All \(Moo.num(targets.ships)) \(targets.ships == fleetShips ? "ships in the fleet" : "of your ships here") will fight."
                        if t.kind == "antares" {
                            Text("\(targets.ships > 1 ? ships + " " : "")There is no retreat from Antares.")
                        } else if chosen < targets.ships { Text(ships) }
                    }
                }
                if let war { Text(war.message).foregroundStyle(Moo.text).fixedSize(horizontal: false, vertical: true) }
            }
        } buttons: {
            MooButton("Cancel", key: .escape, action: onClose)
            if let t = target, let war {
                MooButton(war.declaresWar ? "Declare war and \(t.verb.lowercased())" : t.verb, .confirmDanger) { onAttack(t) }
                    .disabled(war.blocked)
            } else {
                MooButton(target?.verb ?? "Attack", .primary, key: .return) { if let t = target { onAttack(t) } }
                    .disabled(target == nil)
            }
        }
    }

    private var title: String {
        targets.targets.first?.kind == "antares" ? "Attack ANTARES" : targets.targets.count > 1 ? "Choose a target" : "Attack"
    }

    private func row(_ t: CombatTargetDto) -> some View {
        Button { selectedId = t.id } label: {
            HStack(spacing: 12) {
                PostTurnRaceHexBadge(logoPath: "assets/races/\(t.ownerRaceFolder)/logo_big.png", raceName: t.ownerName, color: Color(hex: t.ownerColorHex), size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.label).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(t.enabled ? Moo.text : Moo.textDim).lineLimit(1)
                    if let line = t.enabled ? t.detail : t.reason { Text(line).font(Moo.body(12)).foregroundStyle(Moo.textDim).lineLimit(1) }
                }
                Spacer(minLength: 6)
                if t.victoryChances >= 0 {
                    Text("\(Int((t.victoryChances * 100).rounded()))% chance to win").font(Moo.body(13, weight: .medium))
                        .foregroundStyle(CombatArt.chanceColor(t.victoryChances))
                } else if let img = t.icon {
                    Image(nsImage: img).resizable().interpolation(.high).scaledToFit().frame(width: 20, height: 20)
                }
            }
            .padding(.horizontal, 10)
            .mooRow(selected: t.id == selectedId, height: t.enabled && t.detail != nil ? 50 : 44, hoverable: t.enabled)
        }
        .buttonStyle(.plain)
        .disabled(!t.enabled)
    }

    // MARK: Colonia

    private func assault(_ a: CombatAssaultDto) -> some View {
        HStack(spacing: 0) {
            if let p = a.population {
                figure("Population", "POPULATION", Moo.num(p))
                figure("Marines", "MARINES", Moo.num(a.marines))
                figure("Tanks", "ARMOR", Moo.num(a.tanks))
            }
            figure("Buildings", "STRUCTURES", Moo.num(a.structures))
            if a.shieldTotal > 0 { figure("Shield", nil, "\(Moo.num(a.shield)) / \(Moo.num(a.shieldTotal))") }
        }
    }

    private func figure(_ name: String, _ icon: String?, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            MooCaps(name)
            HStack(spacing: 6) {
                if let icon, let img = AssetCatalog.shared.image(relativePath: "assets/combat/COMBAT_RESULT_\(icon).png") {
                    Image(nsImage: img).resizable().interpolation(.high).scaledToFit().frame(width: 20, height: 20)
                }
                Text(value).font(Moo.title(16)).foregroundStyle(Moo.text).monospacedDigit()
            }
            .frame(height: 20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension CombatTargetDto {
    var verb: String { kind != "assault" ? "Attack" : assault?.population == nil ? "Bombard" : "Bombard or invade" }

    @MainActor var icon: NSImage? { kind == "assault" ? AssetCatalog.shared.swf("FleetControl", 155) : nil }
}
