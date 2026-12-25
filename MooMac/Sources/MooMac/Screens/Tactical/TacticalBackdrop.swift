import Foundation
import Metal
import simd

/// Lo que rodea a la flota según `scenes` de fx.json: cielo, nebulosas y estrellas del escenario, planeta, destello, polvo y asteroides.
/// Se carga fuera del hilo principal; `draw` corre dentro del mismo encoder que las naves.
final class TacticalBackdrop: @unchecked Sendable {
    private struct Prefab: Decodable {
        struct Material: Decodable {
            let queue: Int
            let kind, diffuse: String
            let tint, color, spec, diffuseST, speed: [Float]?
            let factor, emission, shininess: Float?
            let normal: String?
            let diffuseClamp: Int?
        }
        let nodes: [TacticalPrefab.Node]
        let meshes: [TacticalPrefab.Mesh]
        let materials: [Material]
    }
    private struct Draw {
        let vertices: MTLBuffer, count: Int
        let texture, bump: MTLTexture
        let clamp, solid: Bool
        let queue: Int, distance: Float
        var info: [SIMD4<Float>]
    }
    private struct Rock { let vertices: MTLBuffer, count: Int; let texture, bump: MTLTexture; let info: [SIMD4<Float>]; let spin: SIMD3<Float>; let base: simd_float4x4; let radius: Float }
    private struct Flare { let size, at: Float; let rect: SIMD4<Float>; let color: SIMD4<Float> }

    private(set) var lights: [(dir: SIMD4<Float>, color: SIMD4<Float>)] = []
    private(set) var ambient = SIMD4<Float>(0.2, 0.2, 0.2, 0)
    private var draws: [Draw] = []
    private var rocks: [String: Rock] = [:]
    private var sky: MTLTexture
    private var globe: (texture: MTLTexture, info: [SIMD4<Float>], spin: Float)?
    private var flare: (at: SIMD3<Float>, atlas: MTLTexture, parts: [Flare])?
    private let pipes: [String: MTLRenderPipelineState]
    private let repeating, clamping: MTLSamplerState
    private let write, test, free: MTLDepthStencilState
    private let radius: Float

