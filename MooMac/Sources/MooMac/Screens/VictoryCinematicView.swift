import AppKit
import Metal
import SceneKit
import SwiftUI

// Cinemática de victoria, como StageCinematicVictoryView: la escena 3D de la raza que ganó (económica, militar o científica),
// con su emperador, el narrador y los subtítulos. Va antes de la pantalla del fin (EndGamePopup.swift), también cuando gana un
// rival. Clic o Esc la saltan; MOO_NO_ANIM=1 la omite, y si faltan los archivos se pasa directo a la pantalla del fin.
// Los datos salen de tools/extraer_victoria.py; el emperador es el modelo de la audiencia (VictoryLeader).

/// Qué parte del fin de la partida ya se vio y se oyó. La voz suena una sola vez: en la cinemática o, si no la hay, en la pantalla del fin.
@MainActor final class VictoryCinema: ObservableObject {
    static let shared = VictoryCinema()
    @Published private var seen: Set<String> = []
    private var voiced: Set<String> = []

    private func key(_ store: GameStore, _ game: EndGameDto) -> String { "\(store.sessionGeneration)|\(game.id)" }

    /// La cinemática que toca ver ahora: espera a que pasen las pantallas del turno, como la pantalla del fin.
    func pending(_ store: GameStore) -> EndGameDto? {
        guard let game = store.endGame, let c = game.victoryCinematic, store.postTurnQueue.isEmpty, store.screen == .galaxy, store.menuRoute == nil,
              !seen.contains(key(store, game)), VictoriaEscena.disponible(c) else { return nil }
        return game
    }
    func finish(_ store: GameStore, _ game: EndGameDto) {
        seen.insert(key(store, game))
        store.objectWillChange.send()   // los atajos de la barra de menús (navegacionLibre) vuelven a estar disponibles
    }
    func replay(_ store: GameStore, _ game: EndGameDto) {
        voiced.remove("\(key(store, game))|\(game.victoryCinematic?.voicePath ?? "")")
        seen.remove(key(store, game))
    }

    /// true la primera vez que se pide esa frase en este fin de partida.
    func claimVoice(_ store: GameStore, _ game: EndGameDto, _ clip: String) -> Bool { voiced.insert("\(key(store, game))|\(clip)").inserted }
}

struct VictoryCinematicOverlay: View {
    @ObservedObject var store: GameStore
    @ObservedObject private var cinema = VictoryCinema.shared

    var body: some View {
        if let game = cinema.pending(store), let c = game.victoryCinematic {
            VictoryCinematicView(store: store, game: game, info: c).id(game.id)
        }
    }
}

private struct VictoryCinematicView: View {
    let store: GameStore
    let game: EndGameDto
    let info: VictoryCinematicDto

    @State private var escena: VictoriaEscena?
    @State private var frase = ""
    @State private var voz: Int?
    @State private var tareas: [Task<Void, Never>] = []
    @State private var fin = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let escena {
                VictoriaSceneView(escena: escena)
                    .allowsHitTesting(false)   // los clics van a la capa de salto, no a la SCNView
                GeometryReader { g in
                    let franja = g.size.height * 0.12
                    if !ColonizacionEscena.ultraancho(g.size) {
                        VStack(spacing: 0) { Color.black.frame(height: franja); Spacer(minLength: 0); Color.black.frame(height: franja) }
                    }
                    Text(frase)
                        .font(Moo.body(20)).foregroundStyle(.white).shadow(color: .black, radius: 3)
                        .multilineTextAlignment(.center)
                        .frame(width: g.size.width * 0.7, height: franja)
                        .offset(x: g.size.width * 0.15, y: g.size.height - franja)
                }
                .allowsHitTesting(false)
            }
            MooStage {
                VStack { Spacer(); HStack { Spacer(); MooButton(info.skipLabel, key: .escape, action: terminar) } }
                    .padding(.trailing, 24).padding(.bottom, 30)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Button(action: terminar) { Color.clear.contentShape(Rectangle()).frame(maxWidth: .infinity, maxHeight: .infinity) }
                .buttonStyle(.plain)
                .ignoresSafeArea()
        }
        .task { await empezar() }
        .onDisappear { soltar() }
    }

    private func empezar() async {
        let info = info
        guard let e = await Task.detached(priority: .userInitiated, operation: { VictoriaEscena.cargar(info) }).value else { return terminar() }
        guard !Task.isCancelled, !fin else { return e.soltar() }
        escena = e
        fputs("[victoria] cinemática \(info.type) de \(info.race) (\(info.model)), \(e.duracion) s\n", stderr)
        let audio = AudioManager.shared
        let tipo = info.type.uppercased()
        audio.setMusicOverride("VICTORY_\(tipo)")
        if info.type != "economic" { audio.play("VICTORY_\(tipo)_AMBIENCE") }   // la económica no tiene ambiente
        guard VictoriaEscena.tiemposFijos == nil else { frase = info.narration?.first?.text ?? ""; return }
        let inicio = ContinuousClock.now
        func en(_ s: Double, _ hacer: @escaping @MainActor () -> Void) {
            tareas.append(Task { @MainActor in
                try? await Task.sleep(until: inicio + .seconds(s))
                if !Task.isCancelled { hacer() }
            })
        }
        for s in e.efectos { en(s.segundos) { audio.play(s.clave) } }
        let lineas = info.narration ?? []
        for l in lineas {
            en(l.start) { frase = l.text }
            en(l.end) { if frase == l.text { frase = "" } }
        }
        // Se marca como dicha recién al empezar: si se salta antes, la dice la pantalla del fin
        if let clip = info.voicePath {
            en(lineas.first?.start ?? 1) { if VictoryCinema.shared.claimVoice(store, game, clip) { voz = audio.playVoice(clip) } }
        }
        en(e.duracion) { terminar() }
    }

    private func terminar() {
        guard !fin else { return }
        fputs("[victoria] fin de la cinemática\n", stderr)
        soltar()
        VictoryCinema.shared.finish(store, game)
    }

    /// Termina, se salta o la vista se va (otra partida, menú principal): nada de la cinemática sigue sonando ni en memoria.
    private func soltar() {
        guard !fin else { return }
        fin = true
        tareas.forEach { $0.cancel() }
        tareas = []
        let audio = AudioManager.shared
        audio.stop("VICTORY_\(info.type.uppercased())_AMBIENCE")
        for s in escena?.efectos ?? [] { audio.stop(s.clave) }
        if let voz { audio.stopVoice(token: voz) }
        // Si ganó el jugador, la pantalla del fin sigue con la misma música
        if game.isDefeat || !game.localWon { audio.setMusicOverride(nil) }
        escena?.soltar()
        escena = nil
    }
}

