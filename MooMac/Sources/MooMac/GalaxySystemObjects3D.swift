import AppKit
import MetalKit
import SceneKit
import SwiftUI
import simd

// MARK: - Objetos 3D de la vista de sistema
// Como el original, con los modelos reales (tools/extraer_objetos_sistema.py):
// - campo de asteroides: el original arma un anillo de 250 rocas parejas y un cúmulo de 8 en el nodo; aquí es un cinturón
//   de tres capas con ~1.000 rocas de tamaños muy distintos, polvo y un cúmulo
//   grande en el nodo (`belt` y `asteroidCluster`), con las formas reales de quince asteroides;
// - ruinas antaranas: PlanetsFactory usa antaranRelicPrefab (cúmulo de reliquias y rocas con brillo) en vez de un planeta;
// - estructuras: SettlementIcon instancia el prefab de la raza en el nodo (posición 0, escala 1) con sus partes AutoRotate
//   y FX aditivos; la obra en curso va en GalaxyMapObra.swift.
// Unidades: 1 unidad de galaxia = 8 de Unity (GalaxyVisualSettings.scaleGalaxy).

@MainActor
final class SystemObjectsLibrary {
    static let shared = SystemObjectsLibrary()

    private struct PF: Decodable { let nodes: [N]; let meshes: [M]; let materials: [Mat]; let particles: [P] }
    private struct N: Decodable { let name: String; let parent: Int; let t: [Float]; let r: [Float]; let s: [Float]; let rot: [Float]? }
    private struct M: Decodable { let node: Int; let vertexCount: Int; let positions: Int; let normals: Int?; let uv: Int?; let submeshes: [Sub] }
    private struct Sub: Decodable { let indices: Int; let count: Int; let material: Int }
    private struct Mat: Decodable { let name: String; let shader: String; let queue: Int; let tex: String?; let color: [Float] }
    private struct P: Decodable { let name: String; let tex: String; let color: [Float]; let material: String }
    private struct Root: Decodable { let prefabs: [String: PF] }

    private let dir = MooPaths.extracted + "/objetos_sistema/"
    private var prefabs: [String: PF] = [:]
    private var bin = Data()
    private var templates: [String: SCNNode] = [:]
    private var images: [String: NSImage] = [:]
    private var glowMats: [String: SCNMaterial] = [:]

    private init() {
        guard let j = FileManager.default.contents(atPath: dir + "objetos.json"),
              let root = try? JSONDecoder().decode(Root.self, from: j),
              let b = FileManager.default.contents(atPath: dir + "objetos.bin") else {
            fputs("[objetos3d] sin \(dir)objetos.json: corre tools/extraer_objetos_sistema.py\n", stderr)
            return
        }
        prefabs = root.prefabs
        bin = b
    }

    var available: Bool { !prefabs.isEmpty }

    /// Resuelve un prefab por nombre o, si es de una raza de mod sin modelos propios, cae a terran_/human_/build_in_prog.
    private func resolvedKey(_ name: String) -> String? {
        if prefabs[name] != nil { return name }
        let lower = name.lowercased()
        if prefabs[lower] != nil { return lower }
        if let idx = lower.firstIndex(of: "_") {
            let suffix = String(lower[lower.index(after: idx)...])
            if prefabs["terran_" + suffix] != nil { return "terran_" + suffix }
            if prefabs["human_" + suffix] != nil { return "human_" + suffix }
        }
        if name != "AntaranRelic" && name != "AsteroidRing_Header" && name != "asteroid_A",
           prefabs["build_in_prog"] != nil {
            return "build_in_prog"
        }
        return nil
    }

    /// Copia del prefab con sus giros (AutoRotate) y brillos ya en marcha. Comparte geometría y materiales.
    func instance(_ name: String) -> SCNNode? {
        guard let n = pieza(name) else { return nil }
        startActions(n)
        return n
    }

    /// Copia del prefab quieta (estructura en obra, GalaxyMapObra.swift).
    func pieza(_ name: String) -> SCNNode? {
        guard let key = resolvedKey(name) else { return nil }
        if templates[key] == nil, let pf = prefabs[key] { templates[key] = build(pf, name: key) }
        return templates[key]?.clone()
    }

    // MARK: Armado

    private func build(_ pf: PF, name: String = "") -> SCNNode {
        // Los cúmulos de la escena (AsteroidRing_Header, AntaranRelic) conservan la escala 2 de su raíz
        let rootScale = name == "AsteroidRing_Header" || name == "AntaranRelic"
        // Cada nodo de Unity: `outer` (posición y rotación) e `inner` (giro AutoRotate y escala), como T·R·Rgiro·S
        var inner: [SCNNode] = []
        var root: SCNNode?
        for (i, n) in pf.nodes.enumerated() {
            let outer = SCNNode()
            let inn = SCNNode()
            outer.addChildNode(inn)
            if n.r.count == 4 { outer.simdOrientation = simd_quatf(ix: n.r[0], iy: n.r[1], iz: n.r[2], r: n.r[3]) }
            if i == 0 {
                root = outer   // SettlementIcon.InstantiateStructurePrefab: posición 0 y escala 1
                if rootScale { inn.simdScale = SIMD3(n.s[0], n.s[1], n.s[2]) }
            } else {
                outer.simdPosition = SIMD3(n.t[0], n.t[1], n.t[2])
                inn.simdScale = SIMD3(n.s[0], n.s[1], n.s[2])
            }
            if let v = n.rot, simd_length(SIMD3(v[0], v[1], v[2])) > 0.01 {
                // Mano izquierda → derecha: se invierten X e Y del eje; el ángulo y el sentido se conservan
                let a = SIMD3(-v[0], -v[1], v[2])
                inn.name = String(format: "giro:%g,%g,%g,%g", a.x, a.y, a.z, simd_length(a))
            }
            if n.parent >= 0, n.parent < inner.count { inner[n.parent].addChildNode(outer) }
            inner.append(inn)
            // Partículas de luz (Particle System / Glow): un brillo aditivo que late
            if n.name.contains("Particle") || n.name.contains("Glow") || n.name.contains("Flare") {
                let p = pf.particles.first { $0.name == n.name }
                inn.addChildNode(glow(tex: p?.tex ?? "tex/Default-Particle.png",
                                      color: p?.color ?? [1, 1, 1, 1],
                                      size: n.name.contains("particles_Glow") ? 0.9 : (n.name.contains("Flare") ? 6 : 0.32),
                                      pulse: !n.name.contains("particles_Glow")))
            }
        }
        let mats = pf.materials.map(material)
        for m in pf.meshes where m.node < inner.count {
            guard let g = geometry(m, mats) else { continue }
            inner[m.node].geometry = g
        }
        return root ?? SCNNode()
    }

