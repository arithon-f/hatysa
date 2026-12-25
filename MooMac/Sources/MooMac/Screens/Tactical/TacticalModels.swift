import Foundation
import ImageIO
import Metal
import MetalKit
import simd

// MARK: - Modelos de naves (tools/extraer_tactico_naves.py) y sus materiales
//
// Se cargan fuera del hilo principal y solo los de la batalla. `modelos.bin` va mapeado; cada malla se copia intercalada a la GPU
// y las texturas se comprimen a BC7 en la propia GPU, con lo que una flota ocupa la cuarta parte.

// MARK: Lo que trae el JSON

struct TacticalPrefab: Decodable {
    struct Node: Decodable { let parent: Int; let t, r, s: [Float]; let rot: [Float]?; let uvSpeed: [Float]? }
    struct Sub: Decodable { let indices, count, material: Int }
    struct Mesh: Decodable {
        let node, vertexCount, positions: Int
        let normals, uv, uv2, colors, boneWeights, boneIndices, bindPoses: Int?
        let bones: [Int]?
        let submeshes: [Sub]
    }
    /// Número o lista de números.
    struct Value: Decodable {
        let v: [Float]
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let x = try? c.decode(Float.self) { v = [x] } else { v = try c.decode([Float].self) }
        }
    }
    struct Material: Decodable {
        let kind: String
        let p: [String: Value]
        let diffuse, illum, normal, spec, data, masks, detail, detailNormal, lightsColor, animMask, fxMap, fxMask, ramp, cube: String?
        let st: [String: [Float]]?
    }
    struct Point: Decodable { let p, dir: [Float]; let node: Int? }
    struct Shape: Decodable { let type: Int }
    struct Emitter: Decodable {
        let p, dir: [Float]
        let node: Int?
        let tex, blend: String
        let tint: [Float]
        let color: [[Float]]
        let life, speed, size: [Float]
        let rate: Float
        let shape: Shape?
        let sizeOverLife: [Float]?
        let colorOverLife: [[Float]]?
    }
    struct Trail: Decodable { let p, tint, width: [Float]; let tex: String; let time: Float; let colors: [[Float]] }
    struct Thrusters: Decodable { let idle, on: [Emitter]; let trails: [Trail] }
    struct Track: Decodable { let node: Int; let kind: String; let off: Int?; let const: [Float]? }
    struct Clip: Decodable { let fps: Float; let frames: Int; let duration: Float; let loop: Bool; let tracks: [Track] }
    struct Bounds: Decodable { let center: [Float]; let radius: Float }

    let nodes: [Node]
    let meshes: [Mesh]
    let materials: [Material]
    let bounds: Bounds
    let weapon, damage: [Point]?
    let thrusters: Thrusters?
    let glows: [Emitter]?
    let clips: [String: Clip]?
}

func tacticalVector(_ v: [Float]?, _ d: SIMD4<Float> = .zero) -> SIMD4<Float> {
    guard let v else { return d }
    return v.count == 4 ? SIMD4(v[0], v[1], v[2], v[3]) : v.count == 3 ? SIMD4(v[0], v[1], v[2], 0) : d
}

struct TacticalTRS {
    var t: SIMD3<Float>, r: simd_quatf, s: SIMD3<Float>

    init(_ t: [Float], _ r: [Float], _ s: [Float]) {
        self.t = SIMD3(t[0], t[1], t[2]); self.r = simd_quatf(ix: r[0], iy: r[1], iz: r[2], r: r[3]); self.s = SIMD3(s[0], s[1], s[2])
    }
    var matrix: simd_float4x4 {
        var m = simd_float4x4(r)
        m.columns.0 *= s.x; m.columns.1 *= s.y; m.columns.2 *= s.z
        m.columns.3 = SIMD4(t, 1)
        return m
    }
}

extension Data {
    /// Copia `count` valores desde el byte `at`; el archivo no siempre queda alineado.
    func tacticalRead<T>(_ at: Int, _ count: Int, _ type: T.Type) -> [T] {
        withUnsafeBytes { src in
            [T](unsafeUninitializedCapacity: count) { out, n in
                memcpy(out.baseAddress!, src.baseAddress! + at, count * MemoryLayout<T>.stride)
                n = count
            }
        }
    }
}

// MARK: Lo que se dibuja

/// Mismo orden que `Mat` en el shader.
struct TacticalMaterialU {
    var v = [SIMD4<Float>](repeating: .zero, count: 19)
}

/// Cómo se dibuja un material; el número es la constante `kind` del shader.
enum TacticalKind: Int {
    case hull = 0, hullAlpha, glass, additive, lights, crystal, toon, toonAlpha, rays, laser