// MARK: - Escena 3D

/// Escena armada desde victoria/escenas/<tipo>_<raza>: el emperador, el escenario, la animación, las partículas y los fundidos.
/// Todo es función del instante, así que un segundo dado siempre se ve igual.
final class VictoriaEscena {
    struct J: Decodable {
        struct Node: Decodable { let name: String; let parent: Int; let t: [Float]; let r: [Float]; let s: [Float] }
        struct Sub: Decodable { let off: Int; let count: Int }
        struct Malla: Decodable { let file: String; let vertexCount: Int; let positions: Int; let normals: Int?; let uv: Int?; let subs: [Sub] }
        struct Mesh: Decodable { let node: Int; let mesh: Malla; let mats: [Int?] }
        struct Mat: Decodable {
            let name: String; let kind: String; let queue: Int; let fog: Bool
            let main: String?; let mainST: [CGFloat]?; let mainClamp: Bool?
            let glow: String?; let normal: String?; let distort: String?; let distortST: [Float]?
            let tint: [Float]?; let second: [Float]?; let factor: Float?; let beam: [Float]?
            let color: [Float]?; let spec: [Float]?; let gloss: Float?; let alpha: Float?
        }
        struct Cam: Decodable { let node: Int; let fov: Double; let near: Double; let far: Double; let background: [CGFloat] }
        struct Luz: Decodable { let color: [Float]; let intensity: Float; let r: [Float] }
        struct Niebla: Decodable { let color: [Float]; let density: Float }
        struct Particulas: Decodable { let name: String; let mat: Int; let count: Int; let off: Int; let life: Int; let maxSize: Float; let order: Int }
        struct Pista: Decodable { let node: Int; let kind: String; let data: Int }
        struct Clip: Decodable { let frames: Int; let fps: Double; let tracks: [Pista] }
        struct Lider: Decodable { let node: Int }
        struct Efecto: Decodable {
            let clave: String, segundos: Double
            init(from d: Decoder) throws {
                var c = try d.unkeyedContainer()
                clave = try c.decode(String.self)
                segundos = try c.decode(Double.self)
            }
        }
        let duration: Double; let fadeIn: [[Double]]; let fadeOut: [[Double]]; let vignette: Double; let bloom: [CGFloat]?
        let nodes: [Node]; let meshes: [Mesh]; let materials: [Mat]; let camera: Cam; let lights: [Luz]; let ambient: [[Float]]
        let particles: [Particulas]; let sfx: [Efecto]; let fog: Niebla?; let clips: [Clip]; let leader: Lider
    }

    static let raiz = URL(fileURLWithPath: MooPaths.extracted).appendingPathComponent("victoria")
    /// Gancho de capturas: MOO_VICTORIA_T=<s>[,<s>…] congela la cinemática en esos instantes; cada captura pasa al siguiente.
    static let tiemposFijos: [Double]? = ProcessInfo.processInfo.environment["MOO_VICTORIA_T"]
        .map { $0.split(separator: ",").compactMap { Double($0) } }.flatMap { $0.isEmpty ? nil : $0 }

    let scene: SCNScene
    let camara: SCNNode
    let duracion: Double
    let efectos: [J.Efecto]
    /// Pantalla ultraancha: CustomCameraPostFX divide el FOV por 1,3 y quita las franjas.
    var esUltraancho = false
    private let j: J
    private let lider: VictoryLeader
    private let pistas: [(track: CharacterPose.Track, frames: Int, fps: Double)]
    private var relojes: [SCNMaterial] = []   // partículas y haces: reciben el instante en `vT`
    private let telon: SCNMaterial

