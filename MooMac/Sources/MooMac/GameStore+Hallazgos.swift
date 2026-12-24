import SwiftUI

// MARK: - Tecnologías obtenidas sin investigar e hitos de Orion (GameSession.Hallazgos.cs)
// Se abren siempre, sin mirar Options ▸ EVENTS: el servidor los junta y el snapshot dice cuántos esperan.

/// Una pantalla por abrir: solo uno de los tres campos trae algo.
private struct HallazgoDto: Decodable {
    let popup: DiscoveryDto?
    let gnn: GnnBroadcastDto?
    let research: MpResearchCompletedDto?
}

/// kind: guardian, portal (StageGuardianView) u orion (consejo del asesor en la primera visita).
struct DiscoveryDto: Decodable {
    let kind: String
    let title: String
    let text: String
    let techName: String?
}

extension GameStore {
    /// Único enganche: lo llaman los cambios de `snapshot` y de `screen` (GameStore.swift). La respuesta llega después de que la
    /// orden o el turno encolaron sus batallas, así que estas pantallas quedan detrás. En diplomacia espera a que termine la audiencia.
    func checkDiscoveries() {
        guard (snapshot?.news?.discoveries ?? 0) > 0, screen != .diplomacy else { return }
        let session = sessionGeneration
        discoveriesTask = Task {
            guard let list: [HallazgoDto] = try? await client.call("discoveries_pending"), session == sessionGeneration else { return }
            for h in list {
                if let p = h.popup, p.kind != "orion" || !MooPrefs.disableAdvisor { enqueuePostTurn(.discovery(p)) }
                if let g = h.gnn { enqueuePostTurn(.gnn(g)) }
                if let r = h.research { enqueuePostTurn(.research(r)) }
            }
        }
    }
}

/// Guardián vencido, portal descubierto o aviso del asesor: el cuadro del original sobre su cabecera genérica.
struct DiscoveryPanel: View {
    let store: GameStore
    let info: DiscoveryDto

    private var advisor: Bool { info.kind == "orion" }

    var body: some View {
        MooPopup(title: info.title, width: 640, onCancel: close) {
            VStack(alignment: .leading, spacing: 16) {
                GameAssetImage(AssetCatalog.shared.image(relativePath: "assets/popup_headers/generic.png"), fallback: "sparkles", color: Moo.research)
                    .frame(height: 128)
                Text(info.text).font(Moo.body(16)).foregroundStyle(Moo.text).fixedSize(horizontal: false, vertical: true)
                if let tech = info.techName {
                    Text(tech.uppercased()).font(Moo.title(16)).foregroundStyle(Moo.research)
                }
            }
        } buttons: {
            ContinueButton(action: close)
        }
        .onAppear { if advisor { AdvisorVoice.shared.speak(.orionSighted, store: store) } }
        .advisorVoiceLifecycle(store: store)
    }

    private func close() {
        guard store.frontAcceptsInput else { return }
        Task { await store.dismissPostTurn(PostTurnItem.discovery(info).id) }
    }
}
