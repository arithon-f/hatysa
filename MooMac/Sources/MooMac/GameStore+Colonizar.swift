import Foundation

/// Colonia nueva del jugador que espera su cinemática (colonization_pending, GameSession.Colonizar.cs).
struct ColonizacionDto: Decodable, Equatable {
    let planetId: Int
    let colonyId: Int
    let starId: Int
    let starName: String
    let name: String
    /// Carpeta de ~/Builds/MOO2016/extracted/colonizacion (terran, ocean, orion…)
    let cinematic: String
    /// Parámetro de COLONIZATION_AMBIENT / COLONIZATION_SHIP_SFX
    let biomeSound: String
    /// RaceType.filename del jugador (nave colonia)
    let race: String
    let hasMoon: Bool
    let isOrion: Bool
    /// SWFColonization.FillScreen: «Planet: X» y pares etiqueta/valor
    let title: String
    let rows: [[String]]
    let canRenameSystem: Bool
    let skipLabel: String
    /// Lo que dice el narrador al colonizar Orion (nil si la raza no tiene voz)
    let narration: [Linea]?

    struct Linea: Decodable, Equatable {
        let text: String
        let start: Double
        let end: Double
    }
}

private struct ColonizacionAck: Decodable { let ok: Bool }

extension GameStore {
    /// Tras colonizar (orden de flota, pantalla del planeta o fin de turno): toma la primera colonia pendiente.
    /// Como StageGalaxyView.RunColonizationSequence, solo para colonias propias; las siguientes esperan su turno.
    func revisarColonizaciones() async {
        await discoveriesTask?.value   // la noticia de Orion va antes que su cinemática (GameStore+Hallazgos.swift)
        // La pantalla de la colonia recién fundada sigue abierta: la próxima espera a que se vuelva al mapa (`screen`, GameStore.swift)
        guard colonizacion == nil, coloniaRecienAbierta == nil, snapshot != nil else { return }
        let session = sessionGeneration
        guard let lista: [ColonizacionDto] = try? await client.call("colonization_pending", params: [:]),
              let primera = lista.first,
              session == sessionGeneration, colonizacion == nil else { return }   // la respuesta tardía de otra partida no abre nada
        fputs("[colonizar] colonia nueva: \(primera.name) (planeta \(primera.planetId))\n", stderr)
        colonizacion = primera
    }

    /// Fin de la secuencia: la saca de la cola del servidor y abre la colonia, también si las opciones piden solo un aviso. El juego, al salir de la cinemática,
    /// deja la cámara fija en el planeta (SetPlanetLock → vista del planeta). Sin `open`, queda su fila en la franja.
    func terminarColonizacion(_ c: ColonizacionDto, open opens: Bool = true) async {
        let session = sessionGeneration
        _ = try? await client.call("colonization_ack", params: ["planetId": c.planetId], as: ColonizacionAck.self)
        // Otra partida (Cargar, Return to Main Menu) o la misma colonia ya cerrada mientras tanto: la colonia ya no existe aquí
        guard session == sessionGeneration, colonizacion == nil || colonizacion?.planetId == c.planetId else { return }
        colonizacion = nil
        if !opens {
            let id = "colony-founded:\(c.colonyId)"
            turnNotices.append(TurnNotice(id: id, text: c.name, isName: true, value: "new colony", valueColor: Moo.positive, starId: c.starId) { store in
                store.turnNotices.removeAll { $0.id == id }
                store.open(.colony(c.colonyId))
            })
        } else {
            if screen != .colony(c.colonyId) { open(.colony(c.colonyId)) }
            coloniaRecienAbierta = c.colonyId
        }
        await refreshGalaxy()
        guard session == sessionGeneration else { return }
        await revisarColonizaciones()
    }
}