    /// Con las animaciones apagadas o sin los archivos extraídos no hay cinemática.
    static func disponible(_ c: VictoryCinematicDto) -> Bool {
        ProcessInfo.processInfo.environment["MOO_NO_ANIM"] != "1" && DiplomacyCharacter3D.available(c.model)
            && ["escenas/\(c.type)_\(c.race).json", "escenas/\(c.type)_\(c.race).bin", "lideres/\(c.race).json", "lideres/\(c.race).bin"]
                .allSatisfy { FileManager.default.fileExists(atPath: raiz.appendingPathComponent($0).path) }
    }

    /// Fuera del hilo principal. nil si algo no calza: se pasa a la pantalla del fin.
    static func cargar(_ c: VictoryCinematicDto) -> VictoriaEscena? {
        do { return try VictoriaEscena(c) } catch {
            fputs("[victoria] no se pudo armar \(c.type) de \(c.race): \(error)\n", stderr)
            return nil
        }
    }

    private struct Falla: Error { let que: String }

    private init(_ c: VictoryCinematicDto) throws {
        let base = Self.raiz.appendingPathComponent("escenas/\(c.type)_\(c.race)")
        let json = try Data(contentsOf: base.appendingPathExtension("json"))
        let j = try JSONDecoder().decode(J.self, from: json)
        let bin = try Data(contentsOf: base.appendingPathExtension("bin"), options: .mappedIfSafe)
        func tramo(_ d: Data, _ off: Int, _ n: Int) throws -> Data {
            guard off >= 0, n >= 0, off <= d.count - n else { throw Falla(que: "rango \(off)+\(n)") }
            return d.subdata(in: off..<(off + n))
        }

        // Nodos del prefab: el esqueleto del emperador no viene, solo la rama de la cámara que cuelga de él
        var nodos: [SCNNode] = [], rutas = [String?](repeating: nil, count: j.nodes.count)
        for (i, n) in j.nodes.enumerated() {
            guard n.parent < i, n.t.count == 3, n.r.count == 4, n.s.count == 3 else { throw Falla(que: "nodo \(i)") }
            let s = SCNNode()
            s.name = n.name
            s.simdPosition = SIMD3(n.t[0], n.t[1], n.t[2])
            s.simdOrientation = simd_quatf(ix: n.r[0], iy: n.r[1], iz: n.r[2], r: n.r[3])
            s.simdScale = SIMD3(n.s[0], n.s[1], n.s[2])
            if n.parent >= 0 { nodos[n.parent].addChildNode(s) }
            nodos.append(s)
            if n.parent == j.leader.node { rutas[i] = n.name } else if n.parent >= 0 { rutas[i] = rutas[n.parent].map { "\($0)/\(n.name)" } }
        }
        guard nodos.indices.contains(j.leader.node), nodos.indices.contains(j.camera.node), j.ambient.count == 3 else { throw Falla(que: "índices") }

        // Ambiente en tres colores (cielo, horizonte y suelo); el toon del emperador solo lleva uno
        let amb = j.ambient.map { SIMD3($0[0], $0[1], $0[2]) }
        guard let lider = VictoryLeader(stage: json, type: c.type, race: c.race, model: c.model, ambient: (amb[0] + amb[1] * 2 + amb[2]) / 4, mount: { scene in
            for (i, n) in j.nodes.enumerated() where n.parent < 0 { scene.rootNode.addChildNode(nodos[i]) }
            let hijos = rutas.enumerated().compactMap { i, r in r.map { ($0, nodos[i]) } }
            return (nodos[j.leader.node], Dictionary(hijos, uniquingKeysWith: { a, _ in a }))
        }) else { throw Falla(que: "emperador \(c.model)") }
        let scene = lider.scene
        let fondo = j.camera.background
        scene.background.contents = NSColor(srgbRed: fondo[0], green: fondo[1], blue: fondo[2], alpha: 1)

        // Animación legacy del prefab («Take 001»: cámara y naves de la militar, haz de la científica)
        pistas = try j.clips.flatMap { clip in
            try clip.tracks.map { t in
                let ancho = t.kind == "r" ? 4 : 3
                guard nodos.indices.contains(t.node), clip.frames > 0 else { throw Falla(que: "pista") }
                let d = try tramo(bin, t.data, clip.frames * ancho * 4).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                return (CharacterPose.Track(node: nodos[t.node], kind: t.kind, morph: 0, data: d, width: ancho), clip.frames, clip.fps)
            }
        }

        // Materiales y mallas: las naves de una flota comparten geometría
        let luz = Shaders(j)
        let mats = j.materials.map { luz.material($0) }
        for (m, d) in zip(mats, j.materials) where d.kind == "beam" { relojes.append(m) }
        var geometrias: [String: SCNGeometry] = [:]
        var transparentes: [(nodo: SCNNode, orden: Int, cola: Int, centro: SIMD3<Float>?)] = lider.glass.map { ($0, 0, 3000, nil) }
        for m in j.meshes {
            let clave = m.mesh.file + m.mats.map { "|\($0 ?? -1)" }.joined()
            guard nodos.indices.contains(m.node), m.mats.allSatisfy({ $0.map(mats.indices.contains) ?? true }) else { throw Falla(que: "malla") }
            if geometrias[clave] == nil {
                let d = try Data(contentsOf: Self.raiz.appendingPathComponent(m.mesh.file)), n = m.mesh.vertexCount
                func fuente(_ off: Int, _ s: SCNGeometrySource.Semantic, _ k: Int) throws -> SCNGeometrySource {
                    SCNGeometrySource(data: try tramo(d, off, n * k * 4), semantic: s, vectorCount: n, usesFloatComponents: true,
                                      componentsPerVector: k, bytesPerComponent: 4, dataOffset: 0, dataStride: k * 4)
                }
                var f = [try fuente(m.mesh.positions, .vertex, 3)]
                if let o = m.mesh.normals { f.append(try fuente(o, .normal, 3)) }
                if let o = m.mesh.uv { f.append(try fuente(o, .texcoord, 2)) }
                let usadas = zip(m.mesh.subs, m.mats).filter { $0.1 != nil }
                let g = SCNGeometry(sources: f, elements: try usadas.map {
                    SCNGeometryElement(data: try tramo(d, $0.0.off, $0.0.count * 4), primitiveType: .triangles, primitiveCount: $0.0.count / 3, bytesPerIndex: 4)
                })
                g.materials = usadas.map { mats[$0.1!] }
                geometrias[clave] = g
            }
            let nodo = nodos[m.node], usados = m.mats.compactMap { $0 }
            nodo.geometry = geometrias[clave]
            nodo.renderingOrder = usados.map { j.materials[$0].queue }.max() ?? 2000
            if usados.contains(where: { !mats[$0].writesToDepthBuffer }) { transparentes.append((nodo, 0, nodo.renderingOrder, nil)) }
        }
        for p in j.particles {
            guard j.materials.indices.contains(p.mat), p.count > 0 else { throw Falla(que: "partículas") }
            let datos = try tramo(bin, p.off, p.count * 80)
            let nodo = SCNNode(geometry: Shaders.particulas(p, luz, j.materials[p.mat], datos: datos, vida: try tramo(bin, p.life, 1024)))
            let centro = datos.withUnsafeBytes { b in
                stride(from: 0, to: p.count * 5, by: 5).reduce(SIMD4<Float>()) { $0 + b.loadUnaligned(fromByteOffset: $1 * 16, as: SIMD4<Float>.self) }
            } / Float(p.count)
            nodo.name = p.name
            scene.rootNode.addChildNode(nodo)
            relojes += nodo.geometry!.materials
            transparentes.append((nodo, p.order, j.materials[p.mat].queue, SIMD3(centro.x, centro.y, centro.z)))
        }

        // Cámara del prefab
        camara = nodos[j.camera.node]
        let sc = SCNCamera()
        if let b = j.bloom {
            sc.wantsHDR = true
            sc.wantsExposureAdaptation = false
            sc.bloomIntensity = b[0] * 0.5
            sc.bloomThreshold = b[1]
            sc.bloomBlurRadius = 14
        }
        camara.camera = sc

        // Viñeta y fundidos, delante de todo
        telon = Shaders.telon()
        let velo = SCNNode(geometry: Shaders.cuadros(1))
        velo.geometry!.materials = [telon]
        velo.renderingOrder = 20_000
        scene.rootNode.addChildNode(velo)

        self.j = j
        self.scene = scene
        self.lider = lider
        duracion = j.duration
        efectos = j.sfx

        // Como Unity: por orden, cola y de lejos a cerca (según la cámara a mitad de la cinemática)
        aplicar(duracion / 2)
        let ojo = camara.simdWorldPosition
        func distancia(_ n: SCNNode) -> Float { simd_distance(n.simdConvertPosition(SIMD3<Float>(n.boundingSphere.center), to: nil), ojo) }
        for (i, t) in transparentes.map({ t in (t, t.centro.map { simd_distance($0, ojo) } ?? distancia(t.nodo)) }).sorted(by: { ($0.0.orden, $0.0.cola, -$0.1) < ($1.0.orden, $1.0.cola, -$1.1) }).enumerated() {
            t.0.nodo.renderingOrder = 10_000 + i
        }
        // La niebla exponencial de la militar en el toon del emperador, que solo sabe de la lineal: igual a la distancia en que está
        if let f = j.fog {
            let z = simd_distance(nodos[j.leader.node].simdWorldPosition, ojo)
            let fin = z / max(1 - exp(-f.density * z), 1e-4)
            let rgb = f.color.prefix(3).reduce(0) { $0 * 256 + Int(($1 * 255).rounded()) }
            for m in lider.materials {
                guard let f5 = (m.value(forKey: "usF5") as? NSValue)?.scnVector4Value, let a = (m.value(forKey: "usAmbient") as? NSValue)?.scnVector4Value else { continue }
                m.setValue(NSValue(scnVector4: SCNVector4(f5.x, f5.y, 0, CGFloat(fin))), forKey: "usF5")
                m.setValue(NSValue(scnVector4: SCNVector4(a.x, a.y, a.z, CGFloat(rgb))), forKey: "usAmbient")
            }
        }
        aplicar(0)
    }