    private func floats(_ off: Int, _ count: Int) -> Data? {
        guard off >= 0, count >= 0, off + count * 4 <= bin.count else { return nil }
        return bin.subdata(in: off..<(off + count * 4))
    }

    private func geometry(_ m: M, _ mats: [SCNMaterial]) -> SCNGeometry? {
        let n = m.vertexCount
        guard let pos = floats(m.positions, n * 3) else { return nil }
        var src = [SCNGeometrySource(data: pos, semantic: .vertex, vectorCount: n, usesFloatComponents: true,
                                     componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)]
        if let o = m.normals, let d = floats(o, n * 3) {
            src.append(SCNGeometrySource(data: d, semantic: .normal, vectorCount: n, usesFloatComponents: true,
                                         componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12))
        }
        if let o = m.uv, var d = floats(o, n * 2) {
            // Unity cuenta la v desde abajo; SceneKit desde arriba
            d.withUnsafeMutableBytes { raw in
                let f = raw.bindMemory(to: Float.self)
                for i in stride(from: 1, to: f.count, by: 2) { f[i] = 1 - f[i] }
            }
            src.append(SCNGeometrySource(data: d, semantic: .texcoord, vectorCount: n, usesFloatComponents: true,
                                         componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: 8))
        }
        var els: [SCNGeometryElement] = []
        var ms: [SCNMaterial] = []
        for s in m.submeshes {
            guard let d = floats(s.indices, s.count), s.material < mats.count else { continue }
            els.append(SCNGeometryElement(data: d, primitiveType: .triangles, primitiveCount: s.count / 3, bytesPerIndex: 4))
            ms.append(mats[s.material])
        }
        guard !els.isEmpty else { return nil }
        let g = SCNGeometry(sources: src, elements: els)
        g.materials = ms
        return g
    }

    private func image(_ rel: String) -> NSImage? {
        if let i = images[rel] { return i }
        let i = NSImage(contentsOfFile: dir + rel)
        images[rel] = i
        return i
    }

