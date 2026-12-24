import CoreGraphics
import Foundation
import simd

// MARK: - Qué objeto del mapa está bajo el cursor
// Clic, clic derecho y paso del mouse preguntan aquí, así que los tres eligen siempre lo mismo que marca el selector.

/// Objeto elegible del mapa.
enum MapPick {
    case fleet(GalaxyLayout.FleetMarker)
    case structure(MpDevelopmentDto)
    case planet(MpPlanetDto)
    case warpgate(starId: Int, warpgateId: Int)
    case anomaly(Int)
    case star(StarSummary)

    /// Identidad estable entre un movimiento del mouse y el siguiente.
    var key: String {
        switch self {
        case .fleet(let m): "f\(m.fleet.id)"
        case .structure(let d): "d\(d.id)"
        case .planet(let p): "p\(p.id)"
        case .warpgate(_, let id): "w\(id)"
        case .anomaly(let id): "a\(id)"
        case .star(let s): "s\(s.id)"
        }
    }

    var hoverTarget: GalaxyHoverTarget {
        switch self {
        case .fleet(let m): .fleet(m.fleet.id)
        case .structure(let d): .development(d.id)
        case .planet(let p): .planet(p.id)
        case .warpgate(let s, let id): .warpgate(starId: s, warpgateId: id)
        case .anomaly(let id): .anomaly(id)
        case .star(let s): .star(s.id)
        }
    }
}

@MainActor
struct GalaxyPicker {
    let store: GameStore
    let camera: GalaxyCamera

    /// `reach`: radio del área de clic. Gana el objeto cuyo centro está más cerca en proporción a su tamaño, así un planeta
    /// grande no tapa el punto de salto que tiene al lado ni al revés.
    private struct Candidate { let pick: MapPick; let at: CGPoint; let reach: CGFloat }

    /// Cuánto más cerca tiene que estar otro objeto para quitarle la selección al que ya está marcado.
    private static let hold: CGFloat = 0.3

    private var ui: CGFloat { GalaxyLayout.uiScale(for: camera.viewportSize) }
    private var zEff: Float { GalaxyLayout.zEff(zoom: camera.zoom, viewport: camera.viewportSize) }

    /// `moving`: se busca un destino de viaje; las flotas en marcha y la elegida no cuentan.
    func pick(at pt: CGPoint, moving: Bool = false) -> MapPick? {
        var best: (pick: MapPick, score: CGFloat)?
        for c in candidates() {
            if moving, case .fleet(let m) = c.pick, m.members.allSatisfy({ $0.inTransit || $0.id == store.selectedFleetId || store.fleetExtraIds.contains($0.id) }) { continue }
            var s = hypot(c.at.x - pt.x, c.at.y - pt.y) / c.reach
            let held = c.pick.key == (moving ? camera.destinationKey : camera.pickKey)
            guard s < (held ? 1.12 : 1) else { continue }
            if held { s -= Self.hold }
            if s < (best?.score ?? .infinity) { best = (c.pick, s) }
        }
        return best?.pick
    }

    /// Nodo al que viajaría una flota mandada a ese punto; el sol de un sistema abierto no es destino.
    func destination(at pt: CGPoint) -> Int? {
        pick(at: pt, moving: true).flatMap(node)
    }

    func node(_ pick: MapPick) -> Int? {
        switch pick {
        case .fleet(let m):
            let f = m.members.first { !$0.inTransit } ?? m.fleet
            return GalaxyLayout.planetsSelectable(zEff: zEff) || f.orbitingKind == "anomaly" ? f.orbitingNodeId : f.orbitingStarId ?? f.orbitingNodeId
        case .structure(let d): return d.nodeId
        case .planet(let p): return p.id
        case .warpgate(_, let id): return id
        case .anomaly(let id): return id
        case .star(let s): return isSun(s) ? nil : s.id
        }
    }

    /// El sol del sistema abierto (no un agujero negro): en el juego suelta la flota.
    func isSun(_ s: StarSummary) -> Bool { zEff > 140 && s.id == store.selectedStarDetail?.star.id && !s.isBlackHole }

