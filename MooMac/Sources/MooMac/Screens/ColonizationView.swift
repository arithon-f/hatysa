import AppKit
import SceneKit
import SwiftUI

// Secuencia de colonización, como StageColonizationView + UIStateColonization + SWFColonization del juego:
// 1. Cinemática del bioma (ContentPrefabs/Cinematics/ColonizationCinematic_<bioma>, extraída por
//    tools/extraer_colonizacion.py): pintura mate en capas, cámara y nave colonia de la raza animadas 20 s.
//    Suena MUSIC_COLONY_FOUNDED, el ambiente del bioma (COLONIZATION_AMBIENT) y, al poco, la nave (COLONIZATION_SHIP_SFX).
//    Abajo a la izquierda, los datos del planeta (SWFColonization.ShowPlanetInfo). Clic o Esc la saltan
//    (el juego muestra SKIP al tocar una tecla y Esc sale: UIStateColonization.OnEscape).
//    Options ▸ EVENTS decide si se ve, si sale una ventana (ColonyFoundedPanel) o si se pasa directo a la colonia (la de Orion se ve siempre); MOO_NO_ANIM=1 la omite.
//    «Reducir animaciones» no la omite (es otra opción).
// 2. Abre la colonia (GameStore.terminarColonizacion). El original pide el nombre del sistema (SWFPopupRenameSystem);
//    aquí no se pregunta: se renombra con el lápiz de la pantalla de la colonia.

struct ColonizationOverlay: View {
    @ObservedObject var store: GameStore

    var body: some View {
        // Espera a que se vean las pantallas del turno (audiencias como la presentación de una raza nueva, Consejo,
        // GNN, combate): si no, la cinemática las tapa y su música y su voz suenan a la vez
        if let c = store.colonizacion, store.postTurnQueue.isEmpty {
            if MooPrefs.event(.colonization) == .notice, !c.isOrion {
                Color.clear.task(id: c.planetId) {
                    Self.sound()
                    await store.terminarColonizacion(c)
                }
            } else if MooPrefs.event(.colonization) == .panel, !c.isOrion {
                MooStage { ColonyFoundedPanel(store: store, info: c).id(c.planetId).onAppear { Self.sound() } }
            } else {
                ColonizationView(store: store, info: c)
                    .id(c.planetId)
                    .transition(.opacity)
            }
        }
    }

    /// Sin cinemática no hay música ni nave: suena la colonización del mapa (la que el juego usa con las colonias ajenas).
    static func sound() { AudioManager.shared.play("SFX_IA_COLONIZE") }
}

private struct ColonizationView: View {
    @ObservedObject var store: GameStore
    let info: ColonizacionDto

