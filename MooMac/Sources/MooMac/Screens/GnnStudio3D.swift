import AppKit
import Metal
import SceneKit
import SwiftUI

/// Estudio 3D de la GNN detrás de la interfaz (activo por defecto; MOO_GNN_3D=0 deja el fondo 2D).
/// Dibuja el prefab `contentprefabs/gnn/gnn` extraído por tools/extraer_gnn.py (~/Builds/MOO2016/extracted/gnn): el
/// estudio, el fondo espacial, los dos presentadores (RobH y RobM) con sus AnimatorController y los planos de cámara
/// de GNNCameraSwitch. Un director como GNNDirectorController arma los pasos de cada noticia con el YAML GNNEvent:
/// el robot activo hace el trigger de hablar o el gesto del paso, el inactivo escucha y la cámara corta al plano del paso.
/// Los materiales toon, de vidrio y Standard se dibujan con UnityShading (la cuenta del shader de Unity en espacio Gamma).
/// «Reducir animaciones» y MOO_NO_ANIM=1 congelan a los robots y la entrada de cámara (los cortes y las voces siguen).
struct GnnStudio3D: NSViewRepresentable {
    /// Noticia en pantalla; nil muestra el plano general con los dos robots en reposo (rankings).
    let item: GnnNewsItemDto?
    /// Identidad de lo mostrado: al cambiar, el director prepara la secuencia de esa noticia.
    let key: String
    /// El estudio no se pudo armar (faltan datos o están dañados): la pantalla queda con el fondo 2D.
    var onFailure: (() -> Void)? = nil
    /// Cada paso del director: robot activo (0 = RobH, 1 = RobM; −1 ninguno) y plano de cámara (0…5), en el hilo principal.
    /// La interfaz pone la imagen del evento al lado libre, como SWFGNN.ChangeSide, y la oculta fuera de los planos 0 y 1.
    var onStep: ((Int, Int) -> Void)? = nil

    /// Solo para pruebas: MOO_GNN_3D_EVENT=<evento>[:<tipo>] hace que el director toque esa noticia (p. ej. en los rankings).
    static let testItem: GnnNewsItemDto? = ProcessInfo.processInfo.environment["MOO_GNN_3D_EVENT"].map { v in
        let p = v.split(separator: ":", maxSplits: 1).map(String.init)
        return GnnNewsItemDto(id: "test:" + v, eventKey: p[0], eventType: p.count > 1 ? p[1] : "random",
                              headline: "War erupts between the Klackon Hive and the Elerian Fiefdoms",
                              body: "The two empires have broken off relations and their fleets are on the move.",
                              category: "diplomacy", imageLabel: "", imageSwfId: 85, primaryCivId: nil, primaryRaceName: "Psilon",
                              primaryColorHex: nil, primaryLogoPath: nil, secondaryCivId: nil, secondaryRaceName: "Human",
                              secondaryColorHex: nil, secondaryLogoPath: nil, rankingCategoryKey: nil, rankingTitle: nil,
                              rankingSubtitle: nil)
    }

    static let enabled = MooPrefs.detail3DEnabled(envKey: "MOO_GNN_3D")
    static let root = URL(fileURLWithPath: MooPaths.extracted).appendingPathComponent("gnn")
    /// El modelo falló al armarse: no se reintenta en esta sesión.
    static var broken = false

    private static let extracted = FileManager.default.fileExists(atPath: root.appendingPathComponent("gnn.json").path)
        && FileManager.default.fileExists(atPath: root.appendingPathComponent("gnn.bin").path)

    /// true si hay estudio extraído (y sano).
    static func available() -> Bool { enabled && !broken && extracted }

    /// Un menú de pantalla completa (Cargar, menú principal…) tapa la GNN: la escena y la voz quedan en pausa.
    var suspended: Bool = false

    final class Coordinator {
        var studio: GnnStudio?
        var pending: (item: GnnNewsItemDto?, key: String)?
        var started = false
        /// false desde el desmontaje: una carga que termine después ya no se instala.
        var alive = true
        var suspended = false
        var onStep: ((Int, Int) -> Void)?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> GnnSCNView {
        let v = GnnSCNView(frame: .zero, options: [SCNView.Option.preferredRenderingAPI.rawValue: SCNRenderingAPI.metal.rawValue])
        v.backgroundColor = .clear
        v.antialiasingMode = .multisampling4X
        v.preferredFramesPerSecond = 30   // los clips vienen a 30 fps
        v.rendersContinuously = true
        v.delegate = v
        let c = context.coordinator
        c.pending = (item ?? Self.testItem, Self.testItem.map { _ in "test" } ?? key)
        c.onStep = onStep
        c.suspended = suspended
        guard !c.started else { return v }
        c.started = true
        let t0 = CACurrentMediaTime()
        let onFailure = onFailure
        // El coordinador y la vista van débiles: si la GNN se cierra durante la carga, no la retienen, y tras cada salto
        // al hilo principal se comprueba que sigan vivos antes de instalar la escena o arrancar la narración.
        DispatchQueue.global(qos: .userInitiated).async { [weak c, weak v] in
            // Solo para pruebas: MOO_GNN_3D_DELAY=<s> alarga la carga, para cerrar la GNN mientras tanto
            if let d = ProcessInfo.processInfo.environment["MOO_GNN_3D_DELAY"].flatMap(Double.init) { Thread.sleep(forTimeInterval: d) }
            guard c?.alive == true else { return }
            let studio = GnnModelCache.model().flatMap { GnnStudio.build($0) }
            DispatchQueue.main.async { [weak c, weak v] in
                guard let studio else {
                    fputs("[gnn3d] el estudio no se pudo armar; se usa el fondo 2D\n", stderr)
                    Self.broken = true
                    if c?.alive == true { onFailure?() }
                    return
                }
                guard let v, c?.alive == true else { return }
                // Sube texturas y compila shaders fuera del hilo principal antes de mostrarla
                v.prepare([studio.scene]) { [weak c, weak v] _ in
                    DispatchQueue.main.async { [weak c, weak v] in
                        guard let c, let v, c.alive else { return }
                        c.studio = studio
                        studio.onStep = { [weak c] r, s in c?.onStep?(r, s) }
                        studio.setSuspended(c.suspended)
                        if let p = c.pending { studio.show(item: p.item, key: p.key, intro: true) }
                        studio.update(at: CACurrentMediaTime())
                        v.studio = studio
                        v.scene = studio.scene
                        v.pointOfView = studio.cameraNode
                        v.rendersContinuously = !c.suspended
                        fputs("[gnn3d] estudio listo en \(Int((CACurrentMediaTime() - t0) * 1000)) ms (en segundo plano)\n", stderr)
                    }
                }
            }
        }
        return v
    }

    func updateNSView(_ v: GnnSCNView, context: Context) {
        let c = context.coordinator
        c.onStep = onStep
        c.pending = (item ?? Self.testItem, Self.testItem.map { _ in "test" } ?? key)
        if let p = c.pending { c.studio?.show(item: p.item, key: p.key, intro: false) }
        if c.suspended != suspended {
            c.suspended = suspended
            c.studio?.setSuspended(suspended)
            if c.studio != nil { v.rendersContinuously = !suspended }
        }
    }

