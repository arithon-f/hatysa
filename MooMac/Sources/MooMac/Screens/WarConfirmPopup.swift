import SwiftUI

/// Ventanas de las órdenes de flota, de a una sobre el escenario: atacar (CombatTargetPicker), aviso antes de bloquear,
/// construir, mejorar, desguazar, colonizar y ruta bloqueada. También la audiencia de reacción tras declarar la guerra (ref. 40).
struct CombatOverlay: View {
    @ObservedObject var store: GameStore
    let camera: GalaxyCamera
    @Environment(\.mooTips) private var tips

    var body: some View {
        ZStack {
            if let req = store.combat.audience {
                DiplomacyAudienceView(store: store, targetCivId: req.civId,
                                      onClose: { Task { await store.closeCombatAudience() } },
                                      initialDialog: req.responseText, notice: req.notice, exitOnly: true)
                    .mooDesignScreen()
                    .background(Color.black)
                    .mooTransition(MooAnim.fadeTransition(), z: 0)
            }
            Group {
            if let dialog = store.combat.blockedTravel {
                TravelBlockedPopup(dialog: dialog) { store.closeBlockedTravelDialog() }
            } else if let war = store.combat.confirm?.war {
                WarConfirmPopup(war: war) { accepted in Task { await store.answerCombatConfirm(accepted) } }
            } else if let targets = store.combat.targets {
                CombatTargetPicker(targets: targets, chosen: store.orderedShips(targets.fleetId),
                                   fleetShips: store.fleetControl?.ships.count ?? 0,
                                   onAttack: { store.chooseCombatTarget($0, fleetId: targets.fleetId) },
                                   onClose: { store.combat.targets = nil })
            } else if let choice = store.tacticalChoice {
                TacticalChoicePanel(store: store, choice: choice)
            } else if let popup = store.fleetOrderPopup {
                FleetOrderPopupView(store: store, popup: popup)
            }
            }
            .modifier(FleetPopupTarget(store: store, camera: camera))
        }
        .onChange(of: store.fleetPopupOpen) { _, open in store.modalPopupOpen = open; if open { tips?.close() } }
        // Clic en la barra superior o en las franjas de los lados: cierra la ventana
        .onChange(of: store.modalPopupOpen) { _, open in if !open { store.closeFleetPopups() } }
    }
}

/// En «Glass» las ventanas chicas van junto a la flota de la que hablan, si se ve en el mapa.
private struct FleetPopupTarget: ViewModifier {
    @ObservedObject var store: GameStore
    let camera: GalaxyCamera
    @Environment(\.mooStageSize) private var stage

    private struct Seen: Equatable { var open: Bool, target: CGPoint? }
    /// Dónde estaba al cerrarse: la ventana se apaga ahí mismo y no en el centro.
    @State private var last: CGPoint?

    func body(content: Content) -> some View {
        content.environment(\.mooPopupTarget, store.fleetPopupOpen ? target : last)
            .onChange(of: Seen(open: store.fleetPopupOpen, target: target), initial: true) { if $1.open { last = $1.target } }
    }

    private var target: CGPoint? {
        guard MooStyle.glass, store.fleetPopupOpen, store.screen == .galaxy, let snap = store.snapshot, let id = store.fleetOrderPopup?.fleetId ?? store.selectedFleetId,
              let m = GalaxyLayout.fleetMarkers(snap, zoom: camera.zoom, fitZoom: camera.fitZoom, detail: store.selectedStarDetail).first(where: { $0.members.contains { $0.id == id } }),
              camera.viewportSize.width > 0 else { return nil }
        let p = camera.worldToScreen(m.pos), k = stage.width / camera.viewportSize.width
        let at = CGPoint(x: p.x * k, y: p.y * k)
        return CGRect(x: 0, y: Moo.topBarHeight, width: stage.width, height: stage.height - Moo.topBarHeight).insetBy(dx: 30, dy: 30).contains(at) ? at : nil
    }
}

/// Ruta bloqueada (UIManager.ShowPopup: unstable_wormhole, blocked_wormhole, hyperspace_flux).
private struct TravelBlockedPopup: View {
    let dialog: TravelBlockedDialogDto
    let onClose: () -> Void

    var body: some View {
        MooPopup(title: dialog.title, onCancel: onClose) {
            VStack(alignment: .leading, spacing: 14) {
                if let img = AssetCatalog.shared.image(relativePath: dialog.headerImage) {
                    Image(nsImage: img).resizable().interpolation(.high).scaledToFill().frame(width: 380, height: 84).clipped()
                }
                Text(dialog.message).fixedSize(horizontal: false, vertical: true)
            }
        } buttons: {
            MooButton(dialog.buttonLabel, .primary, key: .return, action: onClose)
                .background { Button("", action: onClose).keyboardShortcut(.escape, modifiers: []).opacity(0) }
        }
    }
}

private struct WarConfirmPopup: View {
    let war: CombatWarCheckDto
    let onAnswer: (Bool) -> Void

    var body: some View {
        MooPopup(title: war.title, headerFill: war.declaresWar ? Moo.dangerWell : Moo.raised, onCancel: { onAnswer(false) }) {
            Text(war.message).fixedSize(horizontal: false, vertical: true)
        } buttons: {
            MooButton(war.blocked ? war.noLabel : "Cancel", key: .escape) { onAnswer(false) }
            if !war.blocked {
                MooButton("Declare war and blockade", .confirmDanger) { onAnswer(true) }
            }
        }
    }
}