    private enum Fase { case cine, fin }
    @State private var fase: Fase = .cine
    @State private var escena: ColonizacionEscena?
    @State private var negro = 0.0
    @State private var frase = ""
    @State private var voz: Int?
    /// Retraso de la nave y duración de la cinemática: se cancelan al cerrarse la vista (cambio de partida, menú principal).
    @State private var tareas: [Task<Void, Never>] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if fase == .cine, let escena {
                // Sin ignoresSafeArea: la barra de título cuenta como safe area y la escena y las franjas se correrían 32 pt
                // hacia arriba, dejando la franja superior más delgada que la inferior en ventana
                ColonizacionSceneView(escena: escena)
                    .allowsHitTesting(false)   // los clics van a la capa de salto de abajo, no a la SCNView
                franjasCine.allowsHitTesting(false)
                subtitulo.allowsHitTesting(false)
                MooStage {
                    ZStack(alignment: .topLeading) {
                        panelPlaneta
                            .offset(x: 37.5, y: 578)
                        VStack { Spacer(); HStack { Spacer(); botonSkip } }
                            .padding(.trailing, 24).padding(.bottom, 30)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)   // el botón de salto queda en la esquina de la ventana, no del 16:10
                }
                Color.black.opacity(negro).ignoresSafeArea().allowsHitTesting(false)
                // Clic en cualquier parte o Esc: salta la cinemática
                Button { terminarCine() } label: {
                    Color.clear.contentShape(Rectangle()).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .buttonStyle(.plain)
                .ignoresSafeArea()
            }
        }
        .task { await empezar() }
        .onDisappear { limpiar() }
    }

    /// Franjas negras del modo cinemático (CustomCameraPostFX.cinematicMode con el shader InGamePostVFX: negro donde
    /// uv.y ≤ 0,12 o uv.y > 0,88). En pantallas ultraanchas (ancho / alto entero ≥ 2) no hay franjas.
    private var franjasCine: some View {
        GeometryReader { g in
            if !ColonizacionEscena.ultraancho(g.size) {
                VStack(spacing: 0) {
                    Color.black.frame(height: g.size.height * 0.12)
                    Spacer(minLength: 0)
                    Color.black.frame(height: g.size.height * 0.12)
                }
            }
        }
    }

    /// Subtítulo del narrador (CinematicSubtitlePlayer), sobre la franja inferior.
    private var subtitulo: some View {
        GeometryReader { g in
            Text(frase)
                .font(Moo.body(20))
                .foregroundStyle(.white)
                .shadow(color: .black, radius: 3)
                .frame(width: g.size.width, height: g.size.height * 0.12)
                .offset(y: g.size.height * 0.88)
        }
    }

    // MARK: Panel de datos (Colonization.swf: planetInfo en (50, 650) de 1920×1080, a 0,75)

    private var panelPlaneta: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                marcador
                Text(info.title.uppercased())
                    .font(Moo.title(22))
                    .tracking(0.6)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.8), radius: 3)
            }
            separador.opacity(0.5).padding(.leading, 15).padding(.top, 6)
            Spacer().frame(height: 26)
            ForEach(Array(info.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 0) {
                    Text(DiplomacyActiveTreatyDto.sentence(row.first ?? ""))
                        .font(Moo.body(13))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .fixedSize()
                        .frame(minWidth: 75, alignment: .leading)
                        .padding(.trailing, 8)
                    Text(row.count > 1 ? row[1] : "")
                        .font(Moo.body(13, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .shadow(color: .black.opacity(0.8), radius: 2)
                .frame(height: 19.5, alignment: .leading)
                separador.opacity(0.25)
            }
        }
        .frame(width: 260, alignment: .leading)
    }

    private var marcador: some View {
        Group {
            if let img = AssetCatalog.shared.swf("Colonization", 2) {
                Image(nsImage: img).resizable().interpolation(.none)
            } else {
                Rectangle().fill(Moo.marker)
            }
        }
        .frame(width: 5.5, height: 5.5)
    }

    private var separador: some View {
        Group {
            if let img = AssetCatalog.shared.swf("Colonization", 4) {
                Image(nsImage: img).resizable()
            } else {
                Rectangle().fill(Color.white)
            }
        }
        .frame(width: 180, height: 1)
    }

    private var botonSkip: some View {
        MooButton(info.skipLabel, key: .escape, action: terminarCine)
    }

    // MARK: Secuencia

    private func empezar() async {
        let sinAnimacion = ProcessInfo.processInfo.environment["MOO_NO_ANIM"] == "1"
        if !sinAnimacion, let e = ColonizacionEscena.cargar(info) {
            escena = e
            AudioManager.shared.setMusicOverride("MUSIC_COLONY_FOUNDED")
            AudioManager.shared.play("COLONIZATION_AMBIENT", params: [info.biomeSound])
            tareas.append(Task { @MainActor in
                // StageColonizationView.RunSFXDelayTimer: la nave suena tras el retraso del bioma (~1 s)
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, fase == .cine else { return }
                AudioManager.shared.play("COLONIZATION_SHIP_SFX", params: [info.biomeSound])
            })
            if let lineas = info.narration, let primera = lineas.first {
                tareas.append(Task { @MainActor in
                    // PlayOrionSoundDelay: la voz parte con la primera línea
                    let inicio = ContinuousClock.now
                    for l in lineas {
                        try? await Task.sleep(until: inicio + .seconds(l.start))
                        guard !Task.isCancelled else { return }
                        if l == primera { voz = AudioManager.shared.playVoice("cutscenes/\(info.race)") }
                        frase = l.text
                        try? await Task.sleep(until: inicio + .seconds(l.end))
                        guard !Task.isCancelled else { return }
                        frase = ""
                    }
                })
            }
            if ColonizacionEscena.tiemposFijos == nil { tareas.append(Task { @MainActor in
                // Al terminar la animación el juego espera blackScreenTime (3 s) y sale; aquí, fundido a negro
                try? await Task.sleep(for: .seconds(max(1, e.duracion - 1)))
                guard !Task.isCancelled, fase == .cine else { return }
                withAnimation(.easeIn(duration: 1)) { negro = 1 }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                terminarCine()
            }) }
        } else {
            ColonizationOverlay.sound()
            terminarCine()
        }
    }

    /// La vista se cierra por cualquier camino: sin tareas pendientes ni sonidos de la cinemática sobre la partida siguiente.
    private func limpiar() {
        tareas.forEach { $0.cancel() }
        tareas = []
        guard fase == .cine else { return }
        fputs("[colonizar] vista cerrada en plena cinemática de \(info.name)\n", stderr)
        AudioManager.shared.stop("COLONIZATION_AMBIENT", params: [info.biomeSound])
        AudioManager.shared.stop("COLONIZATION_SHIP_SFX", params: [info.biomeSound])
        if let voz { AudioManager.shared.stopVoice(token: voz) }
        AudioManager.shared.setMusicOverride(nil)
        escena = nil
    }

    private func terminarCine() {
        guard fase == .cine else { return }
        fputs("[colonizar] fin de la cinemática de \(info.name)\n", stderr)
        tareas.forEach { $0.cancel() }
        tareas = []
        AudioManager.shared.stop("COLONIZATION_AMBIENT", params: [info.biomeSound])
        AudioManager.shared.stop("COLONIZATION_SHIP_SFX", params: [info.biomeSound])
        if let voz { AudioManager.shared.stopVoice(token: voz) }
        AudioManager.shared.setMusicOverride(nil)
        escena = nil
        cerrar()
    }

    private func cerrar() {
        guard fase != .fin else { return }
        fputs("[colonizar] se abre la colonia \(info.name)\n", stderr)
        fase = .fin
        Task { await store.terminarColonizacion(info) }
    }
}

