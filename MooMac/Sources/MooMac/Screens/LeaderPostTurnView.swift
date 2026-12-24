import SwiftUI

// MARK: - Líder después del turno (SWFLeaderPopup, tipos NEW_LEADER y LEVEL_LEADER)

struct LeaderPostTurnView: View {
    @ObservedObject var store: GameStore
    let popup: LeaderPopupDto

    @State private var busy = false

    var body: some View {
        if popup.kind == "level" {
            LeaderLevelPanel(leader: popup.leader, onConfirm: { answer(.upgrade(bonusIndex: $0)) }, onLater: { answer(.later) })
        } else {
            LeaderOfferPanel(leader: popup.leader, onHire: { answer(.hire) }, onHold: { answer(.hold) }, onDismiss: { answer(.dismiss) })
        }
    }

    private func answer(_ a: LeaderPopupAnswer) {
        guard !busy, store.frontAcceptsInput else { return }
        busy = true
        Task {
            // Si falla, el popup sigue abierto y los botones vuelven a responder (#18)
            if await !store.answerLeaderPopup(popup, a) { busy = false }
        }
    }
}

private struct LeaderSummary: View {
    let leader: LeaderDto
    let size: CGFloat

    private var isColony: Bool { leader.postType == "colony" }

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            LeaderPortrait(path: leader.portraitPath, size: size)
            VStack(alignment: .leading, spacing: 4) {
                Text(leader.name.uppercased()).font(Moo.title(20)).foregroundStyle(Moo.text)
                Text(leader.title).font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.text)
                HStack(spacing: 6) {
                    GameAssetImage(AssetCatalog.shared.image(relativePath: leader.rankIcon), fallback: "star.fill", color: Moo.credits).frame(width: 18, height: 18)
                    Text("\(isColony ? "Colony leader" : "Ship leader") · \(leader.raceName.uppercased()) · \(leader.rankName), level \(leader.level)")
                }
                Text(leader.lore).lineLimit(5).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }
        }
    }
}

/// HIRE no lleva Return: contratar cuesta créditos. Esc deja la oferta en espera, como el original.
private struct LeaderOfferPanel: View {
    let leader: LeaderDto
    let onHire: () -> Void
    let onHold: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        MooPopup(title: "\(leader.name.uppercased()) offers to join you", width: 640, onCancel: onHold) {
            VStack(alignment: .leading, spacing: 18) {
                LeaderSummary(leader: leader, size: 132)
                VStack(spacing: 0) {
                    ForEach(leader.bonuses) { b in
                        HStack(spacing: 10) {
                            GameAssetImage(AssetCatalog.shared.image(relativePath: b.icon), fallback: "sparkles", color: Color(hex: b.colorHex)).frame(width: 24, height: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(b.shortName).foregroundStyle(Moo.text)
                                Text(b.effect).foregroundStyle(Moo.textDim)
                            }
                            .lineLimit(1)
                            Spacer()
                            Text(b.formattedValue).font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text)
                        }
                        .mooRow(height: 44, hoverable: false)
                    }
                }
                HStack(spacing: 6) {
                    GameAssetImage(AssetCatalog.shared.swf("LeaderPopup", 82), fallback: "circle.fill", color: Moo.credits).frame(width: 18, height: 18)
                    Text(Moo.num(Int(leader.cost.rounded()))).font(Moo.title(16)).foregroundStyle(leader.canHire ? Moo.credits : Moo.danger)
                    Text("BC to hire, then \(Moo.num(Int(leader.salary.rounded()))) BC per turn")
                }
            }
        } buttons: {
            MooButton("Dismiss", .plain, action: onDismiss)
            MooButton("Hold", key: .escape, action: onHold)
            MooButton("Hire", .buy, key: "h", action: onHire)
                .disabled(!leader.canHire)
                .help(leader.hireTooltip)
        }
    }
}

/// Subida de nivel: nada viene elegido. 1, 2… eligen, Return confirma solo con algo elegido y Esc lo deja para después.
private struct LeaderLevelPanel: View {
    let leader: LeaderDto
    let onConfirm: (Int) -> Void
    let onLater: () -> Void
    @State private var chosen: Int?

    private var options: [LeaderBonusDto] { leader.bonuses.filter(\.canUpgrade) }

    var body: some View {
        MooPopup(title: "\(leader.name.uppercased()) can improve a skill", width: 640, onCancel: onLater) {
            VStack(alignment: .leading, spacing: 18) {
                LeaderSummary(leader: leader, size: 92)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                    ForEach(Array(options.enumerated()), id: \.element.id) { i, b in option(b, number: i + 1) }
                }
            }
        } buttons: {
            MooButton("Later", key: .escape, action: onLater)
            MooButton("Improve", .primary, key: .return) { if let chosen { onConfirm(chosen) } }.disabled(chosen == nil)
        }
    }

    private func option(_ b: LeaderBonusDto, number: Int) -> some View {
        Button { chosen = b.index } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    GameAssetImage(AssetCatalog.shared.image(relativePath: b.icon), fallback: "sparkles", color: Color(hex: b.colorHex)).frame(width: 24, height: 24)
                    Text(b.shortName.uppercased()).font(Moo.title(13)).foregroundStyle(Moo.text)
                    Spacer()
                    MooKeycap("\(number)")
                }
                Text("\(b.formattedValue) → \(b.nextFormattedValue)").font(Moo.body(20, weight: .bold)).foregroundStyle(Moo.text)
                Text(b.effect).foregroundStyle(Moo.textSoft).lineLimit(2, reservesSpace: true)
                Text("Salary \(Moo.num(Int(b.nextSalary.rounded()))) BC per turn").foregroundStyle(Moo.textSoft)
            }
            .font(Moo.body(13))
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(chosen == b.index ? Moo.selected : Moo.control, in: MooStyle.tile(MooStyle.panel))
            .overlay(MooStyle.tile(MooStyle.panel).strokeBorder(chosen == b.index ? Moo.accent : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: [])
    }
}