    static func dismantleNSView(_ v: GnnSCNView, coordinator: Coordinator) {
        coordinator.alive = false
        let studio = coordinator.studio
        studio?.stop()
        coordinator.studio = nil
        coordinator.onStep = nil
        v.rendersContinuously = false
        v.studio = nil
        v.scene = nil
        studio?.stopOwnVoice()   // solo la voz de la GNN: la del asesor de la pantalla siguiente no se toca
    }
}

/// SCNView que avanza el estudio en cada cuadro y también justo antes de un snapshot
/// (la captura sin pantalla de HeadlessCapture usa snapshot(), y ahí no corre el ciclo de render).
final class GnnSCNView: SCNView, SCNSceneRendererDelegate {
    var studio: GnnStudio?

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        studio?.update(at: CACurrentMediaTime())
    }

    override func snapshot() -> NSImage {
        studio?.update(at: CACurrentMediaTime())
        SCNTransaction.flush()
        guard let scene, bounds.width > 0, bounds.height > 0 else { return super.snapshot() }
        let r = offscreen ?? SCNRenderer(device: device ?? MTLCreateSystemDefaultDevice(), options: nil)
        offscreen = r
        r.scene = scene
        r.pointOfView = pointOfView
        let k = window?.backingScaleFactor ?? 2
        let img = r.snapshot(atTime: CACurrentMediaTime(), with: CGSize(width: bounds.width * k, height: bounds.height * k),
                             antialiasingMode: .multisampling4X)
        img.size = bounds.size
        return img
    }
    private var offscreen: SCNRenderer?
}

// MARK: - Formato de gnn.json

private struct GJ: Decodable {
    struct Node: Decodable { let name: String; let parent: Int; let t: [Float]; let r: [Float]; let s: [Float]; let active: Bool; let layer: Int }
    struct Light: Decodable {
        let type: String; let color: [CGFloat]; let intensity: CGFloat; let range: CGFloat; let spotAngle: CGFloat
        let cullingMask: Int; let t: [Float]; let r: [Float]
    }
    struct Sub: Decodable { let indices: Int; let count: Int; let material: Int }
    struct Mesh: Decodable {
        let name: String; let node: Int; let vertexCount: Int
        let positions: Int; let normals: Int?; let uv: Int?; let tangents: Int?; let colors: Int?
        let boneWeights: Int?; let boneIndices: Int?; let bones: [Int]; let bindPoses: Int?
        let submeshes: [Sub]
    }
    struct Material: Decodable {
        let name: String; let shader: String
        let diffuse: String?; let normal: String?; let emissive: String?; let specular: String?
        let color: [CGFloat]; let tint: [CGFloat]?; let mainScale: [CGFloat]; let mainOffset: [CGFloat]
        let emissiveFactor: CGFloat; let rimColor: [CGFloat]; let rimFactor: CGFloat; let rimPower: CGFloat
        let specularColor: [CGFloat]; let specularFactor: CGFloat; let transparent: Bool
        // Propiedades completas para UnityShading (extraer_personajes.material_props)
        struct Tex: Decodable { let path: String; let wrap: Int? }
        let shaderPath: String?; let floats: [String: Double]?; let colors: [String: [Double]]?; let tex: [String: Tex]?
    }
    struct Camera: Decodable { let node: Int; let fov: Double; let near: Double; let far: Double; let shots: [Int?] }
    struct Track: Decodable { let node: Int; let kind: String; let off: Int?; let const: [Float]? }
    struct Event: Decodable { let time: Double; let fn: String }
    struct Clip: Decodable { let name: String; let frames: Int; let duration: Double; let tracks: [Track]; let events: [Event]; let cuts: [[Double]] }
    struct Exit: Decodable { let to: Int; let exitTime: Double; let duration: Double }
    struct State: Decodable { let name: String; let clip: Int?; let loop: Bool; let exit: Exit? }
    struct Trigger: Decodable { let state: Int; let duration: Double }
    struct Speech: Decodable { let ampFactor: Float; let jawSpeed: Float }
    struct Jaw: Decodable { let node: Int; let close: Float; let open: Float; let zInit: Float; let speech: Speech }
    struct Animator: Decodable {
        let node: Int; let defaultState: Int; let states: [State]; let triggers: [String: Trigger]; let clips: [Clip?]; let jaw: Jaw?
    }
    struct Step: Decodable { let active: String; let inactive: String; let cameraNumber: Int; let anchor: String; let sounds: [String]; let delay: Double }
    struct Intro: Decodable { let camera: String; let male: String; let female: String }
    struct EvType: Decodable { let steps: [Step]; let intro: Intro }
    struct Ev: Decodable { let types: [String: EvType] }
    struct Gnn: Decodable { let groups: [String: [String]]; let events: [String: Ev] }
    let nodes: [Node]; let meshes: [Mesh]; let materials: [Material]; let lights: [Light]
    let camera: Camera; let animators: [String: Animator]; let robots: [String: String]; let gnn: Gnn
}

private struct GJVoices: Decodable {
    struct V: Decodable { let duration: Double; let env: Int; let frames: Int }
    let fps: Double
    let clips: [String: V]
}

// MARK: - Datos inmutables del estudio (se leen y validan en segundo plano)

private struct GnnModelError: Error, CustomStringConvertible { let description: String }

/// Estudio listo para armar: buffers copiados del .bin y validados. No cambia después de leerse.
final class GnnModel: @unchecked Sendable {
    struct Mesh {
        let name: String; let node: Int; let vertexCount: Int
        let positions: Data; let normals: Data?; let uv: Data?; let tangents: Data?; let colors: Data?
        let skin: (weights: Data, indices: Data, bones: [Int], bindPoses: [simd_float4x4])?
        let submeshes: [(indices: Data, count: Int, material: Int)]
    }
    struct Track { let node: Int; let kind: String; let data: [Float]; let width: Int; let isConst: Bool }
    struct Clip { let name: String; let frames: Int; let duration: Double; let tracks: [Track]; let cuts: [ClosedRange<Double>]; let actionEnded: Double? }
    struct State { let name: String; let clip: Int?; let loop: Bool; let exit: (to: Int, exitTime: Double)? }
    struct Jaw { let node: Int; let close: Float; let open: Float; let zInit: Float; let ampFactor: Float }
    struct Animator { let node: Int; let defaultState: Int; let states: [State]; let triggers: [String: Int]; let clips: [Clip?]; let jaw: Jaw? }
    struct Step { let active: String; let inactive: String; let cameraNumber: Int; let anchor: String; let sounds: [String]; let delay: Double }
    struct Voice { let duration: Double; let env: [Float] }

    fileprivate let nodes: [GJ.Node]
    fileprivate let lights: [GJ.Light]
    fileprivate let materials: [GJ.Material]
    fileprivate let camera: GJ.Camera
    let meshes: [Mesh]
    let animators: [String: Animator]
    let male: String, female: String
    let groups: [String: [String]]
    let events: [String: [String: (steps: [Step], intro: (camera: String, male: String, female: String))]]
    let textures: [String: CGImage]
    let voices: [String: Voice]
    let voiceFps: Double