    init(_ name: String) {
        switch name {
        case "hullAlpha": self = .hullAlpha
        case "glass": self = .glass
        case "additive": self = .additive
        case "lights": self = .lights
        case "crystal": self = .crystal
        case "toon": self = .toon
        case "toonAlpha": self = .toonAlpha
        case "rays": self = .rays
        case "laser": self = .laser
        default: self = .hull
        }
    }
    var isAdditive: Bool { self == .additive || self == .lights || self == .rays || self == .laser }
    /// 0 opaco, 1 transparente, 2 aditivo.
    var pass: Int { isAdditive ? 2 : self == .hullAlpha || self == .glass || self == .toonAlpha ? 1 : 0 }
}

final class TacticalModel {
    struct Part {
        let node: Int
        let vertices: MTLBuffer, indices: MTLBuffer
        let count: Int, type: MTLIndexType
        let kind: TacticalKind
        let material: MTLBuffer
        let textures: [MTLTexture?]
        let mirrored: Bool
        /// Huesos y pesos; nil si la malla es rígida.
        let skin: (weights: MTLBuffer, bones: [Int], bind: [simd_float4x4])?
    }
    /// Partículas de motor de una misma textura: una tabla fija que el shader anima solo con la hora.
    struct Puffs { let table: MTLBuffer, curves: MTLBuffer; let count: Int; let texture: MTLTexture; let additive: Bool }
    struct Clip { let duration, fps: Float; let frames: Int; let loop: Bool; let tracks: [(node: Int, kind: Int, values: [Float])] }

    let name: String
    let nodes: [TacticalPrefab.Node]
    let rest: [TacticalTRS]
    let parts: [Part]
    let center: SIMD3<Float>
    let radius: Float
    let weapon: [TacticalPrefab.Point]
    let damage: [TacticalPrefab.Point]
    let puffs: [Puffs]
    let trails: (table: MTLBuffer, count: Int, time: Float, texture: MTLTexture)?
    let clips: [String: Clip]
    let skinned: Bool
    /// Nodos que giran solos o con un clip en bucle: la pose cambia igual para todas las naves del modelo.
    let restless: Bool
    let still: [simd_float4x4]

    fileprivate init(name: String, prefab f: TacticalPrefab, parts: [Part], puffs: [Puffs], trails: (MTLBuffer, Int, Float, MTLTexture)?, clips: [String: Clip]) {
        self.name = name
        nodes = f.nodes
        rest = f.nodes.map { TacticalTRS($0.t, $0.r, $0.s) }
        self.parts = parts
        center = SIMD3(f.bounds.center[0], f.bounds.center[1], f.bounds.center[2])
        radius = f.bounds.radius
        weapon = f.weapon ?? []
        damage = f.damage ?? []
        self.puffs = puffs
        self.trails = trails.map { (table: $0.0, count: $0.1, time: $0.2, texture: $0.3) }
        self.clips = clips
        skinned = parts.contains { $0.skin != nil }
        restless = f.nodes.contains { $0.rot != nil } || clips["loop"] != nil
        still = Self.world(rest, f.nodes)
    }

    static func world(_ local: [TacticalTRS], _ nodes: [TacticalPrefab.Node]) -> [simd_float4x4] {
        var out: [simd_float4x4] = []
        out.reserveCapacity(nodes.count)
        for (i, n) in nodes.enumerated() { out.append(n.parent >= 0 ? out[n.parent] * local[i].matrix : local[i].matrix) }
        return out
    }

    /// Mezcla de clips con sus pesos (suman 1) sobre la pose de reposo, más los giros propios de los nodos.
    func pose(_ layers: [(clip: String, time: Float, weight: Float)], time: Float) -> [simd_float4x4] {
        var local = rest
        var sum: Float = 0
        for l in layers where l.weight > 0.001 {
            guard let c = clips[l.clip] else { continue }
            sum += l.weight
            let mix = l.weight / sum
            let t = c.loop ? l.time.truncatingRemainder(dividingBy: c.duration) : min(l.time, c.duration)
            let x = min(max(t, 0) * c.fps, Float(c.frames - 1)), i = min(Int(x), max(c.frames - 2, 0)), k = c.frames > 1 ? x - Float(i) : 0
            for tr in c.tracks {
                let w = tr.kind == 1 ? 4 : 3, a = tr.values.count > w ? i * w : 0, b = tr.values.count > w ? a + w : 0, v = tr.values
                if tr.kind == 1 {
                    let q = simd_slerp(simd_quatf(ix: v[a], iy: v[a + 1], iz: v[a + 2], r: v[a + 3]), simd_quatf(ix: v[b], iy: v[b + 1], iz: v[b + 2], r: v[b + 3]), k)
                    local[tr.node].r = mix > 0.999 ? q : simd_slerp(local[tr.node].r, q, mix)
                } else {
                    let p = simd_mix(SIMD3(v[a], v[a + 1], v[a + 2]), SIMD3(v[b], v[b + 1], v[b + 2]), SIMD3(repeating: k))
                    if tr.kind == 0 { local[tr.node].t = simd_mix(local[tr.node].t, p, SIMD3(repeating: mix)) }
                    else { local[tr.node].s = simd_mix(local[tr.node].s, p, SIMD3(repeating: mix)) }
                }
            }
        }
        for (i, n) in nodes.enumerated() {
            guard let r = n.rot, let len = Optional(simd_length(SIMD3(r[0], r[1], r[2]))), len > 0 else { continue }
            // Grados por segundo en el sentido de Unity
            local[i].r = local[i].r * simd_quatf(angle: len * time * .pi / 180, axis: SIMD3(-r[0], -r[1], r[2]) / len)
        }
        return Self.world(local, nodes)
    }
}

