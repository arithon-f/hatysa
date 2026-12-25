import SwiftUI

// MARK: - Pantalla de la batalla dirigida (spec y medidas: rediseño táctico de diciembre de 2026)

struct TacticalScreen: View {
    let store: GameStore
    @ObservedObject var battle: TacticalBattle
    /// Franja que deja libre la ventana sin bordes, arriba.
    let topInset: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            Moo.space
            TacticalSceneView(field: battle.field, camera: battle.camera, marks: battle.marks) { [battle] in battle.tick($0) }
            TacticalFieldMarks(battle)
            TacticalInput(battle: battle, store: store)
            if !MooStyle.glass { Moo.panel.frame(height: topInset).allowsHitTesting(false) }
            MooStage {
                ZStack(alignment: .topLeading) {
                    TacticalAimLabel(battle, topInset: topInset)
                    hud
                    if battle.over { TacticalEnd(store: store, battle: battle) }
                    if battle.closing { closing }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .mooRestyles()
            }
            .padding(.top, topInset)
        }
        .onChange(of: store.menuRoute) { if store.menuRoute != nil { battle.paused = true } }   // Opciones o Cargar con ⌘, y ⌘O
    }

    private var hud: some View {
        ZStack(alignment: .topLeading) {
            TacticalTopBar(battle: battle)
            TacticalGroups(battle: battle).padding(.leading, 12).padding(.top, 58)
            message.frame(maxWidth: .infinity).padding(.top, 58)
            TacticalReports(battle: battle).frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 15).padding(.top, 58)
            HStack(alignment: .bottom, spacing: 0) {
                if !battle.over { TacticalSquadronPanel(battle: battle).frame(width: 336) }
                Spacer(minLength: 8)
                if !battle.selection.isEmpty, !battle.ended { TacticalOrders(battle: battle) }
                Spacer(minLength: 8)
                if !battle.over { TacticalTime(battle: battle).frame(width: 263) }
            }
            .padding(.leading, 12).padding(.trailing, 15).padding(.bottom, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            if battle.menuOpen { TacticalMenu(store: store, battle: battle).frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 15).padding(.top, Moo.topBarHeight + 4) }
        }
    }

    /// Una sola línea a la vez: lo que se apunta, un aviso o la pausa.
    @ViewBuilder private var message: some View {
        if let text = messageText {
            Text(text).font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.text)
                .padding(.horizontal, 16).frame(height: 34)
                .background { if MooStyle.glass { GlassPane(shape: MooStyle.Box(radius: 17), fill: Glass.floating) } else { MooStyle.Box(radius: MooStyle.control).fill(Moo.selected.opacity(0.94)) } }
                .overlay { if !MooStyle.glass { MooStyle.Box(radius: MooStyle.control).strokeBorder(Moo.primary, lineWidth: 1) } }
                .allowsHitTesting(false)
        }
    }

    private var messageText: String? {
        if battle.ended { return nil }
        if let n = battle.notice { return n }
        switch battle.aim {
        case .move: return "Click where the ships should go. Press Esc to cancel."
        case .attack: return "Click the enemy to attack. Press Esc to cancel."
        case .special(let k):
            let jump = battle.specialSlots.first { $0.id == k }?.info.category == "displacement"
            return jump ? "Click where the ships should land. Press Esc to cancel." : "Click to fire. Press Esc to cancel."
        case nil: break
        }
        return battle.paused ? battle.field.frame.tick == 0 ? "Give your first orders, then start the battle." : "Paused. Your orders will start when you resume." : nil
    }

    private var closing: some View {
        ZStack {
            Moo.scrim.mooStageScrim()
            VStack(spacing: 10) {
                Text(battle.ended ? "THE BATTLE IS OVER" : "YOUR CAPTAINS ARE FINISHING THE BATTLE").font(Moo.title(16)).foregroundStyle(Moo.text)
                Text("The result will appear in a moment.").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
            }
            .padding(24).mooPanel(floating: true)
        }
    }
}

/// Victoria o derrota sobre el campo, tres segundos después del final.
private struct TacticalEnd: View {
    let store: GameStore
    @ObservedObject var battle: TacticalBattle

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).mooStageScrim { go() }
            VStack(spacing: 12) {
                Text(battle.field.frame.winnerSide == nil ? "THE BATTLE IS OVER" : battle.won ? "VICTORY" : battle.escaped ? "RETREAT" : "DEFEAT")
                    .font(Moo.title(26)).tracking(3).foregroundStyle(battle.won ? Moo.accent : battle.field.frame.winnerSide == nil ? Moo.text : battle.escaped ? Moo.warning : Moo.danger)
                Text(line).font(Moo.body(16)).foregroundStyle(Moo.text)
                MooButton("Continue", .primary, size: .large) { go() }.padding(.top, 8)
            }
            .padding(.horizontal, 48).padding(.vertical, 28)
            .mooPanel(floating: true)
            .mooCard()
        }
        .mooTransition(MooAnim.popupTransition())
    }

    private var line: String {
        let race = battle.enemyName, place = battle.field.setup.place.name
        if battle.field.frame.winnerSide == nil { return "Nobody won the field at \(place)." }
        if !battle.won, battle.escaped { return "Your ships left the battle at \(place)." }
        return battle.won ? "You defeated the \(race) at \(place)." : "The \(race) defeated you at \(place)."
    }
    private func go() { Task { await store.closeTactical(auto: false) } }
}

/// Lo que cuelga del botón Menu.
private struct TacticalMenu: View {
    let store: GameStore
    @ObservedObject var battle: TacticalBattle

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row("Let the captains finish", "They fight the rest of the battle and you see the result.") { Task { await store.closeTactical(auto: true) } }
                .disabled(battle.ended)
            row("Game menu", "Load a game, change the options or leave.") { battle.paused = true; store.openInGameMenu() }
        }
        .frame(width: 320)
        .mooPanel(floating: true)
    }

    private func row(_ title: String, _ text: String, _ action: @escaping () -> Void) -> some View {
        Button { battle.menuOpen = false; action() } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Moo.body(13, weight: .medium)).foregroundStyle(Moo.text)
                Text(text).font(Moo.body(11)).foregroundStyle(Moo.textSoft)
            }
            .padding(.horizontal, MooStyle.inset)
            .mooRow(height: 48)
        }
        .buttonStyle(.plain)
    }
}