// MARK: - Escena 3D

/// Escena armada desde escena.json / nave.json, con las pistas de la animación muestreadas a 30 fps.
final class ColonizacionEscena {
    struct Pista {
        let node: SCNNode
        let kind: String   // t | r | s
        let data: [Float]
    }

    let scene: SCNScene
    let camara: SCNNode
    let pistas: [Pista]
    let frames: Int
    let fps: Double
    var duracion: Double { Double(max(frames - 1, 1)) / fps }
    /// Planos de recorte de Unity y el FOV animado de FOVToCamera (nodo y factor), que se aplican en cada cuadro.
    private let near: Double, far: Double
    private let fov: (nodo: SCNNode, factor: Double)?
    private let fovBase: Double
    /// Pantalla ultraancha: CustomCameraPostFX divide el FOV por fovFactor (1,3) y quita las franjas.
    var esUltraancho = false

    /// CustomCameraPostFX.CheckAspect: Screen.width / Screen.height es división entera, así que solo cuenta desde 2:1.
    static func ultraancho(_ size: CGSize) -> Bool {
        size.height > 0 && Int(size.width) / Int(size.height) >= 2
    }
    /// AutoTranslate: posición de mundo inicial y velocidad de cada nube.
    var derivas: [(nodo: SCNNode, base: SIMD3<Float>, v: SIMD3<Float>)] = []