    /// Pone la escena en el instante `t` (segundos desde el inicio).
    func aplicar(_ t: Double) {
        let t = min(max(t, 0), duracion)
        for p in pistas {
            let x = min(t * p.fps, Double(p.frames - 1)), a = Int(x)
            p.track.apply(a, min(a + 1, p.frames - 1), Float(x - Double(a)))
        }
        lider.apply(t)
        for m in relojes { m.setValue(NSNumber(value: Float(t)), forKey: "vT") }
        guard let sc = camara.camera else { return }
        // Unity ignora la escala de la cámara (la de la económica cuelga del esqueleto) y SceneKit mide con ella los planos de recorte
        let w = camara.simdWorldTransform.columns.0, k = Double(max(simd_length(SIMD3(w.x, w.y, w.z)), 1e-4))
        sc.zNear = j.camera.near / k
        sc.zFar = j.camera.far / k
        sc.fieldOfView = esUltraancho ? j.camera.fov / 1.3 : j.camera.fov
        func curva(_ ks: [[Double]]) -> Double {
            let x = t / duracion
            guard let i = ks.firstIndex(where: { $0[0] >= x }) else { return ks.last?[1] ?? 1 }
            guard i > 0 else { return ks[0][1] }
            let a = ks[i - 1], b = ks[i]
            return a[1] + (b[1] - a[1]) * (x - a[0]) / max(b[0] - a[0], 1e-6)
        }
        telon.setValue(NSValue(scnVector4: SCNVector4(CGFloat(curva(j.fadeIn) * curva(j.fadeOut)), CGFloat(j.vignette * 0.1), CGFloat(sc.zNear * 1.02), 0)), forKey: "vF")
    }