// MARK: - Texturas

/// Lee imágenes tal cual (sin gestión de color), con mipmaps, y las comprime a BC7 en la GPU.
final class TacticalTextures: @unchecked Sendable {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let loader: MTKTextureLoader
    private let encoder: MTLComputePipelineState?
    private var cache: [String: MTLTexture] = [:]
    private let lock = NSLock()
    let white, black, flat: MTLTexture
    private(set) var blackCube: MTLTexture

    init(device: MTLDevice, queue: MTLCommandQueue) throws {
        self.device = device
        self.queue = queue
        loader = MTKTextureLoader(device: device)
        encoder = device.supportsBCTextureCompression
            ? try device.makeComputePipelineState(function: device.makeLibrary(source: Self.bc7, options: nil).makeFunction(name: "bc7")!) : nil
        func one(_ px: [UInt8], cube: Bool = false) throws -> MTLTexture {
            let d = cube ? MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: .rgba8Unorm, size: 1, mipmapped: false)
                : MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
            guard let t = device.makeTexture(descriptor: d) else { throw CocoaError(.fileReadUnknown) }
            for f in 0..<(cube ? 6 : 1) { t.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, slice: f, withBytes: px, bytesPerRow: 4, bytesPerImage: 4) }
            return t
        }
        white = try one([255, 255, 255, 255])
        black = try one([0, 0, 0, 0])
        flat = try one([128, 128, 255, 255])
        blackCube = try one([0, 0, 0, 255], cube: true)
    }

    /// Bytes de GPU de las texturas cargadas.
    var bytes: Int { lock.withLock { cache.values.reduce(0) { $0 + $1.allocatedSize } } }

    func cached(_ path: String) -> MTLTexture? { lock.withLock { cache[path] } }

    /// `limit` = lado mayor que se guarda. Se puede llamar desde varios hilos.
    @discardableResult
    func load(_ path: String, limit: Int = 2048, compress: Bool = true) -> MTLTexture? {
        if let t = cached(path) { return t }
        let url = URL(fileURLWithPath: path)
        guard let full = path.hasSuffix(".png") ? raw(url) : try? loader.newTexture(URL: url, options: [
            .SRGB: false, .generateMipmaps: true, .textureUsage: MTLTextureUsage.shaderRead.rawValue, .textureStorageMode: MTLStorageMode.private.rawValue]) else { return nil }
        let t = compress && min(full.width, full.height) >= 64 ? packed(full, limit: limit) ?? full : full
        lock.withLock { cache[path] = t }
        return t
    }

    /// Tira vertical de seis caras (orden y ejes de Unity) a cubo con mipmaps.
    func cube(_ path: String) -> MTLTexture? {
        if let t = cached(path) { return t }
        guard let strip = try? loader.newTexture(URL: URL(fileURLWithPath: path), options: [.SRGB: false]), strip.height == strip.width * 6 else { return nil }
        let n = strip.width, d = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: strip.pixelFormat, size: n, mipmapped: true)
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d), let cb = queue.makeCommandBuffer(), let e = cb.makeBlitCommandEncoder() else { return nil }
        for f in 0..<6 {
            e.copy(from: strip, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: f * n, z: 0), sourceSize: MTLSize(width: n, height: n, depth: 1),
                   to: t, destinationSlice: f, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        }
        e.generateMipmaps(for: t)
        e.endEncoding(); cb.commit()
        lock.withLock { cache[path] = t }
        return t
    }

    /// PNG con datos en el alfa: sin premultiplicar.
    private func raw(_ url: URL) -> MTLTexture? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let im = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let data = im.dataProvider?.data as Data? else { return nil }
        let w = im.width, h = im.height, n = im.bitsPerPixel / 8
        guard im.bitsPerComponent == 8, n == 4 || n == 3 || n == 1 else { return nil }
        var px = [UInt8](repeating: 255, count: w * h * 4)
        data.withUnsafeBytes { (s: UnsafeRawBufferPointer) in
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * im.bytesPerRow + x * n, o = (y * w + x) * 4
                    for c in 0..<3 { px[o + c] = s[i + (n == 1 ? 0 : c)] }
                    if n == 4 { px[o + 3] = s[i + 3] }
                }
            }
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: true)
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: px, bytesPerRow: w * 4)
        if t.mipmapLevelCount > 1, let cb = queue.makeCommandBuffer(), let e = cb.makeBlitCommandEncoder() { e.generateMipmaps(for: t); e.endEncoding(); cb.commit() }
        return t
    }

    private func packed(_ s: MTLTexture, limit: Int) -> MTLTexture? {
        guard let encoder, s.width % 4 == 0, s.height % 4 == 0 else { return nil }
        var top = 0
        while max(s.width, s.height) >> top > limit { top += 1 }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bc7_rgbaUnorm, width: s.width >> top, height: s.height >> top, mipmapped: true)
        d.storageMode = .private
        let levels = min(d.mipmapLevelCount, s.mipmapLevelCount - top)
        d.mipmapLevelCount = levels
        var offsets: [Int] = [], size = 0
        for l in 0..<levels { offsets.append(size); size += max(1, (d.width >> l) + 3 >> 2) * max(1, (d.height >> l) + 3 >> 2) * 16 }
        guard let t = device.makeTexture(descriptor: d), let buf = device.makeBuffer(length: size, options: .storageModePrivate),
              let cb = queue.makeCommandBuffer(), let e = cb.makeComputeCommandEncoder() else { return nil }
        e.setComputePipelineState(encoder)
        e.setTexture(s, index: 0)
        for l in 0..<levels {
            let w = max(1, (d.width >> l) + 3 >> 2), h = max(1, (d.height >> l) + 3 >> 2)
            var info = SIMD2<UInt32>(UInt32(l + top), UInt32(w))
            e.setBytes(&info, length: 8, index: 1)
            e.setBuffer(buf, offset: offsets[l], index: 0)
            e.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        e.endEncoding()
        guard let b = cb.makeBlitCommandEncoder() else { return nil }
        for l in 0..<levels {
            let w = max(1, d.width >> l), h = max(1, d.height >> l)
            b.copy(from: buf, sourceOffset: offsets[l], sourceBytesPerRow: (w + 3 >> 2) * 16, sourceBytesPerImage: 0, sourceSize: MTLSize(width: w, height: h, depth: 1),
                   to: t, destinationSlice: 0, destinationLevel: l, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        }
        b.endEncoding(); cb.commit()
        cb.waitUntilCompleted()   // acota la memoria pasajera: una imagen sin comprimir por hilo
        return cb.status == .completed ? t : nil
    }

    /// BC7 modo 6: un solo par de extremos RGBA de 7 bits + 1, índices de 4 bits.
    private static let bc7 = """
    #include <metal_stdlib>
    using namespace metal;
    static uint4 snap(float4 v, thread uint& p, bool opaque) {
        float best = 1e9; uint4 out = 0;
        for (uint k = opaque ? 1 : 0; k < 2; k++) {
            uint4 q = uint4(clamp(round((v - float(k)) * 0.5), 0.0, 127.0)); float4 d = float4(q * 2 + k) - v; float e = dot(d, d);
            if (e < best) { best = e; out = q; p = k; }
        }
        return out;
    }
    kernel void bc7(texture2d<float> s [[texture(0)]], device uint4* o [[buffer(0)]], constant uint2& info [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {
        uint lod = info.x; uint2 last = uint2(s.get_width(lod), s.get_height(lod)) - 1;
        float4 c[16], mean = 0;
        for (uint i = 0; i < 16; i++) { c[i] = s.read(min(id * 4 + uint2(i & 3, i >> 2), last), lod) * 255; mean += c[i]; }
        mean /= 16;
        float4x4 cov = float4x4(0); float low = 255;
        for (uint i = 0; i < 16; i++) { float4 d = c[i] - mean; cov += float4x4(d * d.x, d * d.y, d * d.z, d * d.w); low = min(low, c[i].w); }
        float4 axis = float4(cov[0][0], cov[1][1], cov[2][2], cov[3][3]) + float4(1e-3, 2e-3, 1e-3, 1e-4);
        axis = cov * axis + axis * 1e-3;
        for (int i = 0; i < 4; i++) { axis = axis / max(max(max(abs(axis.x), abs(axis.y)), max(abs(axis.z), abs(axis.w))), 1e-6); axis = cov * axis + axis * 1e-4; }
        axis = normalize(axis + 1e-9);
        float a = 1e9, b = -1e9;
        for (uint i = 0; i < 16; i++) { float t = dot(c[i] - mean, axis); a = min(a, t); b = max(b, t); }
        uint p0 = 0, p1 = 0; bool opaque = low > 254;
        uint4 e0 = snap(mean + axis * a, p0, opaque), e1 = snap(mean + axis * b, p1, opaque);
        float4 v0 = float4(e0 * 2 + p0), dir = float4(e1 * 2 + p1) - v0; float len = max(dot(dir, dir), 1e-6);
        uint idx[16];
        for (uint i = 0; i < 16; i++) { idx[i] = uint(clamp(round(dot(c[i] - v0, dir) / len * 15), 0.0, 15.0)); }
        if (idx[0] > 7) { uint4 t = e0; e0 = e1; e1 = t; uint q = p0; p0 = p1; p1 = q; for (uint i = 0; i < 16; i++) { idx[i] = 15 - idx[i]; } }
        ulong lo = 64ul | ulong(e0.x) << 7 | ulong(e1.x) << 14 | ulong(e0.y) << 21 | ulong(e1.y) << 28 | ulong(e0.z) << 35 | ulong(e1.z) << 42
                 | ulong(e0.w) << 49 | ulong(e1.w) << 56 | ulong(p0) << 63;
        ulong hi = ulong(p1) | ulong(idx[0]) << 1;
        for (uint i = 1; i < 16; i++) { hi |= ulong(idx[i]) << (4 * i); }
        o[id.y * info.y + id.x] = uint4(uint(lo), uint(lo >> 32), uint(hi), uint(hi >> 32));
    }
    """
}