    init(dir: URL) throws {
        let gj = try JSONDecoder().decode(GJ.self, from: Data(contentsOf: dir.appendingPathComponent("gnn.json")))
        let bin = try Data(contentsOf: dir.appendingPathComponent("gnn.bin"))
        func check(_ ok: Bool, _ what: @autoclosure () -> String) throws {
            if !ok { throw GnnModelError(description: what()) }
        }
        func bytes(_ off: Int, _ count: Int, _ stride: Int, in d: Data) throws -> Data {
            try check(off >= 0 && count >= 0 && count <= d.count / stride && off <= d.count - count * stride,
                      "rango \(off)+\(count)×\(stride) fuera del archivo (\(d.count) bytes)")
            return d.subdata(in: off..<(off + count * stride))
        }
        func array<T>(_ d: Data, _ type: T.Type) -> [T] { d.withUnsafeBytes { Array($0.bindMemory(to: T.self)) } }
        func floats(_ off: Int, _ n: Int) throws -> [Float] { array(try bytes(off, n, 4, in: bin), Float.self) }
        let nn = gj.nodes.count
        func node(_ i: Int) -> Bool { i >= 0 && i < nn }

        for (i, n) in gj.nodes.enumerated() {
            try check(n.parent >= -1 && n.parent < i && n.t.count >= 3 && n.r.count >= 4 && n.s.count >= 3, "nodo \(i) inválido")
        }
        try check(node(gj.camera.node) && gj.camera.shots.count >= 6 && gj.camera.shots.allSatisfy { $0.map(node) ?? false },
                  "cámara o planos inválidos")
        for (i, l) in gj.lights.enumerated() {
            try check(l.color.count >= 3 && l.t.count >= 3 && l.r.count >= 4, "luz \(i) inválida")
        }
        for m in gj.materials {
            try check(m.color.count >= 4 && m.rimColor.count >= 3 && m.specularColor.count >= 3 && m.mainScale.count >= 2
                      && m.mainOffset.count >= 2 && (m.tint?.count ?? 4) >= 4, "material \(m.name) inválido")
        }

        var meshes: [Mesh] = []
        for m in gj.meshes {
            let n = m.vertexCount
            try check(n > 0 && node(m.node), "malla \(m.name) inválida")
            var uv: Data?
            if let o = m.uv {
                // Unity tiene la V hacia arriba; SceneKit la cuenta desde arriba de la imagen
                var f = try floats(o, n * 2)
                for i in stride(from: 1, to: f.count, by: 2) { f[i] = 1 - f[i] }
                uv = f.withUnsafeBufferPointer { Data(buffer: $0) }
            }
            var skin: (weights: Data, indices: Data, bones: [Int], bindPoses: [simd_float4x4])?
            if !m.bones.isEmpty, let w = m.boneWeights, let bi = m.boneIndices, let bp = m.bindPoses {
                try check(m.bones.allSatisfy(node), "malla \(m.name): hueso inválido")
                let idx = try bytes(bi, n, 8, in: bin)
                try check(array(idx, UInt16.self).allSatisfy { Int($0) < m.bones.count }, "malla \(m.name): hueso fuera de rango")
                let bind = try floats(bp, m.bones.count * 16)
                let poses = (0..<m.bones.count).map { b in
                    let c = { (i: Int) in SIMD4<Float>(bind[b * 16 + i * 4], bind[b * 16 + i * 4 + 1], bind[b * 16 + i * 4 + 2], bind[b * 16 + i * 4 + 3]) }
                    return simd_float4x4(columns: (c(0), c(1), c(2), c(3)))
                }
                skin = (try bytes(w, n, 16, in: bin), idx, m.bones, poses)
            }
            let subs = try m.submeshes.map { sm in
                let idx = try bytes(sm.indices, sm.count, 4, in: bin)
                try check(gj.materials.indices.contains(sm.material) && array(idx, UInt32.self).allSatisfy { Int($0) < n },
                          "malla \(m.name): índice de vértice o material fuera de rango")
                return (indices: idx, count: sm.count, material: sm.material)
            }
            meshes.append(Mesh(name: m.name, node: m.node, vertexCount: n,
                               positions: try bytes(m.positions, n, 12, in: bin),
                               normals: try m.normals.map { try bytes($0, n, 12, in: bin) },
                               uv: uv,
                               tangents: try m.tangents.map { try bytes($0, n, 16, in: bin) },
                               colors: try m.colors.map { try bytes($0, n, 16, in: bin) },
                               skin: skin, submeshes: subs))
        }

        var animators: [String: Animator] = [:]
        for (name, a) in gj.animators {
            try check(node(a.node) && a.states.indices.contains(a.defaultState), "animador \(name) inválido")
            var clips: [Clip?] = []
            for c in a.clips {
                guard let c else { clips.append(nil); continue }
                try check(c.frames >= 1 && c.frames <= 100_000, "clip \(c.name): \(c.frames) cuadros")
                var tracks: [Track] = []
                for tr in c.tracks {
                    guard let width = ["r": 4, "t": 3, "s": 3, "fov": 1][tr.kind] else { continue }
                    try check(node(tr.node), "clip \(c.name): nodo \(tr.node)")
                    if let k = tr.const {
                        try check(k.count >= width, "clip \(c.name): pista constante corta")
                        tracks.append(Track(node: tr.node, kind: tr.kind, data: k, width: width, isConst: true))
                    } else {
                        tracks.append(Track(node: tr.node, kind: tr.kind, data: try floats(tr.off ?? 0, c.frames * width), width: width, isConst: false))
                    }
                }
                let cuts = c.cuts.compactMap { $0.count == 2 && $0[0] <= $0[1] ? $0[0]...$0[1] : nil }
                clips.append(Clip(name: c.name, frames: c.frames, duration: max(c.duration, 0.001), tracks: tracks, cuts: cuts,
                                  actionEnded: c.events.first { $0.fn == "ActionEnded" }?.time))
            }
            let states = try a.states.map { s -> State in
                try check(s.clip.map { clips.indices.contains($0) } ?? true && (s.exit.map { a.states.indices.contains($0.to) } ?? true),
                          "animador \(name): estado \(s.name) inválido")
                return State(name: s.name, clip: s.clip, loop: s.loop, exit: s.exit.map { ($0.to, $0.exitTime) })
            }
            try check(a.triggers.values.allSatisfy { states.indices.contains($0.state) }, "animador \(name): trigger inválido")
            if let j = a.jaw { try check(node(j.node), "animador \(name): mandíbula inválida") }
            animators[name] = Animator(node: a.node, defaultState: a.defaultState, states: states,
                                       triggers: a.triggers.mapValues(\.state), clips: clips,
                                       jaw: a.jaw.map { Jaw(node: $0.node, close: $0.close, open: $0.open, zInit: $0.zInit, ampFactor: $0.speech.ampFactor) })
        }
        let male = gj.robots["male"] ?? "RobH", female = gj.robots["female"] ?? "RobM"
        try check(animators[male] != nil && animators[female] != nil && animators["GNNCams"] != nil, "faltan los robots o la cámara")

        // Voces (opcionales): duración y envolvente de amplitud de cada clip
        var voices: [String: Voice] = [:]
        var voiceFps = 30.0
        if let vj = try? JSONDecoder().decode(GJVoices.self, from: Data(contentsOf: dir.appendingPathComponent("voces.json"))),
           let vb = try? Data(contentsOf: dir.appendingPathComponent("voces.bin")) {
            voiceFps = vj.fps
            for (clip, v) in vj.clips {
                guard let d = try? bytes(v.env, v.frames, 2, in: vb) else { continue }
                voices[clip] = Voice(duration: v.duration, env: array(d, UInt16.self).map { Float($0) / 65535 })
            }
        }

        // Texturas decodificadas aquí; una que falte usa el color del material
        var textures: [String: CGImage] = [:]
        for m in gj.materials {
            for rel in [m.diffuse, m.normal, m.emissive, m.specular].compactMap({ $0 }) where textures[rel] == nil {
                if let src = CGImageSourceCreateWithURL(dir.appendingPathComponent(rel) as CFURL, nil),
                   let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
                    textures[rel] = img
                }
            }
        }