    init(textures: TacticalTextures, manifest: [String: Any], place: TacticalPlace, radius: Float, format: MTLPixelFormat, depth: MTLPixelFormat, samples: Int) throws {
        let device = textures.device
        self.radius = radius
        let lib = try device.makeLibrary(source: TacticalShaders.backdrop, options: nil)
        func pipe(_ v: String, _ f: String, blend: Bool = true) throws -> MTLRenderPipelineState {
            try device.makeRenderPipelineState(descriptor: tacticalPipeline(lib, v, f, format: format, depth: depth, samples: samples, blend: blend))
        }
        pipes = ["sky": try pipe("fullV", "skyF", blend: false), "scenery": try pipe("sceneryV", "sceneryF"), "rock": try pipe("sceneryV", "sceneryF", blend: false),
                 "globe": try pipe("globeV", "globeF"), "flare": try pipe("flareV", "flareF"), "dust": try pipe("dustV", "dustF"),
                 "grid": try pipe("gridV", "gridF"), "marks": try pipe("markV", "markF")]
        func sampler(_ m: MTLSamplerAddressMode) -> MTLSamplerState {
            let d = MTLSamplerDescriptor()
            d.minFilter = .linear; d.magFilter = .linear; d.mipFilter = .linear; d.sAddressMode = m; d.tAddressMode = m; d.maxAnisotropy = 4
            return device.makeSamplerState(descriptor: d)!
        }
        repeating = sampler(.repeat); clamping = sampler(.clampToEdge)
        write = tacticalDepth(device, .lessEqual, true); test = tacticalDepth(device, .lessEqual, false); free = tacticalDepth(device, .always, false)
        let folder = TacticalAssets.scenery + "/", tex = folder + "tex/"
        let info = manifest["sky"] as? [String: Any] ?? [:]
        sky = textures.load(folder + (info["file"] as? String ?? "cielo.jpg"), compress: false) ?? textures.black
        ambient = tacticalVector((info["ambient"] as? [NSNumber])?.map(\.floatValue), ambient)

        let scenes = manifest["scenes"] as? [String: Any] ?? [:]
        let named = place.scenario.map { ($0 as NSString).lastPathComponent.replacingOccurrences(of: "TacticalScenario_", with: "") }
        let key = [named, place.starType, "star_yellow"].compactMap { $0 }.first { scenes[$0] != nil } ?? "star_yellow"
        let scene = scenes[key] as? [String: Any] ?? [:]
        func floats(_ v: Any?) -> [Float]? { (v as? [NSNumber])?.map(\.floatValue) }
        for l in scene["lights"] as? [[String: Any]] ?? [] {
            lights.append((tacticalVector(floats(l["dir"])), tacticalVector(floats(l["color"])) * ((l["intensity"] as? NSNumber)?.floatValue ?? 1)))
        }

        let prefabs = try JSONDecoder().decode([String: Prefab].self, from: Data(contentsOf: URL(fileURLWithPath: folder + "modelos.json")))
        let bin = try Data(contentsOf: URL(fileURLWithPath: folder + "modelos.bin"), options: .alwaysMapped)
        var names = [scene["model"] as? String ?? key]
        let rubble = ["biome_asteroid_field", "biome_relics"].contains(place.biome)
        if rubble { names.append("asteroid_field_add") }
        for n in names { if let p = prefabs[n] { draws += Self.bake(p, bin, textures, tex) } }
        // Las capas del agujero negro se suman hasta el blanco y tapan la batalla: van al 70 %
        if key == "star_black_hole" { for i in draws.indices where !draws[i].solid { draws[i].info[0] *= SIMD4(0.7, 0.7, 0.7, 1) } }
        draws.sort { ($0.solid ? 1 : 0, $0.queue, -$0.distance) < ($1.solid ? 1 : 0, $1.queue, -$1.distance) }
        for (n, p) in prefabs where ["asteroid_a", "asteroid_b", "asteroid_c", "asteroid_d"].contains(n) || n.hasPrefix("medium") || n.hasPrefix("small") {
            guard let m = p.meshes.first, let sub = m.submeshes.first else { continue }
            let v = Self.triangles(m, sub, bin, nil), mat = p.materials[sub.material], spin = p.nodes[m.node].rot ?? [0, 0, 0]
            guard let vb = device.makeBuffer(bytes: v, length: v.count * 4) else { continue }
            let at = bin.tacticalRead(m.positions, m.vertexCount * 3, Float.self)
            let far = stride(from: 0, to: at.count, by: 3).map { simd_length(SIMD3(at[$0], at[$0 + 1], at[$0 + 2])) }.max() ?? 1
            rocks[n] = Rock(vertices: vb, count: v.count / 9, texture: textures.load(tex + mat.diffuse) ?? textures.white, bump: mat.normal.flatMap { textures.load(tex + $0) } ?? textures.flat,
                            info: Self.info(mat, nil), spin: SIMD3(-spin[0], -spin[1], spin[2]),
                            base: TacticalModel.world(p.nodes.map { TacticalTRS($0.t, $0.r, $0.s) }, p.nodes)[m.node], radius: far)
        }

        // El globo real de la app (mapa del bioma); sin mapa, no hay planeta
        if !rubble, let planet = scene["planet"] as? [String: Any], let at = floats(planet["pos"]), let biome = place.biome?.replacingOccurrences(of: "biome_", with: "") {
            let skin = PlanetSpin.skin(biome, place.planetId ?? 0), a = ColonySwfAssets.atmosphereRGB(for: skin)
            let size = ((info["planetRadius"] as? NSNumber)?.floatValue ?? 27.05) * ((planet["scale"] as? NSNumber)?.floatValue ?? 1)
            if let t = textures.load(ColonySwfAssets.mapFile(biomeKey: skin), limit: 4096) {
                globe = (t, [SIMD4(at[0], at[1], at[2], size), SIMD4(a.0, a.1, a.2, 0), SIMD4(0, PlanetSpin.tilt(skin) + 0.12, PlanetSpin.ring(skin), 0)],
                         ((info["planetSpin"] as? NSNumber)?.floatValue ?? 0.2) * .pi / 180)
            }
        }

        if let f = scene["flare"] as? [String: Any], let at = floats(f["pos"]), let atlas = textures.load(tex + (info["flareAtlas"] as? String ?? "Cinematics_Intro.jpg"), compress: false) {
            // Atlas de Unity «1 grande, 2 medianas, 8 chicas», alto el doble que ancho
            func rect(_ i: Int) -> SIMD4<Float> {
                if i == 0 { return SIMD4(0, 0, 1, 0.5) }
                if i < 3 { return SIMD4(0, 0.5 + Float(i - 1) * 0.25, 0.5, 0.25) }
                return SIMD4(0.5 + Float((i - 3) % 2) * 0.25, 0.5 + Float((i - 3) / 2) * 0.125, 0.25, 0.125)
            }
            flare = (SIMD3(at[0], at[1], at[2]), atlas, (f["elements"] as? [[String: Any]] ?? []).map { e in
                func n(_ k: String) -> Float { (e[k] as? NSNumber)?.floatValue ?? 0 }
                return Flare(size: n("size"), at: n("at"), rect: rect(Int(n("image"))), color: tacticalVector(floats(e["color"])) + SIMD4(0, 0, 0, 1))
            })
        }
    }

