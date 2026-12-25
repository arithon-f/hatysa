import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd

// MARK: - Datos de los efectos (fx.json de tools/extraer_tactico_fx.py)
//
// El JSON se lee una vez. Lo que hace falta al nacer una partícula queda en estructuras de aquí; lo que cambia durante su vida (curvas,
// degradados, freno, giro) va a tablas que lee el shader. Así cada cuadro solo cuesta emitir lo nuevo y copiar lo vivo.

/// Número al azar del generador rápido de los efectos (0…1).
struct FXRandom {
    var state: UInt64
    mutating func next() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Float(state >> 40) / Float(1 << 24)
    }
    mutating func direction() -> SIMD3<Float> {
        let z = next() * 2 - 1, a = next() * 2 * .pi, r = (1 - z * z).squareRoot()
        return SIMD3(r * cos(a), r * sin(a), z)
    }
}

/// Valor de fx.json: fijo, al azar entre dos, curva de 12 muestras o al azar entre dos curvas.
struct FXValue {
    var a: Float, b: Float
    var c: [Float] = [], d: [Float] = []

    init?(_ v: Any?) {
        if let n = v as? NSNumber { a = n.floatValue; b = a; return }
        guard let o = v as? [String: Any] else { return nil }
        if let r = fxFloats(o["r"]) { a = r[0]; b = r[1]; return }
        guard let k = fxFloats(o["c"]) else { return nil }
        a = 0; b = 0; c = k; d = fxFloats(o["d"]) ?? k
    }
    /// t = avance 0…1; r = azar 0…1.
    func at(_ t: Float, _ r: Float) -> Float {
        if c.isEmpty { return a + (b - a) * r }
        let x = fxCurve(c, t)
        return x + (fxCurve(d, t) - x) * r
    }
    var most: Float { c.isEmpty ? max(a, b) : max(c.max()!, d.max()!) }
    var curves: ([Float], [Float]) { c.isEmpty ? (Array(repeating: a, count: 12), Array(repeating: b, count: 12)) : (c, d) }
}

func fxFloats(_ v: Any?) -> [Float]? { (v as? [NSNumber])?.map(\.floatValue) }
func fxCurve(_ c: [Float], _ t: Float) -> Float {
    let x = min(max(t, 0), 1) * Float(c.count - 1), i = min(Int(x), c.count - 2)
    return c[i] + (c[i + 1] - c[i]) * (x - Float(i))
}

/// Degradado o par de degradados, ya muestreado.
struct FXGradient {
    static let samples = 64
    var a: [SIMD4<Float>], b: [SIMD4<Float>]

    init?(_ v: Any?) {
        func one(_ v: Any?) -> [SIMD4<Float>]? {
            if let c = fxFloats(v), c.count == 4 { return [SIMD4(c[0], c[1], c[2], c[3])] }
            guard let o = v as? [String: Any], let rgb = (o["rgb"] as? [Any])?.compactMap(fxFloats), let al = (o["a"] as? [Any])?.compactMap(fxFloats) else { return nil }
            func key(_ k: [[Float]], _ t: Float, _ i: Int) -> Float {
                guard let hi = k.firstIndex(where: { $0[0] >= t }) else { return k.last![i] }
                guard hi > 0 else { return k[0][i] }
                let p = k[hi - 1], q = k[hi]
                return p[i] + (q[i] - p[i]) * (q[0] > p[0] ? (t - p[0]) / (q[0] - p[0]) : 1)
            }
            return (0..<Self.samples).map { let t = Float($0) / Float(Self.samples - 1); return SIMD4(key(rgb, t, 1), key(rgb, t, 2), key(rgb, t, 3), key(al, t, 1)) }
        }
        if let o = v as? [String: Any], let r = o["r"] as? [Any] {
            guard let x = one(r[0]), let y = one(r[1]) else { return nil }
            a = x; b = y
        } else {
            guard let x = one(v) else { return nil }
            a = x; b = x
        }
    }
    func at(_ t: Float, _ r: Float) -> SIMD4<Float> {
        func s(_ g: [SIMD4<Float>]) -> SIMD4<Float> { g[min(Int(min(max(t, 0), 1) * Float(g.count - 1) + 0.5), g.count - 1)] }
        return simd_mix(s(a), s(b), SIMD4(repeating: r))
    }
}