    /// Gancho de capturas: MOO_COLONIZAR_T=<s>[,<s>…] congela la cinemática en esos instantes; cada captura interna
    /// (snapshot) pasa al siguiente. Sin fundido ni salida automática.
    static let tiemposFijos: [Double]? = ProcessInfo.processInfo.environment["MOO_COLONIZAR_T"]
        .map { $0.split(separator: ",").compactMap { Double($0) } }.flatMap { $0.isEmpty ? nil : $0 }

    private init(scene: SCNScene, camara: SCNNode, pistas: [Pista], frames: Int, fps: Double,
                 near: Double, far: Double, fov: (nodo: SCNNode, factor: Double)?) {
        self.scene = scene
        self.camara = camara
        self.pistas = pistas
        self.frames = frames
        self.fps = fps
        self.near = near
        self.far = far
        self.fov = fov
        self.fovBase = Double(camara.camera?.fieldOfView ?? 30)
    }

    static let raiz = URL(fileURLWithPath: MooPaths.extracted).appendingPathComponent("colonizacion")

    struct J: Decodable {
        struct Node: Decodable { let name: String; let parent: Int; let t: [Float]; let r: [Float]; let s: [Float] }
        struct Sub: Decodable { let indices: Int; let count: Int; let material: Int }
        struct Mesh: Decodable {
            let name: String; let node: Int; let vertexCount: Int; let positions: Int
            let normals: Int?; let uv: Int?; let colors: Int?; let submeshes: [Sub]
        }
        struct Tex: Decodable { let path: String; let scale: [Float]; let offset: [Float]; let wrap: Int }
        struct Mat: Decodable {
            let name: String; let shaderPath: String; let colors: [String: [Float]]; let tex: [String: Tex]; let queue: Int
            let diffuse: String?; let normal: String?; let emissive: String?
        }
        struct Cam: Decodable {
            let node: Int; let fov: Double; let near: Double; let far: Double
            let fovNode: Int?; let fovFactor: Double?   // FOVToCamera (desert, tundra)
        }
        struct Light: Decodable { let node: Int; let type: Int; let color: [Float]; let intensity: Float }
        struct Track: Decodable { let node: Int; let kind: String; let data: Int }
        struct Clip: Decodable { let frames: Int; let fps: Double; let tracks: [Track] }
        let nodes: [Node]
        let meshes: [Mesh]
        let materials: [Mat]
        let camera: Cam?
        let lights: [Light]?
        let clips: [Clip]?
        let shipNode: Int?
        let moonNode: Int?
        struct Drift: Decodable { let node: Int; let velocity: [Float] }
        let drift: [Drift]?   // AutoTranslate: nubes que se desplazan a velocidad fija en el mundo (arid, gaia)
    }

    /// Tramo de `bin` validado contra negativos, desbordamiento y fin de archivo.
    private static func slice(_ bin: Data, offset: Int, length: Int) -> Data? {
        guard offset >= 0, length >= 0 else { return nil }
        let (end, overflow) = offset.addingReportingOverflow(length)
        guard !overflow, end <= bin.count else { return nil }
        return bin.subdata(in: offset..<end)
    }

    private static func byteLength(count: Int, stride: Int) -> Int? {
        guard count >= 0, stride >= 0 else { return nil }
        let (bytes, overflow) = count.multipliedReportingOverflow(by: stride)
        return overflow ? nil : bytes
    }