    /// Textura aditiva con el alfa igual a su brillo (premultiplicada): sobre la vista transparente el negro no debe
    /// escribir alfa, o se vería como un recuadro oscuro encima del mapa.
    private func additiveImage(_ rel: String) -> CGImage? {
        let key = "add:" + rel
        if let i = images[key] { return i.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        guard let src = image(rel)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = src.width, h = src.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let px = ctx.data?.bindMemory(to: UInt8.self, capacity: w * h * 4) else { return nil }
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
        for i in stride(from: 0, to: w * h * 4, by: 4) {
            // Color ya premultiplicado por el alfa original; el alfa nuevo es el canal más brillante
            px[i + 3] = max(px[i], px[i + 1], px[i + 2])
        }
        guard let out = ctx.makeImage() else { return nil }
        images[key] = NSImage(cgImage: out, size: NSSize(width: w, height: h))
        return out
    }

    /// Material según el shader de Unity: aditivo (lásers, centro del jump gate) o modelo iluminado; las rocas llevan el borde claro de «Rim Over».
    private func material(_ m: Mat) -> SCNMaterial {
        let mat = SCNMaterial()
        mat.diffuse.wrapS = .repeat
        mat.diffuse.wrapT = .repeat
        let c = m.color.count == 4 ? m.color : [1, 1, 1, 1]
        if m.shader.contains("Additive") || m.shader.contains("Lasers") {
            mat.lightingModel = .constant
            mat.diffuse.contents = m.tex.flatMap(additiveImage)
            let customTint = abs(c[0] - 1) > 0.02 || abs(c[1] - 1) > 0.02 || abs(c[2] - 1) > 0.02
            if customTint {
                mat.multiply.contents = NSColor(red: CGFloat(c[0]), green: CGFloat(c[1]), blue: CGFloat(c[2]), alpha: 1)
            } else {
                // El anillo de la mina (Tactical Lasers) se ve rojo rosado en el original (ref. 54)
                mat.multiply.contents = m.shader.contains("Lasers") ? NSColor(red: 1, green: 0.42, blue: 0.48, alpha: 1) : NSColor.white
            }
            if m.shader.contains("Lasers") { mat.diffuse.intensity = 2.6 }
            mat.blendMode = .add
            mat.writesToDepthBuffer = false
            mat.isDoubleSided = true
        } else {
            mat.lightingModel = .lambert
            let rgb = m.tex.map { $0.replacingOccurrences(of: ".png", with: "_rgb.png") }
            mat.diffuse.contents = rgb.flatMap(image) ?? m.tex.flatMap(image)
            if m.shader.contains("Rim") {
                mat.multiply.contents = NSColor(red: CGFloat(c[0]), green: CGFloat(c[1]), blue: CGFloat(c[2]), alpha: 1)
                mat.shaderModifiers = [.fragment: """
                    float rim = 1.0 - saturate(dot(_surface.normal, _surface.view));
                    _output.color.rgb += pow(rim, 2.0) * float3(0.42, 0.58, 0.68);
                    """]
            }
        }
        return mat
    }

    func glow(tex: String, color: [Float], size: CGFloat, pulse: Bool) -> SCNNode {
        let key = tex + color.map { String($0) }.joined(separator: ",")
        let mat: SCNMaterial
        if let m = glowMats[key] {
            mat = m
        } else {
            mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.diffuse.contents = additiveImage(tex)
            mat.multiply.contents = NSColor(red: CGFloat(color[0]), green: CGFloat(color[1]), blue: CGFloat(color[2]), alpha: 1)
            mat.blendMode = .add
            mat.writesToDepthBuffer = false
            mat.readsFromDepthBuffer = false
            glowMats[key] = mat
        }
        let p = SCNPlane(width: size, height: size)
        p.materials = [mat]
        let n = SCNNode(geometry: p)
        n.constraints = [SCNBillboardConstraint()]
        n.name = pulse ? "latido" : nil
        return n
    }

    /// Giros (AutoRotate) y latido de las luces: acciones de SceneKit, que se congelan con la escena.
    private func startActions(_ n: SCNNode) {
        n.enumerateHierarchy { node, _ in
            guard let name = node.name else { return }
            if name.hasPrefix("giro:") {
                let v = name.dropFirst(5).split(separator: ",").compactMap { Float($0) }
                guard v.count == 4, v[3] > 0 else { return }
                let axis = SCNVector3(v[0] / v[3], v[1] / v[3], v[2] / v[3])
                node.runAction(.repeatForever(.rotate(by: .pi * 2, around: axis, duration: TimeInterval(360 / v[3]))))
            } else if name == "latido" {
                let d = Double.random(in: 0.7...1.4)
                node.opacity = 0.7
                node.runAction(.repeatForever(.sequence([.fadeOpacity(to: 1, duration: d), .fadeOpacity(to: 0.45, duration: d)])))
            }
        }
    }

    // MARK: Piezas armadas en la app

    // Formas reales de asteroides, lunas chicas y cometas (tools/rocas_nasa.py)
    private struct Shape { var pos: [SIMD3<Float>], nor: [SIMD3<Float>], uv: [SIMD2<Float>], idx: [UInt32] }
    /// [forma][detalle: 0 = 5120 triángulos, 1 = 320, 2 = 80]
    private lazy var shapes: [[Shape]] = {
        guard let d = FileManager.default.contents(atPath: MooPaths.free + "/rocas/rocas.bin") else {
            fputs("[objetos3d] sin \(MooPaths.free)/rocas/rocas.bin: corre tools/rocas_nasa.py\n", stderr)
            // La roca del juego original, igual en los tres niveles
            guard let m = prefabs["asteroid_A"]?.meshes.first, let sub = m.submeshes.first, let no = m.normals, let uo = m.uv,
                  let p = floats(m.positions, m.vertexCount * 3), let nd = floats(no, m.vertexCount * 3),
                  let ud = floats(uo, m.vertexCount * 2), let id = floats(sub.indices, sub.count) else { return [] }
            func read(_ d: Data) -> [Float] { d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } }
            let pf = read(p), nf = read(nd), uf = read(ud)
            let s = Shape(pos: (0..<m.vertexCount).map { SIMD3(pf[$0 * 3], pf[$0 * 3 + 1], pf[$0 * 3 + 2]) },
                          nor: (0..<m.vertexCount).map { SIMD3(nf[$0 * 3], nf[$0 * 3 + 1], nf[$0 * 3 + 2]) },
                          uv: (0..<m.vertexCount).map { SIMD2(uf[$0 * 2], 1 - uf[$0 * 2 + 1]) },
                          idx: id.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) })
            return [[s, s, s]]
        }
        return d.withUnsafeBytes { b in
            var at = 0
            func int() -> Int { defer { at += 4 }; return Int(b.loadUnaligned(fromByteOffset: at, as: Int32.self)) }
            func num() -> Float { defer { at += 4 }; return b.loadUnaligned(fromByteOffset: at, as: Float.self) }
            let count = int(), levels = int()
            return (0..<count).map { _ in (0..<levels).map { _ in
                let nv = int(), ni = int()
                var s = Shape(pos: [], nor: [], uv: [], idx: [])
                for _ in 0..<nv {
                    s.pos.append(SIMD3(num(), num(), num())); s.nor.append(SIMD3(num(), num(), num())); s.uv.append(SIMD2(num(), num()))
                }
                s.idx = (0..<ni).map { _ in UInt32(int()) }
                return s
            } }
        }
    }()

    /// Material de las rocas: la superficie de Bennu en grises, el color de cada roca (por vértice) y un borde claro suave.
    private lazy var fieldRock: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .lambert
        m.diffuse.contents = NSImage(contentsOfFile: MooPaths.free + "/rocas/piedra.jpg") ?? image("tex/Star_System_asteroid_A_D_rgb.png")
        m.diffuse.mipFilter = .linear
        m.diffuse.wrapS = .repeat
        m.shaderModifiers = [.fragment: """
            float rim = 1.0 - saturate(dot(_surface.normal, _surface.view));
            _output.color.rgb += pow(rim, 2.5) * float3(0.26, 0.27, 0.30);
            """]
        return m
    }()

    /// Una roca de un campo: posición, tamaño (1 = ~0,27 de diámetro), nivel de detalle y, si se pide, una forma concreta.
    private struct Rock { var pos: SIMD3<Float>; var size: Float; var detail = 2; var shape: Int? = nil }

    // Los colores de los asteroides de verdad: carbonosos oscuros, de silicatos tostados y rojizos, metálicos, y algún óxido o hielo
    private static let tints: [SIMD3<Float>] = [[0.62, 0.62, 0.66], [0.78, 0.74, 0.70], [1.34, 1.18, 0.98], [1.30, 1.02, 0.74], [1.24, 0.84, 0.60],
                                                [1.20, 1.20, 1.24], [1.02, 0.96, 0.90], [1.10, 1.28, 1.46]]

    /// Funde muchas rocas en una sola malla: un solo dibujo y ninguna animación por roca.
    private func merged(_ rocks: [Rock], _ rng: inout SplitMix) -> SCNNode {
        guard !shapes.isEmpty else { return SCNNode() }
        var pos: [SCNVector3] = [], nor: [SCNVector3] = [], uv: [CGPoint] = [], col: [Float] = [], idx: [UInt32] = []
        for rock in rocks {
            let s = shapes[(rock.shape ?? Int(rng.range(0, Float(shapes.count) - 0.01))) % shapes.count][rock.detail]
            let q = simd_quatf(angle: rng.range(0, 2 * .pi), axis: rng.axis())
            let squash = SIMD3(rng.range(0.88, 1.12), rng.range(0.88, 1.12), rng.range(0.88, 1.12)) * rock.size
            let tint = Self.tints[Int(rng.range(0, Float(Self.tints.count) - 0.01))] * rng.range(0.62, 0.95)
            let base = UInt32(pos.count)
            for v in s.pos.indices {
                let a = rock.pos + q.act(s.pos[v] * squash)
                let b = simd_normalize(q.act(s.nor[v] / squash))
                pos.append(SCNVector3(a.x, a.y, a.z)); nor.append(SCNVector3(b.x, b.y, b.z))
                uv.append(CGPoint(x: CGFloat(s.uv[v].x), y: CGFloat(s.uv[v].y)))
                col += [tint.x, tint.y, tint.z]
            }
            idx += s.idx.map { $0 + base }
        }
        let colors = SCNGeometrySource(data: col.withUnsafeBytes { Data($0) }, semantic: .color, vectorCount: pos.count, usesFloatComponents: true,
                                       componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: pos), SCNGeometrySource(normals: nor), SCNGeometrySource(textureCoordinates: uv), colors],
                            elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        g.materials = [fieldRock]
        return SCNNode(geometry: g)
    }

    /// Una roca suelta con todo su detalle (ficha del campo de asteroides), del tamaño de la del original.
    func rock(_ i: Int) -> SCNNode? {
        guard !shapes.isEmpty else { return nil }
        var rng = SplitMix(seed: UInt64(truncatingIfNeeded: i &* 7919 &+ 5))
        return merged([Rock(pos: .zero, size: 1, detail: 0, shape: i)], &rng)
    }

    private func spin(_ n: SCNNode, _ axis: SIMD3<Float>, seconds: Float) {
        n.runAction(.repeatForever(.rotate(by: .pi * 2, around: SCNVector3(axis.x, axis.y, axis.z), duration: TimeInterval(seconds))))
    }

    /// Cinturón en la órbita del campo (radio en unidades de galaxia): gravilla, rocas medianas y grandes en tres capas que
    /// giran a distinta velocidad, sobre dos bandas de polvo. Ocupa ±0,07, dentro del espacio entre órbitas (0,15).
    func belt(radius: Float, seed: Int) -> SCNNode {
        let root = SCNNode()
        var rng = SplitMix(seed: UInt64(truncatingIfNeeded: seed &* 2_654_435_761 &+ 97))
        let k = max(0.45, radius / 0.8)   // las órbitas interiores llevan menos rocas, con la misma densidad
        let wave = rng.range(0, 2 * .pi)
        for (count, sizes, width, seconds) in [(620, Float(0.025)...0.075, Float(0.070), Float(1500)),
                                               (260, 0.075...0.16, 0.055, 1100), (54, 0.16...0.28, 0.042, 800)] {
            var rocks: [Rock] = []
            while rocks.count < Int(Float(count) * k) {
                let a = rng.range(0, 2 * .pi)
                // Tramos más poblados que otros
                guard rng.range(0, 1) < 0.62 + 0.38 * sin(a * 3 + wave) * sin(a * 7 + wave * 2) else { continue }
                let d = (rng.range(-1, 1) + rng.range(-1, 1)) / 2 * width, u = rng.range(0, 1)
                rocks.append(Rock(pos: SIMD3((radius + d) * cos(a), rng.range(-1, 1) * width * 0.35, (radius + d) * sin(a)),
                                  size: sizes.lowerBound + (sizes.upperBound - sizes.lowerBound) * u * u,
                                  detail: sizes.lowerBound > 0.05 ? 1 : 2))
            }
            let layer = merged(rocks, &rng)
            spin(layer, SIMD3(0, -1, 0), seconds: seconds)
            root.addChildNode(layer)
        }
        for (i, seconds) in [Float(1900), 1300].enumerated() {
            let dust = dustRing(radius: radius, half: i == 0 ? 0.10 : 0.06)
            dust.simdEulerAngles.y = Float(i) * 2.1
            spin(dust, SIMD3(0, -1, 0), seconds: seconds)
            root.addChildNode(dust)
        }
        return root
    }

    /// Radio visible del cúmulo principal en unidades de galaxia (a lo largo de la órbita; a lo ancho, dos tercios).
    static let clusterRadius: Float = 0.21

    /// Cúmulo del nodo, en unidades de galaxia: un asteroide mayor, varios grandes que giran sobre sí mismos, un enjambre
    /// alargado según la órbita (eje X) y una bruma tibia que lo señala como destino.
    func asteroidCluster(seed: Int) -> SCNNode {
        let root = SCNNode()
        var rng = SplitMix(seed: UInt64(truncatingIfNeeded: seed &* 40_503 &+ 11))
        let r = Self.clusterRadius
        // Bruma detrás de las rocas
        for (size, alpha, dx) in [(r * 2.7, CGFloat(0.70), Float(0)), (r * 1.7, 0.55, r * 0.35), (r * 1.5, 0.50, -r * 0.4)] {
            let p = SCNPlane(width: CGFloat(size), height: CGFloat(size) * 0.72)
            p.materials = [hazeMaterial]
            let n = SCNNode(geometry: p)
            n.opacity = alpha
            n.simdPosition = SIMD3(dx, 0, 0)
            n.renderingOrder = -1
            n.constraints = [SCNBillboardConstraint()]
            root.addChildNode(n)
        }
        let big: [(SIMD3<Float>, Float)] = [([0, 0, 0], 0.66), ([0.098, 0.014, -0.040], 0.42), ([-0.092, -0.010, 0.036], 0.46),
                                            ([0.062, -0.018, 0.074], 0.30), ([-0.070, 0.020, -0.066], 0.28), ([0.158, 0, 0.024], 0.24),
                                            ([-0.166, 0.006, -0.014], 0.28)]
        let first = Int(rng.range(0, 14.9))
        for (i, (at, size)) in big.enumerated() {
            let n = merged([Rock(pos: .zero, size: size, detail: 0, shape: first + i * 4)], &rng)   // siete formas distintas
            n.simdPosition = at + SIMD3(rng.range(-0.01, 0.01), 0, rng.range(-0.01, 0.01))
            spin(n, rng.axis(), seconds: 40 + size * 160)
            root.addChildNode(n)
        }
        // Dos enjambres que se cruzan despacio
        for (count, sizes, seconds) in [(110, Float(0.025)...0.08, Float(420)), (26, 0.08...0.16, 300)] {
            let rocks = (0..<count).map { _ in
                let a = rng.range(0, 2 * .pi), d = pow(rng.range(0.05, 1), 0.65) * r * 0.9
                return Rock(pos: SIMD3(d * cos(a), rng.range(-0.03, 0.03), d * sin(a)), size: rng.range(sizes.lowerBound, sizes.upperBound), detail: sizes.lowerBound > 0.05 ? 1 : 2)
            }
            // El óvalo queda fijo a lo largo de la órbita; lo que gira es el enjambre dentro de él
            let oval = SCNNode()
            oval.simdScale = SIMD3(1, 1, 0.66)
            let swarm = merged(rocks, &rng)
            spin(swarm, SIMD3(0, 1, 0), seconds: seconds)
            oval.addChildNode(swarm)
            root.addChildNode(oval)
        }
        return root
    }

    private static func dustMaterial(_ image: CGImage?) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = image
        m.diffuse.wrapS = .repeat
        m.diffuse.mipFilter = .linear
        m.writesToDepthBuffer = false
        m.isDoubleSided = true
        // SceneKit mezcla en lineal sobre una vista transparente: sin esto lo tenue sale blanquecino en vez de translúcido
        m.shaderModifiers = [.fragment: "_output.color.rgb *= pow(max(_output.color.a, 0.0001), 0.9);"]
        return m
    }

    /// Imagen premultiplicada de polvo: `alpha(x, y)` en 0…1 da la densidad de cada punto.
    private static func dustImage(_ w: Int, _ h: Int, _ color: SIMD3<Float>, _ alpha: (Float, Float) -> Float) -> CGImage? {
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let a = min(1, max(0, alpha((Float(x) + 0.5) / Float(w), (Float(y) + 0.5) / Float(h)))), i = (y * w + x) * 4
                for c in 0..<3 { px[i + c] = UInt8(min(1, color[c]) * a * 255) }
                px[i + 3] = UInt8(a * 255)
            }
        }
        return CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    }

    private lazy var hazeMaterial = Self.dustMaterial(Self.dustImage(128, 128, [0.78, 0.60, 0.42]) { x, y in
        let d = min(1, hypot(x - 0.5, y - 0.5) * 2)
        return pow(1 - d, 1.6)
    })

    /// Polvo del cinturón: grumos a lo largo (x, periódico) que se apagan hacia los dos bordes (y).
    private lazy var beltMaterial = Self.dustMaterial(Self.dustImage(1024, 64, [0.52, 0.43, 0.36]) { x, y in
        let t = x * 2 * .pi, e = 1 - abs(y * 2 - 1)
        let clumps = 0.5 + 0.22 * sin(t * 5 + 3 * y) + 0.16 * sin(t * 13 + 1.7 - 5 * y) + 0.12 * sin(t * 29 + 0.6 + 7 * y)
        return pow(e, 1.5) * max(0.08, clumps) * 0.70
    })

    private func dustRing(radius: Float, half: Float) -> SCNNode {
        let n = 128
        var pos: [SCNVector3] = [], uv: [CGPoint] = [], idx: [UInt32] = []
        for i in 0...n {
            let a = Float(i) / Float(n) * 2 * .pi
            for (j, d) in [-half, half].enumerated() {
                pos.append(SCNVector3((radius + d) * cos(a), 0, (radius + d) * sin(a)))
                uv.append(CGPoint(x: Double(i) / Double(n), y: Double(j)))
            }
            if i < n { let b = UInt32(i * 2); idx += [b, b + 1, b + 2, b + 1, b + 3, b + 2] }
        }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: pos), SCNGeometrySource(textureCoordinates: uv)],
                            elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        g.materials = [beltMaterial]
        let node = SCNNode(geometry: g)
        node.renderingOrder = -1
        return node
    }

    /// Disco invisible que solo escribe profundidad: tapa las rocas y el polvo que pasarían por encima de un planeta.
    func planetMask() -> SCNNode {
        let g = SCNCylinder(radius: 1, height: 0.001)
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.colorBufferWriteMask = []
        g.materials = [m]
        let n = SCNNode(geometry: g)
        n.renderingOrder = -2
        return n
    }
}