/// Sistema de partículas de un nodo: lo que decide el nacimiento. El resto está en `FXNodeGPU`.
struct FXEmitterDef {
    enum Shape { case none, sphere(Float, shell: Bool), cone(angle: Float, radius: Float, length: Float, shell: Bool), mesh([SIMD3<Float>], [SIMD3<Float>]) }
    enum Render: UInt32 { case billboard, stretch, horizontal, mesh }
    let node: Int
    let gpu: UInt32
    let material: Int
    let duration, delay: Float
    let life, speed, size, rotation: FXValue
    let rate: FXValue?
    let bursts: [(time: Float, count: Int)]
    let color: FXGradient
    let limit: Int
    let loop, prewarm, world: Bool
    let shape: Shape
    let render: Render
    let mesh: Int
    let order: Int
    /// Emisores que nacen de estas partículas.
    var children: [(emitter: Int, death: Bool)] = []
    var isChild = false
    /// Tamaño y rapidez: k × escala del nodo que manda (−1 = sin escala propia).
    var scaler: (k: Float, node: Int, local: Bool)?
    /// Para repetir en la CPU el recorrido de una partícula (solo lo usan los emisores hijos).
    let velocity, force: [FXValue]?
    let brake: (FXValue, Float)?
    let gravity: Float
}

struct FXNodeDef {
    struct Line { let material: Int; let width: SIMD2<Float>; let colors: (SIMD4<Float>, SIMD4<Float>) }
    struct Trail { let material: Int; let width: SIMD2<Float>; let time: Float; let colors: [SIMD4<Float>]; let step: Float }
    struct Fade { let from, to, speed, delay: Float; let curve: [Float]; let time: Float }
    let parent: Int
    let t: SIMD3<Float>, q: simd_quatf, s: SIMD3<Float>
    let mesh: Int?
    let material: Int
    let line: Line?
    let trail: Trail?
    let fades: [Fade]
    /// Giro constante: eje y radianes por segundo.
    let spin: (SIMD3<Float>, Float)?
}

struct FXEffectDef {
    let name: String
    let nodes: [FXNodeDef]
    let emitters: [FXEmitterDef]
    let ttl: Float?
    let spins: Bool
    /// Segundos hasta que nace lo último; nil si emite siempre.
    let emission: Float?
}

/// Mismo layout que FXNode en Metal.
struct FXNodeGPU {
    var sheet = SIMD4<Float>(1, 1, 1, 0)      // columnas, filas, vueltas, tamaño máximo en pantalla
    var phys = SIMD4<Float>()                 // estirado × tamaño, × rapidez, gravedad, freno
    var head = SIMD4<UInt32>()                // banderas, forma de dibujo, material, color A
    var cur1 = SIMD4<UInt32>()                // color B, tamaño A, tamaño B, giro A
    var cur2 = SIMD4<UInt32>()                // giro B, límite A, límite B
    var velC = SIMD4<UInt32>(), velD = SIMD4<UInt32>(), forC = SIMD4<UInt32>(), forD = SIMD4<UInt32>()
}

/// Mismo layout que FXMat en Metal.
struct FXMaterialGPU {
    var tint = SIMD4<Float>(1, 1, 1, 1), second = SIMD4<Float>(), st = SIMD4<Float>(1, 1, 0, 0), speed = SIMD4<Float>()
    var rim = SIMD4<Float>()                  // color del borde y su fuerza
    var misc = SIMD4<Float>()                 // tipo, factor, exponente (borde o encare), sin repetir
    var extra = SIMD4<Float>()                // intensidad del escudo, tiene segunda textura
}

struct FXMaterialInfo {
    enum Kind: Float { case add, alpha, premul, addmul, laser, beam, shield, lit, skip }
    let kind: Kind
    let queue: Int
    let texture: Int
    let texture2: Int
    /// Se suma: el orden entre iguales no importa.
    var commutes: Bool { switch kind { case .add, .laser, .beam, .shield: true; default: false } }
}

struct FXMesh { let vertices: MTLBuffer; let count: Int }

/// Todo fx.json listo para usar.
final class FXLibrary {
    let raw: [String: Any]
    private(set) var effects: [String: FXEffectDef] = [:]
    private(set) var materials: [FXMaterialInfo] = []
    private(set) var textures: [MTLTexture] = []
    private(set) var meshes: [FXMesh] = []
    let nodeTable, materialTable, curveTable, colorTable: MTLBuffer