    /// Nodos y mallas de un json; devuelve los nodos por índice (la raíz queda colgada de `padre`), o `nil` ante inconsistencia.
    private static func armar(_ j: J, bin: Data, dir: URL, padre: SCNNode, nave: Bool) -> [SCNNode]? {
        var nodos: [SCNNode] = []
        nodos.reserveCapacity(j.nodes.count)
        for n in j.nodes {
            guard n.t.count == 3, n.r.count == 4, n.s.count == 3 else { return nil }
            let s = SCNNode()
            s.name = n.name
            s.simdPosition = SIMD3(n.t[0], n.t[1], n.t[2])
            s.simdOrientation = simd_quatf(ix: n.r[0], iy: n.r[1], iz: n.r[2], r: n.r[3])
            s.simdScale = SIMD3(n.s[0], n.s[1], n.s[2])
            nodos.append(s)
        }
        for (i, n) in j.nodes.enumerated() {
            if n.parent == -1 {
                padre.addChildNode(nodos[i])
            } else if n.parent >= 0, n.parent < nodos.count, n.parent != i {
                nodos[n.parent].addChildNode(nodos[i])
            } else {
                return nil
            }
        }
        var texturas: [String: NSImage] = [:]
        func imagen(_ rel: String?) -> NSImage? {
            guard let rel else { return nil }
            if let i = texturas[rel] { return i }
            let i = NSImage(contentsOf: dir.appendingPathComponent(rel))
            texturas[rel] = i
            return i
        }
        var materiales: [SCNMaterial] = []
        materiales.reserveCapacity(j.materials.count)
        for m in j.materials {
            guard let mat = material(m, imagen: imagen, nave: nave) else { return nil }
            materiales.append(mat)
        }
        for m in j.meshes {
            guard m.node >= 0, m.node < nodos.count else { return nil }
            let n = m.vertexCount
            guard n > 0 else { return nil }
            func datos(_ off: Int, _ comps: Int) -> Data? {
                guard let len = byteLength(count: n, stride: comps * 4) else { return nil }
                return slice(bin, offset: off, length: len)
            }
            guard let posData = datos(m.positions, 3) else { return nil }
            var fuentes = [SCNGeometrySource(data: posData, semantic: .vertex, vectorCount: n,
                                             usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                             dataOffset: 0, dataStride: 12)]
            if let off = m.normals {
                guard let d = datos(off, 3) else { return nil }
                fuentes.append(SCNGeometrySource(data: d, semantic: .normal, vectorCount: n, usesFloatComponents: true,
                                                 componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12))
            }
            if let off = m.uv {
                guard var d = datos(off, 2) else { return nil }
                // Unity: v hacia arriba; SceneKit: v hacia abajo
                d.withUnsafeMutableBytes { raw in
                    let f = raw.bindMemory(to: Float.self)
                    for i in 0..<n { f[i * 2 + 1] = 1 - f[i * 2 + 1] }
                }
                fuentes.append(SCNGeometrySource(data: d, semantic: .texcoord, vectorCount: n, usesFloatComponents: true,
                                                 componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: 8))
            }
            var elementos: [SCNGeometryElement] = []
            var subMats: [SCNMaterial] = []
            var maxQueue = Int.min
            for sub in m.submeshes {
                guard sub.count >= 0, sub.count % 3 == 0,
                      sub.material >= 0, sub.material < materiales.count,
                      let idxLen = byteLength(count: sub.count, stride: 4),
                      let idxData = slice(bin, offset: sub.indices, length: idxLen),
                      let matCopy = materiales[sub.material].copy() as? SCNMaterial else {
                    return nil
                }
                elementos.append(SCNGeometryElement(data: idxData, primitiveType: .triangles,
                                                    primitiveCount: sub.count / 3, bytesPerIndex: 4))
                subMats.append(matCopy)
                maxQueue = max(maxQueue, j.materials[sub.material].queue)
            }
            let g = SCNGeometry(sources: fuentes, elements: elementos)
            g.materials = subMats
            let geo = SCNNode(geometry: g)
            geo.name = m.name
            // Cola de render de Unity (Background < Geometry < AlphaTest < Transparent): orden de dibujo
            geo.renderingOrder = maxQueue == Int.min ? 2000 : maxQueue
            nodos[m.node].addChildNode(geo)
        }
        return nodos
    }