    /// Lugar y radio visible de un nodo, para dibujar el selector alrededor.
    func outline(node id: Int) -> (at: CGPoint, radius: CGFloat)? {
        guard let snap = store.snapshot else { return nil }
        if let a = MapAnomalies.shared.items.first(where: { $0.id == id }) { return (camera.worldToScreen(SIMD2(a.x, a.y)), 17 * ui) }
        if let s = snap.stars.first(where: { $0.id == id }) { return (camera.worldToScreen(SIMD2(s.x, s.y)), max(14 * ui, CGFloat(GalaxyLayout.starRadius(s) * camera.zoom) * 1.12)) }
        guard let map = snap.map else { return nil }
        if let p = map.planets.first(where: { $0.id == id }), let s = snap.stars.first(where: { $0.id == p.starId }) {
            return (camera.worldToScreen(GalaxyLayout.planetPosition(p, star: s)), Self.planetRadius(p, zoom: camera.zoom, ui: ui))
        }
        for sys in map.systems {
            if let w = sys.warpgates.first(where: { $0.id == id }), let s = snap.stars.first(where: { $0.id == sys.starId }) {
                return (camera.worldToScreen(GalaxyLayout.warpgatePosition(w, star: s)), GalaxyLayout.warpgateRadius(zEff: zEff, ui: ui))
            }
        }
        return nil
    }

    static func planetRadius(_ p: MpPlanetDto, zoom: Float, ui: CGFloat) -> CGFloat {
        p.isAsteroid ? CGFloat(0.17 * max(zoom, 150 * Float(ui))) : GalaxyLayout.screenGlobeRadius(p, zoom: zoom, ui: ui)
    }

    private func candidates() -> [Candidate] {
        guard let snap = store.snapshot else { return [] }
        let ui = ui, zEff = zEff
        let starById = Dictionary(uniqueKeysWithValues: snap.stars.map { ($0.id, $0) })
        var out: [Candidate] = []
        if GalaxyLayout.fleetMarkersVisible(zoom: camera.zoom, fitZoom: camera.fitZoom) {
            let system = GalaxyLayout.isSystemFleetView(zoom: camera.zoom, fitZoom: camera.fitZoom)
            let side = FleetArt.shipSide(zEff: camera.zoom / Float(max(ui, 0.01)), ui: ui)
            for m in GalaxyLayout.fleetMarkers(snap, zoom: camera.zoom, fitZoom: camera.fitZoom, detail: store.selectedStarDetail, viewport: camera.viewportSize) {
                var p = camera.worldToScreen(m.pos)
                if system { p.y += (ColonyWidgetFit.namesColony(at: m.fleet, snap: snap) ? 1 : -1) * side * 0.18 }   // hacia la insignia
                // La insignia queda a una distancia fija de la nave: lejos, con la nave chica, no la alcanza su círculo
                if system {
                    let ship = camera.worldToScreen(m.pos), side0 = side * 0.22 + 32 * ui
                    let y = ship.y + (ColonyWidgetFit.namesColony(at: m.fleet, snap: snap) ? side0 : -side0)
                    out.append(Candidate(pick: .fleet(m), at: CGPoint(x: ship.x - 6 * ui, y: y), reach: 16 * ui))
                }
                out.append(Candidate(pick: .fleet(m), at: p, reach: system ? side * 0.46 : FleetArt.triangleSide(ui: ui) * 0.46))
            }
        }
        for a in MapAnomalies.shared.items {
            out.append(Candidate(pick: .anomaly(a.id), at: camera.worldToScreen(SIMD2(a.x, a.y)), reach: 18 * ui))
        }
        if GalaxyLayout.planetsSelectable(zEff: zEff), let map = snap.map {
            for p in map.planets {
                guard let s = starById[p.starId] else { continue }
                out.append(Candidate(pick: .planet(p), at: camera.worldToScreen(GalaxyLayout.planetPosition(p, star: s)),
                                     reach: max(12 * ui, Self.planetRadius(p, zoom: camera.zoom, ui: ui) + 4 * ui)))
            }
            for d in MapObjects.placed(snap: snap, camera: camera, ui: ui) {
                // La estructura va sobre su nodo: solo su parte central, para poder elegir también el planeta
                out.append(Candidate(pick: .structure(d.dev), at: CGPoint(x: d.rect.midX, y: d.rect.midY), reach: max(9 * ui, min(d.rect.width, d.rect.height) * 0.36)))
            }
        }
        if GalaxyLayout.boundaryBlend(zEff: zEff) > 0.25, let map = snap.map {
            for sys in map.systems where sys.showBoundary {
                guard let s = starById[sys.starId] else { continue }
                for w in sys.warpgates where w.discovered {
                    out.append(Candidate(pick: .warpgate(starId: sys.starId, warpgateId: w.id), at: camera.worldToScreen(GalaxyLayout.warpgatePosition(w, star: s)),
                                         reach: GalaxyLayout.warpgateRadius(zEff: zEff, ui: ui) + 6 * ui))
                }
            }
        }
        for s in snap.stars {
            out.append(Candidate(pick: .star(s), at: camera.worldToScreen(SIMD2(s.x, s.y)), reach: max((zEff > 160 ? 34 : 22) * ui, CGFloat(GalaxyLayout.starRadius(s) * camera.zoom))))
        }
        return out
    }
}