// MARK: - Biblioteca

/// Naves del juego y, si existe, la carpeta de naves de mods. Todo se llama desde el hilo de carga.
final class TacticalShipLibrary: @unchecked Sendable {
    private struct Index: Decodable {
        struct Entry: Decodable { let file: String }
        let models: [String: Entry]
        let fallback: String?
        let common: [String: String]?
        let cubes: [String: String]?
        let sky: String?
    }
    private struct Source { let folder: String; let index: Index; let bin: Data }

    let textures: TacticalTextures
    private let sources: [Source]
    private var races: [String: [String: TacticalPrefab]] = [:]
    private let fallback: String

    init(textures: TacticalTextures) throws {
        self.textures = textures
        var list: [Source] = []
        for folder in [TacticalAssets.ships, TacticalAssets.extraShips] {
            guard let raw = try? Data(contentsOf: URL(fileURLWithPath: folder + "/indice.json")) else { continue }
            list.append(Source(folder: folder, index: try JSONDecoder().decode(Index.self, from: raw),
                               bin: try Data(contentsOf: URL(fileURLWithPath: folder + "/modelos.bin"), options: .alwaysMapped)))
        }
        guard let first = list.first else { throw CocoaError(.fileNoSuchFile) }
        sources = list
        fallback = first.index.fallback ?? "human"
    }

