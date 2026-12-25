import Foundation
import simd

// MARK: - Estado de la batalla en pantalla
//
// `TacticalField` recibe los cuadros del motor en orden y contesta «dónde está cada cosa ahora», interpolando entre los dos últimos.
// Lo comparten el dibujo (TacticalRenderer), los efectos (TacticalFX), el sonido y la interfaz. No sabe de RPC ni de vistas.

@MainActor
final class TacticalField {
    struct Object {
        let info: TacticalCreated
        var from: TacticalPose
        var to: TacticalPose
        var ship: TacticalShipRow?
        var shotState = 1
        var beam: TacticalBeamRow?
    }

    private(set) var setup: TacticalSetup
    private(set) var designs: [Int: TacticalDesign] = [:]
    private(set) var objects: [Int: Object] = [:]
    private(set) var squadrons: [TacticalSquadron] = []
    private(set) var frame: TacticalFrame
    /// Avance entre los dos últimos cuadros, 0…1; lo mueve quien lleva el reloj.
    var blend: Float = 1

    /// Quien necesita cada cuadro entero (efectos, sonido, avisos). Se llama después de actualizar `objects`; lo retirado en ese cuadro
    /// llega aparte porque ya no está en `objects`.
    var onFrame: [(TacticalFrame, [Int: Object]) -> Void] = []

    init(_ setup: TacticalSetup) {
        self.setup = setup
        frame = setup.frame
        ingest(setup.frame)
    }

    func ingest(_ f: TacticalFrame) {
        frame = f
        for d in f.designs { designs[d.id] = d }
        for c in f.created {
            let p = TacticalPose(p: tacticalPoint(c.pos ?? []), yaw: 0, pitch: 0)
            objects[c.id] = Object(info: c, from: p, to: p)
        }
        func move(_ id: Int, _ pose: TacticalPose, _ change: (inout Object) -> Void) {
            guard var o = objects[id] else { return }
            let first = (o.info.isVessel && o.ship == nil) || (o.info.isProjectile && o.shotState == 1)
            o.from = first ? pose : o.to
            o.to = pose
            change(&o)
            objects[id] = o
        }
        for s in f.ships { move(s.id, s.pose) { $0.ship = s } }
        for s in f.shots { move(s.id, s.pose) { $0.shotState = s.state } }
        for s in f.obstacles { move(s.id, s.pose) { _ in } }
        for b in f.beams { objects[b.id]?.beam = b; objects[b.id]?.shotState = b.state }
        if let s = f.squadrons { squadrons = s }
        var gone: [Int: Object] = [:]
        for r in f.removed { gone[r.id] = objects.removeValue(forKey: r.id) }
        blend = 0
        for listener in onFrame { listener(f, gone) }
    }

    func pose(_ o: Object) -> TacticalPose { .mix(o.from, o.to, blend) }
    func pose(_ id: Int) -> TacticalPose? { objects[id].map(pose) }
    func design(_ o: Object) -> TacticalDesign? { o.info.design.flatMap { designs[$0] } }
    func isOurs(_ o: Object) -> Bool { o.info.side == setup.playerSide }
    /// El motor manda la posición real de las naves enemigas ocultas: nadie debe mostrarlas.
    func isVisible(_ o: Object) -> Bool {
        guard let s = o.ship else { return true }
        return s.flags.isDisjoint(with: [.destroyed, .retreated]) && (isOurs(o) || !s.flags.contains(.concealed))
    }
    func squadron(_ id: Int) -> TacticalSquadron? { squadrons.first { $0.id == id } }
}

/// De dónde salen los cuadros: el motor o una batalla grabada.
protocol TacticalFeed: Sendable {
    func step(ticks: Int, orders: [[String: Any]]) async throws -> TacticalStep
}

struct TacticalStep {
    let frame: TacticalFrame?
    var rejected: [TacticalRejected] = []
    /// La batalla terminó en el motor (falló y se resolvió en automático): no hay más cuadros.
    var outcome: TacticalOutcome? = nil
}

/// Batalla grabada (MOO_TACTICAL_RECORDING=<archivo .jsonl>): la primera línea es el `setup`, las demás son cuadros. No atiende órdenes.
actor TacticalRecording: TacticalFeed {
    private let handle: FileHandle
    private var buffer = Data()
    private var ended = false

    init(path: String) throws { handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path)) }

    func setup() throws -> TacticalSetup {
        guard let line = try line() else { throw CocoaError(.fileReadCorruptFile) }
        return try JSONDecoder().decode(TacticalSetup.self, from: line)
    }

    /// Los cuadros se grabaron de a un tick: siempre avanza uno. Al terminar devuelve nil.
    func step(ticks: Int, orders: [[String: Any]]) async throws -> TacticalStep {
        guard ticks > 0, let line = try line() else { return TacticalStep(frame: nil) }
        return TacticalStep(frame: try JSONDecoder().decode(TacticalFrame.self, from: line))
    }

    private func line() throws -> Data? {
        while true {
            if let end = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<end)
                buffer = buffer.subdata(in: buffer.index(after: end)..<buffer.endIndex)
                if line.isEmpty { continue }
                return line
            }
            guard !ended else { return nil }
            guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { ended = true; continue }
            buffer.append(chunk)
        }
    }
}

/// Recursos de la batalla (tools/extraer_tactico_*.py). MOO_TACTICAL_ASSETS sirve para probar sin tocar los datos instalados.
enum TacticalAssets {
    static let root = ProcessInfo.processInfo.environment["MOO_TACTICAL_ASSETS"] ?? MooPaths.extracted + "/tactico"
    static let ships = root + "/naves"
    /// Naves de razas agregadas por mods, con el mismo formato que `ships`; puede no existir.
    static let extraShips = ProcessInfo.processInfo.environment["MOO_TACTICAL_EXTRA_SHIPS"] ?? root + "/naves-extra"
    static let effects = root + "/fx"
    static let scenery = root + "/escena"
    static let hud = root + "/hud"
    static let manifest = root + "/fx.json"
    static var available: Bool {
        [manifest, ships + "/indice.json", ships + "/modelos.bin", effects + "/modelos.json", effects + "/modelos.bin", scenery + "/modelos.json", scenery + "/modelos.bin"]
            .allSatisfy(FileManager.default.fileExists)
    }
}