/// Azar reproducible por campo (mismo anillo en cada sesión).
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func axis() -> SIMD3<Float> { simd_normalize(SIMD3(range(-1, 1), range(-1, 1), range(-1, 1)) + 0.001) }
    mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * Float(next() >> 40) / Float(1 << 24) }
}

// MARK: - Vista SceneKit transparente sobre el mapa

/// No recibe el mouse: los clics y el hover siguen en el mapa Metal de abajo.
final class PassThroughSCNView: SCNView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Options ▸ DISPLAY: FRAME RATE CAP y ANTI-ALIASING se reaplican al cambiar (y al pasar a pantalla completa, donde el
    /// AA se limita a 2×: MooPrefs.effectiveAntiAliasing).
    nonisolated(unsafe) private var prefsObserver: NSObjectProtocol?

    func applyDisplayPrefs() {
        if preferredFramesPerSecond != MooPrefs.frameRateCap { preferredFramesPerSecond = MooPrefs.frameRateCap }
        if antialiasingMode != MooPrefs.sceneAntialiasingMode { antialiasingMode = MooPrefs.sceneAntialiasingMode }
        guard prefsObserver == nil else { return }
        prefsObserver = NotificationCenter.default.addObserver(forName: MooPrefs.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyDisplayPrefs() }
        }
    }

    deinit {
        if let o = prefsObserver { NotificationCenter.default.removeObserver(o) }
    }
}

