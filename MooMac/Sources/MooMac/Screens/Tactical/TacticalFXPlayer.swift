import Metal
import simd

// MARK: - Reproductor de efectos
//
// Una `FXInstance` es un efecto de fx.json sonando en un lugar que puede moverse. Cada cuadro emite lo que toca y se copia lo vivo al
// búfer, en orden de cola; el movimiento de las partículas lo calcula el shader.

struct FXPlace {
    var p = SIMD3<Float>()
    var q = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    var s = SIMD3<Float>(repeating: 1)

    func child(_ t: SIMD3<Float>, _ r: simd_quatf, _ k: SIMD3<Float>) -> FXPlace { FXPlace(p: p + q.act(s * t), q: q * r, s: s * k) }
    static func == (a: FXPlace, b: FXPlace) -> Bool { a.p == b.p && a.q.vector == b.q.vector && a.s == b.s }
}

final class FXInstance {
    struct Emitter {
        var slot: Int
        var clock: Float
        var debt: Float = 0
        var particles: ContiguousArray<FXParticle> = []
        var death: Float = -1          // último nacido en morir
        var sweep: Float = 0
    }
    struct TrailPoint { var p: SIMD3<Float>; var t: Float }

    let def: FXEffectDef
    let start: Float
    var place: FXPlace
    /// Escudos: el efecto va dentro de una elipsoide (giro de la nave y diámetros), antes de su propio giro.
    var hull: (q: simd_quatf, size: SIMD3<Float>)?
    /// Extremos y anchura de la línea del efecto (rayos y disparos).
    var line: (a: SIMD3<Float>, b: SIMD3<Float>, width: SIMD2<Float>?)?
    var opacity: Float = 1
    /// Opacidad solo de líneas, estelas y mallas: se apaga antes que las partículas.
    var solid: Float = 1
    var solidFade: Float = 0
    var hidden = false
    private(set) var stopped = false
    /// Hora en que se quita aunque le quede algo.
    var end: Float
    fileprivate(set) var emitters: [Emitter]
    fileprivate var world: [FXPlace] = []
    fileprivate var previous: [FXPlace] = []
    fileprivate var placed: FXPlace?
    fileprivate var trails: [[TrailPoint]]
    fileprivate(set) var finished = false

    fileprivate init(_ def: FXEffectDef, at place: FXPlace, now: Float, slots: [Int]) {
        self.def = def; self.place = place; start = now
        end = .infinity
        emitters = zip(def.emitters, slots).map { Emitter(slot: $1, clock: $0.prewarm ? -$0.life.most : -$0.delay) }
        trails = def.nodes.map { _ in [] }
    }

    /// Deja de emitir; las mallas se apagan en `fade` segundos y lo ya emitido termina solo, a más tardar en el `ttl` del efecto.
    func stop(_ now: Float, fade: Float = 0.12) {
        guard !stopped else { return }
        stopped = true
        solidFade = 1 / max(fade, 0.01)
        end = min(end, now + max(def.ttl ?? 6, fade))
    }
}

@MainActor
final class FXPlayer {
    let library: FXLibrary
    private(set) var time: Float = 0
    private(set) var instances: [FXInstance] = []
    /// Reparte las emisiones de alto ritmo cuando la cámara está lejos (1 = todas).
    var density: Float = 1
    private(set) var liveParticles = 0
    /// Pantallas llenas que ocupan las nubes grandes (varios agujeros negros juntos), a ojo; pasadas 12 se emiten menos.
    private(set) var coverage: Float = 0
    private(set) var drawCalls = 0