    /// Nombre del modelo con el que se ve un diseño; nil si el original tampoco dibuja nada.
    func name(race: String, model: String) -> String? {
        [race.lowercased() + "_" + model, fallback + "_" + model, fallback + "_frigate"].first { n in sources.contains { $0.index.models[n] != nil } }
    }

    private func file(_ key: KeyPath<Index, String?>, common: String) -> String? { sources[0].index.common?[common].map { sources[0].folder + "/tex/" + $0 } }
    var damageMap: MTLTexture? { file(\.sky, common: "damage").flatMap { textures.load($0) } }
    var sky: MTLTexture? { sources[0].index.sky.flatMap { cubePath($0) }.flatMap { textures.cube($0) } }

    private func cubePath(_ name: String) -> String? {
        for s in sources { if let f = s.index.cubes?[name] { return s.folder + "/tex/" + f } }
        return nil
    }

    func load(_ names: [String]) -> [String: TacticalModel] {
        var found: [(String, Source, TacticalPrefab)] = []
        for n in names {
            guard let s = sources.first(where: { $0.index.models[n] != nil }), let file = s.index.models[n]?.file else { continue }
            let path = s.folder + "/" + file
            if races[path] == nil {
                do { races[path] = try JSONDecoder().decode([String: TacticalPrefab].self, from: Data(contentsOf: URL(fileURLWithPath: path))) }
                catch { fputs("[táctico] \(file): \(error)\n", stderr); races[path] = [:] }
            }
            if let p = races[path]?[n] { found.append((n, s, p)) }
        }
        // Primero todas las imágenes, en paralelo; luego las mallas
        var jobs: [String: Int] = [:]
        for (_, s, p) in found {
            for m in p.materials {
                for f in [m.diffuse, m.normal] { if let f { jobs[s.folder + "/tex/" + f] = 2048 } }
                for f in [m.illum, m.spec, m.data, m.masks, m.detail, m.detailNormal, m.lightsColor, m.animMask, m.fxMap, m.fxMask, m.ramp] {
                    if let f, jobs[s.folder + "/tex/" + f] == nil { jobs[s.folder + "/tex/" + f] = 1024 }
                }
            }
            let t = p.thrusters
            for f in ((t?.idle ?? []) + (t?.on ?? []) + (p.glows ?? [])).map(\.tex) + (t?.trails ?? []).map(\.tex) { jobs[s.folder + "/tex/" + f] = 1024 }
        }
        let list = Array(jobs)
        DispatchQueue.concurrentPerform(iterations: list.count) { i in _ = autoreleasepool { textures.load(list[i].key, limit: list[i].value) } }
        var out: [String: TacticalModel] = [:]
        for (n, s, p) in found { out[n] = build(n, s, p) }
        return out
    }