    /// SceneKit retiene geometrías y texturas si la escena se suelta armada.
    func soltar() {
        scene.rootNode.enumerateHierarchy { n, _ in
            n.geometry?.materials = []
            n.geometry = nil
            n.skinner = nil
            n.morpher = nil
        }
        for n in scene.rootNode.childNodes { n.removeFromParentNode() }
        UnityShading.release()
    }

    /// Hoja de contacto sin abrir ventana: MOO_RENDER_VICTORIA="<tipo>|<raza>|<modelo>|<s>,<s>…|<prefijo de salida>[;…]"
    static func renderIfRequested() {
        guard let pedido = ProcessInfo.processInfo.environment["MOO_RENDER_VICTORIA"] else { return }
        for p in pedido.split(separator: ";").map({ $0.split(separator: "|").map(String.init) }) where p.count == 5 {
            let c = VictoryCinematicDto(type: p[0], race: p[1], model: p[2], raceName: "", voicePath: nil, narration: nil, skipLabel: "")
            guard let e = cargar(c) else { continue }
            let r = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
            r.scene = e.scene
            r.pointOfView = e.camara
            for t in p[3].split(separator: ",").compactMap({ Double($0) }) {
                e.aplicar(t)
                SCNTransaction.flush()
                let img = r.snapshot(atTime: 0, with: CGSize(width: 1280, height: 800), antialiasingMode: .multisampling4X)
                guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { continue }
                try? png.write(to: URL(fileURLWithPath: "\(p[4])_\(String(format: "%05.2f", t)).png"))
            }
            e.soltar()
        }
        exit(0)
    }
}

// MARK: - Materiales

/// Los shaders de Unity de estas escenas, a partir de su GLSL. Como en UnityShading, la cuenta va en gamma sobre las texturas
/// crudas y pasa a lineal al final. Luces, ambiente y niebla son fijos en cada escena y van como texto, no como uniformes.
private struct Shaders {
    private let luces: String, ambiente: String, niebla: VictoriaEscena.J.Niebla?

    init(_ j: VictoriaEscena.J) {
        luces = j.lights.map { l in
            let d = simd_quatf(ix: l.r[0], iy: l.r[1], iz: l.r[2], r: l.r[3]).act(SIMD3(0, 0, 1))   // hacia la luz
            return "L = normalize((scn_frame.viewTransform * float4(\(Self.f([d.x, d.y, d.z])), 0.0)).xyz); LC = float3(\(Self.f(l.color.prefix(3).map { $0 * l.intensity }))); LUZ\n"
        }.joined()
        ambiente = "mix(float3(\(Self.f(j.ambient[1]))), Nw.y > 0.0 ? float3(\(Self.f(j.ambient[0]))) : float3(\(Self.f(j.ambient[2]))), abs(Nw.y))"
        niebla = j.fog
    }

    static func f(_ v: any Sequence<Float>) -> String { v.map { String(format: "%.5f", $0) }.joined(separator: ", ") }

    private static let lineal = "col = saturate(col);\ncol = select(pow((col + 0.055) / 1.055, 2.4), col / 12.92, col <= 0.04045);\n"
    /// Lo aditivo, que Unity suma en gamma y SceneKit en lineal: lo que aportaría sobre un fondo medio (0,15). Sin esto los brillos
    /// tenues se pierden sobre el cielo.
    private static let linealAditivo = "col = pow(saturate(col) + 0.15, 2.2) - 0.0154;\n"

