import Foundation
import MetalKit
import QuartzCore
import simd

/// Dibuja la batalla: fondo, plano, naves, motores, efectos y marcas en una sola pasada con MSAA 4×, y después el brillo.
/// Todo corre en el hilo principal salvo la carga de modelos y del escenario.
@MainActor
final class TacticalRenderer: NSObject, MTKViewDelegate {
    nonisolated static let format = MTLPixelFormat.bgra8Unorm
    nonisolated static let depth = MTLPixelFormat.depth32Float
    nonisolated static let samples = 4

    let device: MTLDevice
    let queue: MTLCommandQueue
    let field: TacticalField
    let camera: TacticalCamera
    let marks: TacticalMarks
    var onTick: (Float) -> Float
    private(set) var effects: TacticalFX?
    /// Tiempos del último cuadro, en milisegundos.
    private(set) var cpuMs = 0.0
    private(set) var gpuMs = 0.0
    /// Bytes de GPU en texturas de naves y escenario.
    var textureBytes: Int { textures.bytes }
    /// Falso mientras faltan el fondo o las naves del comienzo.
    private(set) var isReady = false { didSet { marks.sceneReady = isReady } }

    private let manifest: [String: Any]
    private let textures: TacticalTextures
    private let loading = DispatchQueue(label: "tactico.carga", qos: .userInitiated)
    private var library: TacticalShipLibrary?
    private var backdrop: TacticalBackdrop?
    private var models: [String: TacticalModel] = [:]
    private var requested: Set<String> = []
    private var pending = 0
    private var shipPipes: [Int: MTLRenderPipelineState] = [:]
    private var extraPipes: [String: MTLRenderPipelineState] = [:]
    private let write, test: MTLDepthStencilState

    // Búferes que cambian en cada cuadro, por triplicado
    private let slots = 3
    private let gate = DispatchSemaphore(value: 3)
    private var turn = 0
    private var shipBuffers: [MTLBuffer] = [], pastBuffers: [MTLBuffer] = [], boneBuffers: [MTLBuffer] = [], markBuffers: [MTLBuffer] = []
    nonisolated private static let maxShips = 512, rows = 22, maxBones = 8192, maxMarks = 6000

    private var clock: Float = 0
    private var realClock: Float = 0
    private var last = CACurrentMediaTime()
    private var ships: [Int: Ship] = [:]
    private var freeRows = Array((0..<TacticalRenderer.maxShips).reversed())

    private var targets: (color: MTLTexture, depth: MTLTexture, scene: MTLTexture, bloom: [MTLTexture])?