/// Vista Metal de los objetos 3D del mapa: SCNRenderer en vez de SCNView, que dibuja en su propio hilo y se desfasa del resto
/// del mapa al mover la cámara (MapLayerSync). No recibe el mouse.
final class MapObjectsMTKView: MTKView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }
    nonisolated(unsafe) private var prefsObserver: NSObjectProtocol?

    /// Options ▸ DISPLAY: FRAME RATE CAP y ANTI-ALIASING se reaplican al cambiar.
    func applyDisplayPrefs() {
        if preferredFramesPerSecond != MooPrefs.frameRateCap { preferredFramesPerSecond = MooPrefs.frameRateCap }
        let samples = max(1, MooPrefs.effectiveAntiAliasing)
        if sampleCount != samples, device?.supportsTextureSampleCount(samples) == true { sampleCount = samples }
        guard prefsObserver == nil else { return }
        prefsObserver = NotificationCenter.default.addObserver(forName: MooPrefs.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyDisplayPrefs() }
        }
    }

    deinit {
        if let o = prefsObserver { NotificationCenter.default.removeObserver(o) }
    }
}

struct GalaxySystemObjects3D: NSViewRepresentable {
    @ObservedObject var store: GameStore
    @ObservedObject var camera: GalaxyCamera
    let orbitT: Double
    let fade: Double
    let ui: CGFloat