    private func build(_ name: String, _ s: Source, _ f: TacticalPrefab) -> TacticalModel {
        let device = textures.device, bin = s.bin
        let world = TacticalModel.world(f.nodes.map { TacticalTRS($0.t, $0.r, $0.s) }, f.nodes)
        let materials = f.materials.map { material($0, s) }
        var parts: [TacticalModel.Part] = []
        for m in f.meshes {
            let n = m.vertexCount
            func floats(_ at: Int?, _ w: Int) -> [Float]? { at.map { bin.tacticalRead($0, n * w, Float.self) } }
            let vertices = tacticalVertices(n, floats(m.positions, 3)!, floats(m.normals, 3), floats(m.uv, 2), floats(m.uv2, 2), floats(m.colors, 4))
            guard let vb = device.makeBuffer(bytes: vertices, length: vertices.count * 4) else { continue }
            var skin: (MTLBuffer, [Int], [simd_float4x4])?
            if let bones = m.bones, let w = floats(m.boneWeights, 4), let ix = m.boneIndices.map({ bin.tacticalRead($0, n * 4, UInt16.self) }), let bp = m.bindPoses {
                var px = [UInt8](repeating: 0, count: n * 8)
                for i in 0..<n * 4 { px[i / 4 * 8 + i % 4] = UInt8(ix[i]); px[i / 4 * 8 + 4 + i % 4] = UInt8(min(255, w[i] * 255 + 0.5)) }
                let b = bin.tacticalRead(bp, bones.count * 16, Float.self)
                let bind = bones.indices.map { k in simd_float4x4(columns: (tacticalVector(Array(b[k * 16..<k * 16 + 4])), tacticalVector(Array(b[k * 16 + 4..<k * 16 + 8])),
                                                                            tacticalVector(Array(b[k * 16 + 8..<k * 16 + 12])), tacticalVector(Array(b[k * 16 + 12..<k * 16 + 16])))) }
                if let buf = device.makeBuffer(bytes: px, length: px.count) { skin = (buf, bones, bind) }
            }
            for sub in m.submeshes where sub.count > 0 {
                let idx = bin.tacticalRead(sub.indices, sub.count, UInt32.self), small = n < 65536
                let ib = small ? device.makeBuffer(bytes: idx.map(UInt16.init), length: sub.count * 2) : device.makeBuffer(bytes: idx, length: sub.count * 4)
                guard let ib else { continue }
                let mat = materials[sub.material]
                parts.append(.init(node: m.node, vertices: vb, indices: ib, count: sub.count, type: small ? .uint16 : .uint32, kind: mat.kind, material: mat.buffer,
                                   textures: mat.textures, mirrored: simd_determinant(world[m.node]) < 0, skin: skin))
            }
        }
        let clips = (f.clips ?? [:]).mapValues { c in
            TacticalModel.Clip(duration: max(c.duration, 0.01), fps: c.fps, frames: c.frames, loop: c.loop, tracks: c.tracks.compactMap { t in
                let k = t.kind == "t" ? 0 : t.kind == "r" ? 1 : 2, w = k == 1 ? 4 : 3
                guard let v = t.const ?? t.off.map({ bin.tacticalRead($0, c.frames * w, Float.self) }) else { return nil }
                return (node: t.node, kind: k, values: v)
            })
        }
        return TacticalModel(name: name, prefab: f, parts: parts.sorted { $0.kind.pass < $1.kind.pass }, puffs: puffs(f, s), trails: trails(f, s), clips: clips)
    }

    // MARK: Materiales