        nodes = gj.nodes
        lights = gj.lights
        materials = gj.materials
        camera = gj.camera
        self.meshes = meshes
        self.animators = animators
        self.male = male
        self.female = female
        groups = gj.gnn.groups
        events = gj.gnn.events.mapValues { ev in
            ev.types.mapValues { ty in
                (ty.steps.map { Step(active: $0.active, inactive: $0.inactive, cameraNumber: $0.cameraNumber, anchor: $0.anchor,
                                     sounds: $0.sounds, delay: $0.delay) },
                 (ty.intro.camera, ty.intro.male, ty.intro.female))
            }
        }
        self.textures = textures
        self.voices = voices
        self.voiceFps = voiceFps
    }
}

/// El estudio leído se comparte mientras alguna escena lo usa (referencia débil): con las texturas decodificadas pesa
/// ~200 MB y la GNN sale cada varios turnos, así que no se retiene con la pantalla cerrada (leerlo toma ~0,5 s).
private enum GnnModelCache {
    private static let lock = NSLock()
    private static weak var cached: GnnModel?

    static func model() -> GnnModel? {
        if let m = lock.withLock({ cached }) { return m }
        do {
            let m = try GnnModel(dir: GnnStudio3D.root)
            lock.withLock { cached = m }
            return m
        } catch {
            fputs("[gnn3d] estudio dañado o ilegible: \(error)\n", stderr)
            return nil
        }
    }
}

// MARK: - Reproductor de un AnimatorController

/// Estado actual de un Animator: estado, instante en que empezó y el estado anterior mientras dura el fundido.
private final class AnimPlayer {
    let a: GnnModel.Animator
    let nodes: [SCNNode]
    private(set) var state: Int
    private var start: Double
    private var prev: (state: Int, start: Double)?
    private var fadeStart = 0.0, fadeLength = 0.0

    init(_ a: GnnModel.Animator, nodes: [SCNNode], at t: Double) {
        self.a = a
        self.nodes = nodes
        state = a.defaultState
        start = t
    }

    /// Dispara un trigger del controller (como Animator.SetTrigger con transición desde Any State). false si no existe.
    @discardableResult
    func trigger(_ name: String, at t: Double) -> Bool {
        guard let s = a.triggers[name] else { return false }
        play(s, at: t, fade: name.hasPrefix("intro") ? 0 : 0.3)
        return true
    }

    func play(_ s: Int, at t: Double, fade: Double) {
        prev = fade > 0 ? (state, start) : nil
        fadeStart = t
        fadeLength = fade
        state = s
        start = t
    }

    var clip: GnnModel.Clip? { a.states[state].clip.flatMap { a.clips[$0] } }

    /// Tiempo local del clip del estado actual (en bucle o detenido en el último cuadro).
    func localTime(at t: Double) -> Double { local(state, start, t) }

    private func local(_ s: Int, _ st: Double, _ t: Double) -> Double {
        guard let c = a.states[s].clip.flatMap({ a.clips[$0] }) else { return 0 }
        let lt = max(0, t - st)
        return a.states[s].loop ? lt.truncatingRemainder(dividingBy: c.duration) : min(lt, c.duration)
    }

    func apply(at t: Double) {
        // Salida automática al terminar un estado sin bucle (stopFilming → idle)
        if let ex = a.states[state].exit, let c = clip, t - start >= ex.exitTime * c.duration {
            play(ex.to, at: start + ex.exitTime * c.duration, fade: 0.25)
        }
        let w: Float
        if let p = prev, t - fadeStart < fadeLength {
            sample(p.state, local(p.state, p.start, t), blend: 1)
            w = Float((t - fadeStart) / fadeLength)
        } else {
            prev = nil
            w = 1
        }
        sample(state, localTime(at: t), blend: w)
    }

    /// Escribe el clip del estado `s` en el instante local `lt`; con blend < 1 lo mezcla con la pose actual de cada nodo.
    private func sample(_ s: Int, _ lt: Double, blend: Float) {
        guard let c = a.states[s].clip.flatMap({ a.clips[$0] }) else { return }
        let phase = lt / c.duration * Double(c.frames - 1)
        let i0 = min(max(Int(phase), 0), c.frames - 1), i1 = min(i0 + 1, c.frames - 1)
        let f = Float(phase - Double(i0))
        for tr in c.tracks {
            let node = nodes[tr.node]
            let i = tr.isConst ? 0 : i0 * tr.width, j = tr.isConst ? 0 : i1 * tr.width
            let d = tr.data
            switch tr.kind {
            case "r":
                let q = simd_slerp(simd_quatf(ix: d[i], iy: d[i + 1], iz: d[i + 2], r: d[i + 3]),
                                   simd_quatf(ix: d[j], iy: d[j + 1], iz: d[j + 2], r: d[j + 3]), f)
                node.simdOrientation = blend >= 1 ? q : simd_slerp(node.simdOrientation, q, blend)
            case "t", "s":
                let va = SIMD3(d[i], d[i + 1], d[i + 2]), vb = SIMD3(d[j], d[j + 1], d[j + 2])
                let v = va + (vb - va) * f
                if tr.kind == "t" {
                    node.simdPosition = blend >= 1 ? v : node.simdPosition + (v - node.simdPosition) * blend
                } else {
                    node.simdScale = blend >= 1 ? v : node.simdScale + (v - node.simdScale) * blend
                }
            default:
                break
            }
        }
    }
}

// MARK: - Estudio armado y director