    final class Coordinator: NSObject, MTKViewDelegate, OffscreenRenderable {
        weak var camera: GalaxyCamera?
        @MainActor let sync = MapLayerSync()
        let renderer: SCNRenderer
        private let queue: MTLCommandQueue?

        init(device: MTLDevice?) {
            renderer = SCNRenderer(device: device, options: nil)
            queue = device?.makeCommandQueue()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            MainActor.assumeIsolated {
                guard !view.isHidden, sync.shouldDraw(view, camera: camera),
                      let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                      let cb = queue?.makeCommandBuffer() else { return }
                avanzarObras()
                renderer.render(atTime: CACurrentMediaTime(), viewport: CGRect(origin: .zero, size: view.drawableSize), commandBuffer: cb, passDescriptor: pass)
                cb.finish(drawable, in: view)
            }
        }

        func renderOffscreen(_ view: MTKView, scale: CGFloat, colorSpace: CGColorSpace) -> CGImage? {
            let size = CGSize(width: view.bounds.width * scale, height: view.bounds.height * scale)
            MainActor.assumeIsolated { avanzarObras() }
            return renderer.snapshot(atTime: CACurrentMediaTime(), with: size, antialiasingMode: MooPrefs.sceneAntialiasingMode)
                .cgImage(forProposedRect: nil, context: nil, hints: nil)
        }

        static let maxCachedSystems = 4
        let scene = SCNScene()
        let world = SCNNode()
        let cameraNode = SCNNode()
        /// Raíz inclinada de cada sistema, con su firma de contenido (se rearma si cambia) y turno de último uso (LRU).
        var systems: [Int: (node: SCNNode, sig: String, lastUsed: UInt64)] = [:]
        var useTick: UInt64 = 0

        /// Estructuras de los sistemas armados, por id: el modelo terminado o la obra (GalaxyMapObra.swift).
        var estructuras: [Int: (starId: Int, sig: String, node: SCNNode, obra: ObraNodo?)] = [:]
        var mapaLibre = false

        @MainActor func avanzarObras() {
            let reloj = ProcessInfo.processInfo.systemUptime
            ObraFX.shared.soldando = [:]
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            for e in estructuras.values {
                guard let o = e.obra, let sistema = systems[e.starId], !sistema.node.isHidden else { continue }
                o.poner(ObraFX.shared.cuadro(o.dev, alaVista: mapaLibre), reloj: MooAnim.disabled() ? 0 : reloj)
                guard let alto = camera?.viewportSize.height else { continue }
                func pt(_ p: SIMD3<Float>) -> CGPoint { CGPoint(x: CGFloat(p.x), y: alto - CGFloat(p.y)) }
                ObraFX.shared.soldando[o.dev.nodeId] = (pt(o.root.simdWorldPosition), pt(o.soldando.punto), Double(o.soldando.fuerza))
            }
            SCNTransaction.commit()
        }