    /// Mezclas que aparecen con cada forma de FXPlayer.Kind: solo para esas se compila el fragmento.
    func used(_ shape: Int) -> Set<FXMaterialInfo.Kind> {
        Set(effects.values.flatMap { e -> [Int] in
            switch shape {
            case 0: e.emitters.filter { $0.render != .mesh }.map(\.material)
            case 1: e.emitters.filter { $0.render == .mesh }.map(\.material)
            case 2: e.nodes.filter { $0.mesh != nil }.map(\.material)
            default: e.nodes.flatMap { [$0.line?.material, $0.trail?.material].compactMap { $0 } }
            }
        }.map { materials[$0].kind }).subtracting([.skip])
    }

    init(device: MTLDevice) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: TacticalAssets.manifest))
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mats = raw["materials"] as? [String: [String: Any]], let defs = raw["effects"] as? [String: [String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
        self.raw = raw

        // Texturas, sin repetir archivo
        var files: [String: Int] = [:], images: [String] = []
        func texture(_ v: Any?) -> Int {
            guard let n = v as? String else { return 0 }
            if let i = files[n] { return i }
            images.append(n); files[n] = images.count
            return images.count
        }
        var matIndex: [String: Int] = [:], infos: [FXMaterialInfo] = [], table: [FXMaterialGPU] = []
        func v4(_ v: Any?, _ d: SIMD4<Float>) -> SIMD4<Float> {
            guard let f = fxFloats(v) else { return d }
            return SIMD4(f[0], f.count > 1 ? f[1] : 0, f.count > 2 ? f[2] : 0, f.count > 3 ? f[3] : 1)
        }
        func num(_ v: Any?, _ d: Float) -> Float { (v as? NSNumber)?.floatValue ?? d }
        let kinds: [String: FXMaterialInfo.Kind] = ["add": .add, "alpha": .alpha, "premul": .premul, "addmul": .addmul, "laser": .laser, "beam": .beam, "shield": .shield, "lit": .lit]
        for (name, m) in mats.sorted(by: { $0.key < $1.key }) {
            let kind = kinds[m["kind"] as? String ?? ""] ?? .skip
            var g = FXMaterialGPU()
            let second = kind == .beam ? m["distort"] : kind == .lit ? m["illum"] : m["mask"]
            g.tint = v4(m["tint"] ?? m["color"], g.tint)
            g.second = v4(m["second"] ?? m["illumColor"], kind == .lit && m["illum"] != nil ? SIMD4(1, 1, 1, 1) : g.second)
            g.st = v4(m["diffuseST"], g.st)
            g.speed = v4(m["speed"] ?? m["maskSpeed"], .zero)
            if kind == .shield { g.speed = SIMD4(num(m["speed"], 0), 0, 0, 0) }
            let rim = v4(m["rim"], .zero)
            g.rim = kind == .lit ? SIMD4(rim.x, rim.y, rim.z, 1) : SIMD4(rim.x, rim.y, rim.z, num(m["rimIntensity"], 0))
            g.misc = SIMD4(kind.rawValue, num(m["factor"], 1), kind == .lit ? rim.w : num(m["rimPower"] ?? m["facing"], 0), num(m["diffuseClamp"], 0))
            g.extra = SIMD4(num(m["intensity"], 1), second == nil ? 0 : 1, 0, 0)
            matIndex[name] = infos.count
            infos.append(FXMaterialInfo(kind: kind, queue: Int(num(m["queue"], 3000)), texture: kind == .skip ? 0 : texture(m["diffuse"]), texture2: kind == .skip ? 0 : texture(second)))
            table.append(g)
        }
        materials = infos

        // Mallas
        let modelText = try Data(contentsOf: URL(fileURLWithPath: TacticalAssets.effects + "/modelos.json"))
        let bin = try Data(contentsOf: URL(fileURLWithPath: TacticalAssets.effects + "/modelos.bin"))
        guard let models = try JSONSerialization.jsonObject(with: modelText) as? [String: [String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
        var meshIndex: [String: Int] = [:], built: [FXMesh] = [], points: [String: ([SIMD3<Float>], [SIMD3<Float>])] = [:]
        for (name, model) in models.sorted(by: { $0.key < $1.key }) {
            guard let m = (model["meshes"] as? [[String: Any]])?.first, let n = (m["vertexCount"] as? NSNumber)?.intValue, let subs = m["submeshes"] as? [[String: Any]] else { continue }
            func floats(_ k: String, _ w: Int) -> [Float]? {
                (m[k] as? NSNumber).map { o in bin.withUnsafeBytes { p in (0..<n * w).map { p.loadUnaligned(fromByteOffset: o.intValue + $0 * 4, as: Float.self) } } }
            }
            guard let p = floats("positions", 3) else { continue }
            let nor = floats("normals", 3), uv = floats("uv", 2), col = floats("colors", 4)
            func three(_ a: [Float]) -> [SIMD3<Float>] { (0..<n).map { SIMD3(a[$0 * 3], a[$0 * 3 + 1], a[$0 * 3 + 2]) } }
            points[name] = (three(p), nor.map(three) ?? three(p).map { simd_length($0) > 0 ? simd_normalize($0) : SIMD3(0, 1, 0) })
            var out: [Float] = []
            for s in subs {
                let at = (s["indices"] as! NSNumber).intValue, count = (s["count"] as! NSNumber).intValue
                for k in 0..<count {
                    let i = Int(bin.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at + k * 4, as: UInt32.self) })
                    out += [p[i * 3], p[i * 3 + 1], p[i * 3 + 2]]
                    out += nor.map { [$0[i * 3], $0[i * 3 + 1], $0[i * 3 + 2]] } ?? [0, 1, 0]
                    out += uv.map { [$0[i * 2], $0[i * 2 + 1]] } ?? [0, 0]
                    out += col.map { [$0[i * 4], $0[i * 4 + 1], $0[i * 4 + 2], $0[i * 4 + 3]] } ?? [1, 1, 1, 1]
                }
            }
            guard let b = device.makeBuffer(bytes: out, length: out.count * 4) else { continue }
            meshIndex[name] = built.count
            built.append(FXMesh(vertices: b, count: out.count / 12))
        }
        meshes = built

        // Efectos
        var nodeGPU: [FXNodeGPU] = [], curves: [Float] = [], colors: [SIMD4<UInt8>] = []
        func curve(_ v: FXValue) -> (UInt32, UInt32) {
            let (a, b) = v.curves, at = UInt32(curves.count)
            curves += a
            guard a != b else { return (at, at) }
            curves += b
            return (at, at + 12)
        }
        func gradient(_ g: FXGradient) -> (UInt32, UInt32) {
            func put(_ s: [SIMD4<Float>]) -> UInt32 {
                let at = UInt32(colors.count)
                for i in 0..<FXGradient.samples { colors.append(fxPack(s[min(i, s.count - 1)])) }
                return at
            }
            let a = put(g.a)
            return (a, g.a == g.b ? a : put(g.b))
        }
        for (name, e) in defs {
            guard let list = e["nodes"] as? [[String: Any]] else { continue }
            var nodes: [FXNodeDef] = [], emitters: [FXEmitterDef] = [], owner: [Int: Int] = [:], subs: [(child: Int, of: Int, death: Bool)] = []
            for (i, n) in list.enumerated() {
                let t = fxFloats(n["t"])!, r = fxFloats(n["r"])!, s = fxFloats(n["s"])!
                var line: FXNodeDef.Line?, trail: FXNodeDef.Trail?
                if let l = n["line"] as? [String: Any], let w = fxFloats(l["w"]), let c = (l["color"] as? [Any])?.compactMap(fxFloats), let m = matIndex[l["mat"] as? String ?? ""] {
                    line = .init(material: m, width: SIMD2(w[0], w[1]), colors: (v4(c[0], .zero), v4(c[1], .zero)))
                }
                if let l = n["trail"] as? [String: Any], let w = fxFloats(l["w"]), let c = (l["colors"] as? [Any])?.compactMap(fxFloats), let m = matIndex[l["mat"] as? String ?? ""] {
                    trail = .init(material: m, width: SIMD2(w[0], w[1]), time: num(l["time"], 0.5), colors: c.map { v4($0, .zero) }, step: max(num(l["minDist"], 0.1), 0.05))
                }
                let fades = (n["fade"] as? [[String: Any]] ?? []).map {
                    FXNodeDef.Fade(from: num($0["from"], 1), to: num($0["to"], 0), speed: num($0["speed"], 0), delay: num($0["delay"], 0), curve: fxFloats($0["curve"]) ?? [], time: num($0["time"], 1))
                }
                var spin: (SIMD3<Float>, Float)?
                if let a = fxFloats(n["rot"]), a.contains(where: { $0 != 0 }) {   // en el sentido de Unity: se invierten X e Y del eje
                    let v = SIMD3(-a[0], -a[1], a[2])
                    spin = (simd_normalize(v), simd_length(v) * .pi / 180)
                }
                nodes.append(FXNodeDef(parent: (n["parent"] as! NSNumber).intValue, t: SIMD3(t[0], t[1], t[2]), q: simd_quatf(ix: r[0], iy: r[1], iz: r[2], r: r[3]).normalized, s: SIMD3(s[0], s[1], s[2]),
                                       mesh: (n["mesh"] as? String).flatMap { meshIndex[$0] }, material: matIndex[n["mat"] as? String ?? ""] ?? 0, line: line, trail: trail, fades: fades, spin: spin))

                guard let p = n["ps"] as? [String: Any], let m = matIndex[p["mat"] as? String ?? ""], infos[m].kind != .skip,
                      let life = FXValue(p["life"]), let speed = FXValue(p["speed"]), let size = FXValue(p["size"]), let color = FXGradient(p["color"]) else { continue }
                var g = FXNodeGPU(), flags: UInt32 = 0
                let render: FXEmitterDef.Render = ["stretch": .stretch, "horizontal": .horizontal, "mesh": .mesh][p["render"] as? String ?? ""] ?? .billboard
                if let s = fxFloats(p["sheet"]) { g.sheet = SIMD4(s[0], s[1], s[2], 0); flags |= 32 }
                g.sheet.w = num(p["maxScreen"], 0.5)
                let st = fxFloats(p["stretch"]) ?? [1, 0], limit = p["limit"] as? [Any]
                g.phys = SIMD4(st[0], st[1], num(p["gravity"], 0), limit.map { num($0[1], 0) } ?? 0)
                let isWorld = num(p["world"], 0) != 0
                if isWorld { flags |= 1 }
                if let l = limit, let v = FXValue(l[0]) { (g.cur2.y, g.cur2.z) = curve(v); flags |= 2 }
                func axes(_ k: String) -> [FXValue]? { (p[k] as? [Any])?.compactMap { FXValue($0) } }
                if let f = axes("force"), f.count == 3 { for a in 0..<3 { (g.forC[a], g.forD[a]) = curve(f[a]) }; flags |= 4 }
                if let f = axes("vel"), f.count == 3 { for a in 0..<3 { (g.velC[a], g.velD[a]) = curve(f[a]) }; flags |= 8 }
                if let v = FXValue(p["spin"]) { (g.cur1.w, g.cur2.x) = curve(v); flags |= 16 }
                if num(p["forceWorld"], 0) != 0 { flags |= 64 }
                if num(p["velWorld"], 0) != 0 { flags |= 128 }
                if let c = FXGradient(p["colorLife"]) { (g.head.w, g.cur1.x) = gradient(c); flags |= 256 }
                if let v = FXValue(p["sizeLife"]) { (g.cur1.y, g.cur1.z) = curve(v); flags |= 512 }
                g.head.x = flags; g.head.y = render.rawValue; g.head.z = UInt32(m)

                var shape = FXEmitterDef.Shape.none
                if let s = p["shape"] as? [String: Any], let k = s["type"] as? String {
                    let radius = num(s["radius"], 0), shell = k.contains("Shell")
                    if k.hasPrefix("sphere") { shape = .sphere(radius, shell: shell) }
                    else if k.hasPrefix("cone") { shape = .cone(angle: num(s["angle"], 0) * .pi / 180, radius: radius, length: k.contains("Volume") ? num(s["length"], 0) : 0, shell: shell) }
                    else if k == "mesh", let v = points[s["mesh"] as? String ?? ""] { shape = .mesh(v.0, v.1) }
                }
                if let s = p["sub"] as? [String: Any], let of = (s["of"] as? NSNumber)?.intValue { subs.append((emitters.count, of, s["at"] as? String == "death")) }
                owner[i] = emitters.count
                emitters.append(FXEmitterDef(
                    node: i, gpu: UInt32(nodeGPU.count), material: m, duration: max(num(p["dur"], 1), 0.01), delay: num(p["delay"], 0), life: life, speed: speed, size: size,
                    rotation: FXValue(p["rot"]) ?? FXValue(0 as NSNumber)!, rate: FXValue(p["rate"]),
                    bursts: (p["bursts"] as? [Any] ?? []).compactMap(fxFloats).filter { $0[1] >= 1 }.map { ($0[0], Int($0[1])) }, color: color, limit: Int(num(p["max"], 1000)),
                    loop: num(p["loop"], 0) != 0, prewarm: num(p["prewarm"], 0) != 0, world: isWorld, shape: shape, render: render, mesh: meshIndex[p["mesh"] as? String ?? ""] ?? 0,
                    order: Int(num(p["order"], 0)), velocity: axes("vel"), force: axes("force"), brake: limit.flatMap { l in FXValue(l[0]).map { ($0, num(l[1], 0)) } }, gravity: num(p["gravity"], 0)))
                nodeGPU.append(g)
            }
            for (i, n) in list.enumerated() {
                guard let s = n["scaler"] as? [String: Any], let which = fxFloats(s["nodes"]) else { continue }
                for j in which { if let e = owner[Int(j)] { emitters[e].scaler = (num(s["k"], 1), i, num(s["local"], 0) != 0) } }
            }
            for s in subs { emitters[s.child].isChild = true; if let o = owner[s.of] { emitters[o].children.append((s.child, s.death)) } }
            let forever = emitters.contains { $0.loop && !$0.isChild } || nodes.contains { ($0.mesh != nil && $0.fades.isEmpty) || $0.line != nil || $0.trail != nil }
            let last = emitters.map { $0.delay + $0.duration + $0.life.most }.max() ?? 0
            let fade = nodes.flatMap(\.fades).map { $0.curve.isEmpty ? $0.delay + 1 / max($0.speed, 0.01) : $0.delay + $0.time }.max() ?? 0
            effects[name] = FXEffectDef(name: name, nodes: nodes, emitters: emitters, ttl: (e["ttl"] as? NSNumber)?.floatValue, spins: nodes.contains { $0.spin != nil }, emission: forever ? nil : max(last, fade))
        }
        func buffer<T>(_ a: [T]) -> MTLBuffer { a.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count)! } }
        nodeTable = buffer(nodeGPU); materialTable = buffer(table); curveTable = buffer(curves); colorTable = buffer(colors)
        guard let queue = device.makeCommandQueue(), let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() else { throw CocoaError(.featureUnsupported) }
        textures = [Self.pixel(device, 255)] + images.map { Self.load($0, device, blit) ?? Self.pixel(device, 0) }
        blit.endEncoding(); commands.commit(); commands.waitUntilCompleted()
    }

    private static func pixel(_ device: MTLDevice, _ v: UInt8) -> MTLTexture {
        let t = device.makeTexture(descriptor: .texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false))!
        t.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [v, v, v, v], bytesPerRow: 4)
        return t
    }

    /// Los bytes del archivo tal cual: pasar por CGContext multiplicaría el color por el alfa.
    private static func load(_ file: String, _ device: MTLDevice, _ blit: MTLBlitCommandEncoder) -> MTLTexture? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: TacticalAssets.effects + "/" + file) as CFURL, nil), let im = CGImageSourceCreateImageAtIndex(src, 0, nil),
              im.bitsPerComponent == 8, let data = im.dataProvider?.data as Data? else { return nil }
        let w = im.width, h = im.height, n = im.bitsPerPixel / 8, row = im.bytesPerRow
        var px = [UInt8](repeating: 255, count: w * h * 4)
        let indexed = im.colorSpace?.model == .indexed
        var palette = [UInt8]()
        if indexed, let space = im.colorSpace, let t = space.colorTable { palette = t }
        data.withUnsafeBytes { p in
            for y in 0..<h { for x in 0..<w {
                let i = y * row + x * n, o = (y * w + x) * 4
                if indexed { for c in 0..<3 { px[o + c] = palette[Int(p[i]) * 3 + c] } }
                else if n < 3 { for c in 0..<3 { px[o + c] = p[i] }; if n == 2 { px[o + 3] = p[i + 1] } }
                else { for c in 0..<3 { px[o + c] = p[i + c] }; if n == 4 && im.alphaInfo != .noneSkipLast { px[o + 3] = p[i + 3] } }
            } }
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: true)
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: px, bytesPerRow: w * 4)
        if t.mipmapLevelCount > 1 { blit.generateMipmaps(for: t) }
        return t
    }
}

func fxPack(_ c: SIMD4<Float>) -> SIMD4<UInt8> {
    let v = simd_clamp(c, .zero, SIMD4(repeating: 1)) * 255
    return SIMD4(UInt8(v.x + 0.5), UInt8(v.y + 0.5), UInt8(v.z + 0.5), UInt8(v.w + 0.5))
}