/// Escena SceneKit del estudio con su director. update() corre en el hilo de render; show() en el principal (con candado).
final class GnnStudio {
    let scene: SCNScene
    let cameraNode: SCNNode
    private let model: GnnModel
    private let nodes: [SCNNode]
    private let shots: [SCNNode]
    private let rest: [(SCNNode, SIMD3<Float>, simd_quatf, SIMD3<Float>)]   // pose del prefab de los planos (write defaults)
    private let robots: [AnimPlayer]   // 0 = RobH (Anchor 1), 1 = RobM (Anchor 2)
    private let cams: AnimPlayer
    private let lock = NSLock()
    private let frozen = MooAnim.disabled()
    /// Paso nuevo (robot activo, plano): lo recibe la interfaz en el hilo principal.
    var onStep: ((Int, Int) -> Void)?
    private let t0 = CACurrentMediaTime()
    /// Reloj del estudio: el real menos el tiempo en pausa (`pausedAt` es el instante real en que se detuvo).
    private var pausedAt: Double?
    private var pausedTotal = 0.0
    private var stopped = false
    private func clock(_ real: Double) -> Double { (pausedAt ?? real) - pausedTotal }
    /// Para los saltos al hilo principal: el estudio sigue en pantalla.
    private var live: Bool { lock.withLock { !stopped } }

    // Director
    private struct Step { let robot: Int; let active: String; let inactive: String; let shot: Int; let sounds: [String]; let delay: Double; let estimate: Double }
    private enum Phase { case idle, intro(end: Double), talking, waitCut(since: Double), pause(until: Double), done }
    private var key = ""
    private var steps: [Step] = []
    private var stepIndex = 0
    private var phase = Phase.idle
    private var shot = 4
    private var soundIndex = 0
    private var soundStart = 0.0
    private var soundEnd = 0.0
    private var speaking: (robot: Int, clip: String, start: Double)?
    private var talked: Set<Int> = []
    private var rng = SplitMix(seed: 1)
    private var lastTrigger: [String: String] = [:]

    private init(model: GnnModel, scene: SCNScene, nodes: [SCNNode], camera: SCNNode, shots: [SCNNode]) {
        self.model = model
        self.scene = scene
        self.nodes = nodes
        cameraNode = camera
        self.shots = shots
        rest = shots.compactMap { $0.parent }.map { ($0, $0.simdPosition, $0.simdOrientation, $0.simdScale) }
        let now = CACurrentMediaTime()
        robots = [model.male, model.female].map { AnimPlayer(model.animators[$0]!, nodes: nodes, at: now) }
        cams = AnimPlayer(model.animators["GNNCams"]!, nodes: nodes, at: now)
    }

    deinit { fputs("[gnn3d] estudio liberado\n", stderr) }

    /// La GNN se cerró: el director no avanza más y los avisos y voces ya encolados se descartan.
    func stop() {
        lock.withLock { phase = .done; speaking = nil; stopped = true; onStep = nil }
    }

    /// Pausa o reanuda la escena (el reloj de animación y del director) y la voz en curso. Hilo principal.
    @MainActor func setSuspended(_ on: Bool) {
        let changed: Bool = lock.withLock {
            guard !stopped, on != (pausedAt != nil) else { return false }
            let now = CACurrentMediaTime()
            if on { pausedAt = now } else if let p = pausedAt { pausedTotal += now - p; pausedAt = nil }
            return true
        }
        guard changed else { return }
        fputs("[gnn3d] \(on ? "en pausa (menú encima)" : "reanudado")\n", stderr)
        if on { AudioManager.shared.pauseVoice(token: voiceToken) } else { AudioManager.shared.resumeVoice(token: voiceToken) }
    }

    /// Token de AudioManager de la voz que puso este estudio (hilo principal): solo corta, pausa o reanuda esa.
    private var voiceToken: Int?

    @MainActor func stopOwnVoice() {
        AudioManager.shared.stopVoice(token: voiceToken)
        voiceToken = nil
    }