    /// Unity FOG_EXP: exp(−densidad · distancia). Lo aditivo se apaga hacia negro.
    private func nublar(_ m: VictoriaEscena.J.Mat) -> String {
        guard m.fog, let n = niebla else { return "" }
        let color = m.kind == "additive" || m.kind == "beam" ? "0.0" : Self.f(n.color.prefix(3))
        return "col = mix(float3(\(color)), col, exp(_surface.position.z * length(scn_frame.viewTransform[0].xyz) * \(n.density)));\n"
    }

    private func textura(_ rel: String?) -> MTLTexture? { rel.flatMap { UnityShading.texture(VictoriaEscena.raiz.appendingPathComponent($0)) } }

    func material(_ m: VictoriaEscena.J.Mat) -> SCNMaterial {
        let s = SCNMaterial()
        s.name = m.name
        s.lightingModel = .constant
        // Unlit dibuja solo la cara de adelante (en la económica la cámara pasa por detrás de la pared); partículas y haces, las dos
        s.isDoubleSided = !["opaque", "alpha"].contains(m.kind)
        s.diffuse.contents = textura(m.main) ?? NSColor.white
        let st = m.mainST ?? [1, 1, 0, 0]
        var x = SCNMatrix4Identity
        x.m11 = st[0]; x.m22 = st[1]; x.m41 = st[2]; x.m42 = 1 - st[1] - st[3]
        s.diffuse.contentsTransform = x
        s.diffuse.wrapS = m.mainClamp == true ? .clamp : .repeat
        s.diffuse.wrapT = s.diffuse.wrapS
        s.diffuse.mipFilter = .linear
        var args = "", cuerpo: String, salida = "float4(col, 1.0)"
        switch m.kind {
        case "opaque":
            s.blendMode = .replace
            cuerpo = "float3 col = m.rgb;\n"
        case "alpha", "alphaTint":
            s.blendMode = .alpha
            cuerpo = m.kind == "alpha" ? "float4 c = m;\n" : "float4 c = 2.0 * float4(\(Self.f(m.tint!))) * m;\n"
            cuerpo += "float3 col = c.rgb; float a = saturate(c.a);\n"
            salida = "float4(col * a, a)"
        case "additive":
            s.blendMode = .add
            cuerpo = "float4 c = 2.0 * float4(\(Self.f(m.tint!))) * m;\nfloat3 col = c.rgb * saturate(c.a);\n"
        case "beam":   // Moo/Tactical Long Beams
            s.blendMode = .add
            args = "texture2d<float> vMain;\ntexture2d<float> vDist;\nfloat vT;\n"
            s.setValue(SCNMaterialProperty(contents: textura(m.main) as Any), forKey: "vMain")
            s.setValue(SCNMaterialProperty(contents: textura(m.distort) as Any), forKey: "vDist")
            s.setValue(NSNumber(value: Float(0)), forKey: "vT")
            s.diffuse.contentsTransform = SCNMatrix4Identity
            let b = m.beam!, d = m.distortST!, sm = st.map { Float($0) }
            cuerpo = """
                constexpr sampler vS(filter::linear, mip_filter::linear, address::repeat);
                #define U(p) float2((p).x, 1.0 - (p).y)
                float2 u = U(_surface.diffuseTexcoord);
                float2 stM = float2(\(Self.f(sm[0..<2]))), stD = float2(\(Self.f(d[0..<2])));
                float2 u1 = float2(u.x + vT * 0.05 * \(b[0]), u.y) * stM, u2 = float2(u.x + vT * \(b[0] * b[1]), u.y) * stM;
                float2 d1 = float2(u.x + vT * 0.05 * \(b[2]), u.y) * stD, d2 = float2(-(u.x + vT * \(b[2])), u.y) * stD;
                float2 q = ((vDist.sample(vS, U(d1)) * vDist.sample(vS, U(d2)) * 0.2 - 0.1) * \(b[3])).xy;
                u1 += q; u2 += q;
                u1.y = saturate(u1.y + \(b[3] * 0.05)); u2.y = -saturate(u2.y + \(b[3] * 0.05));
                float4 m1 = vMain.sample(vS, U(u1)), tint = float4(\(Self.f(m.tint!)));
                float4 c = (2.0 * m1 * tint + vMain.sample(vS, U(u2)) * float4(\(Self.f(m.second!))) * 2.0) * \(m.factor!);
                float3 col = c.rgb * saturate(c.a);

                """
        default:   // lit | ship | shipAlpha: difuso y especular con las luces del prefab
            s.lightingModel = .lambert   // solo para que SceneKit aplique el normal map a _surface.normal
            s.isDoubleSided = false
            s.blendMode = .replace
            if let n = textura(m.normal) { s.normal.contents = n; s.normal.wrapS = .repeat; s.normal.wrapT = .repeat }
            if m.glow != nil {
                args = "texture2d<float> vGlow;\n"
                s.setValue(SCNMaterialProperty(contents: textura(m.glow) as Any), forKey: "vGlow")
            }
            let brillo = "pow(max(dot(N, normalize(L + V)), 1e-5), \(max(m.gloss! * 128, 1)))"
            cuerpo = """
                float3 N = normalize(_surface.normal), V = normalize(_surface.view), L, LC;
                float3 Nw = normalize((scn_frame.inverseViewTransform * float4(N, 0.0)).xyz);
                float3 alb = m.rgb * float3(\(Self.f(m.color ?? [1, 1, 1])));
                float3 col = alb * \(ambiente);
                #define LUZ col += LC * (alb * max(dot(N, L), 0.0) + float3(\(Self.f(m.spec!))) * \(brillo) * step(0.0, dot(N, L)));
                \(luces)
                """
            if m.glow != nil {
                cuerpo += "constexpr sampler vS(filter::linear, mip_filter::linear, address::repeat);\ncol += vGlow.sample(vS, _surface.diffuseTexcoord).rgb;\n"
            }
            if let a = m.alpha {
                s.blendMode = .alpha
                salida = "float4(col * \(a), \(a))"
            }
        }
        s.writesToDepthBuffer = s.blendMode == .replace
        s.shaderModifiers = [.fragment: "#pragma arguments\n\(args)#pragma body\nfloat4 m = _surface.diffuse;\n\(cuerpo)\(nublar(m))\(s.blendMode == .add ? Self.linealAditivo : Self.lineal)_output.color = \(salida);"]
        return s
    }