    // MARK: Mallas

    private static func info(_ m: Prefab.Material, _ scroll: [Float]?) -> [SIMD4<Float>] {
        let kind: Float = m.kind == "add" ? 0 : m.kind == "alpha" ? 1 : m.kind == "funnel" ? 2 : 3
        let run = scroll ?? [0, 0]
        return [kind == 3 ? tacticalVector(m.color, .one) : tacticalVector(m.tint, .one), m.diffuseST.map { tacticalVector($0) } ?? SIMD4(1, 1, 0, 0),
                SIMD4(kind, m.factor ?? 1, m.emission ?? 0, max((m.shininess ?? 0.1) * 128, 2)), SIMD4(run[0], run[1], 0, 0), tacticalVector(m.spec) * 0.5]
    }

    private static func triangles(_ m: TacticalPrefab.Mesh, _ sub: TacticalPrefab.Sub, _ bin: Data, _ world: simd_float4x4?) -> [UInt32] {
        func floats(_ at: Int?, _ w: Int) -> [Float]? { at.map { bin.tacticalRead($0, m.vertexCount * w, Float.self) } }
        var p = floats(m.positions, 3)!, n = floats(m.normals, 3)
        if let w = world {
            let k = simd_float3x3(SIMD3(w.columns.0.x, w.columns.0.y, w.columns.0.z), SIMD3(w.columns.1.x, w.columns.1.y, w.columns.1.z), SIMD3(w.columns.2.x, w.columns.2.y, w.columns.2.z))
            let inv = k.inverse.transpose
            for i in 0..<m.vertexCount {
                let q = w * SIMD4(p[i * 3], p[i * 3 + 1], p[i * 3 + 2], 1)
                p[i * 3] = q.x; p[i * 3 + 1] = q.y; p[i * 3 + 2] = q.z
                if let a = n { let r = inv * SIMD3(a[i * 3], a[i * 3 + 1], a[i * 3 + 2]); n![i * 3] = r.x; n![i * 3 + 1] = r.y; n![i * 3 + 2] = r.z }
            }
        }
        let v = tacticalVertices(m.vertexCount, p, n, floats(m.uv, 2), nil, floats(m.colors, 4))
        var out: [UInt32] = []
        out.reserveCapacity(sub.count * 9)
        for i in bin.tacticalRead(sub.indices, sub.count, UInt32.self) { out += v[Int(i) * 9..<Int(i) * 9 + 9] }
        return out
    }