    /// Pide una voz en el hilo principal solo si el estudio sigue abierto; si quedó en pausa entre medio, la deja pausada.
    private func voice(_ clip: String?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.live else { return }
            guard let clip else { self.stopOwnVoice(); return }
            self.voiceToken = AudioManager.shared.playVoice(clip)
            if self.lock.withLock({ self.pausedAt != nil }) { AudioManager.shared.pauseVoice(token: self.voiceToken) }
        }
    }

    /// Prepara la secuencia de una noticia (o el reposo de los rankings). `intro`: la primera vez que se abre la GNN,
    /// la cámara hace su entrada (Intro, Intro2 o Intro3) con el narrador, como StageGNNView.PlayIntroduction.
    func show(item: GnnNewsItemDto?, key newKey: String, intro: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard newKey != key else { return }
        key = newKey
        rng = SplitMix(seed: fnv(newKey))
        let now = clock(CACurrentMediaTime())
        speaking = nil
        voice(nil)
        guard let item else {
            // Rankings: plano general y los dos en reposo
            steps = []
            for r in robots { r.trigger("idleGeneric01", at: now) }
            shot = 4
            phase = .done
            notify(-1, 4)
            return
        }
        steps = plan(item)
        stepIndex = 0
        if intro && !frozen, let ty = eventType(item) {
            let camTrig = pick(ty.intro.camera.isEmpty ? "camera_intro_group_1" : ty.intro.camera, id: "camera")
            let maleTrig = pick(ty.intro.male.isEmpty ? "robot_male_intro_group_1" : ty.intro.male, id: "intro_male")
            var femTrig = pick(ty.intro.female.isEmpty ? "robot_female_intro_group_1" : ty.intro.female, id: "intro_female")
            // El juego evita que ella se despierte mientras él coquetea o conversa
            while femTrig == "introWakingUp" && (maleTrig == "introFlirting" || maleTrig == "introTalking") {
                femTrig = pick("robot_female_intro_group_1", id: "intro_female")
            }
            cams.trigger(camTrig, at: now)
            robots[0].trigger(maleTrig, at: now)
            robots[1].trigger(femTrig, at: now)
            shot = 5
            var end = now + (cams.clip?.actionEnded ?? 5)
            // Narrador de apertura (GNN_OPENING: «01 Opening 1» … «06 Opening 6»)
            let narrator = model.voices.keys.filter { $0.hasPrefix("narrator/other dialogs/01 gnn/0") }.sorted()
            if let n = narrator.isEmpty ? nil : narrator[Int(rng.next() % UInt64(narrator.count))] {
                voice(n)
                end = max(end, now + (model.voices[n]?.duration ?? 0))
            }
            phase = .intro(end: end)
            notify(-1, 5)
        } else {
            startStep(at: now)
        }
    }

    /// Avanza la animación, el director y la cámara. Lo llama el render en cada cuadro (y el snapshot de la captura).
    func update(at real: Double) {
        lock.lock()
        defer { lock.unlock() }
        let now = clock(real)
        direct(at: now)
        let t = frozen ? t0 : now
        cams.apply(at: t)
        for r in robots { r.apply(at: t) }
        if case .intro = phase {} else {
            // Fuera de la entrada, el estado Loop1 no anima los planos: vuelven a su pose del prefab
            for (n, p, q, s) in rest { n.simdPosition = p; n.simdOrientation = q; n.simdScale = s }
        }
        // Mandíbula: como GNNRobotController.LateUpdate, abierta según la amplitud de la voz
        for (i, r) in robots.enumerated() {
            guard let jaw = r.a.jaw, talked.contains(i) else { continue }
            var amp: Float = 0
            if !frozen, let s = speaking, s.robot == i, let v = model.voices[s.clip], !v.env.isEmpty {
                let k = Int((now - s.start) * model.voiceFps)
                if k >= 0 && k < v.env.count { amp = min(1, v.env[k] * max(1, jaw.ampFactor)) }
            }
            let y = (jaw.close + amp * (jaw.open - jaw.close)) * .pi / 180, z = jaw.zInit * .pi / 180
            // Quaternion.Euler(0, y, z) de Unity (orden ZXY) y de vuelta a mano derecha (−x, −y, z, w)
            let q = simd_quatf(angle: y, axis: [0, 1, 0]) * simd_quatf(angle: z, axis: [0, 0, 1])
            nodes[jaw.node].simdOrientation = simd_quatf(ix: -q.imag.x, iy: -q.imag.y, iz: q.imag.z, r: q.real)
        }
        let s = Self.forcedShot ?? shot
        cameraNode.simdWorldTransform = shots[min(max(s, 0), shots.count - 1)].simdWorldTransform
    }

    // MARK: Director (GNNDirectorController / GNNSequence)

    private func direct(at now: Double) {
        switch phase {
        case .intro(let end):
            if now >= end { startStep(at: now) }
        case .talking:
            guard now >= soundEnd else { return }
            soundIndex += 1
            if soundIndex < steps[stepIndex].sounds.count {
                playSound(at: now)
            } else {
                speaking = nil
                phase = .waitCut(since: now)
            }
        case .waitCut(let since):
            // GNNRobotController: el corte espera a que el hueso cutAnimation lo permita (como mucho 0,5 s, o
            // cualquier instante si el clip no trae ventanas de corte)
            let r = robots[steps[stepIndex].robot]
            let lt = r.localTime(at: now)
            let cuts = r.clip?.cuts ?? []
            if frozen || cuts.isEmpty || cuts.contains(where: { $0.contains(lt) }) || now - since > 0.5 {
                endStep(at: now)
            }
        case .pause(let until):
            if now >= until { startStep(at: now) }
        case .idle, .done:
            break
        }
    }

    private func startStep(at now: Double) {
        guard stepIndex < steps.count else { phase = .done; return }
        let st = steps[stepIndex]
        let active = robots[st.robot], inactive = robots[1 - st.robot]
        if !trigger(active, st.active) { trigger(active, pick("robot_speak_group_S", id: "defaultSpeak")) }
        if !trigger(inactive, st.inactive) { trigger(inactive, pick("robot_listen_group_1", id: "defaultIdle")) }
        shot = st.shot
        notify(st.robot, st.shot)
        talked.insert(st.robot)
        soundIndex = 0
        if st.sounds.isEmpty {
            // Sin voces extraídas: el paso dura lo que tomaría leerlo
            speaking = nil
            soundStart = now
            soundEnd = now + st.estimate
        } else {
            playSound(at: now)
        }
        phase = .talking
    }

    private func playSound(at now: Double) {
        let st = steps[stepIndex]
        let clip = st.sounds[soundIndex]
        soundStart = now
        soundEnd = now + (model.voices[clip]?.duration ?? 0)
        speaking = (st.robot, clip, now)
        voice(clip)
    }

    /// Fin del paso: el activo pasa a escuchar (o a reposo si era el último), como GNNSequence.OnCutAnimationEvent.
    private func endStep(at now: Double) {
        let st = steps[stepIndex]
        let last = stepIndex >= steps.count - 1
        trigger(robots[st.robot], pick(last ? "robot_idle_group_1" : "robot_listen_group_1", id: last ? "stop_active" : "listen_active"))
        if last {
            trigger(robots[1 - st.robot], pick("robot_idle_group_1", id: "stop_inactive"))
            phase = .done
            return
        }
        stepIndex += 1
        phase = .pause(until: now + steps[stepIndex - 1].delay)
    }

    private func notify(_ robot: Int, _ shot: Int) {
        let cb = onStep
        DispatchQueue.main.async { [weak self] in
            guard self?.live == true else { return }
            cb?(robot, shot)
        }
    }

    @discardableResult
    private func trigger(_ r: AnimPlayer, _ name: String) -> Bool {
        r.trigger(name, at: clock(CACurrentMediaTime()))
    }

    private func eventType(_ item: GnnNewsItemDto) -> (steps: [GnnModel.Step], intro: (camera: String, male: String, female: String))? {
        guard let types = model.events[item.eventKey.lowercased()] else { return nil }
        if let t = types[item.eventType] { return t }
        let keys = types.keys.sorted()
        return keys.isEmpty ? nil : types[keys[Int(rng.next() % UInt64(keys.count))]]
    }

    /// Pasos de la noticia como CreateGNNEventSequence: presentador por paso (Any/Both al azar), plano de cámara de la
    /// tabla cameraIndex {RobH: 0, 2, 4; RobM: 1, 3, 4}, triggers de los grupos del YAML y voces con su ruta formateada.
    private func plan(_ item: GnnNewsItemDto) -> [Step] {
        let table = [[0, 2, 4], [1, 3, 4]]
        let base: [GnnModel.Step] = eventType(item)?.steps ?? [GnnModel.Step(active: "robot_speak_group_S", inactive: "robot_listen_group_1",
                                                                              cameraNumber: -1, anchor: "Any", sounds: [], delay: 0.1)]
        let anyAnchor = Int(rng.next() % 2)
        let words = Double((item.body.isEmpty ? item.headline : item.body).split(separator: " ").count)
        let estimate = max(3.5, words / 2.6 / Double(max(base.count, 1)))   // ~2,6 palabras por segundo
        var randomCamera = false
        return base.map { s in
            let robot: Int
            switch s.anchor {
            case "Anchor 1": robot = 0
            case "Anchor 2": robot = 1
            default: robot = anyAnchor
            }
            var cam = s.cameraNumber
            if cam == -1 { randomCamera = true }
            if randomCamera {
                cam = table[robot][Int(rng.next() % 3)]
            } else if !table[robot].contains(cam) {
                let col = (0..<3).last { table[0][$0] == cam || table[1][$0] == cam } ?? 2
                cam = table[robot][col]
            }
            let sounds = s.sounds.compactMap { voicePath($0, anchor: robot + 1, item: item) }
            return Step(robot: robot, active: s.active, inactive: s.inactive, shot: cam, sounds: sounds, delay: s.delay,
                        estimate: estimate)
        }
    }

    /// Ruta de la voz como GetFormatedSoundPath: {0} presentador, {1} raza principal y {2} la otra (con variación 01/02
    /// si la ruta no la trae), {7} monstruo (el genérico: la noticia no dice cuál). nil si la voz no está extraída.
    private func voicePath(_ pattern: String, anchor: Int, item: GnnNewsItemDto) -> String? {
        func race(_ name: String?) -> String {
            guard let name, !name.isEmpty else { return "" }
            let base = name.lowercased().replacingOccurrences(of: " ", with: "")
            return pattern.contains("01") || pattern.contains("02") ? base : base + "0\(Int(rng.next() % 2) + 1)"
        }
        let monster = "monster0\(Int(rng.next() % 2) + 1)"
        var p = pattern.replacingOccurrences(of: "{0}", with: "\(anchor)")
            .replacingOccurrences(of: "{1}", with: race(item.primaryRaceName))
            .replacingOccurrences(of: "{2}", with: race(item.secondaryRaceName ?? item.primaryRaceName))
            .replacingOccurrences(of: "{7}", with: monster)
        p = "gnn/" + p.lowercased()
        if model.voices[p] != nil { return p }
        // Como el juego: si falta la variación 02 de un nombre, usa la 01
        let alt = p.replacingOccurrences(of: "02", with: "01")
        return model.voices[alt] != nil ? alt : nil
    }

    /// Trigger concreto: si es un grupo del YAML (gnn_trigger_group), uno al azar sin repetir el último de ese uso.
    private func pick(_ triggerOrGroup: String, id: String) -> String {
        let parts = triggerOrGroup.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        var options: [String] = []
        for p in parts { options += model.groups[p] ?? [p] }
        guard !options.isEmpty else { return triggerOrGroup }
        if options.count > 1, let last = lastTrigger[id] { options.removeAll { $0 == last } }
        let t = options[Int(rng.next() % UInt64(options.count))]
        lastTrigger[id] = t
        return t
    }

    private func fnv(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }

    // MARK: Armado de la escena (fuera del hilo principal)

    /// Solo para pruebas: MOO_GNN_3D_SHOT=0…5 fija el plano (PEntero RobH, PEntero RobM, PP RobH, PP RobM, General, Intro).
    private static let forcedShot = ProcessInfo.processInfo.environment["MOO_GNN_3D_SHOT"].flatMap { Int($0) }

    /// Factor de intensidad Unity → SceneKit, el mismo de los líderes de la audiencia.
    private static let lightScale: CGFloat = 450

    static func build(_ md: GnnModel) -> GnnStudio? {
        let scene = SCNScene()
        scene.background.contents = NSColor.black

        var nodes: [SCNNode] = []
        for n in md.nodes {
            let node = SCNNode()
            node.name = n.name
            node.simdPosition = SIMD3(n.t[0], n.t[1], n.t[2])
            node.simdOrientation = simd_quatf(ix: n.r[0], iy: n.r[1], iz: n.r[2], r: n.r[3])
            node.simdScale = SIMD3(n.s[0], n.s[1], n.s[2])
            node.isHidden = !n.active
            node.categoryBitMask = 1 << n.layer
            (n.parent >= 0 ? nodes[n.parent] : scene.rootNode).addChildNode(node)
            nodes.append(node)
        }

        // Cámara: Unity mide el campo vertical en 16:9; se conserva el horizontal para que el encuadre a 16:10 sea el mismo
        let cam = SCNCamera()
        let vfov = md.camera.fov * .pi / 180
        cam.projectionDirection = .horizontal
        cam.fieldOfView = 2 * atan(tan(vfov / 2) * 16 / 9) * 180 / .pi
        cam.zNear = md.camera.near
        cam.zFar = md.camera.far
        let camNode = nodes[md.camera.node]
        camNode.camera = cam

        // Luces con su máscara de capas (las del fondo no alumbran a los robots, capa 24). El ambiente del nivel es negro.
        for l in md.lights {
            let light = SCNLight()
            switch l.type {
            case "directional": light.type = .directional
            case "spot": light.type = .spot
            default: light.type = .omni
            }
            light.color = NSColor(srgbRed: l.color[0], green: l.color[1], blue: l.color[2], alpha: 1)
            light.intensity = l.intensity * lightScale
            light.categoryBitMask = l.cullingMask
            if l.type != "directional" {
                light.attenuationStartDistance = 0
                light.attenuationEndDistance = l.range
                light.attenuationFalloffExponent = 2
            }
            if l.type == "spot" {
                light.spotOuterAngle = l.spotAngle
                light.spotInnerAngle = l.spotAngle * 0.6
            }
            let ln = SCNNode()
            ln.light = light
            ln.simdPosition = SIMD3(l.t[0], l.t[1], l.t[2])
            ln.simdOrientation = simd_quatf(ix: l.r[0], iy: l.r[1], iz: l.r[2], r: l.r[3])
            scene.rootNode.addChildNode(ln)
        }

        // Materiales: los shaders del juego que UnityShading emula van con las luces de su capa como uniformes
        let usLights = md.lights.map {
            UnityShading.Light(type: $0.type, color: $0.color, intensity: $0.intensity, range: $0.range, spotAngle: $0.spotAngle,
                               cullingMask: $0.cullingMask, t: $0.t, r: $0.r)
        }
        var layerOf: [Int: Int] = [:]
        for m in md.meshes { for s in m.submeshes where layerOf[s.material] == nil { layerOf[s.material] = md.nodes[m.node].layer } }
        // RenderSettingsApply pide ambiente plano negro, pero en Unity 5.2 cambiarlo en tiempo de ejecución no
        // regenera la sonda SH que usan los shaders: queda el gris 0.2 (cielo, ecuador y suelo) de la escena. Es una
        // inferencia; con negro RobM sale casi negro de frente, porque la luz «Contra» es contraluz en este plano.
        let ambient = SIMD3<Float>(repeating: 0.2)
        let materials = md.materials.enumerated().map { i, m in
            unityMaterial(m, md, layer: layerOf[i] ?? 0, lights: usLights, ambient: ambient) ?? material(m, md)
        }

        for m in md.meshes {
            let n = m.vertexCount
            let mats = m.submeshes.map { md.materials[$0.material] }
            let particle = mats.allSatisfy { family($0.shader) != .lit }
            var sources = [SCNGeometrySource(data: m.positions, semantic: .vertex, vectorCount: n, usesFloatComponents: true,
                                             componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)]
            if let d = m.normals {
                sources.append(SCNGeometrySource(data: d, semantic: .normal, vectorCount: n, usesFloatComponents: true,
                                                 componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12))
            }
            if let d = m.uv {
                sources.append(SCNGeometrySource(data: d, semantic: .texcoord, vectorCount: n, usesFloatComponents: true,
                                                 componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: 8))
            }
            if let d = m.tangents {
                sources.append(SCNGeometrySource(data: d, semantic: .tangent, vectorCount: n, usesFloatComponents: true,
                                                 componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16))
            }
            // Color de vértice: solo lo usan los shaders de partículas (los toon lo ignoran)
            if particle, let d = m.colors {
                sources.append(SCNGeometrySource(data: d, semantic: .color, vectorCount: n, usesFloatComponents: true,
                                                 componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16))
            }
            let elements = m.submeshes.map {
                SCNGeometryElement(data: $0.indices, primitiveType: .triangles, primitiveCount: $0.count / 3, bytesPerIndex: 4)
            }
            let geo = SCNGeometry(sources: sources, elements: elements)
            geo.materials = m.submeshes.map { materials[$0.material] }

            if let skin = m.skin {
                // Con skinning la geometría cuelga de la raíz: el skinner deja los vértices en el mundo del prefab
                let node = SCNNode(geometry: geo)
                node.name = m.name
                node.categoryBitMask = nodes[m.node].categoryBitMask
                let weights = SCNGeometrySource(data: skin.weights, semantic: .boneWeights, vectorCount: n, usesFloatComponents: true,
                                                componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
                let indices = SCNGeometrySource(data: skin.indices, semantic: .boneIndices, vectorCount: n, usesFloatComponents: false,
                                                componentsPerVector: 4, bytesPerComponent: 2, dataOffset: 0, dataStride: 8)
                let skinner = SCNSkinner(baseGeometry: geo, bones: skin.bones.map { nodes[$0] },
                                         boneInverseBindTransforms: skin.bindPoses.map { NSValue(scnMatrix4: SCNMatrix4($0)) },
                                         boneWeights: weights, boneIndices: indices)
                skinner.skeleton = scene.rootNode
                node.skinner = skinner
                scene.rootNode.addChildNode(node)
            } else {
                nodes[m.node].geometry = geo
            }
        }

        let shots = md.camera.shots.map { nodes[$0!] }
        let studio = GnnStudio(model: md, scene: scene, nodes: nodes, camera: camNode, shots: shots)
        // Un plano con escala en la jerarquía cambiaría los planos de recorte: se compensan como en la audiencia
        let w = shots[4].simdWorldTransform.columns.0
        let k = Double(max(simd_length(SIMD3(w.x, w.y, w.z)), 0.0001))
        cam.zNear = md.camera.near / k
        cam.zFar = md.camera.far / k
        return studio
    }

    private enum Family { case lit, additive, alpha, unlit }

    private static func family(_ shader: String) -> Family {
        if shader.hasPrefix("Particle Add") || shader.hasPrefix("Layer") { return .additive }
        if shader.hasPrefix("Particle Alpha") || shader.hasPrefix("Alpha") { return .alpha }
        if shader.hasPrefix("Unlit") { return .unlit }
        return .lit
    }

    private static func unityMaterial(_ m: GJ.Material, _ md: GnnModel, layer: Int, lights: [UnityShading.Light],
                                      ambient: SIMD3<Float>) -> SCNMaterial? {
        guard UnityShading.handles(m.shaderPath) else { return nil }
        let props = UnityShading.Props(shaderPath: m.shaderPath ?? "", floats: m.floats ?? [:], colors: m.colors ?? [:],
                                       tex: (m.tex ?? [:]).mapValues { $0.path },
                                       mainScale: SIMD2(Float(m.mainScale[0]), Float(m.mainScale[1])),
                                       mainOffset: SIMD2(Float(m.mainOffset[0]), Float(m.mainOffset[1])))
        return UnityShading.material(name: m.name, props: props, root: GnnStudio3D.root, normal: m.normal.flatMap { md.textures[$0] },
                                     lights: lights, layer: layer, ambient: ambient)
    }

    private static func material(_ m: GJ.Material, _ md: GnnModel) -> SCNMaterial {
        func tex(_ rel: String?) -> CGImage? { rel.flatMap { md.textures[$0] } }
        let mat = SCNMaterial()
        mat.name = m.name
        // _MainTex_ST de Unity, con la V invertida: escala (sx, sy) y desplazamiento (ox, 1 − sy − oy)
        let sx = Float(m.mainScale[0]), sy = Float(m.mainScale[1]), ox = Float(m.mainOffset[0]), oy = Float(m.mainOffset[1])
        var st = SCNMatrix4Identity
        st.m11 = CGFloat(sx); st.m22 = CGFloat(sy); st.m41 = CGFloat(ox); st.m42 = CGFloat(1 - sy - oy)
        let fam = family(m.shader)
        switch fam {
        case .additive, .alpha:
            // Partículas de Unity: 2 · _TintColor · textura · color de vértice
            let t = m.tint ?? [0.5, 0.5, 0.5, 0.5]
            mat.lightingModel = .constant
            mat.diffuse.contents = tex(m.diffuse) ?? NSColor.white
            mat.multiply.contents = NSColor(srgbRed: min(1, t[0] * 2), green: min(1, t[1] * 2), blue: min(1, t[2] * 2), alpha: 1)
            mat.transparency = min(1, t[3] * 2)
            mat.blendMode = fam == .additive ? .add : .alpha
            mat.writesToDepthBuffer = false
            mat.isDoubleSided = true
        case .unlit:
            mat.lightingModel = .constant
            mat.diffuse.contents = tex(m.diffuse) ?? NSColor(srgbRed: m.color[0], green: m.color[1], blue: m.color[2], alpha: 1)
        case .lit:
            mat.lightingModel = .blinn
            mat.diffuse.contents = tex(m.diffuse) ?? NSColor(srgbRed: m.color[0], green: m.color[1], blue: m.color[2], alpha: 1)
            if m.diffuse != nil {
                // _Color solo como tinte (normalizado): el toon del juego lo compensa con su rampa
                let cmax = max(m.color[0], m.color[1], m.color[2], 0.001)
                mat.multiply.contents = NSColor(srgbRed: m.color[0] / cmax, green: m.color[1] / cmax, blue: m.color[2] / cmax, alpha: 1)
            }
            if let n = tex(m.normal) { mat.normal.contents = n }
            if m.emissive?.hasSuffix("/_white.png") == false, let e = tex(m.emissive) {
                mat.emission.contents = e
                mat.emission.intensity = min(1, m.emissiveFactor)
            }
            mat.specular.contents = tex(m.specular) ?? NSColor(srgbRed: m.specularColor[0], green: m.specularColor[1], blue: m.specularColor[2], alpha: 1)
            mat.specular.intensity = m.specularFactor * 0.5
            mat.shininess = 1.0
            if m.transparent {
                mat.blendMode = .alpha
                mat.transparencyMode = .aOne
                mat.writesToDepthBuffer = false
                mat.transparency = m.color[3]
            }
            if m.rimFactor > 0 {
                // Borde iluminado (rim) del shader toon del juego, acotado al contorno
                mat.shaderModifiers = [.fragment: """
                    #pragma arguments
                    float3 rimColor;
                    float rimPower;
                    float rimFactor;
                    #pragma body
                    float rim = pow(1.0 - saturate(dot(_surface.normal, _surface.view)), max(rimPower, 1.0) * 2.5);
                    _output.color.rgb += rimColor * rim * rimFactor * 0.25;
                    """]
                mat.setValue(NSValue(scnVector3: SCNVector3(m.rimColor[0], m.rimColor[1], m.rimColor[2])), forKey: "rimColor")
                mat.setValue(NSNumber(value: Float(m.rimPower)), forKey: "rimPower")
                mat.setValue(NSNumber(value: Float(min(m.rimFactor, 2.5))), forKey: "rimFactor")
            }
        }
        for p in [mat.diffuse, mat.normal, mat.emission, mat.specular] {
            p.wrapS = .repeat
            p.wrapT = .repeat
            p.mipFilter = .linear
            p.contentsTransform = st
        }
        // TextureWrapMode Clamp de Unity: el degradado de la atmósfera del planeta va estirado ×5 en V y recortado (con
        // repeat salían cinco franjas celestes sobre todo el fondo)
        if m.tex?["_MainTex"]?.wrap == 1 {
            mat.diffuse.wrapS = .clamp
            mat.diffuse.wrapT = .clamp
        }
        return mat
    }
}

/// Generador determinista (SplitMix64): la misma noticia elige siempre los mismos triggers y planos (capturas estables).
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