    private func material(_ m: TacticalPrefab.Material, _ s: Source) -> (kind: TacticalKind, buffer: MTLBuffer, textures: [MTLTexture?]) {
        let kind = TacticalKind(m.kind)
        func c(_ k: String, _ d: SIMD4<Float> = .one) -> SIMD4<Float> { tacticalVector(m.p[k]?.v, d) }
        func n(_ k: String, _ d: Float = 1) -> Float { m.p[k]?.v.first ?? d }
        func t(_ f: String?, _ d: MTLTexture) -> MTLTexture { f.flatMap { textures.cached(s.folder + "/tex/" + $0) } ?? d }
        var v = TacticalMaterialU().v
        v[0] = c("_Color"); v[1] = c("_ColorDesign"); v[2] = c("_ColorDesign2"); v[3] = c("_ColorDesign3"); v[4] = c("_ColorDesign4")
        v[5] = SIMD4(n("_ColorDesignGlobalFactor"), n("_ColorDesignSpec"), n("_ColorDesignGloss"), 0)
        v[6] = c("_SpecColor")
        v[7] = SIMD4(n("_SpecInt", 0), n("_Shininess", 4), n("_Fresnel", 0), n("_Metalness"))
        v[8] = SIMD4(n("_DetailSize"), n("_DetailIntensity", 0), n("_DetailNormalIntensity"), n("_BumpIntensity"))
        v[9] = c("_EnginesColor"); v[9].w = n("_EnginesSpeed", 0.2)
        v[10] = c("_LightsColor"); v[11] = c("_LightsColor2"); v[11].w = n("_LightSpeed")
        v[12] = SIMD4(kind == .toon || kind == .toonAlpha ? n("_EmissiveFactor", 0) : n("_GlowStrength", 0), n("_IllumDetailSize"), n("_LightsColorStrength"), n("_AddFactor"))
        v[13] = c("_ReflectivityColor"); v[13].w = n("_Reflectivity")
        v[14] = kind == .toon ? c("_RimColor") : c("_TintColor", SIMD4(repeating: 0.5))
        v[15] = kind == .crystal ? SIMD4(n("_DistortFactor"), n("_DistortSize"), n("_DiffuseFactor"), n("_EmissiveFactor"))
            : SIMD4(n("_FXFactor", 0), n("_FXSize"), n("_FXSpeed", 0), n("_AlphaShip"))
        v[16] = kind == .crystal ? c("_DistortColor") : c("_FXColor")
        v[17] = kind == .rays ? SIMD4(n("_Tile"), n("_Tile2"), n("_Speed"), n("_Speed2")) : kind == .laser ? SIMD4(n("_Factor"), 0, n("_Speed"), n("_Speed2"))
            : m.st?["_MainTex"].map { tacticalVector($0) } ?? SIMD4(1, 1, 0, 0)
        v[18] = c("_DamageEmissiveColor", SIMD4(0.58, 0.25, 0.01, 1)); v[18].w = n("_DamageSize", 4)
        if kind == .laser { v[1] = m.st?["_MainTex"].map { tacticalVector($0) } ?? SIMD4(1, 1, 0, 0) }
        if kind == .rays { v[0] = .one }
        let cube = m.cube.flatMap { cubePath($0) }.flatMap { textures.cube($0) } ?? sky ?? textures.blackCube
        let w = textures.white, b = textures.black
        let list: [MTLTexture?] = [t(m.diffuse, w), t(m.illum, b), t(m.normal, textures.flat), t(m.spec, w), t(m.data, w), t(m.masks, b), t(m.detail, w),
                                   t(m.detailNormal, textures.flat), cube, t(m.lightsColor ?? m.ramp, w), t(m.fxMap, b), t(m.fxMask ?? m.animMask, b), damageMap ?? w]
        return (kind, textures.device.makeBuffer(bytes: v, length: v.count * 16)!, list)
    }

    // MARK: Motores