    /// Junta en un búfer lo que comparte material: el escenario no se mueve. Lo transparente queda ordenado de lejos a cerca.
    private static func bake(_ p: Prefab, _ bin: Data, _ textures: TacticalTextures, _ tex: String) -> [Draw] {
        let world = TacticalModel.world(p.nodes.map { TacticalTRS($0.t, $0.r, $0.s) }, p.nodes)
        var joined: [Int: [UInt32]] = [:], out: [Draw] = []
        func emit(_ v: [UInt32], _ m: Prefab.Material, _ distance: Float, _ scroll: [Float]?) {
            guard let vb = textures.device.makeBuffer(bytes: v, length: v.count * 4) else { return }
            out.append(Draw(vertices: vb, count: v.count / 9, texture: textures.load(tex + m.diffuse) ?? textures.white, bump: m.normal.flatMap { textures.load(tex + $0) } ?? textures.flat,
                            clamp: m.diffuseClamp == 1, solid: m.kind == "lit", queue: m.queue, distance: distance, info: info(m, scroll)))
        }
        for m in p.meshes {
            let w = world[m.node]
            for sub in m.submeshes where sub.count > 0 {
                let mat = p.materials[sub.material], v = triangles(m, sub, bin, w)
                if mat.kind == "lit" || mat.queue == 2998 { joined[sub.material, default: []] += v; continue }
                emit(v, mat, simd_length(SIMD3(w.columns.3.x, w.columns.3.y, w.columns.3.z)), p.nodes[m.node].uvSpeed)
            }
        }
        for (k, v) in joined { emit(v, p.materials[k], 1e6, nil) }
        return out
    }

    // MARK: Dibujo