    // MARK: Partículas

    /// `n` cuadrados sin tamaño: la posición lleva el número de cada uno y el shader los pone en su lugar.
    static func cuadros(_ n: Int) -> SCNGeometry {
        var pos: [Float] = [], uv: [Float] = [], idx: [UInt32] = []
        for i in 0..<n {
            for (u, v) in [(0, 0), (1, 0), (1, 1), (0, 1)] as [(Float, Float)] { pos += [Float(i), 0, 0]; uv += [u, v] }
            let b = UInt32(i * 4)
            idx += [b, b + 1, b + 2, b, b + 2, b + 3]
        }
        func datos<T>(_ a: [T]) -> Data { a.withUnsafeBufferPointer { Data(buffer: $0) } }
        let g = SCNGeometry(sources: [
            SCNGeometrySource(data: datos(pos), semantic: .vertex, vectorCount: n * 4, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12),
            SCNGeometrySource(data: datos(uv), semantic: .texcoord, vectorCount: n * 4, usesFloatComponents: true, componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: 8),
        ], elements: [SCNGeometryElement(data: datos(idx), primitiveType: .triangles, primitiveCount: n * 2, bytesPerIndex: 4)])
        // El tamaño real lo pone el shader: sin esto SceneKit los descarta por fuera de cuadro
        g.boundingBox = (SCNVector3(-5000, -5000, -5000), SCNVector3(5000, 5000, 5000))
        return g
    }

