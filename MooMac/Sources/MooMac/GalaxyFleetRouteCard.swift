import SwiftUI

/// Tarjeta junto al destino bajo el mouse (o el de RALLY) con una flota propia elegida: turnos, quién está ahí y qué hace el clic derecho.
struct FleetRouteCard: View {
    @ObservedObject var store: GameStore
    @ObservedObject var camera: GalaxyCamera
    @ObservedObject private var reach = FleetReachState.shared
    private let width: CGFloat = 230

    var body: some View {
        GeometryReader { geo in
            if store.screen == .galaxy, !store.fleetPopupOpen, let snap = store.snapshot, let fc = store.fleetControl, fc.isPlayerOwned,
               let r = reach.rallyRoute ?? groupRoute, let place = place(r, snap),
               CGRect(origin: .zero, size: geo.size).contains(place.point) {
                let ui = min(geo.size.width / Moo.design.width, geo.size.height / Moo.design.height)
                let limit = GalaxyLayout.cardRightLimit(geo.size.width, top: place.point.y - 58 * ui, margin: 12 * ui, ui: ui)
                let globe = place.planet.map { GalaxyLayout.screenGlobeRadius($0, zoom: camera.zoom, ui: ui) }
                // La ficha del planeta abre a la derecha del globo y esta tarjeta a la izquierda; si allá no cabe la ficha, esta va debajo
                let below = globe.map { place.point.x + $0 + (12 + 250) * ui > limit } ?? false
                let left = globe != nil || place.point.x + (44 + width) * ui > limit
                let gap = max(44 * ui, (globe ?? 0) + 12 * ui)
                card(r, star: place.star, planet: place.planet, fc: fc)
                    .scaleEffect(ui, anchor: .topLeading)
                    .offset(x: below ? min(place.point.x - (globe ?? 0), geo.size.width - (width + 12) * ui)
                                : max(8, left ? min(place.point.x - gap, limit) - width * ui : place.point.x + gap),
                            y: below ? place.point.y + (globe ?? 0) + 12 * ui : max((Moo.topBarHeight + 8) * ui, place.point.y - 58 * ui))
            }
        }
        .allowsHitTesting(false)
    }

    /// La ruta de la flota elegida; si ella no puede ir (o ya está ahí) y otra del grupo sí, la de esa otra.
    private var groupRoute: FleetRouteDto? {
        guard let main = store.fleetRoutePreview, main.fleetId == store.selectedFleetId else { return nil }
        return main.canTravel ? main : store.fleetExtraRoutes.first { $0.canTravel } ?? main
    }

    private func place(_ r: FleetRouteDto, _ snap: GalaxySnapshot) -> (point: CGPoint, star: StarSummary?, planet: MpPlanetDto?)? {
        let fleet = snap.fleets.first { $0.id == r.fleetId }
        // Donde ya está la flota no hay viaje que mostrar
        guard r.targetNodeId != fleet?.orbitingNodeId, r.targetNodeId != fleet?.orbitingStarId else { return nil }
        if r.canTravel, let last = r.nodes.last {
            let w = GalaxyLayout.routeNodePosition(last, snap: snap, zoom: camera.zoom, fitZoom: camera.fitZoom, detail: store.selectedStarDetail, viewport: camera.viewportSize)
            return (camera.worldToScreen(w), snap.stars.first { $0.id == last.starId }, store.mapPlanet(last.id))
        }
        if let s = snap.stars.first(where: { $0.id == r.targetNodeId }) { return (camera.worldToScreen(SIMD2<Float>(s.x, s.y)), s, nil) }
        guard let p = store.mapPlanet(r.targetNodeId), let s = snap.stars.first(where: { $0.id == p.starId }) else { return nil }
        return (camera.worldToScreen(GalaxyLayout.planetPosition(p, star: s)), s, p)
    }

    private func card(_ r: FleetRouteDto, star: StarSummary?, planet: MpPlanetDto?, fc: FleetControlDto) -> some View {
        // Con varias flotas, el turno en que llega la última
        let group = reach.rallyRoute != nil ? [r] : [store.fleetRoutePreview].compactMap { $0 } + store.fleetExtraRoutes
        let go = group.filter(\.canTravel), stay = group.compactMap { g in store.whyNotGoing(g).map { (id: g.fleetId, why: $0) } }
        let turns = go.map(\.turns).max() ?? r.turns, ships = go.map { store.orderedShips($0.fleetId) }.reduce(0, +)
        let send = "\(store.pendingMoveFleetId == nil ? "Right-click" : "Click") to send \(Moo.plural(ships, "ship"))"
        return VStack(alignment: .leading, spacing: 4) {
            Text(r.targetName.uppercased() + (r.canTravel ? ", \(Moo.plural(turns, "turn"))" : "")).font(Moo.title(16)).foregroundStyle(Moo.text)
            if planet.map({ $0.colony?.isOwn == true }) ?? (star?.hasPlayerColony == true) {
                Text(planet == nil ? "You have a colony here" : "Your colony").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
            }
            ForEach((r.present ?? []).prefix(4)) { p in
                Text("\(p.civId == fc.ownerCivId ? "Your fleet" : p.owner): \(Moo.plural(p.ships, "ship")), \(Moo.num(p.attack)) attack")
                    .font(Moo.body(13)).foregroundStyle(Moo.textSoft)
            }
            if group.count > 1 {
                ForEach(stay, id: \.id) { Text("\(store.fleetPlace($0.id)) \($0.why)").font(Moo.body(13)).foregroundStyle(Moo.warning) }
            }
            Text(!r.canTravel ? (group.count > 1 ? "No fleet to send" : "This fleet can't get there.") : reach.rallyRoute != nil ? "Rally point" : send)
                .font(Moo.body(11)).foregroundStyle(Moo.textDim)
        }
        .padding(.horizontal, MooStyle.inset - 2).padding(.vertical, 9)
        .frame(width: width, alignment: .leading)
        .mooTipCard()
    }
}
