import Foundation
import simd

// MARK: - Datos de la batalla táctica (RPC de GameSession.Tactico.cs)
//
// El motor habla en ejes de Unity; los modelos y el dibujo usan mano derecha (Y arriba). La conversión se hace aquí, una sola vez:
// z cambia de signo al leer y al mandar una orden (`TacticalOrder`). Con eso, `yaw` es un giro normal sobre +Y y la proa mira a +X.

struct TacticalPlace: Decodable {
    let name: String
    let nodeKind: String
    let starType: String?
    let scenario: String?
    let planetId: Int?
    let biome: String?
    let hasColony: Bool?
}

struct TacticalSide: Decodable {
    let side: Int
    let civId: Int
    let name: String
    let race: String
    let colorHex: String
    let isPlayer: Bool
    let canRetreat: Bool
}

struct TacticalFormation: Decodable, Identifiable {
    let key: String
    let name: String
    let description: String?
    let icon: String?
    let minShips: Int
    var id: String { key }
}

struct TacticalSetup: Decodable {
    let battleId: Int
    /// `offense` o `defense`.
    let kind: String
    let playerSide: Int
    let tickMs: Int
    let radius: Float
    let moveRadius: Float
    let retreatCooldown: Double
    let place: TacticalPlace
    let sides: [TacticalSide]
    let formations: [TacticalFormation]
    let profiles: [String]
    let frame: TacticalFrame
}

struct TacticalWeapon: Decodable {
    let index: Int
    let key: String
    let name: String
    let icon: String
    let `class`: String
    let model: String
    let count: Int
    let facing: Int
    let arcs: [[Float]]
    let range: Float
    let cooldown: Float
    let damageMin: Float
    let damageMax: Float
    let ammo: Int
    let pointDefense: Bool
    let bomb: Bool
    let mods: [String]
}

struct TacticalSpecial: Decodable {
    let key: String
    let name: String
    let icon: String
    let category: String
    /// `none`, `self`, `ship`, `space` o `direction`.
    let targeting: String
    let passive: Bool
    let wholeSquadron: Bool
    let range: Float
    let area: Float
    let cooldown: Float
    let duration: Float
}

struct TacticalDesign: Decodable {
    let id: Int
    let side: Int
    let name: String
    let race: String
    let model: String
    let hull: String
    let hullClass: Int
    let flagType: String
    let structure: Bool
    let unarmed: Bool
    /// Largo, ancho y alto de la caja de choque, en unidades de batalla.
    let size: [Float]?
    let visualScale: Float
    /// Librea 0…3 de la raza (`masks` del modelo).
    let decal: Int?
    let maxHull: Float
    let maxShield: Float
    let maxSpeed: Float
    let shieldOffset: [Float]?
    let shieldSize: [Float]?
    let weapons: [TacticalWeapon]
    let specials: [TacticalSpecial]
    /// Imagen de la nave para los paneles (`AssetCatalog`); falta en las batallas grabadas antes.
    let icon: String?
}

struct TacticalSpecialState: Decodable {
    let key: String
    let cooldown: Float
    let ready: Int
    let autoCast: Bool
    let canUse: Bool
}

struct TacticalSquadron: Decodable, Identifiable {
    let id: Int
    let side: Int
    let fighters: Bool
    let lead: Int?
    let ships: [Int]
    let formation: String?
    /// Escuadrón al que ataca.
    let target: Int?
    let cloaked: Bool
    // Solo de los nuestros:
    let order: String?
    let profile: String?
    let autoFormation: Bool?
    let ceaseFire: Bool?
    let speed: Float?
    let range: [Float]?
    /// Destinos en cola, en ejes del motor; usar `route`.
    let path: [[Float]]?
    /// [índice, espera, encendida 0/1, munición (−1 = sin límite)] del líder.
    let weapons: [[Float]]?
    let specials: [TacticalSpecialState]?

    var route: [SIMD3<Float>] { (path ?? []).map(tacticalPoint) }
}

/// Lo fijo de un objeto, que llega una vez. Los campos que no van con su clase faltan.
struct TacticalCreated: Decodable {
    let id: Int
    /// `ship`, `fighter`, `drone`, `shot`, `beam`, `obstacle`, `nebula` o `mine`.
    let kind: String
    let side: Int
    let design: Int?
    let squadron: Int?
    let shipId: Int?
    let leader: String?
    let owner: Int?
    let target: Int?
    let `class`: String?
    let model: String?
    let weapon: String?
    let mods: [String]?
    let to: [Float]?
    let area: Float?
    let duration: Float?
    let pos: [Float]?
    let scale: [Float]?

    var isVessel: Bool { kind == "ship" || kind == "fighter" || kind == "drone" }
    var isProjectile: Bool { kind == "shot" || kind == "beam" }
}

struct TacticalRemoved: Decodable {
    let id: Int
    /// `expired`, `docked`, `retreated` o `destroyed`.
    let reason: String
}

struct TacticalEvent: Decodable {
    let type: String
    let ship: Int?
    let on: Bool?
    let to: [Float]?
    let squadron: Int?
    let key: String?
    let text: String?
}

struct TacticalFlags: OptionSet {
    let rawValue: Int
    static let destroyed = Self(rawValue: 1), retreating = Self(rawValue: 2), concealed = Self(rawValue: 4), inBlackHole = Self(rawValue: 8)
    static let ftl = Self(rawValue: 16), beforeRam = Self(rawValue: 32), ramming = Self(rawValue: 64), afterRam = Self(rawValue: 128)
    static let captainOff = Self(rawValue: 256), retreated = Self(rawValue: 512), notProcessed = Self(rawValue: 1024), obscured = Self(rawValue: 2048)
}