    @MainActor
    func draw(_ e: MTLRenderCommandEncoder, scene: inout TacticalSceneU) {
        let size = MemoryLayout<TacticalSceneU>.stride
        e.setFragmentBytes(&scene, length: size, index: 1)
        e.setVertexBytes(&scene, length: size, index: 1)
        e.setDepthStencilState(free)
        e.setCullMode(.none)
        e.setRenderPipelineState(pipes["sky"]!)
        e.setFragmentTexture(sky, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.setRenderPipelineState(pipes["scenery"]!)
        for d in draws where !d.solid { draw(d, e) }
        if var g = globe {
            g.info[2].x = scene.time.y * g.spin
            e.setRenderPipelineState(pipes["globe"]!)
            e.setVertexBytes(g.info, length: g.info.count * 16, index: 2)
            e.setFragmentBytes(g.info, length: g.info.count * 16, index: 2)
            e.setFragmentTexture(g.texture, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        if draws.contains(where: \.solid) {
            e.setRenderPipelineState(pipes["rock"]!)
            e.setDepthStencilState(write)
            for d in draws where d.solid { draw(d, e) }
        }
    }

    private func draw(_ d: Draw, _ e: MTLRenderCommandEncoder) {
        var m = matrix_identity_float4x4
        e.setVertexBuffer(d.vertices, offset: 0, index: 0)
        e.setVertexBytes(&m, length: 64, index: 2)
        e.setFragmentBytes(d.info, length: d.info.count * 16, index: 3)
        e.setFragmentTexture(d.texture, index: 0)
        e.setFragmentTexture(d.bump, index: 1)
        e.setFragmentSamplerState(d.clamp ? clamping : repeating, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: d.count)
    }

    /// Plano: aros cada 20, doce radios y borde punteado.
    func drawGrid(_ e: MTLRenderCommandEncoder) {
        let g = [SIMD4<Float>(radius, 20, 12, (radius * 2 * .pi / 2.6 / 32).rounded() * 32), SIMD4(0.62, 0.80, 0.95, 0)]
        e.setDepthStencilState(free)
        e.setCullMode(.none)
        e.setRenderPipelineState(pipes["grid"]!)
        e.setVertexBytes(g, length: 32, index: 2)
        e.setFragmentBytes(g, length: 32, index: 2)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    func drawMarks(_ e: MTLRenderCommandEncoder, _ buffer: MTLBuffer, offset: Int, start: Int, count: Int) {
        guard count > 0 else { return }
        e.setDepthStencilState(free)
        e.setCullMode(.none)
        e.setRenderPipelineState(pipes["marks"]!)
        e.setVertexBuffer(buffer, offset: offset, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: start, vertexCount: count)
    }

    /// Asteroides del campo, con la pose que manda el motor.
    @MainActor
    func drawRocks(_ e: MTLRenderCommandEncoder, field: TacticalField, time: Float) {
        var ready = false
        for (id, o) in field.objects where o.info.kind == "obstacle" {
            let names = (o.info.model ?? "").split(separator: ",").map { ($0 as Substring).split(separator: "/").last.map { $0.lowercased() } ?? "" }
            guard !names.isEmpty, let r = rocks[names[id % names.count]] else { continue }
            if !ready { e.setRenderPipelineState(pipes["rock"]!); e.setDepthStencilState(write); e.setCullMode(.none); ready = true }
            let s = o.info.scale ?? [1], k = s.count == 3 ? SIMD3(s[0], s[1], s[2]) : SIMD3(repeating: s[0]), pose = field.pose(o)
            let turn = simd_length(r.spin)
            var m = simd_float4x4(pose.rotation * (turn > 0 ? simd_quatf(angle: turn * time * .pi / 180, axis: r.spin / turn) : simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))))
            m.columns.0 *= k.x; m.columns.1 *= k.y; m.columns.2 *= k.z
            m.columns.3 = SIMD4(pose.p, 1)
            m = m * r.base
            e.setVertexBuffer(r.vertices, offset: 0, index: 0)
            e.setVertexBytes(&m, length: 64, index: 2)
            e.setFragmentBytes(r.info, length: r.info.count * 16, index: 3)
            e.setFragmentTexture(r.texture, index: 0)
            e.setFragmentTexture(r.bump, index: 1)
            e.setFragmentSamplerState(repeating, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: r.count)
        }
    }

    /// Polvo cercano y destello de la estrella: van encima de todo.
    @MainActor
    func drawAir(_ e: MTLRenderCommandEncoder, camera: TacticalCamera) {
        e.setDepthStencilState(test)
        e.setRenderPipelineState(pipes["dust"]!)
        let near = min(max(camera.seenDistance * 0.9, 14), 90)
        var at = SIMD4((camera.eye + camera.focus) / 2, near)
        e.setVertexBytes(&at, length: 16, index: 2)
        e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: 420)
        guard let f = flare, let p = camera.project(f.at) else { return }
        let c = SIMD2(p.x / camera.viewport.x * 2 - 1, 1 - p.y / camera.viewport.y * 2), out = max(abs(c.x), abs(c.y))
        var glow = 1 - min(max((out - 1) / 0.35, 0), 1)
        if let g = globe {   // tapada por el planeta
            let to = simd_normalize(f.at - camera.eye), oc = SIMD3(g.info[0].x, g.info[0].y, g.info[0].z) - camera.eye, along = simd_dot(oc, to)
            if along > 0 { glow *= min(max((simd_length(oc - to * along) / g.info[0].w - 0.98) / 0.05, 0), 1) }
        }
        guard glow > 0 else { return }
        let aspect = camera.viewport.x / camera.viewport.y
        var quads: [SIMD4<Float>] = []
        for q in f.parts {
            let h = q.size / 100, at = c * (1 - q.at)
            quads += [SIMD4(at.x, at.y, h / aspect, h), q.rect, SIMD4(q.color.x, q.color.y, q.color.z, glow * 0.8)]
        }
        e.setDepthStencilState(free)
        e.setRenderPipelineState(pipes["flare"]!)
        e.setVertexBytes(quads, length: quads.count * 16, index: 0)
        e.setFragmentTexture(f.atlas, index: 0)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: f.parts.count)
    }
}

func tacticalPipeline(_ lib: MTLLibrary, _ v: String, _ f: String, format: MTLPixelFormat, depth: MTLPixelFormat, samples: Int, blend: Bool,
                      constants: MTLFunctionConstantValues? = nil) throws -> MTLRenderPipelineDescriptor {
    let p = MTLRenderPipelineDescriptor()
    p.vertexFunction = try constants.map { try lib.makeFunction(name: v, constantValues: $0) } ?? lib.makeFunction(name: v)
    p.fragmentFunction = try constants.map { try lib.makeFunction(name: f, constantValues: $0) } ?? lib.makeFunction(name: f)
    p.rasterSampleCount = samples
    p.depthAttachmentPixelFormat = depth
    let c = p.colorAttachments[0]!
    c.pixelFormat = format
    c.isBlendingEnabled = blend
    c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
    c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    return p
}

func tacticalDepth(_ device: MTLDevice, _ compare: MTLCompareFunction, _ write: Bool) -> MTLDepthStencilState {
    let d = MTLDepthStencilDescriptor()
    d.depthCompareFunction = compare
    d.isDepthWriteEnabled = write
    return device.makeDepthStencilState(descriptor: d)!
}