    /// El emisor de muchas naves es una malla que no se extrajo: sus partículas salen entonces de donde nacen las estelas, que son las toberas.
    private func puffs(_ f: TacticalPrefab, _ s: Source) -> [TacticalModel.Puffs] {
        var nozzles: [SIMD3<Float>] = []
        for t in f.thrusters?.trails ?? [] {
            let p = SIMD3(t.p[0], t.p[1], t.p[2])
            if !nozzles.contains(where: { simd_distance($0, p) < f.bounds.radius * 0.07 }) { nozzles.append(p) }
        }
        struct Group { var table: [SIMD4<Float>] = [], curves: [SIMD4<Float>] = []; let additive: Bool }
        var groups: [String: Group] = [:]
        func add(_ e: TacticalPrefab.Emitter, gate: Float) {
            let p = SIMD3(e.p[0], e.p[1], e.p[2]), wide = ![nil, 0, 1, 2, 3, 4].contains(e.shape?.type)
            let from = wide && !nozzles.isEmpty && e.node == nil ? nozzles : [p]
            let life = max((e.life[0] + e.life[1]) / 2, 0.05), alive = max(e.rate * life, 1), each = alive / Float(from.count)
            let count = min(max(Int(each.rounded(.up)), 1), e.speed[1] > 0.05 ? 12 : 4)
            var g = groups[e.tex] ?? Group(additive: e.blend == "add")
            let curve = Float(g.curves.count / 8), grow = (e.sizeOverLife?.first ?? 1, e.sizeOverLife?.last ?? 1)
            for i in 0..<8 {
                let c = e.colorOverLife.map { tacticalVector($0[min(i, $0.count - 1)]) } ?? .one
                g.curves.append(c)
            }
            // Color ya multiplicado por el tinte (que Unity duplica) y por las partículas que esta representa
            let tint = tacticalVector(e.tint) * 2, c = (tacticalVector(e.color[0]) + tacticalVector(e.color[1])) / 2 * tint
            for (k, at) in from.enumerated() {
                for i in 0..<count {
                    let r = Float((k * 7 + i * 13) % 17) / 17
                    let dim = e.size[0] + (e.size[1] - e.size[0]) * (Float(i) + 0.5) / Float(count)
                    g.table.append(SIMD4(at, (Float(i) + r * 0.5) / Float(count)))
                    g.table.append(SIMD4(SIMD3(e.dir[0], e.dir[1], e.dir[2]) * (e.speed[0] + e.speed[1]) / 2, life))
                    g.table.append(SIMD4(dim, grow.0, grow.1, curve))
                    g.table.append(SIMD4(c.x, c.y, c.z, c.w * each / Float(count)))
                    g.table.append(SIMD4(gate, r, e.tex.hasPrefix("Explosion_FX") ? 1 : 0, 0))
                }
            }
            groups[e.tex] = g
        }
        for e in f.thrusters?.idle ?? [] { add(e, gate: 0) }
        for e in f.glows ?? [] { add(e, gate: 0) }
        for e in f.thrusters?.on ?? [] { add(e, gate: 1) }
        return groups.sorted { $0.key < $1.key }.compactMap { tex, g in
            guard let t = textures.cached(s.folder + "/tex/" + tex), let a = textures.device.makeBuffer(bytes: g.table, length: g.table.count * 16),
                  let b = textures.device.makeBuffer(bytes: g.curves, length: g.curves.count * 16) else { return nil }
            return .init(table: a, curves: b, count: g.table.count / 5, texture: t, additive: g.additive)
        }
    }

    private func trails(_ f: TacticalPrefab, _ s: Source) -> (MTLBuffer, Int, Float, MTLTexture)? {
        guard let list = f.thrusters?.trails, let first = list.first, let t = textures.cached(s.folder + "/tex/" + first.tex) else { return nil }
        var table: [SIMD4<Float>] = []
        for r in list {
            table.append(SIMD4(r.p[0], r.p[1], r.p[2], r.time))
            table.append(SIMD4(r.width[0], r.width[1], 0, 0))
            table += (0..<5).map { tacticalVector(r.colors[$0]) * tacticalVector(r.tint) * 2 }
        }
        return textures.device.makeBuffer(bytes: table, length: table.count * 16).map { ($0, list.count, list.map(\.time).max() ?? 1, t) }
    }
}

/// Vértices intercalados como `Vtx` en el shader: posición, normal octaédrica, uv, uv2 y color.
func tacticalVertices(_ n: Int, _ p: [Float], _ nor: [Float]?, _ uv: [Float]?, _ uv2: [Float]?, _ color: [Float]?) -> [UInt32] {
    var out = [UInt32](repeating: 0, count: n * 9)
    func snorm(_ x: Float) -> UInt32 { UInt32(UInt16(bitPattern: Int16(min(max(x, -1), 1) * 32767))) }
    for i in 0..<n {
        let o = i * 9
        for k in 0..<3 { out[o + k] = p[i * 3 + k].bitPattern }
        var d = nor.map { SIMD3($0[i * 3], $0[i * 3 + 1], $0[i * 3 + 2]) } ?? SIMD3(0, 1, 0)
        d /= max(abs(d.x) + abs(d.y) + abs(d.z), 1e-6)
        let q = d.z >= 0 ? SIMD2(d.x, d.y) : (1 - SIMD2(abs(d.y), abs(d.x))) * SIMD2(d.x >= 0 ? 1 : -1, d.y >= 0 ? 1 : -1)
        out[o + 3] = snorm(q.x) | snorm(q.y) << 16
        for k in 0..<2 { out[o + 4 + k] = (uv?[i * 2 + k] ?? 0).bitPattern; out[o + 6 + k] = (uv2?[i * 2 + k] ?? uv?[i * 2 + k] ?? 0).bitPattern }
        var c: UInt32 = 0
        for k in 0..<4 { c |= UInt32(min(max(color?[i * 4 + k] ?? 1, 0), 1) * 255 + 0.5) << UInt32(8 * k) }
        out[o + 8] = c
    }
    return out
}