    private static func material(_ m: J.Mat, imagen: (String?) -> NSImage?, nave: Bool) -> SCNMaterial? {
        let s = SCNMaterial()
        s.name = m.name
        let sh = m.shaderPath
        let principal = m.tex["_MainTex"]
        // Naves: la difusa sin alfa (en los shaders de naves el alfa es una máscara, no opacidad)
        let difusa = nave && !sh.hasPrefix("Particles") && sh != "Standard" ? (m.diffuse ?? principal?.path) : (principal?.path ?? m.diffuse)
        s.diffuse.contents = imagen(difusa) ?? NSColor.gray
        if let t = principal {
            guard t.scale.count >= 2, t.offset.count >= 2 else { return nil }
            s.diffuse.wrapS = t.wrap == 1 ? .clamp : .repeat
            s.diffuse.wrapT = t.wrap == 1 ? .clamp : .repeat
            if t.scale != [1, 1] || t.offset != [0, 0] {
                s.diffuse.contentsTransform = SCNMatrix4Mult(
                    SCNMatrix4MakeScale(CGFloat(t.scale[0]), CGFloat(t.scale[1]), 1),
                    SCNMatrix4MakeTranslation(CGFloat(t.offset[0]), CGFloat(-t.offset[1]), 0))
            }
        }
        if nave && !sh.hasPrefix("Particles") {
            // Naves: con luz (el juego usa los shaders Marmoset de las naves tácticas con la luz del Sky)
            s.lightingModel = .blinn
            s.normal.contents = imagen(m.normal)
            s.emission.contents = imagen(m.emissive ?? m.tex["_EmissiveMap"]?.path ?? m.tex["_Illum"]?.path)
            s.specular.contents = NSColor(white: 0.35, alpha: 1)
            if sh == "Standard", let c = m.colors["_Color"] {
                guard c.count >= 4 else { return nil }
                if c[3] < 0.99 {
                    s.transparency = CGFloat(c[3])
                    s.blendMode = .alpha
                }
            }
            return s
        }
        // Pintura mate y efectos: sin luz, como los shaders Unlit/Particles del juego
        s.lightingModel = .constant
        s.isDoubleSided = true
        if sh.contains("Water 2D") && !sh.contains("Over") {
            s.blendMode = .replace   // fondo opaco: el alfa de la textura es la máscara del agua animada
            return s
        }
        s.writesToDepthBuffer = false
        if sh.contains("Additive") {
            s.blendMode = .add
        } else {
            s.blendMode = .alpha
        }
        if sh.hasPrefix("Particles"), let t = m.colors["_TintColor"] {
            guard t.count >= 4 else { return nil }
            // Particles/Alpha Blended: color = 2 · _TintColor · textura
            s.multiply.contents = NSColor(srgbRed: CGFloat(min(1, t[0] * 2)), green: CGFloat(min(1, t[1] * 2)),
                                          blue: CGFloat(min(1, t[2] * 2)), alpha: 1)
            s.transparency = CGFloat(min(1, t[3] * 2))
        }
        return s
    }