    /// Lo que el dibujo recuerda de cada nave entre cuadros.
    private final class Ship {
        let model: TacticalModel
        let design: TacticalDesign
        let row: Int
        var matrix = matrix_identity_float4x4
        var pose = TacticalPose(p: .zero, yaw: 0, pitch: 0)
        var velocity = SIMD3<Float>()
        var turn: Float = 0, roll: Float = 0, engine: Float = 0, trail: Float = 0
        var warp: Float = 0, alpha: Float = 1, whole: Float = 1, damage: Float = 0
        var hidden = false, ours = false
        var past: [SIMD4<Float>] = []
        var sinceSample: Float = 0
        var bones: [simd_float4x4] = []
        var move: Float = 0, shot: Float = -1, seed: Float
        /// Segundos desde que estalló; nil si sigue viva.
        var dead: Float?
        var death: (time: Float, fade: Float, stop: Float, axis: SIMD3<Float>, speed: Float) = (0.5, 1, 1.5, SIMD3(1, 0, 0), 5)
        var tumble = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))

        init(model: TacticalModel, design: TacticalDesign, row: Int, id: Int) {
            self.model = model; self.design = design; self.row = row
            seed = Float((id &* 2_654_435_761) % 1000) / 1000
        }
        var sampleTime: Float { max(model.trails?.time ?? 1, 0.4) / Float(TacticalRenderer.rows - 3) }
        var clip: String? { ["shoot_A", "attack_A", "Attack"].first { model.clips[$0] != nil } }
        var last: String? { ["death", "Death"].first { model.clips[$0] != nil } }
    }

    init(device: MTLDevice, field: TacticalField, camera: TacticalCamera, marks: TacticalMarks, onTick: @escaping (Float) -> Float) throws {
        guard let q = device.makeCommandQueue() else { throw CocoaError(.featureUnsupported) }
        self.device = device
        queue = q
        self.field = field
        self.camera = camera
        self.marks = marks
        self.onTick = onTick
        manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: TacticalAssets.manifest))) as? [String: Any] ?? [:]
        textures = try TacticalTextures(device: device, queue: q)
        write = tacticalDepth(device, .lessEqual, true)
        test = tacticalDepth(device, .lessEqual, false)
        for _ in 0..<slots {
            shipBuffers.append(device.makeBuffer(length: Self.maxShips * MemoryLayout<TacticalShipU>.stride)!)
            pastBuffers.append(device.makeBuffer(length: Self.maxShips * Self.rows * 16)!)
            boneBuffers.append(device.makeBuffer(length: Self.maxBones * 64)!)
            markBuffers.append(device.makeBuffer(length: Self.maxMarks * MemoryLayout<Mark>.stride)!)
        }
        super.init()
        camera.configure(manifest["camera"] as? [String: Any] ?? [:], radius: field.setup.radius, playerSide: field.setup.playerSide)
        effects = try TacticalFX(device: device, field: field, color: Self.format, depth: Self.depth, samples: Self.samples)
        effects?.muzzle = { [weak self] id, to in self?.muzzle(id, to) }
        field.onFrame.append { [weak self] frame, gone in self?.ingest(frame, gone) }
        load()
    }

    // MARK: Carga

    private func load() {
        let place = field.setup.place, radius = field.setup.radius, textures = textures, manifest = manifest
        pending += 1
        loading.async {
            var pipes: [Int: MTLRenderPipelineState] = [:], extra: [String: MTLRenderPipelineState] = [:]
            var back: TacticalBackdrop?, library: TacticalShipLibrary?
            do {
                (pipes, extra) = try Self.pipelines(textures.device)
                library = try TacticalShipLibrary(textures: textures)
                back = try TacticalBackdrop(textures: textures, manifest: manifest, place: place, radius: radius, format: Self.format, depth: Self.depth, samples: Self.samples)
            } catch { fputs("[táctico] \(error)\n", stderr) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                (self.shipPipes, self.extraPipes, self.library, self.backdrop) = (pipes, extra, library, back)
                self.request()
                self.done()
            }
        }
    }

    /// Pide los modelos de los diseños que aún no tienen.
    private func request() {
        guard let library else { return }
        let names = Set(field.designs.values.compactMap { library.name(race: $0.race, model: $0.model) }).subtracting(requested)
        guard !names.isEmpty else { return }
        requested.formUnion(names)
        pending += 1
        loading.async {
            let found = library.load(Array(names))
            DispatchQueue.main.async { [weak self] in
                self?.models.merge(found) { a, _ in a }
                self?.done()
            }
        }
    }

    private func done() {
        pending -= 1
        if pending == 0 { isReady = true }
    }

    nonisolated private static func pipelines(_ device: MTLDevice) throws -> ([Int: MTLRenderPipelineState], [String: MTLRenderPipelineState]) {
        let lib = try device.makeLibrary(source: TacticalShaders.ships, options: nil)
        var keys: [(TacticalKind, Bool, Bool)] = (0..<10).map { (TacticalKind(rawValue: $0)!, false, false) }
        keys += [(.hull, true, false), (.crystal, true, false), (.hullAlpha, true, false), (.glass, true, false), (.toon, true, false),
                 (.hull, false, true), (.hull, true, true), (.toon, false, true), (.toon, true, true), (.toonAlpha, false, true)]
        nonisolated(unsafe) var out: [Int: MTLRenderPipelineState] = [:]
        let lock = NSLock()
        nonisolated(unsafe) var failure: Error?
        DispatchQueue.concurrentPerform(iterations: keys.count) { i in
            let (kind, fades, skinned) = keys[i], c = MTLFunctionConstantValues()
            var k = Int32(kind.rawValue), f = fades, s = skinned
            c.setConstantValue(&k, type: .int, index: 0); c.setConstantValue(&f, type: .bool, index: 1); c.setConstantValue(&s, type: .bool, index: 2)
            do {
                let p = try device.makeRenderPipelineState(descriptor: tacticalPipeline(lib, "shipV", "shipF", format: format, depth: depth, samples: samples,
                                                                                        blend: fades || kind.pass > 0, constants: c))
                lock.withLock { out[key(kind, fades, skinned)] = p }
            } catch { lock.withLock { failure = error } }
        }
        if let failure { throw failure }
        var extra: [String: MTLRenderPipelineState] = [:]
        for (n, v, f) in [("puffAdd", "puffV", "puffAdd"), ("puffAlpha", "puffV", "puffAlpha"), ("trail", "trailV", "puffAdd")] {
            extra[n] = try device.makeRenderPipelineState(descriptor: tacticalPipeline(lib, v, f, format: format, depth: depth, samples: samples, blend: true))
        }
        let post = try device.makeLibrary(source: TacticalShaders.post, options: nil)
        for f in ["brightF", "downF", "upF", "finalF"] {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = post.makeFunction(name: "fullV"); d.fragmentFunction = post.makeFunction(name: f)
            d.colorAttachments[0].pixelFormat = format
            if f == "upF" { d.colorAttachments[0].isBlendingEnabled = true; d.colorAttachments[0].destinationRGBBlendFactor = .one }
            extra[f] = try device.makeRenderPipelineState(descriptor: d)
        }
        return (out, extra)
    }

    nonisolated private static func key(_ kind: TacticalKind, _ fades: Bool, _ skinned: Bool) -> Int { kind.rawValue * 4 + (fades ? 2 : 0) + (skinned ? 1 : 0) }

    /// Parte de la resolución a la que se dibuja la escena.
    private(set) var detail: Float = 1
    private var load60 = 8.0, sinceDetail = 0

    // MARK: Cuadros del motor

    private func ingest(_ frame: TacticalFrame, _ gone: [Int: TacticalField.Object]) {
        if !frame.designs.isEmpty { request() }
        for c in frame.created { if let o = c.owner, c.isProjectile, let s = ships[o], s.model.skinned, s.shot < 0 { s.shot = 0 } }
        for r in frame.removed where gone[r.id]?.info.isVessel == true {
            guard let s = ships[r.id] else { continue }
            if r.reason == "destroyed" { kill(s) } else if s.dead == nil { drop(r.id) }
        }
    }

    private func drop(_ id: Int) { if let s = ships.removeValue(forKey: id) { freeRows.append(s.row) } }

    private func kill(_ s: Ship) {
        guard s.dead == nil else { return }
        s.dead = 0
        if let v = (manifest["ships"] as? [String: Any])?[s.model.name] as? [Any], v.count >= 6, let a = v[4] as? [NSNumber] {
            func n(_ i: Int) -> Float { (v[i] as? NSNumber)?.floatValue ?? 0 }
            // El eje viene en Unity: el giro cambia de sentido en X e Y
            let axis = SIMD3(-a[0].floatValue, -a[1].floatValue, a[2].floatValue)
            s.death = (n(1), max(n(2), 0.1), max(n(3), 0.1), simd_length(axis) > 0 ? simd_normalize(axis) : SIMD3(1, 0, 0), n(5))
        }
        if s.last != nil { s.death.time = max(s.death.time, 4); s.death.speed = 0 }
    }

    /// Cañón de la nave más cercano a ese punto.
    private func muzzle(_ id: Int, _ to: SIMD3<Float>) -> SIMD3<Float>? {
        guard let s = ships[id] else { return nil }
        var best: SIMD3<Float>?, least = Float.infinity
        for w in s.model.weapon {
            var p = SIMD4(w.p[0], w.p[1], w.p[2], 1)
            if let n = w.node, n < s.bones.count { p = s.bones[n].columns.3 }
            let q = s.matrix * p, d = simd_distance_squared(SIMD3(q.x, q.y, q.z), to)
            if d < least { least = d; best = SIMD3(q.x, q.y, q.z) }
        }
        return best ?? SIMD3(s.matrix.columns.3.x, s.matrix.columns.3.y, s.matrix.columns.3.z)
    }

    // MARK: Naves

    private func advance(_ dt: Float) {
        for (id, o) in field.objects where o.info.isVessel {
            guard let d = field.design(o) else { continue }
            let s: Ship
            if let known = ships[id] { s = known } else {
                guard let name = library?.name(race: d.race, model: d.model), let m = models[name], let row = freeRows.popLast() else { continue }
                s = Ship(model: m, design: d, row: row, id: id)
                s.pose = field.pose(o)
                s.damage = 1 - (o.ship?.hull ?? 1)
                ships[id] = s
            }
            if s.dead != nil { continue }
            let flags = o.ship?.flags ?? []
            if flags.contains(.destroyed) { kill(s); continue }
            s.ours = field.isOurs(o)
            s.hidden = !field.isVisible(o)
            let pose = field.pose(o), ease = 1 - exp(-6 * dt)
            if dt > 0 {
                let v = (pose.p - s.pose.p) / dt, jump = simd_length(v) > 60
                if jump { s.past.removeAll() } else { s.velocity += (v - s.velocity) * min(1, dt * 8) }
                let rate = remainder(pose.yaw - s.pose.yaw, 2 * .pi) / dt
                s.turn += (max(-3, min(3, rate)) - s.turn) * min(1, dt * 6)
                // El original inclina 60° por rad/s hasta 45°, con un segundo de inercia
                let bank = s.model.skinned || d.structure ? 0 : max(-45, min(45, -s.turn * 60)) * .pi / 180
                s.roll = (s.roll + bank * dt) / (1 + dt)
                let moving = simd_length(s.velocity) > max(0.12, d.maxSpeed * 0.08)
                s.engine += ((moving ? 1 : 0) - s.engine) * min(1, dt * 3)
                s.trail += ((moving && !jump ? 1 : 0) - s.trail) * min(1, dt * 1.5)
                s.warp += ((flags.contains(.ftl) ? 1 : 0) - s.warp) * min(1, dt * 9)
            }
            s.damage += (1 - (o.ship?.hull ?? 1) - s.damage) * (dt > 0 ? ease : 0)
            s.alpha += ((flags.contains(.concealed) ? 0.4 : 1) - s.alpha) * (dt > 0 ? min(1, dt * 2.6) : 0)
            s.pose = pose
        }
        for (id, s) in ships {
            if let age = s.dead {
                let now = age + dt
                s.dead = now
                let push = max(0, 1 - now / s.death.stop)
                s.pose.p += s.velocity * push * dt
                s.tumble = s.tumble * simd_quatf(angle: s.death.speed * dt * .pi / 180, axis: s.death.axis)
                s.engine *= max(0, 1 - dt * 6)
                s.trail *= max(0, 1 - dt * 1.5)
                s.damage = min(1, s.damage + dt * 2)
                s.whole = max(0, 1 - max(0, now - s.death.time) / s.death.fade)
                if s.whole <= 0 { drop(id); continue }
            }
            record(s, dt)
            animate(s, dt)
            place(s)
        }
    }

    private func place(_ s: Ship) {
        let k = s.design.visualScale, w = s.warp * s.warp
        var m = simd_float4x4(s.pose.rotation * simd_quatf(angle: s.roll, axis: SIMD3(1, 0, 0)) * s.tumble)
        m.columns.0 *= k * (1 + w * 7); m.columns.1 *= k * (1 - w * 0.93); m.columns.2 *= k * (1 - w * 0.93)
        m.columns.3 = SIMD4(s.pose.p, 1)
        s.matrix = m
    }

    /// Historia de posiciones para la estela: la primera fila es la de ahora.
    private func record(_ s: Ship, _ dt: Float) {
        let now = SIMD4(s.pose.p, s.pose.yaw)
        if s.past.count != Self.rows { s.past = Array(repeating: now, count: Self.rows); s.sinceSample = 0 }
        s.past[0] = now
        s.sinceSample += dt
        while s.sinceSample >= s.sampleTime {
            s.sinceSample -= s.sampleTime
            s.past.removeLast()
            s.past.insert(now, at: 0)
        }
    }

    private func animate(_ s: Ship, _ dt: Float) {
        guard s.model.skinned else { return }
        let t = clock + s.seed * 7, c = s.model.clips
        if let age = s.dead, let d = s.last {
            s.bones = s.model.pose([(d, age, 1)], time: t)
            return
        }
        s.move += (s.engine - s.move) * min(1, dt * 2)
        let side = min(1, abs(s.turn) * 2)
        var layers: [(clip: String, time: Float, weight: Float)] = [(c["idle_A"] != nil ? "idle_A" : "Idle", t, 1)]
        if c["Move_Fwd"] != nil { layers.append(("Move_Fwd", t, s.move * (1 - side * 0.6) * 2)) }
        let turn = s.turn > 0 ? "Turn_Left" : c["Turn_Right"] != nil ? "Turn_Right" : "idle_TurnRight"
        if c[turn] != nil { layers.append((turn, t, side * 2)) }
        if s.shot >= 0, let name = s.clip, let clip = c[name] {
            let k = min(s.shot / 0.25, (clip.duration - s.shot) / 0.35, 1)
            layers.append((name, s.shot, max(0, k) * 12))
            s.shot += dt
            if s.shot >= clip.duration { s.shot = -1 }
        }
        s.bones = s.model.pose(layers, time: t)
    }

    // MARK: Marcas

    private struct Mark { var x, y, z, kind: Float; var q: SIMD2<Float>; var dash: SIMD2<Float>; var c: SIMD4<Float> }
    private static let accent = SIMD3<Float>(0.086, 0.973, 0.847), danger = SIMD3<Float>(1, 0.42, 0.39)

    private func mark(_ out: inout [Mark], _ p: SIMD3<Float>, _ kind: Float, _ q: SIMD2<Float>, _ dash: SIMD2<Float> = .zero, _ c: SIMD4<Float>) {
        out.append(Mark(x: p.x, y: p.y, z: p.z, kind: kind, q: q, dash: dash, c: c))
    }
    /// Unidades del mundo que mide un punto de pantalla a esa distancia.
    private func unit(_ p: SIMD3<Float>) -> Float {
        max(simd_dot(p - camera.eye, SIMD3(-camera.view.transpose.columns.2.x, -camera.view.transpose.columns.2.y, -camera.view.transpose.columns.2.z)), 0.5)
            * 2 * tan(camera.fov / 2) / camera.viewport.y
    }
    private func line(_ out: inout [Mark], _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ width: Float, _ c: SIMD4<Float>, dashed: Bool = false, from: Float = 0) {
        let side = simd_cross(b - a, camera.eye - (a + b) / 2), n = simd_length(side)
        guard n > 1e-5 else { return }
        let u = side / n, wa = unit(a) * width * 0.9, wb = unit(b) * width * 0.9, k: Float = dashed ? 3 : 2
        let end = from + simd_distance(a, b) / (13 * unit((a + b) / 2))
        let v: [(SIMD3<Float>, SIMD2<Float>)] = [(a - u * wa, SIMD2(from, -1)), (a + u * wa, SIMD2(from, 1)), (b - u * wb, SIMD2(end, -1)), (b + u * wb, SIMD2(end, 1))]
        for i in [0, 1, 2, 2, 1, 3] { mark(&out, v[i].0, k, v[i].1, .zero, c) }
    }
    private func disc(_ out: inout [Mark], _ p: SIMD3<Float>, _ r: Float, _ width: Float, fill: Float, _ c: SIMD4<Float>) {
        let e = r * 1.06, dash = SIMD2(min(width * unit(p) / r, 1), fill)
        for (x, z) in [(-1, -1), (1, -1), (-1, 1), (-1, 1), (1, -1), (1, 1)] as [(Float, Float)] { mark(&out, p + SIMD3(x * e, 0, z * e), 1, SIMD2(x, z) * 1.06, dash, c) }
    }

    /// Lo que va bajo las naves y lo que va encima, en ese orden.
    private func buildMarks() -> (under: [Mark], over: [Mark]) {
        var under: [Mark] = [], over: [Mark] = []
        func ground(_ p: SIMD3<Float>) -> SIMD3<Float> { SIMD3(p.x, 0, p.z) }
        for l in marks.lines where l.points.count > 1 {
            let c = SIMD4(l.attack ? Self.danger : Self.accent, l.dimmed ? 0.45 : 0.95)
            var run: Float = 0
            for (a, b) in zip(l.points, l.points.dropFirst()) { line(&under, a, b, 1.8, c, from: run); run += simd_distance(a, b) }
            if let e = l.points.last, !l.attack { disc(&under, ground(e), 6 * unit(e), 1.8, fill: 0.15, c) }
        }
        func ring(_ id: Int, _ strength: Float, _ fill: Float) {
            guard let s = ships[id], s.dead == nil, !s.hidden else { return }
            let r = max(s.model.radius * s.design.visualScale * 1.04, 7 * unit(s.pose.p)), c = s.ours ? Self.accent : Self.danger
            disc(&under, ground(s.pose.p), r, 1.6, fill: fill, SIMD4(c, strength))
            if abs(s.pose.p.y) > 0.4 { line(&under, ground(s.pose.p), s.pose.p, 1, SIMD4(c, strength * 0.7)) }
        }
        for id in marks.selected { ring(id, 1, 0.10) }
        if let h = marks.hovered, !marks.selected.contains(h) { ring(h, 0.55, 0.05) }
        let v = camera.view.transpose, right = SIMD3(v.columns.0.x, v.columns.0.y, v.columns.0.z), up = SIMD3(v.columns.1.x, v.columns.1.y, v.columns.1.z)
        for id in marks.targets {
            guard let s = ships[id], s.dead == nil, !s.hidden else { continue }
            let p = s.pose.p, u = unit(p), h = max(s.model.radius * s.design.visualScale * 0.8, 15 * u), leg = max(h * 0.32, 7 * u), c = SIMD4(Self.danger, 1)
            for (x, y) in [(-1, -1), (1, -1), (-1, 1), (1, 1)] as [(Float, Float)] {
                let k = p + right * h * x + up * h * y
                line(&over, k, k - right * leg * x, 2, c)
                line(&over, k, k - up * leg * y, 2, c)
            }
        }
        if let a = marks.aim {
            let c = a.valid ? SIMD3<Float>(1, 1, 1) : Self.danger
            if a.range > 0 {
                let n = 96, from = ground(a.from), step = 2 * Float.pi / Float(n)
                var run: Float = 0
                for i in 0..<n {
                    let p = from + SIMD3(cos(Float(i) * step), 0, sin(Float(i) * step)) * a.range, q = from + SIMD3(cos(Float(i + 1) * step), 0, sin(Float(i + 1) * step)) * a.range
                    line(&under, p, q, 1.5, SIMD4(c, 0.55), dashed: true, from: run)
                    run += simd_distance(p, q) / (13 * unit((p + q) / 2))
                }
            }
            disc(&over, ground(a.at), max(a.area, 5 * unit(a.at)), 2, fill: 0.20, SIMD4(c, 0.95))
        }
        return (under, over)
    }

    // MARK: Cuadro

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime(), dt = Float(min(now - last, 0.1))
        last = now
        camera.viewport = SIMD2(Float(max(view.bounds.width, 1)), Float(max(view.bounds.height, 1)))
        frame(dt) { view.currentDrawable.map { ($0.texture, $0) } }
    }

    /// Un cuadro completo. `target` se pide al final, para no retener la pantalla mientras se calcula.
    func frame(_ dt: Float, target: () -> (MTLTexture, MTLDrawable?)?) {
        let begin = CACurrentMediaTime()
        let battle = onTick(dt)
        clock += battle
        realClock += dt
        camera.update(dt)
        advance(battle)
        limitCamera()
        if isReady { effects?.update(battle, camera: camera) }
        guard isReady, let out = target() else { return }
        render(to: out.0, drawable: out.1, detail: detail)
        cpuMs = (CACurrentMediaTime() - begin) * 1000
    }

    /// La captura del arnés: el mismo cuadro a resolución completa, sin hacer avanzar la batalla.
    func renderOffscreen(_ view: MTKView, scale: CGFloat, colorSpace: CGColorSpace) -> CGImage? {
        let w = Int(view.bounds.width * scale), h = Int(view.bounds.height * scale)
        guard isReady, w > 0, h > 0 else { return nil }
        camera.viewport = SIMD2(Float(view.bounds.width), Float(view.bounds.height))
        camera.update(0)
        advance(0)
        effects?.update(0, camera: camera)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.format, width: w, height: h, mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = .shared
        guard let out = device.makeTexture(descriptor: d) else { return nil }
        render(to: out, drawable: nil, detail: 1)?.waitUntilCompleted()
        var px = [UInt8](repeating: 0, count: w * h * 4)
        out.getBytes(&px, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: colorSpace,
                         bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage()
    }

    @discardableResult
    private func render(to out: MTLTexture, drawable: MTLDrawable?, detail: Float) -> MTLCommandBuffer? {
        gate.wait()
        turn = (turn + 1) % slots
        guard let cb = queue.makeCommandBuffer(), let t = sized(Int(Float(out.width) * detail), Int(Float(out.height) * detail)) else { gate.signal(); return nil }
        let gate = gate
        cb.addCompletedHandler { [weak self] cb in
            gate.signal()
            let ms = (cb.gpuEndTime - cb.gpuStartTime) * 1000
            if let e = cb.error { fputs("[táctico] \(e)\n", stderr) }
            DispatchQueue.main.async { self?.measured(ms) }
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = t.color
        pass.colorAttachments[0].resolveTexture = t.scene
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = t.depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        if let e = cb.makeRenderCommandEncoder(descriptor: pass) { scene(e, t.scene.width, t.scene.height); e.endEncoding() }
        post(cb, t, out)
        if let d = drawable { cb.present(d) }
        cb.commit()
        return cb
    }

    /// Si la tarjeta no alcanza los 60 cuadros, la escena se dibuja más chica y se agranda al final; vuelve a subir cuando sobra tiempo.
    private func measured(_ ms: Double) {
        gpuMs = ms
        load60 += (min(ms, 40) - load60) * 0.05
        sinceDetail += 1
        guard sinceDetail > 45 else { return }
        if load60 > 14, detail > 0.6 { detail = max(0.6, detail - 0.13) }
        else if detail < 1, load60 * Double(pow(min(1, detail + 0.13) / detail, 2)) < 9, sinceDetail > 180 { detail = min(1, detail + 0.13) }
        else { return }
        sinceDetail = 0
        load60 = 10
    }

    /// Sobre una nave grande, la cámara se detiene antes de meterse en el casco.
    private func limitCamera() {
        var near: Float = 6
        for s in ships.values where s.dead == nil && !s.hidden {
            let r = s.model.radius * s.design.visualScale
            if r > 4, simd_distance(SIMD3(s.pose.p.x, 0, s.pose.p.z), camera.focus) < r { near = max(near, r * 1.5 + abs(s.pose.p.y)) }
        }
        camera.nearLimit = near
    }

    private struct Batch { let model: TacticalModel; var start = 0, solid = 0, fading = 0; var ids: [Ship] = [] }

    private func scene(_ e: MTLRenderCommandEncoder, _ width: Int, _ height: Int) {
        var u = TacticalSceneU()
        u.vp = camera.viewProjection
        let v = camera.view.transpose, t = tan(camera.fov / 2)
        u.right = SIMD4(v.columns.0.x, v.columns.0.y, v.columns.0.z, t * camera.viewport.x / camera.viewport.y)
        u.up = SIMD4(v.columns.1.x, v.columns.1.y, v.columns.1.z, t)
        u.ahead = SIMD4(-v.columns.2.x, -v.columns.2.y, -v.columns.2.z, 0)
        u.eye = SIMD4(camera.eye, 1)
        if let b = backdrop {
            u.ambient = b.ambient
            withUnsafeMutableBytes(of: &u.lightDir) { p in for (i, l) in b.lights.prefix(4).enumerated() { p.bindMemory(to: SIMD4<Float>.self)[i] = l.dir } }
            withUnsafeMutableBytes(of: &u.lightColor) { p in for (i, l) in b.lights.prefix(4).enumerated() { p.bindMemory(to: SIMD4<Float>.self)[i] = l.color } }
        }
        u.time = SIMD4(clock, realClock, Float(width), Float(height))
        let size = MemoryLayout<TacticalSceneU>.stride

        e.setFrontFacing(.counterClockwise)
        backdrop?.draw(e, scene: &u)
        backdrop?.drawGrid(e)
        let m = buildMarks(), under = min(m.under.count, Self.maxMarks), over = min(m.over.count, Self.maxMarks - under), buffer = markBuffers[turn]
        m.under.withUnsafeBytes { if let p = $0.baseAddress { memcpy(buffer.contents(), p, under * MemoryLayout<Mark>.stride) } }
        m.over.withUnsafeBytes { if let p = $0.baseAddress { memcpy(buffer.contents() + under * MemoryLayout<Mark>.stride, p, over * MemoryLayout<Mark>.stride) } }
        backdrop?.drawMarks(e, buffer, offset: 0, start: 0, count: under)
        backdrop?.drawRocks(e, field: field, time: clock)
        drawShips(e)
        effects?.draw(e, camera: camera)
        e.setVertexBytes(&u, length: size, index: 1)
        e.setFragmentBytes(&u, length: size, index: 1)
        backdrop?.drawAir(e, camera: camera)
        backdrop?.drawMarks(e, buffer, offset: 0, start: under, count: over)
    }

    private func drawShips(_ e: MTLRenderCommandEncoder) {
        // Fuera de la pantalla no se dibuja; el margen cubre la estela
        let m = camera.viewProjection.transpose
        let planes = [m.columns.3 + m.columns.0, m.columns.3 - m.columns.0, m.columns.3 + m.columns.1, m.columns.3 - m.columns.1].map { $0 / simd_length(SIMD3($0.x, $0.y, $0.z)) }
        var batches: [String: Batch] = [:]
        for s in ships.values.sorted(by: { $0.row < $1.row }) where !s.hidden {
            let r = s.model.radius * s.design.visualScale * (1 + 7 * s.warp) + 5, p = SIMD4(s.pose.p, 1)
            if planes.contains(where: { simd_dot($0, p) < -r }) { continue }
            batches[s.model.name, default: Batch(model: s.model)].ids.append(s)
        }
        let out = shipBuffers[turn].contents().bindMemory(to: TacticalShipU.self, capacity: Self.maxShips)
        let past = pastBuffers[turn].contents()
        let marked = marked
        var n = 0
        var list: [Batch] = []
        for (_, b) in batches.sorted(by: { $0.key < $1.key }) {
            var b = b
            func fades(_ s: Ship) -> Bool { s.whole < 1 || s.alpha < 0.99 || s.warp > 0.02 }
            b.ids = b.ids.filter { !fades($0) } + b.ids.filter(fades)
            b.start = n
            b.solid = b.ids.filter { !fades($0) }.count
            b.fading = b.ids.count - b.solid
            for s in b.ids {
                var u = TacticalShipU()
                u.m = s.matrix
                let d = s.design.decal ?? 0
                u.decal = SIMD4(d == 0 ? 1 : 0, d == 1 ? 1 : 0, d == 2 ? 1 : 0, d == 3 ? 1 : 0)
                u.state = SIMD4(max(0, s.damage), s.whole, s.alpha * (1 - s.warp), s.seed)
                if s.dead == nil {
                    // `row` identifica a la nave en las marcas sin buscar en diccionarios
                    if marked.targets.contains(s.row) { u.rim = SIMD4(Self.danger, 0.8) }
                    else if marked.selected.contains(s.row) { u.rim = SIMD4(Self.accent, 0.7) }
                    else if marked.hovered == s.row { u.rim = SIMD4(s.ours ? Self.accent : Self.danger, 0.9) }
                    else if s.alpha < 0.99 { u.rim = SIMD4(0.45, 0.8, 1, 2 * (1 - s.alpha)) }   // camuflada
                }
                u.extra = SIMD4(min(1, s.warp * 1.2), s.engine * (1 - s.warp), s.trail * (1 - s.warp), Float(s.row))
                out[n] = u
                s.past.withUnsafeBytes { _ = memcpy(past + s.row * Self.rows * 16, $0.baseAddress!, Self.rows * 16) }
                n += 1
            }
            list.append(b)
        }
        guard !list.isEmpty else { return }

        let ships = shipBuffers[turn], stride = MemoryLayout<TacticalShipU>.stride
        let palettes = boneBuffers[turn].contents().bindMemory(to: simd_float4x4.self, capacity: Self.maxBones)
        var used = 0, moving: [String: [simd_float4x4]] = [:]
        for b in list where b.model.restless && !b.model.skinned {
            moving[b.model.name] = b.model.pose(b.model.clips["loop"] != nil ? [("loop", clock, 1)] : [], time: clock)
        }
        for pass in 0..<3 {
            e.setDepthStencilState(pass == 0 ? write : test)
            for b in list {
                let world = moving[b.model.name] ?? b.model.still
                for part in b.model.parts where part.kind.pass == pass {
                    e.setCullMode(pass == 2 || part.kind == .hullAlpha ? .none : part.mirrored ? .front : .back)
                    if part.kind == .hullAlpha { e.setDepthStencilState(write) }
                    e.setVertexBuffer(part.vertices, offset: 0, index: 0)
                    e.setFragmentBuffer(part.material, offset: 0, index: 3)
                    e.setFragmentTextures(part.textures, range: 0..<13)
                    func go(_ start: Int, _ count: Int, _ fades: Bool) {
                        guard count > 0, let p = shipPipes[Self.key(part.kind, fades, part.skin != nil)] ?? shipPipes[Self.key(part.kind, false, part.skin != nil)] else { return }
                        e.setRenderPipelineState(p)
                        e.setVertexBuffer(ships, offset: start * stride, index: 2)
                        e.setFragmentBuffer(ships, offset: start * stride, index: 2)
                        e.drawIndexedPrimitives(type: .triangle, indexCount: part.count, indexType: part.type, indexBuffer: part.indices, indexBufferOffset: 0, instanceCount: count)
                    }
                    if let skin = part.skin {   // cada animal lleva su propia pose
                        e.setVertexBuffer(skin.weights, offset: 0, index: 4)
                        for (k, s) in b.ids.enumerated() where used + skin.bones.count <= Self.maxBones && !s.bones.isEmpty {
                            for (j, bone) in skin.bones.enumerated() { palettes[used + j] = s.bones[bone] * skin.bind[j] }
                            e.setVertexBuffer(boneBuffers[turn], offset: used * 64, index: 5)
                            used += skin.bones.count
                            var node = Self.node(matrix_identity_float4x4)
                            e.setVertexBytes(&node, length: MemoryLayout.stride(ofValue: node), index: 3)
                            go(b.start + k, 1, k >= b.solid)
                        }
                    } else {
                        var node = Self.node(world[part.node])
                        e.setVertexBytes(&node, length: MemoryLayout.stride(ofValue: node), index: 3)
                        go(b.start, b.solid, false)
                        go(b.start + b.solid, b.fading, true)
                    }
                }
            }
        }
        // Motores y estelas
        e.setDepthStencilState(test)
        e.setCullMode(.none)
        for b in list {
            e.setVertexBuffer(ships, offset: b.start * stride, index: 2)
            if let t = b.model.trails, let p = extraPipes["trail"] {
                e.setRenderPipelineState(p)
                e.setVertexBuffer(t.table, offset: 0, index: 3)
                e.setVertexBuffer(pastBuffers[turn], offset: 0, index: 4)
                e.setFragmentTexture(t.texture, index: 0)
                for (k, s) in b.ids.enumerated() where s.trail > 0.02 {
                    var info = SIMD4(Float(t.count), Float(Self.rows), s.sampleTime, s.sinceSample)
                    e.setVertexBufferOffset((b.start + k) * stride, index: 2)
                    e.setVertexBytes(&info, length: 16, index: 5)
                    e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: Self.rows * 2, instanceCount: t.count)
                }
                e.setVertexBufferOffset(b.start * stride, index: 2)
            }
            for g in b.model.puffs {
                guard let p = extraPipes[g.additive ? "puffAdd" : "puffAlpha"] else { continue }
                var count = UInt32(g.count)
                e.setRenderPipelineState(p)
                e.setVertexBuffer(g.table, offset: 0, index: 3)
                e.setVertexBuffer(g.curves, offset: 0, index: 4)
                e.setVertexBytes(&count, length: 4, index: 5)
                e.setFragmentTexture(g.texture, index: 0)
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: g.count * b.ids.count)
            }
        }
    }

    /// Las marcas, por fila de nave.
    private var marked: (selected: Set<Int>, targets: Set<Int>, hovered: Int?) {
        (Set(marks.selected.compactMap { ships[$0]?.row }), Set(marks.targets.compactMap { ships[$0]?.row }), marks.hovered.flatMap { ships[$0]?.row })
    }

    private struct NodeU { var m: simd_float4x4; var a, b, c: SIMD4<Float> }
    private static func node(_ m: simd_float4x4) -> NodeU {
        let k = simd_float3x3(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z), SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z), SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z)).inverse.transpose
        return NodeU(m: m, a: SIMD4(k.columns.0, 0), b: SIMD4(k.columns.1, 0), c: SIMD4(k.columns.2, 0))
    }

    // MARK: Destinos y brillo

    private func sized(_ w: Int, _ h: Int) -> (color: MTLTexture, depth: MTLTexture, scene: MTLTexture, bloom: [MTLTexture])? {
        if let t = targets, t.scene.width == w, t.scene.height == h { return t }
        func make(_ f: MTLPixelFormat, _ w: Int, _ h: Int, samples: Int = 1) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: max(w, 1), height: max(h, 1), mipmapped: false)
            d.usage = samples > 1 ? .renderTarget : [.renderTarget, .shaderRead]
            d.storageMode = .private
            if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples; if device.supportsFamily(.apple1) { d.storageMode = .memoryless } }
            return device.makeTexture(descriptor: d)
        }
        guard let c = make(Self.format, w, h, samples: Self.samples), let z = make(Self.depth, w, h, samples: Self.samples), let s = make(Self.format, w, h) else { return nil }
        targets = (c, z, s, (2...5).compactMap { make(Self.format, w >> $0, h >> $0) })
        return targets
    }

    private func post(_ cb: MTLCommandBuffer, _ t: (color: MTLTexture, depth: MTLTexture, scene: MTLTexture, bloom: [MTLTexture]), _ out: MTLTexture) {
        // Umbral, fuerza del brillo y viñeta
        var k = SIMD4<Float>(0.62, 0.55, 0.32, 0)
        func run(_ name: String, from: [MTLTexture], to: MTLTexture, keep: Bool = false) {
            let p = MTLRenderPassDescriptor()
            p.colorAttachments[0].texture = to
            p.colorAttachments[0].loadAction = keep ? .load : .dontCare
            p.colorAttachments[0].storeAction = .store
            guard let pipe = extraPipes[name], let e = cb.makeRenderCommandEncoder(descriptor: p) else { return }
            e.setRenderPipelineState(pipe)
            e.setFragmentTextures(from, range: 0..<from.count)
            e.setFragmentBytes(&k, length: 16, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
        let b = t.bloom
        run("brightF", from: [t.scene], to: b[0])
        for i in 1..<b.count { run("downF", from: [b[i - 1]], to: b[i]) }
        for i in stride(from: b.count - 1, to: 0, by: -1) { run("upF", from: [b[i]], to: b[i - 1], keep: true) }
        run("finalF", from: [t.scene, b[0]], to: out)
    }
}