struct TacticalShipRow: Decodable {
    let id: Int
    var pose: TacticalPose
    var hull: Float
    var shield: Float
    var flags: TacticalFlags
    var matrixShield: Float

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        id = try c.decode(Int.self)
        pose = try TacticalPose(&c)
        hull = try c.decode(Float.self)
        shield = try c.decode(Float.self)
        flags = TacticalFlags(rawValue: try c.decode(Int.self))
        matrixShield = try c.decode(Float.self)
    }
}

struct TacticalShotRow: Decodable {
    let id: Int
    var pose: TacticalPose
    /// 1 nada, 2 cargando, 4 en vuelo, 12 impactando, 16 impactó, 48 destruido.
    var state: Int

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        id = try c.decode(Int.self)
        pose = try TacticalPose(&c)
        state = try c.decode(Int.self)
    }
}

struct TacticalBeamRow: Decodable {
    let id: Int
    let origin: SIMD3<Float>
    let end: SIMD3<Float>
    let state: Int
    /// El rayo dispara en este cuadro.
    let pulse: Bool

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        id = try c.decode(Int.self)
        origin = try tacticalPoint(&c)
        end = try tacticalPoint(&c)
        state = try c.decode(Int.self)
        pulse = try c.decode(Int.self) == 1
    }
}

struct TacticalObstacleRow: Decodable {
    let id: Int
    let pose: TacticalPose
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        id = try c.decode(Int.self)
        pose = try TacticalPose(&c)
    }
}

struct TacticalHit: Decodable {
    /// −1 = no hay.
    let projectile: Int, attacker: Int, target: Int
    let missed: Bool, onShield: Bool, destroyed: Bool, oneShot: Bool
    let shieldDamage: Float, hullDamage: Float
    let point: SIMD3<Float>

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        projectile = try c.decode(Int.self)
        attacker = try c.decode(Int.self)
        target = try c.decode(Int.self)
        let f = try c.decode(Int.self)
        missed = f & 1 != 0; onShield = f & 2 != 0; destroyed = f & 4 != 0; oneShot = f & 8 != 0
        shieldDamage = try c.decode(Float.self)
        hullDamage = try c.decode(Float.self)
        point = try tacticalPoint(&c)
    }
}

struct TacticalFrame: Decodable {
    let tick: Int
    let time: Double
    /// `fight` o `end`.
    let state: String
    let winnerSide: Int?
    let admiralAi: Bool
    let retreatIn: Double
    let ships: [TacticalShipRow]
    let shots: [TacticalShotRow]
    let beams: [TacticalBeamRow]
    let obstacles: [TacticalObstacleRow]
    let hits: [TacticalHit]
    let created: [TacticalCreated]
    let removed: [TacticalRemoved]
    let designs: [TacticalDesign]
    let events: [TacticalEvent]
    /// nil = sin cambios.
    let squadrons: [TacticalSquadron]?
}

struct TacticalRejected: Decodable {
    let index: Int
    let reason: String
}

// MARK: - Posiciones

struct TacticalPose: Equatable {
    var p: SIMD3<Float>
    var yaw: Float
    var pitch: Float

    var heading: SIMD3<Float> { SIMD3(cos(yaw), 0, -sin(yaw)) }

    /// Giro de modelo a mundo: la proa (+X) queda en `heading`, levantada `pitch`.
    var rotation: simd_quatf {
        simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pitch, axis: SIMD3(0, 0, 1))
    }

    /// Entre dos cuadros, por el lado corto del giro.
    static func mix(_ a: TacticalPose, _ b: TacticalPose, _ t: Float) -> TacticalPose {
        func turn(_ x: Float, _ y: Float) -> Float { x + remainder(y - x, 2 * .pi) * t }
        return TacticalPose(p: simd_mix(a.p, b.p, SIMD3(repeating: t)), yaw: turn(a.yaw, b.yaw), pitch: turn(a.pitch, b.pitch))
    }
}

extension TacticalPose {
    init(_ c: inout UnkeyedDecodingContainer) throws {
        p = try tacticalPoint(&c)
        yaw = try c.decode(Float.self)
        pitch = try c.decode(Float.self)
    }
}

/// Punto del motor (Unity) a nuestros ejes. Sirve igual de vuelta.
func tacticalPoint(_ v: [Float]) -> SIMD3<Float> { v.count < 3 ? .zero : SIMD3(v[0], v[1], -v[2]) }
private func tacticalPoint(_ c: inout UnkeyedDecodingContainer) throws -> SIMD3<Float> {
    let x = try c.decode(Float.self), y = try c.decode(Float.self), z = try c.decode(Float.self)
    return SIMD3(x, y, -z)
}

// MARK: - Órdenes

/// Una orden como la espera `tactical_step`. Los puntos entran en nuestros ejes.
struct TacticalOrder {
    var body: [String: Any]

    init(_ type: String, squadrons: [Int] = [], _ extra: [String: Any] = [:], at point: SIMD3<Float>? = nil) {
        body = extra
        body["type"] = type
        if !squadrons.isEmpty { body["squadrons"] = squadrons }
        if let point { body["x"] = Double(point.x); body["z"] = Double(-point.z) }
    }
}