    static func cargar(_ c: ColonizacionDto) -> ColonizacionEscena? {
        // Pruebas: MOO_COLONIZAR_CINE=<bioma> y MOO_COLONIZAR_RAZA=<raza> cambian la cinemática y la nave
        let env = ProcessInfo.processInfo.environment
        let cine = env["MOO_COLONIZAR_CINE"] ?? c.cinematic
        let raza = env["MOO_COLONIZAR_RAZA"] ?? c.race
        let dir = raiz.appendingPathComponent(cine)
        guard let jd = try? Data(contentsOf: dir.appendingPathComponent("escena.json")),
              let j = try? JSONDecoder().decode(J.self, from: jd),
              let bin = try? Data(contentsOf: dir.appendingPathComponent("escena.bin")),
              let cam = j.camera else {
            fputs("[colonizar] sin escena para \(cine)\n", stderr)
            return nil
        }
        let scene = SCNScene()
        scene.background.contents = NSColor.black
        guard let nodos = armar(j, bin: bin, dir: dir, padre: scene.rootNode, nave: false) else {
            fputs("[colonizar] escena inconsistente o truncada para \(cine)\n", stderr)
            return nil
        }
        if let luna = j.moonNode {
            guard luna >= 0, luna < nodos.count else { return nil }
            nodos[luna].isHidden = !c.hasMoon
        }

        // Nave colonia de la raza en shipContainer (posición, rotación y escala identidad)
        if let ship = j.shipNode {
            guard ship >= 0, ship < nodos.count else { return nil }
            let dirNave = raiz.appendingPathComponent("naves/\(raza)")
            if let nd = try? Data(contentsOf: dirNave.appendingPathComponent("nave.json")),
               let nj = try? JSONDecoder().decode(J.self, from: nd),
               let nb = try? Data(contentsOf: dirNave.appendingPathComponent("nave.bin")) {
                let base = SCNNode()
                base.name = "nave"
                guard armar(nj, bin: nb, dir: dirNave, padre: base, nave: true) != nil else {
                    fputs("[colonizar] nave inconsistente o truncada para \(raza)\n", stderr)
                    return nil
                }
                nodos[ship].addChildNode(base)
            }
        }

        // Luces del prefab: solo alumbran la nave (el resto es sin luz)
        for l in j.lights ?? [] {
            guard l.node >= 0, l.node < nodos.count, l.color.count >= 3 else { return nil }
            let luz = SCNLight()
            luz.type = l.type == 1 ? .directional : .omni
            luz.color = NSColor(srgbRed: CGFloat(l.color[0]), green: CGFloat(l.color[1]), blue: CGFloat(l.color[2]), alpha: 1)
            luz.intensity = CGFloat(l.intensity) * 1000
            nodos[l.node].light = luz
        }
        let amb = SCNNode()
        amb.light = SCNLight()
        amb.light!.type = .ambient
        amb.light!.intensity = 350
        scene.rootNode.addChildNode(amb)

        guard cam.node >= 0, cam.node < nodos.count else { return nil }
        let camara = nodos[cam.node]
        let sc = SCNCamera()
        sc.fieldOfView = cam.fov
        sc.zNear = cam.near
        sc.zFar = cam.far
        camara.camera = sc

        var pistas: [Pista] = []
        var frames = 1, fps = 30.0
        if let clip = j.clips?.first {
            guard clip.frames > 0, clip.fps > 0, clip.fps.isFinite else { return nil }
            frames = clip.frames
            fps = clip.fps
            for t in clip.tracks {
                guard t.node >= 0, t.node < nodos.count,
                      t.kind == "t" || t.kind == "r" || t.kind == "s" else { return nil }
                let ancho = t.kind == "r" ? 4 : 3
                guard let len = byteLength(count: clip.frames, stride: ancho * 4),
                      let d = slice(bin, offset: t.data, length: len) else { return nil }
                let arr = d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                guard arr.count == clip.frames * ancho else { return nil }
                pistas.append(Pista(node: nodos[t.node], kind: t.kind, data: arr))
            }
        }
        var fov: (nodo: SCNNode, factor: Double)?
        if let n = cam.fovNode {
            guard n >= 0, n < nodos.count else { return nil }
            if let f = cam.fovFactor { fov = (nodos[n], f) }
        }
        let e = ColonizacionEscena(scene: scene, camara: camara, pistas: pistas, frames: frames, fps: fps,
                                   near: cam.near, far: cam.far, fov: fov)
        var derivas: [(nodo: SCNNode, base: SIMD3<Float>, v: SIMD3<Float>)] = []
        for d in j.drift ?? [] {
            guard d.node >= 0, d.node < nodos.count, d.velocity.count == 3 else { return nil }
            derivas.append((nodos[d.node], nodos[d.node].simdWorldPosition, SIMD3(d.velocity[0], d.velocity[1], d.velocity[2])))
        }
        e.derivas = derivas
        e.aplicar(0)
        return e
    }

