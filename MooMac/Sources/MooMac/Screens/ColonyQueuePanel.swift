import AppKit
import SwiftUI

/// Cola de producción de la colonia: lo que se construye arriba, con su barra y BUY, y debajo lo que sigue (hasta 10).
/// Las filas se arrastran para reordenar; las naves se pueden repetir.
struct ColonyQueuePanel: View {
    let colony: ColonyViewDto
    /// Algo de la lista de construcción se arrastra encima.
    let dropping: Bool
    let onBuy: () -> Void
    let onCancel: (ColonyQueueItemDto) -> Void
    let onMove: (ColonyQueueItemDto, Int) -> Void
    let onQuantity: (ColonyQueueItemDto, Int, Int) async -> Void
    let onRepeat: (ColonyQueueItemDto, Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let frame = CGRect(x: 24, y: 532, width: 300, height: 334)
    private static let card: CGFloat = 96, row: CGFloat = 42, gap: CGFloat = 8

    @State private var drag: (from: Int, dy: CGFloat)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                MooLabel("Queue")
                Spacer()
                Text("\(colony.queue.count) of 10").font(Moo.body(13)).foregroundStyle(Moo.textDim)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(colony.queue) { item in
                        Group {
                            if item.index == 0 { current(item).frame(height: Self.card).padding(.bottom, Self.gap) } else { waiting(item) }
                        }
                        .overlay(alignment: .leading) { reorderArea(item).help(item.turnsLeft > 0 ? "\(item.title), \(ColonyText.turns(item.turnsLeft))" : item.title) }
                        .overlay { dropLine(item.index) }
                        .offset(y: drag?.from == item.index ? drag!.dy : 0)
                        .zIndex(drag?.from == item.index ? 1 : 0)
                    }
                    if colony.queue.count < 10 && colony.isPlayerOwned { dropZone.padding(.top, colony.queue.count > 1 ? Self.gap : 0) }
                    if let note { Text(note).font(Moo.body(13)).foregroundStyle(Moo.textDim).fixedSize(horizontal: false, vertical: true).padding(.top, 10) }
                }
                .animation(MooAnim.queue(reduceMotion), value: colony.queue.map(\.id))
            }
            .scrollIndicators(colony.queue.count > 3 ? .automatic : .never)
        }
        .padding(14)
        .frame(width: Self.frame.width, height: Self.frame.height, alignment: .topLeading)
        .mooPanel(overArt: true)
    }

    private var note: String? {
        if let why = colony.autobuildReason, colony.queue.count < 3 { return why }
        return colony.showQueue ? nil : "Queue off: new items replace the current one."
    }

    // MARK: Lo que se construye

    private func current(_ item: ColonyQueueItemDto) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                GameAssetImage(AssetCatalog.shared.image(relativePath: item.icon), fallback: "hammer.fill", color: Moo.production).frame(width: 44, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(counts(item) ? item.shortName : item.name).font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.text)
                        .lineLimit(counts(item) ? 1 : 2).minimumScaleFactor(0.85).fixedSize(horizontal: false, vertical: true)
                    if counts(item) { stepper(item) } else if item.turnsLeft > 0 { turns(item) }
                }
                Spacer(minLength: 0)
                repeatButton(item)
                controls(item)
            }
            .frame(maxHeight: .infinity)
            if item.buyoutCost > 0 || item.isBought || item.itemType == "ship" {   // una nave ya pagada con lo producido no tiene precio
                HStack(spacing: 10) {
                    ColonyBar(value: item.progress, next: item.projectedProgress, color: Moo.production, height: 6)
                    if counts(item), item.turnsLeft > 0 { turns(item) }   // junto al «− N +» no cabe
                    if item.isBought {
                        MooBadge(text: "Bought", color: Moo.buyText)
                    } else if item.itemType != "project" && item.buyoutCost > 0 {   // el juego no deja comprar proyectos
                        MooButton("Buy \(Moo.num(item.buyoutCost)) BC", .buy, size: .small, action: onBuy)
                            .disabled(!item.canBuy || !colony.isPlayerOwned)
                            .fixedSize()
                    }
                }
            }
        }
        .padding(10)
        .background(Moo.raised, in: MooStyle.tile)
    }

    private func turns(_ item: ColonyQueueItemDto) -> some View {
        Text(((counts(item) ? item.raceName.map { "\($0) · " } : nil) ?? "") + ColonyText.turns(item.turnsLeft)).font(Moo.body(13)).foregroundStyle(Moo.textSoft).fixedSize()
    }

    private func waiting(_ item: ColonyQueueItemDto) -> some View {
        HStack(spacing: 4) {
            GameAssetImage(AssetCatalog.shared.image(relativePath: item.icon), fallback: "cube.fill", color: Moo.textDim).frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.shortName).font(Moo.body(13)).foregroundStyle(Moo.text).lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.85)
                // Un Civil Transport dice qué colonos lleva; si no cabe todo, los turnos quedan en el tooltip
                ViewThatFits(in: .horizontal) {
                    Text((item.raceName.map { "\($0) · " } ?? "") + ColonyText.turns(item.turnsLeft)).lineLimit(1)
                    Text(item.raceName ?? ColonyText.turns(item.turnsLeft)).lineLimit(1)
                }
                .font(Moo.body(12)).foregroundStyle(Moo.textDim)
            }
            Spacer(minLength: 0)
            repeatButton(item)   // a la izquierda: al pasar de una nave a dos desaparece y «− N +» no se mueve
            if counts(item) { stepper(item) }
            controls(item)
        }
        .mooRow(height: Self.row)
        .background(drag?.from == item.index ? Moo.raised : .clear)
    }

    private func counts(_ item: ColonyQueueItemDto) -> Bool { colony.isPlayerOwned && QueueCountStepper.applies(item) }

    private func stepper(_ item: ColonyQueueItemDto) -> some View {
        QueueCountStepper(item: item) { await onQuantity(item, $0, $1) }
    }

    @ViewBuilder private func repeatButton(_ item: ColonyQueueItemDto) -> some View {
        // Solo naves sueltas: el juego saca un grupo de la cola al terminarlo
        if colony.isPlayerOwned && item.itemType == "ship" && (item.quantity ?? 1) == 1 {
            ColonyRowButton(symbol: "repeat", color: item.isRepeating ? Moo.accent : Moo.textOff) { onRepeat(item, !item.isRepeating) }
                .help((item.isRepeating ? "Repeating: builds this ship continuously" : "Build this ship continuously") + (item.race != nil ? ", while there are colonists to send" : ""))
        }
    }

    @ViewBuilder private func controls(_ item: ColonyQueueItemDto) -> some View {
        if colony.isPlayerOwned {
            if !counts(item), (item.quantity ?? 1) > 1 {
                Text("×\(item.quantity!)").font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.text)
            }
            ColonyRowButton(symbol: "xmark", color: Moo.textSoft) { onCancel(item) }
                .help(item.key == ColonyKeys.tradeGoods ? "Remove from the queue (⌃I)" : "Remove from the queue")
        }
    }

    // MARK: Arrastre

    /// Deja libres los botones de la derecha y, en la tarjeta de arriba, la fila de BUY y el «− N +» bajo el nombre.
    @ViewBuilder private func reorderArea(_ item: ColonyQueueItemDto) -> some View {
        if item.index == 0 {
            if counts(item) {
                VStack(alignment: .leading, spacing: 0) {
                    grip(item).frame(height: 27).padding(.trailing, 74)
                    grip(item).frame(width: 58)
                }
                .padding(.bottom, 44)
            } else {
                grip(item).padding(.trailing, 66).padding(.bottom, 44)
            }
        } else {
            grip(item).padding(.trailing, counts(item) ? 138 : 66)
        }
    }

    private func grip(_ item: ColonyQueueItemDto) -> some View {
        ColonyDragArea(enabled: colony.isPlayerOwned && colony.queue.count > 1, onDrag: { start, at in drag = (item.index, at.y - start.y) }, onDrop: { _ in
            guard let d = drag else { return }
            let to = target(d)
            drag = nil
            if to != d.from { onMove(item, to) }
        })
    }

    /// Lugar de la cola bajo el centro del elemento arrastrado.
    private func target(_ d: (from: Int, dy: CGFloat)) -> Int {
        func center(_ i: Int) -> CGFloat { i == 0 ? Self.card / 2 : Self.card + Self.gap + (CGFloat(i) - 0.5) * Self.row }
        let y = center(d.from) + d.dy
        return colony.queue.map(\.index).min { abs(center($0) - y) < abs(center($1) - y) } ?? d.from
    }

    @ViewBuilder private func dropLine(_ index: Int) -> some View {
        if let d = drag, d.from != index, target(d) == index {
            MooStyle.tile.strokeBorder(Moo.accent, lineWidth: 1).allowsHitTesting(false)
        }
    }

    private var dropZone: some View {
        Text(colony.queue.isEmpty ? "Nothing in production. Press + on an item" : "Drop here, or press + on an item")
            .font(Moo.body(13)).foregroundStyle(dropping ? Moo.accent : (colony.queue.isEmpty ? Moo.warning : Moo.textDim))
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(dropping ? Moo.selected : .clear, in: MooStyle.tile)
            .overlay(MooStyle.tile.strokeBorder(dropping ? Moo.accent : Moo.lineControl, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
    }
}