        func releaseNode(_ root: SCNNode) {
            root.enumerateHierarchy { node, _ in
                node.removeAllActions()
            }
            root.removeFromParentNode()
        }

        func releaseSystem(_ id: Int) {
            guard let old = systems.removeValue(forKey: id) else { return }
            releaseNode(old.node)
            estructuras = estructuras.filter { $0.value.starId != id }
        }

        func clearSystems() {
            for id in Array(systems.keys) { releaseSystem(id) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(device: MTLCreateSystemDefaultDevice()) }

    func makeNSView(context: Context) -> MapObjectsMTKView {
        let v = MapObjectsMTKView(frame: .zero, device: context.coordinator.renderer.device)
        v.colorPixelFormat = .bgra8Unorm_srgb   // SceneKit entrega valores lineales, como en SCNView
        v.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        v.depthStencilPixelFormat = .depth32Float
        v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        v.presentsWithTransaction = true
        v.wantsLayer = true
        v.layer?.isOpaque = false
        // 2× por defecto: 4× en Retina a pantalla completa costaba ~200 MB de búfer (Options ▸ DISPLAY, con tope 2× a
        // pantalla completa)
        v.applyDisplayPrefs()
        let c = context.coordinator
        c.camera = camera
        v.delegate = c
        c.renderer.scene = c.scene
        c.scene.background.contents = NSColor.clear
        c.scene.rootNode.addChildNode(c.world)
        let cam = SCNCamera()
        cam.usesOrthographicProjection = true
        cam.zNear = 1
        cam.zFar = 20000
        c.cameraNode.camera = cam
        c.scene.rootNode.addChildNode(c.cameraNode)
        c.renderer.pointOfView = c.cameraNode
        // Luz principal desde arriba a la izquierda (como el sombreado de las naves del mapa) y ambiente frío
        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 1900
        sun.simdPosition = SIMD3(-1, 1.2, 1)
        sun.simdLook(at: .zero)
        c.scene.rootNode.addChildNode(sun)
        let amb = SCNNode()
        amb.light = SCNLight()
        amb.light?.type = .ambient
        amb.light?.intensity = 240
        amb.light?.color = NSColor(red: 0.75, green: 0.85, blue: 1, alpha: 1)
        c.scene.rootNode.addChildNode(amb)
        return v
    }

    static func dismantleNSView(_ nsView: MapObjectsMTKView, coordinator: Coordinator) {
        nsView.isPaused = true
        coordinator.clearSystems()
        coordinator.renderer.scene = nil
    }

    func updateNSView(_ v: MapObjectsMTKView, context: Context) {
        let c = context.coordinator
        let size = v.bounds.size
        guard size.width > 1, size.height > 1, let snap = store.snapshot, let map = snap.map,
              SystemObjectsLibrary.shared.available else { return }
        // Sin nada que mostrar (vista galáctica lejana) la vista deja de dibujar y suelta los nodos de sistemas visitados
        let active = fade > 0.01
        if v.isPaused == active { v.isPaused = !active; v.isHidden = !active }
        let frozen = MooAnim.disabled() && ProcessInfo.processInfo.environment["MOO_SPIN"] != "1"
        if c.scene.isPaused != frozen { c.scene.isPaused = frozen }
        if !active {
            if !c.systems.isEmpty {
                SCNTransaction.begin()
                SCNTransaction.disableActions = true
                c.clearSystems()
                SCNTransaction.commit()
            }
            return
        }
        c.cameraNode.camera?.orthographicScale = Double(size.height / 2)
        c.cameraNode.simdPosition = SIMD3(Float(size.width / 2), Float(size.height / 2), 8000)
        c.world.opacity = CGFloat(fade)
        c.mapaLibre = fade > 0.5 && store.screen == .galaxy && store.postTurnQueue.isEmpty && !store.mapaOculto && store.colonizacion == nil

        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        let tilt = asin(GalaxyLayout.tilt)
        let zoom = camera.zoom
        // Puntos por unidad de Unity de los modelos: tamaño real con un mínimo legible (como los sprites de MapObjects)
        let k = max(Float(MapObjects.unityUnit) * zoom, Float(0.13 * 90 * ui))
        let starById = Dictionary(snap.stars.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let devsByStar = Dictionary(grouping: map.developments ?? [], by: { $0.starId })
        let fieldsByStar = Dictionary(grouping: map.planets.filter { $0.isAsteroid || $0.isAntaranRelic }, by: { $0.starId })
        let planetsByStar = Dictionary(grouping: map.planets, by: { $0.starId })
        // Capas de profundidad (la cámara es ortográfica: alejar no cambia el tamaño). Al fondo, cinturones y cúmulos con sus
        // estructuras; delante, los discos de los planetas, que las tapan, y las estructuras de esos planetas.
        let tiltQ = simd_quatf(angle: tilt, axis: SIMD3(1, 0, 0))
        let towardCamera = tiltQ.inverse.act(SIMD3(0, 0, 1)) / zoom
        let fieldIds = Set(map.planets.filter { $0.isAsteroid }.map(\.id))
        var seen = Set<Int>()
        c.useTick &+= 1
        let tick = c.useTick
        for sys in map.systems {
            guard let star = starById[sys.starId] else { continue }
            let fields = fieldsByStar[sys.starId] ?? []
            let devs = devsByStar[sys.starId] ?? []
            if fields.isEmpty && devs.isEmpty {
                c.releaseSystem(sys.starId)
                continue
            }
            let p = camera.worldToScreen(SIMD2(star.x, star.y))
            let r = CGFloat(max(sys.boundaryRadius, 0.85) * zoom) + 60
            guard p.x + r > 0, p.x - r < size.width, p.y + r > 0, p.y - r < size.height else { continue }
            seen.insert(sys.starId)
            let sig = fields.map { "f\($0.id):\($0.isAntaranRelic)" }.joined()
            var entry = c.systems[sys.starId]
            if entry?.sig != sig {
                c.releaseSystem(sys.starId)
                let n = SCNNode()
                let lib = SystemObjectsLibrary.shared
                for f in fields {
                    let belt = lib.belt(radius: f.orbitDistance, seed: f.id)
                    belt.name = "cinturon"
                    n.addChildNode(belt)
                    if let h = f.isAntaranRelic ? lib.instance("AntaranRelic") : lib.asteroidCluster(seed: f.id) {
                        h.name = (f.isAntaranRelic ? "nodo:p" : "cumu:p") + "\(f.id)"
                        n.addChildNode(h)
                    }
                }
                for pl in planetsByStar[sys.starId] ?? [] where !fields.isEmpty && !pl.isAsteroid && !pl.isAntaranRelic {
                    let mask = lib.planetMask()
                    mask.name = "disc:p\(pl.id)"
                    n.addChildNode(mask)
                }
                c.world.addChildNode(n)
                entry = (n, sig, tick)
                c.systems[sys.starId] = entry
            } else if let existing = entry {
                c.systems[sys.starId] = (existing.node, existing.sig, tick)
            }
            guard let node = entry?.node else { continue }
            for (id, e) in c.estructuras where e.starId == sys.starId && !devs.contains(where: { $0.id == id }) {
                c.releaseNode(e.node)
                c.estructuras[id] = nil
            }
            for d in devs {
                let obra = ObraFX.shared.obra(d), sig = obra.map { "obra:\($0.prefab):\($0.buildingPrefab ?? "")" } ?? d.prefab
                if c.estructuras[d.id]?.sig != sig {
                    if let old = c.estructuras[d.id] { c.releaseNode(old.node) }
                    let o = obra.map { ObraNodo($0, lib: SystemObjectsLibrary.shared, haciaCamara: tiltQ.inverse) }
                    guard let s = o?.root ?? SystemObjectsLibrary.shared.instance(MapObjects.spriteName(d)) else { continue }
                    s.name = "nodo:\(d.nodeKind == "warpgate" ? "w" : "p")\(d.nodeId)"
                    node.addChildNode(s)
                    c.estructuras[d.id] = (sys.starId, sig, s, o)
                    // El andamio, las chispas, la onda y el modelo terminado aparecen después: se compilan antes, fuera del hilo principal
                    if let o { c.renderer.prepare([s, SystemObjectsLibrary.shared.pieza(MapObjects.modelName(o.dev.buildingPrefab ?? ""))].compactMap { $0 }) { _ in } }
                }
                c.estructuras[d.id]?.obra?.dev = d
            }
            node.isHidden = false
            node.simdPosition = SIMD3(Float(p.x), Float(size.height - p.y), 0)
            node.simdOrientation = tiltQ
            node.simdScale = SIMD3(repeating: zoom)
            // Cúmulos y estructuras en su nodo (órbita de GalaxyLayout.planetPosition o punto de salto)
            let ks = k / zoom
            for child in node.childNodes {
                guard let nm = child.name else { continue }
                if nm == "cinturon" { child.simdPosition = towardCamera * -4000; continue }
                guard let id = Int(nm.dropFirst(6)) else { continue }
                let kind = nm.prefix(4), isGate = nm.dropFirst(5).first == "w"
                let planet = isGate ? nil : map.planets.first { $0.id == id }
                let w: SIMD2<Float>?
                if isGate {
                    w = sys.warpgates.first { $0.id == id }.map { GalaxyLayout.warpgatePosition($0, star: star) }
                } else {
                    w = planet.map { GalaxyLayout.planetPosition($0, star: star, at: orbitT) }
                }
                guard let w else { continue }
                let at = SIMD3(w.x - star.x, 0, -(w.y - star.y))
                child.simdPosition = at + towardCamera * (kind == "disc" ? -2000 : !isGate && fieldIds.contains(id) ? -4000 : 0)
                if kind == "disc", let planet {
                    // El disco mira a la cámara, un pelo más chico que el globo para no morder su borde
                    child.simdOrientation = tiltQ.inverse * simd_quatf(angle: .pi / 2, axis: SIMD3(1, 0, 0))
                    child.simdScale = SIMD3(repeating: Float(GalaxyLayout.screenGlobeRadius(planet, zoom: zoom, ui: ui)) * 0.98 / zoom)
                } else if kind == "cumu" {
                    // Tamaño real, con un mínimo de zoom medio, y alargado a lo largo de la órbita
                    child.simdScale = SIMD3(repeating: max(zoom, 150 * Float(ui)) / zoom)
                    child.simdOrientation = simd_quatf(angle: atan2(at.x, at.z), axis: SIMD3(0, 1, 0))
                } else {
                    child.simdScale = SIMD3(repeating: ks)
                }
            }
        }
        for (id, e) in c.systems where !seen.contains(id) { e.node.isHidden = true }
        // Expulsión LRU de sistemas fuera de pantalla para acotar el número de SCNNode al desplazarse
        if c.systems.count > Coordinator.maxCachedSystems {
            let overflow = c.systems.count - Coordinator.maxCachedSystems
            let victims = c.systems
                .filter { !seen.contains($0.key) }
                .sorted { $0.value.lastUsed < $1.value.lastUsed }
                .prefix(overflow)
            for id in victims.map(\.key) { c.releaseSystem(id) }
        }
        SCNTransaction.commit()
        c.sync.update(v, camera: camera, visible: true)
    }
}