    private let device: MTLDevice
    /// Por forma (Kind) y mezcla de material.
    private var pipes: [Int: MTLRenderPipelineState] = [:]
    private let live: MTLRenderPipelineState
    /// Lo que la tarjeta calcula de cada partícula en este cuadro (64 bytes); no lo lee la CPU.
    private var states: MTLBuffer?
    /// Dos triángulos por partícula. Una sola lista larga le cuesta a la tarjeta mucho menos que miles de copias de cuatro vértices.
    private var corners: MTLBuffer?
    private let depth: MTLDepthStencilState
    private var random = FXRandom(state: 0x9E3779B97F4A7C15)
    private var freeSlots: [Int] = [], slotCount = 0
    private var ring: [[MTLBuffer?]] = Array(repeating: [nil, nil, nil, nil], count: 4), turn = 0

    init(device: MTLDevice, color: MTLPixelFormat, depth depthFormat: MTLPixelFormat, samples: Int) throws {
        self.device = device
        library = try FXLibrary(device: device)
        let code = try device.makeLibrary(source: tacticalFXSource, options: nil)
        func pipeline(_ vertex: String, _ kind: FXMaterialInfo.Kind) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor(), chosen = MTLFunctionConstantValues()
            var k = Int32(kind.rawValue)
            chosen.setConstantValue(&k, type: .int, index: 0)
            d.vertexFunction = code.makeFunction(name: vertex); d.fragmentFunction = try code.makeFunction(name: "fx_fragment", constantValues: chosen)
            d.rasterSampleCount = samples; d.depthAttachmentPixelFormat = depthFormat
            if depthFormat == .depth32Float_stencil8 { d.stencilAttachmentPixelFormat = depthFormat }
            let c = d.colorAttachments[0]!
            c.pixelFormat = color; c.isBlendingEnabled = true
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
            return try device.makeRenderPipelineState(descriptor: d)
        }
        for (shape, name) in ["fx_quad", "fx_shard", "fx_mesh", "fx_ribbon"].enumerated() {
            for kind in library.used(shape) { pipes[shape << 8 | Int(kind.rawValue)] = try pipeline(name, kind) }
        }
        let l = MTLRenderPipelineDescriptor()
        l.vertexFunction = code.makeFunction(name: "fx_live"); l.isRasterizationEnabled = false
        l.rasterSampleCount = samples; l.depthAttachmentPixelFormat = depthFormat; l.colorAttachments[0].pixelFormat = color
        live = try device.makeRenderPipelineState(descriptor: l)
        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = .lessEqual; d.isDepthWriteEnabled = false
        guard let s = device.makeDepthStencilState(descriptor: d) else { throw CocoaError(.featureUnsupported) }
        depth = s
    }

    /// nil si el efecto no existe (varias armas dejan casilleros vacíos).
    @discardableResult
    func play(_ name: String?, at place: FXPlace) -> FXInstance? {
        guard let name, let def = library.effects[name] else { return nil }
        let slots = def.emitters.map { _ -> Int in
            if let s = freeSlots.popLast() { return s }
            slotCount += 1
            return slotCount - 1
        }
        let i = FXInstance(def, at: place, now: time, slots: slots)
        if let e = def.emission { i.end = time + min(def.ttl ?? e, e + 0.1) }
        locate(i)   // en pausa se dibuja sin pasar por `update`
        instances.append(i)
        return i
    }

    func removeAll() {
        for i in instances { i.finished = true; freeSlots += i.emitters.map(\.slot) }
        instances = []
    }

    // MARK: Avance

    func update(_ dt: Float) {
        guard dt > 0 else { return }
        time += dt
        liveParticles = 0
        for i in instances { advance(i, dt) }
        instances.removeAll { i in
            guard i.finished else { return false }
            freeSlots += i.emitters.map(\.slot)
            return true
        }
    }

    private func locate(_ i: FXInstance) {
        if let p = i.placed, p == i.place, !i.def.spins, i.hull == nil { i.previous = i.world; return }
        let age = time - i.start
        i.previous = i.world
        var w: [FXPlace] = []
        w.reserveCapacity(i.def.nodes.count)
        for n in i.def.nodes {
            let q = n.spin.map { n.q * simd_quatf(angle: $0.1 * age, axis: $0.0) } ?? n.q
            w.append((n.parent < 0 ? i.place : w[n.parent]).child(n.t, q, n.s))
        }
        i.world = w
        if i.previous.isEmpty { i.previous = w }
        i.placed = i.place
    }

    private func advance(_ i: FXInstance, _ dt: Float) {
        locate(i)
        var alive = false
        for e in i.def.emitters.indices {
            let d = i.def.emitters[e]
            if !d.isChild && !i.stopped { emit(i, e, d, dt) }
            i.emitters[e].clock += dt
            if i.emitters[e].death > time { alive = true }
            else if !i.emitters[e].particles.isEmpty { i.emitters[e].particles.removeAll(keepingCapacity: true) }
            if !i.emitters[e].particles.isEmpty, time > i.emitters[e].sweep {
                let now = time
                i.emitters[e].particles.removeAll { now - $0.a.w >= $0.b.w }
                i.emitters[e].sweep = time + 0.12
            }
            liveParticles += i.emitters[e].particles.count
        }
        if i.stopped { i.solid = max(0, i.solid - i.solidFade * dt) }
        for (k, n) in i.def.nodes.enumerated() {
            guard let t = n.trail else { continue }
            let p = i.world[k].p, now = time
            i.trails[k].removeAll { now - $0.t > t.time }
            if !i.stopped, i.trails[k].last.map({ simd_distance($0.p, p) >= t.step }) ?? true { i.trails[k].append(.init(p: p, t: time)) }
        }
        if time >= i.end || (i.stopped && !alive && i.solid <= 0) { i.finished = true }
    }

    private func emit(_ i: FXInstance, _ e: Int, _ d: FXEmitterDef, _ dt: Float) {
        // El primer cuadro de un emisor precalentado recorre de una vez toda su historia
        let first = i.emitters[e].clock
        let from = first < 0 && !d.prewarm ? max(first, -dt) : first
        var to = d.prewarm && first < 0 ? dt : first + dt
        if d.prewarm && first < 0 { i.emitters[e].clock = 0 }
        guard to > 0, d.loop || from < d.duration else { return }
        let base = time - to
        if !d.loop { to = min(to, d.duration) }
        let span = max(to - from, 1e-5)
        // Hacer nacer en la hora `at` del reloj del emisor
        func birth(_ at: Float) { spawn(i, e, d, at: at, birth: base + at, along: d.prewarm ? 1 : (at - from) / span) }
        for b in d.bursts {
            var at = b.time + max(d.prewarm && d.loop ? -.infinity : 0, (from / d.duration).rounded(.down)) * d.duration
            while at < to {
                if at >= from || (from <= 0 && at == 0) { for _ in 0..<b.count { birth(at) } }
                guard d.loop else { break }
                at += d.duration
            }
        }
        if let rate = d.rate {
            let begin = d.prewarm ? from : max(from, 0), length = to - begin
            guard length > 0 else { return }
            var t = (begin / d.duration).truncatingRemainder(dividingBy: 1)
            if t < 0 { t += 1 }
            let r = rate.at(t, 0.5) * (rate.most > 20 ? density : 1) * (rate.most >= 10 && d.size.most > 5 ? min(1, 12 / max(coverage, 1)) : 1)
            let total = i.emitters[e].debt + r * length, n = Int(total)
            if n > 0 { for k in 1...n { birth(begin + (Float(k) - i.emitters[e].debt) / max(r, 1e-6)) } }
            i.emitters[e].debt = total - Float(n)
        }
    }

    private func spawn(_ i: FXInstance, _ e: Int, _ d: FXEmitterDef, at: Float, birth: Float, along: Float, from origin: SIMD3<Float>? = nil) {
        guard i.emitters[e].particles.count < d.limit else { return }
        var phase = (at / d.duration).truncatingRemainder(dividingBy: 1)
        if phase < 0 { phase += 1 }
        let life = max(d.life.at(phase, random.next()), 0.001)
        guard birth + life > time else { return }
        let w = i.world[d.node]
        var k: Float = 1
        if let s = d.scaler { k = s.k * (s.local ? i.def.nodes[s.node].s.z : i.world[s.node].s.z) }
        var p = SIMD3<Float>(), v = SIMD3<Float>(0, 0, -1)
        switch d.shape {
        case .none: break
        case let .sphere(r, shell):
            v = random.direction()
            p = v * r * (shell ? 1 : cbrtf(random.next()))
        case let .cone(angle, radius, length, shell):
            let a = random.next() * 2 * .pi, r = shell ? 1 : random.next().squareRoot(), g = angle * r
            v = SIMD3(cos(a) * sin(g), sin(a) * sin(g), -cos(g))
            p = SIMD3(cos(a), sin(a), 0) * radius * r + v * random.next() * length
        case let .mesh(points, normals):
            let j = min(Int(random.next() * Float(points.count)), points.count - 1)
            p = points[j]; v = normals[j]
        }
        p *= w.s; v *= d.speed.at(phase, random.next()) * k
        if d.world {
            p = origin.map { $0 + w.q.act(p) } ?? simd_mix(i.previous[d.node].p, w.p, SIMD3(repeating: along)) + w.q.act(p)
            v = w.q.act(v)
        } else if let origin { p += w.q.inverse.act(origin - w.p) }
        let one = FXParticle(a: SIMD4(p, birth), b: SIMD4(v, life), color: fxPack(d.color.at(phase, random.next())), size: d.size.at(phase, random.next()) * k,
                             rotation: d.rotation.at(phase, random.next()) * .pi / 180, tag: d.gpu | UInt32(i.emitters[e].slot) << 12)
        i.emitters[e].particles.append(one)
        i.emitters[e].death = max(i.emitters[e].death, birth + life)
        for c in d.children {
            let s = i.def.emitters[c.emitter]
            func child(_ t: Float, _ offset: Float) {
                let q = trace(d, one, t, k, w.q)
                spawn(i, c.emitter, s, at: offset, birth: birth + t + (c.death ? offset : 0), along: 1, from: d.world ? q : w.p + w.q.act(q))
            }
            for b in s.bursts { for _ in 0..<b.count { child(c.death ? life : min(b.time, life), b.time) } }
            if !c.death, let r = s.rate?.most, r > 0 {
                var t: Float = 0
                while t < min(life, s.duration) { child(t, t); t += 1 / (r * density) }
            }
        }
    }

    /// Dónde va una partícula a los `age` segundos: la misma cuenta del shader, sin el azar de sus curvas. Solo para los emisores hijos.
    private func trace(_ d: FXEmitterDef, _ o: FXParticle, _ age: Float, _ k: Float, _ q: simd_quatf) -> SIMD3<Float> {
        var p = SIMD3(o.a.x, o.a.y, o.a.z), v = SIMD3(o.b.x, o.b.y, o.b.z)
        let steps = 8, dt = age / Float(steps)
        for i in 0..<steps {
            let t = (Float(i) + 0.5) / Float(steps) * age / o.b.w
            func axes(_ f: [FXValue]?) -> SIMD3<Float> { f.map { let w = SIMD3($0[0].at(t, 0.5), $0[1].at(t, 0.5), $0[2].at(t, 0.5)) * k; return d.world ? q.act(w) : w } ?? .zero }
            v += axes(d.force) * dt
            if let b = d.brake {
                let limit = b.0.at(t, 0.5) * k, m = simd_length(v)
                if m > limit { v *= 1 - (1 - limit / max(m, 1e-6)) * (b.1 >= 1 ? 1 : 1 - powf(1 - b.1, dt * 30)) }
            }
            p += (v + axes(d.velocity)) * dt
        }
        let fall = SIMD3<Float>(0, -4.905 * d.gravity * age * age, 0)
        return p + (d.world ? fall : q.inverse.act(fall))
    }

    // MARK: Dibujo

    private enum Kind: Int { case quad, shard, body, ribbon }
    private struct Item { var key: UInt64; var kind: Kind; var instance: Int32; var part: Int32; var material: Int32; var mesh: Int32 }
    private var items: [Item] = []

    private func buffer(_ which: Int, _ length: Int) -> MTLBuffer {
        if let b = ring[turn][which], b.length >= length { return b }
        let b = device.makeBuffer(length: max(length * 3 / 2, 1 << 16), options: .storageModeShared)!
        ring[turn][which] = b
        return b
    }

    func draw(_ encoder: MTLRenderCommandEncoder, view: simd_float4x4, projection: simd_float4x4, eye: SIMD3<Float>) {
        drawCalls = 0; coverage = 0
        guard !instances.isEmpty else { return }
        let vp = projection * view
        func row(_ r: Int) -> SIMD4<Float> { SIMD4(view.columns.0[r], view.columns.1[r], view.columns.2[r], 0) }
        var u = FXView(vp: vp, eye: SIMD4(eye, time), right: row(0), up: row(1), look: -row(2), misc: SIMD4(1 / projection.columns.1.y, 0, 0, 0))

        // Qué se dibuja y en qué orden: cola, orden propio, lo que tapa de lejos a cerca y lo que suma agrupado por material
        items.removeAll(keepingCapacity: true)
        var particles = 0, meshCount = 0, ribbonCount = 0
        func add(_ kind: Kind, _ n: Int, _ part: Int, material m: Int, mesh: Int = 0, order: Int = 0, far: Float) {
            let info = library.materials[m]
            guard info.kind != .skip else { return }
            var key = UInt64(info.queue) << 40 | UInt64(max(0, min(255, order + 100))) << 32
            if info.commutes { key |= 1 << 31 | UInt64(m) << 16 | UInt64(kind.rawValue) << 12 | UInt64(mesh) }
            else { key |= UInt64(max(0, 1 << 30 - Int(far * 4096))) }
            items.append(Item(key: key, kind: kind, instance: Int32(n), part: Int32(part), material: Int32(m), mesh: Int32(mesh)))
        }
        for (n, i) in instances.enumerated() where !i.hidden && i.opacity > 0 {
            let far = simd_dot(i.place.p - eye, SIMD3(u.look.x, u.look.y, u.look.z))
            for e in i.emitters.indices where !i.emitters[e].particles.isEmpty {
                let d = i.def.emitters[e]
                add(d.render == .mesh ? .shard : .quad, n, e, material: d.material, mesh: d.render == .mesh ? d.mesh : 0, order: d.order, far: far)
                particles += i.emitters[e].particles.count
                if d.size.most > 5, far > 0 {
                    let tall = d.size.most * 0.7 * projection.columns.1.y / max(far, d.size.most) / 2
                    coverage += Float(i.emitters[e].particles.count) * tall * tall * 0.6
                }
            }
            guard i.solid > 0 else { continue }
            for (k, node) in i.def.nodes.enumerated() {
                if let m = node.mesh { add(.body, n, k, material: node.material, mesh: m, far: far); meshCount += 1 }
                if let l = node.line, i.line != nil { add(.ribbon, n, k, material: l.material, far: far); ribbonCount += 1 }
                if let t = node.trail, i.trails[k].count > 0 { add(.ribbon, n, -k - 1, material: t.material, far: far); ribbonCount += i.trails[k].count }
            }
        }
        guard !items.isEmpty else { return }
        items.sort { $0.key != $1.key ? $0.key < $1.key : ($0.instance, $0.part) < ($1.instance, $1.part) }

        turn = (turn + 1) % ring.count
        let pBuffer = buffer(0, particles * MemoryLayout<FXParticle>.stride), sBuffer = buffer(1, slotCount * MemoryLayout<FXSlot>.stride)
        let mBuffer = buffer(2, meshCount * MemoryLayout<FXMeshInstance>.stride), rBuffer = buffer(3, ribbonCount * MemoryLayout<FXRibbon>.stride)
        let pOut = pBuffer.contents().assumingMemoryBound(to: FXParticle.self), sOut = sBuffer.contents().assumingMemoryBound(to: FXSlot.self)
        let mOut = mBuffer.contents().assumingMemoryBound(to: FXMeshInstance.self), rOut = rBuffer.contents().assumingMemoryBound(to: FXRibbon.self)
        var pAt = 0, mAt = 0, rAt = 0

        if (states?.length ?? 0) < particles * 64 { states = device.makeBuffer(length: max(particles * 96, 1 << 16), options: .storageModePrivate) }
        if (corners?.length ?? 0) < particles * 24 {
            let n = max(particles * 3 / 2, 4096)
            corners = device.makeBuffer(length: n * 24, options: .storageModeShared)
            let c = corners!.contents().assumingMemoryBound(to: UInt32.self)
            for q in 0..<n { for (k, v) in [0, 1, 2, 2, 1, 3].enumerated() { c[q * 6 + k] = UInt32(q * 4 + v) } }
        }
        encoder.setDepthStencilState(depth)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setVertexBytes(&u, length: MemoryLayout<FXView>.stride, index: 1)
        encoder.setFragmentBytes(&u, length: MemoryLayout<FXView>.stride, index: 1)
        encoder.setVertexBuffer(sBuffer, offset: 0, index: 2)
        encoder.setVertexBuffer(library.nodeTable, offset: 0, index: 3)
        encoder.setVertexBuffer(library.curveTable, offset: 0, index: 4)
        encoder.setVertexBuffer(library.colorTable, offset: 0, index: 5)
        encoder.setFragmentBuffer(library.materialTable, offset: 0, index: 3)

        // La primera pasada se manda antes que los dibujos aunque el búfer de partículas se llene después: la tarjeta aún no parte
        if particles > 0 {
            encoder.setRenderPipelineState(live)
            encoder.setVertexBuffer(pBuffer, offset: 0, index: 0)
            encoder.setVertexBuffer(states, offset: 0, index: 7)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: particles)
            encoder.memoryBarrier(scope: .buffers, after: .vertex, before: .vertex)
        }
        var k = 0
        while k < items.count {
            let head = items[k], info = library.materials[Int(head.material)]
            let begin = head.kind == .body ? mAt : head.kind == .ribbon ? rAt : pAt
            while k < items.count, items[k].kind == head.kind, items[k].material == head.material, items[k].mesh == head.mesh {
                let i = instances[Int(items[k].instance)], part = Int(items[k].part)
                switch head.kind {
                case .quad, .shard:
                    let d = i.def.emitters[part], e = i.emitters[part], w = i.world[d.node]
                    let factor = d.scaler.map { $0.k * ($0.local ? i.def.nodes[$0.node].s.z : i.world[$0.node].s.z) } ?? 1
                    sOut[e.slot] = FXSlot(q: w.q.vector, p: SIMD4(w.p, factor), misc: SIMD4(i.opacity, 0, 0, 0))
                    e.particles.withUnsafeBufferPointer { (pOut + pAt).update(from: $0.baseAddress!, count: $0.count) }
                    pAt += e.particles.count
                case .body:
                    mOut[mAt] = body(i, part); mAt += 1
                case .ribbon:
                    rAt = ribbon(i, part, rOut, rAt)
                }
                k += 1
            }
            let count = (head.kind == .body ? mAt : head.kind == .ribbon ? rAt : pAt) - begin
            guard count > 0 else { continue }
            encoder.setFragmentTexture(library.textures[info.texture], index: 0)
            encoder.setFragmentTexture(library.textures[info.texture2], index: 1)
            encoder.setCullMode(info.kind == .lit ? .back : .none)
            encoder.setRenderPipelineState(pipes[head.kind.rawValue << 8 | Int(info.kind.rawValue)]!)
            switch head.kind {
            case .quad:
                encoder.setVertexBuffer(states, offset: 0, index: 0)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: count * 6, indexType: .uint32, indexBuffer: corners!, indexBufferOffset: begin * 24)
            case .ribbon:
                encoder.setVertexBuffer(rBuffer, offset: 0, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count, baseInstance: begin)
            case .shard, .body:
                let mesh = library.meshes[Int(head.mesh)]
                encoder.setVertexBuffer(head.kind == .shard ? states : mBuffer, offset: 0, index: 0)
                encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 6)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: mesh.count, instanceCount: count, baseInstance: begin)
            }
            drawCalls += 1
        }
        encoder.setCullMode(.none)
    }

    private func body(_ i: FXInstance, _ k: Int) -> FXMeshInstance {
        let n = i.def.nodes[k], w = i.world[k], age = time - i.start
        var fade: Float = 1
        for f in n.fades where age >= f.delay {
            fade *= max(0, f.curve.isEmpty ? f.from + (f.to - f.from) * min(1, (age - f.delay) * f.speed) : fxCurve(f.curve, (age - f.delay) / f.time))
        }
        var m = simd_float4x4(w.q) * simd_float4x4(diagonal: SIMD4(w.s, 1))
        if let h = i.hull {   // dentro de la elipsoide de la nave: `place` queda en los ejes de ella
            m = simd_float4x4(h.q) * simd_float4x4(diagonal: SIMD4(h.size, 1)) * m
        }
        m.columns.3 = SIMD4(w.p, 1)
        return FXMeshInstance(m: m, color: SIMD4(1, 1, 1, fade), info: SIMD4(UInt32(n.material), (i.solid * i.opacity).bitPattern, 0, 0))
    }

    private func ribbon(_ i: FXInstance, _ part: Int, _ out: UnsafeMutablePointer<FXRibbon>, _ start: Int) -> Int {
        let fade = (i.solid * i.opacity).bitPattern
        if part >= 0 {
            guard let l = i.def.nodes[part].line, let line = i.line, line.a != line.b else { return start }
            let w = (line.width ?? l.width) / 2, d = simd_normalize(line.b - line.a)
            out[start] = FXRibbon(a: SIMD4(line.a, w.x), b: SIMD4(line.b, w.y), ta: SIMD4(d, 0), tb: SIMD4(d, 1), ca: l.colors.0, cb: l.colors.1, info: SIMD4(UInt32(l.material), fade, 0, 0))
            return start + 1
        }
        let k = -part - 1
        guard let t = i.def.nodes[k].trail else { return start }
        var points = i.trails[k]
        if !i.stopped, let last = points.last, simd_distance(last.p, i.world[k].p) > 0.001 { points.append(.init(p: i.world[k].p, t: time)) }
        guard points.count > 1 else { return start }
        let colors = t.colors, now = time
        func end(_ j: Int) -> (p: SIMD4<Float>, t: SIMD4<Float>, c: SIMD4<Float>) {
            let u = min((now - points[j].t) / t.time, 1), a = points[max(j - 1, 0)].p, b = points[min(j + 1, points.count - 1)].p
            let x = u * Float(colors.count - 1), c = min(Int(x), colors.count - 2)
            return (SIMD4(points[j].p, (t.width.x + (t.width.y - t.width.x) * u) / 2), SIMD4(a == b ? SIMD3(1, 0, 0) : simd_normalize(b - a), u), simd_mix(colors[c], colors[c + 1], SIMD4(repeating: x - Float(c))))
        }
        var at = start, last = end(0)
        for j in 1..<points.count {
            let next = end(j)
            out[at] = FXRibbon(a: last.p, b: next.p, ta: last.t, tb: next.t, ca: last.c, cb: next.c, info: SIMD4(UInt32(t.material), fade, 0, 0))
            at += 1; last = next
        }
        return at
    }
}