    /// Textura de float4 para leer los datos de cada partícula en el shader de vértices.
    private static func tabla(_ d: Data, ancho: Int) -> MTLTexture? {
        let alto = (d.count / 16 + ancho - 1) / ancho
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: ancho, height: alto, mipmapped: false)
        guard let t = UnityShading.device?.makeTexture(descriptor: desc) else { return nil }
        let lleno = d + Data(count: ancho * alto * 16 - d.count)
        lleno.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, ancho, alto), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: ancho * 16) }
        return t
    }

    /// Sistema de partículas de Unity ya sorteado por el extractor: 5 float4 por partícula (posición y nacimiento, velocidad y vida,
    /// aceleración y tamaño, color, giro) y 32 muestras de tinte y tamaño a lo largo de la vida.
    static func particulas(_ p: VictoriaEscena.J.Particulas, _ sh: Shaders, _ m: VictoriaEscena.J.Mat, datos: Data, vida: Data) -> SCNGeometry {
        let g = cuadros(p.count), s = sh.material(m)
        s.setValue(SCNMaterialProperty(contents: tabla(datos, ancho: 1000) as Any), forKey: "vDatos")
        s.setValue(SCNMaterialProperty(contents: tabla(vida, ancho: 32) as Any), forKey: "vVida")
        s.setValue(NSNumber(value: Float(0)), forKey: "vT")
        s.shaderModifiers = [
            .geometry: """
                #pragma arguments
                texture2d<float> vDatos;
                texture2d<float> vVida;
                float vT;
                #pragma varyings
                float4 vTinte;
                #pragma body
                uint i = uint(_geometry.position.x + 0.5);
                uint2 o = uint2((i % 200) * 5, i / 200);
                float4 a = vDatos.read(o), b = vDatos.read(o + uint2(1, 0)), c = vDatos.read(o + uint2(2, 0));
                float edad = vT - a.w, u = edad / b.w;
                float x = saturate(u) * 31.0;
                uint k = uint(x);
                float4 tinte = mix(vVida.read(uint2(k, 0)), vVida.read(uint2(min(k + 1, 31u), 0)), fract(x));
                float talla = mix(vVida.read(uint2(k, 1)).x, vVida.read(uint2(min(k + 1, 31u), 1)).x, fract(x));
                float2 giro = vDatos.read(o + uint2(4, 0)).xy;
                float4 v = scn_frame.viewTransform * float4(a.xyz + b.xyz * edad + 0.5 * c.xyz * edad * edad, 1.0);
                // m_MaxParticleSize: tope como fracción del alto de la pantalla
                float lado = min(c.w * talla * length(scn_frame.viewTransform[0].xyz), \(p.maxSize) * 2.0 * abs(v.z) / scn_frame.projectionTransform[1][1]);
                lado = u >= 0.0 && u < 1.0 ? lado : 0.0;
                float an = giro.x + giro.y * edad;
                float2 q = float2(_geometry.texcoords[0].x - 0.5, 0.5 - _geometry.texcoords[0].y) * lado;
                v.xy += float2(q.x * cos(an) - q.y * sin(an), q.x * sin(an) + q.y * cos(an));
                _geometry.position = float4((scn_node.inverseModelViewTransform * v).xyz, 1.0);
                out.vTinte = vDatos.read(o + uint2(3, 0)) * tinte;
                """,
            .fragment: s.shaderModifiers![.fragment]!
                .replacingOccurrences(of: "#pragma body", with: "#pragma varyings\nfloat4 vTinte;\n#pragma body")
                .replacingOccurrences(of: "float4 m = _surface.diffuse;", with: "float4 m = _surface.diffuse * in.vTinte;"),
        ]
        g.materials = [s]
        return g
    }

    /// Velo negro de pantalla completa: la viñeta de Unity (1 − intensidad · 0,1 · distancia²) por el fundido.
    static func telon() -> SCNMaterial {
        let s = SCNMaterial()
        s.lightingModel = .constant
        s.isDoubleSided = true
        s.blendMode = .multiply
        s.writesToDepthBuffer = false
        s.setValue(NSValue(scnVector4: SCNVector4(0, 0, 1, 0)), forKey: "vF")
        s.shaderModifiers = [
            .geometry: """
                #pragma arguments
                float4 vF;
                #pragma body
                float2 e = _geometry.texcoords[0] * 2.0 - 1.0;
                float4 v = float4(e.x * vF.z / scn_frame.projectionTransform[0][0], e.y * vF.z / scn_frame.projectionTransform[1][1], -vF.z, 1.0);
                _geometry.position = float4((scn_node.inverseModelViewTransform * v).xyz, 1.0);
                """,
            .fragment: """
                #pragma arguments
                float4 vF;
                #pragma body
                float2 e = _surface.diffuseTexcoord * 2.0 - 1.0;
                _output.color = float4(float3(pow(saturate(vF.x * (1.0 - dot(e, e) * vF.y)), 2.2)), 1.0);
                """,
        ]
        return s
    }
}

// MARK: - Vista

/// SCNView que avanza la cinemática en cada cuadro y también justo antes de un snapshot (captura sin pantalla), como ColonizacionSCNView.
private final class VictoriaSCNView: SCNView, SCNSceneRendererDelegate {
    var escena: VictoriaEscena?
    var inicio = CACurrentMediaTime()
    private var offscreen: SCNRenderer?
    private var fijo = 0

    private var instante: Double {
        if let ts = VictoriaEscena.tiemposFijos { return ts[min(fijo, ts.count - 1)] }
        return CACurrentMediaTime() - inicio
    }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) { escena?.aplicar(instante) }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        escena?.esUltraancho = ColonizacionEscena.ultraancho(newSize)
    }

    override func snapshot() -> NSImage {
        escena?.aplicar(instante)
        if let ts = VictoriaEscena.tiemposFijos {
            fputs("[victoria] captura en t=\(instante) s\n", stderr)
            fijo = min(fijo + 1, ts.count - 1)
        }
        SCNTransaction.flush()
        guard let scene, bounds.width > 0, bounds.height > 0 else { return super.snapshot() }
        let r = offscreen ?? SCNRenderer(device: device ?? MTLCreateSystemDefaultDevice(), options: nil)
        offscreen = r
        r.scene = scene
        r.pointOfView = pointOfView
        let k = window?.backingScaleFactor ?? 2
        let img = r.snapshot(atTime: CACurrentMediaTime(), with: CGSize(width: bounds.width * k, height: bounds.height * k), antialiasingMode: .multisampling4X)
        img.size = bounds.size
        return img
    }

    func soltar() {
        isPlaying = false
        rendersContinuously = false
        delegate = nil
        escena = nil
        offscreen?.scene = nil
        offscreen = nil
        pointOfView = nil
        scene = nil
    }
}

private struct VictoriaSceneView: NSViewRepresentable {
    let escena: VictoriaEscena

    func makeNSView(context: Context) -> VictoriaSCNView {
        let v = VictoriaSCNView(frame: .zero, options: [SCNView.Option.preferredRenderingAPI.rawValue: SCNRenderingAPI.metal.rawValue])
        v.escena = escena
        v.scene = escena.scene
        v.pointOfView = escena.camara
        v.delegate = v
        v.isPlaying = true
        v.rendersContinuously = true
        v.backgroundColor = .black
        v.antialiasingMode = .multisampling4X
        v.inicio = CACurrentMediaTime()
        return v
    }

    func updateNSView(_ v: VictoriaSCNView, context: Context) {}

    static func dismantleNSView(_ v: VictoriaSCNView, coordinator: ()) { v.soltar() }
}