    /// Pone la pose del instante `t` (segundos desde el inicio), interpolando entre los dos cuadros vecinos.
    func aplicar(_ t: Double) {
        let x = min(max(t * fps, 0), Double(frames - 1))
        let a = Int(x), b = min(a + 1, frames - 1)
        let f = Float(x - Double(a))
        for p in pistas {
            if p.kind == "r" {
                let i = a * 4, k = b * 4
                let qa = simd_quatf(ix: p.data[i], iy: p.data[i + 1], iz: p.data[i + 2], r: p.data[i + 3])
                let qb = simd_quatf(ix: p.data[k], iy: p.data[k + 1], iz: p.data[k + 2], r: p.data[k + 3])
                p.node.simdOrientation = simd_slerp(qa, qb, f)
            } else {
                let i = a * 3, k = b * 3
                let va = SIMD3(p.data[i], p.data[i + 1], p.data[i + 2]), vb = SIMD3(p.data[k], p.data[k + 1], p.data[k + 2])
                let v = va + (vb - va) * f
                if p.kind == "t" { p.node.simdPosition = v } else { p.node.simdScale = v }
            }
        }
        for d in derivas { d.nodo.simdWorldPosition = d.base + d.v * Float(t) }
        guard let sc = camara.camera else { return }
        // Unity arma la vista sin la escala de la cámara (Gaia: cam_shaker a 0,41; Ocean: Main Camera a 13,2) y SceneKit
        // sí la aplica, así que los planos de recorte se dividen por esa escala: sin esto Gaia corta el fondo a ~410 y
        // Ocean recorta lo cercano a 1,32.
        let k = Double(simd_length(SIMD3(camara.simdWorldTransform.columns.0.x, camara.simdWorldTransform.columns.0.y,
                                         camara.simdWorldTransform.columns.0.z)))
        if k > 1e-4 {
            sc.zNear = near / k
            sc.zFar = far / k
        }
        // FOVToCamera.Update: fieldOfView = FOVObject.localPosition.z · FOVFactor (z de Unity = −z de SceneKit)
        let campo = fov.map { Double(-$0.nodo.simdPosition.z) * $0.factor } ?? fovBase
        sc.fieldOfView = esUltraancho ? campo / 1.3 : campo
    }
}

/// SCNView que avanza la animación en cada cuadro y también justo antes de un snapshot (captura sin pantalla).
final class ColonizacionSCNView: SCNView, SCNSceneRendererDelegate {
    var escena: ColonizacionEscena?
    var inicio = CACurrentMediaTime()
    private var offscreen: SCNRenderer?
    /// Índice del instante fijo vigente (MOO_COLONIZAR_T).
    private var fijo = 0

    private var instante: Double {
        if let ts = ColonizacionEscena.tiemposFijos { return ts[min(fijo, ts.count - 1)] }
        return CACurrentMediaTime() - inicio
    }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        escena?.aplicar(instante)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        escena?.esUltraancho = ColonizacionEscena.ultraancho(newSize)
    }

    override func snapshot() -> NSImage {
        escena?.aplicar(instante)
        if let ts = ColonizacionEscena.tiemposFijos {
            fputs("[colonizar] captura en t=\(instante) s\n", stderr)
            fijo = min(fijo + 1, ts.count - 1)
        }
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
}

private struct ColonizacionSceneView: NSViewRepresentable {
    let escena: ColonizacionEscena

    func makeNSView(context: Context) -> ColonizacionSCNView {
        let v = ColonizacionSCNView(frame: .zero, options: [SCNView.Option.preferredRenderingAPI.rawValue: SCNRenderingAPI.metal.rawValue])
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

    func updateNSView(_ v: ColonizacionSCNView, context: Context) {}
}
