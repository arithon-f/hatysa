import AppKit
import Metal
import SceneKit
import SwiftUI

/// Frase que actúa el líder: el estado del Animator de AudienceEvent (002_Friendly_Hello…). Un id nuevo vuelve a actuarla.
struct CharacterSpeech: Equatable {
    let id: Int
    let state: String
    /// Instante (`CACurrentMediaTime`) en que comenzó el clip de voz correspondiente; `nil` arranca desde el inicio.
    var startedAt: CFTimeInterval? = nil
}

/// Líder 3D animado de la audiencia diplomática (activo por defecto; MOO_DIPLO_3D=0 usa el retrato 2D).
/// Dibuja el modelo extraído del juego por tools/extraer_personajes.py (~/Builds/MOO2016/extracted/personajes/<raza>/)
/// con la cámara y las luces de su prefab de audiencia, el idle del tono en bucle y fondo transparente.
/// Ocupa todo el escenario: la cámara original deja al líder donde lo pone el juego.
struct DiplomacyCharacter3D: NSViewRepresentable {
    let raceFolder: String
    let tone: String   // friendly | hostile | afraid
    /// El modelo no se pudo armar (archivos dañados o fuera de rango): la audiencia vuelve al retrato 2D.
    var onFailure: (() -> Void)? = nil
    /// Races: busto del líder, con la cabeza siempre en el mismo punto de un panel de `bustSize`.
    var bust = false
    static let bustSize = CGSize(width: 560, height: 854)
    /// Audiencia: dibuja también la sala propia de la raza (el resto de race_<raza>_audience) con el fondo de su cámara.
    var room: Bool = false
    /// Selección de raza: las luces de ContentPrefabs/RaceSelection/<raza> y el ambiente del menú (seleccion.json), no las
    /// de la audiencia.
    var raceSelection: Bool = false
    /// Partida nueva: el cuello del líder cae en esta x del escenario (el plano de audiencia deja a varios fuera de lugar).
    var centerX: CGFloat? = nil
    /// Frase en curso: el clip de habla de su estado del Animator una vez y vuelta al idle (como AudienceCharacterController).
    var speech: CharacterSpeech? = nil
    /// Otra carpeta de modelos con el mismo formato (el asesor de investigación: extracted/mentats, ResearchMentat3D).
    var modelRoot: URL? = nil
    /// Modo estático («Reducir animaciones» / MOO_NO_ANIM=1): pose fija sin bucles ni render continuo a 30 fps.
    var reduceAnimations: Bool = false
    /// Races: bustos ya armados, para que cambiar de raza sea inmediato.
    var busts: CharacterBusts? = nil
    /// El líder ya se ve (Races lo hace aparecer entonces).
    var onReady: (() -> Void)? = nil
    /// Ajuste final de la escena armada, en segundo plano antes de mostrarla (el proyector del asesor de investigación).
    var configure: ((SCNScene) -> Void)? = nil

    /// Activo por defecto ; MOO_DIPLO_3D=0 o DISPLAY ▸ 3D Characters desactivado vuelven al retrato 2D.
    static let enabled = MooPrefs.detail3DEnabled(envKey: "MOO_DIPLO_3D")
    /// MOO_PERSONAJES_DIR: otra carpeta de modelos (pruebas de tools/extraer_personajes.py sin tocar la vigente).
    static let root = ProcessInfo.processInfo.environment["MOO_PERSONAJES_DIR"].map { URL(fileURLWithPath: $0) }
        ?? URL(fileURLWithPath: MooPaths.extracted).appendingPathComponent("personajes")

    /// Clave compartida entre la caché de modelos y `broken`: distingue la carpeta (p. ej. mentats vs personajes).
    static func cacheKey(modelRoot: URL? = nil, race: String) -> String {
        let dir = (modelRoot ?? root).standardizedFileURL
        return "\(dir.path)/\(race.lowercased())"
    }

    /// Claves `(carpeta, raza)` cuyo modelo falló al armarse: no se reintentan en esta sesión.
    static var broken: Set<String> = []

    static func isBroken(modelRoot: URL? = nil, race: String) -> Bool {
        broken.contains(cacheKey(modelRoot: modelRoot, race: race))
    }

    /// true si hay modelo extraído (y sano) para la raza (si no, la audiencia usa el retrato 2D).
    static func available(_ raceFolder: String) -> Bool {
        let dir = root.appendingPathComponent(raceFolder.lowercased())
        return !isBroken(race: raceFolder)
            && FileManager.default.fileExists(atPath: dir.appendingPathComponent("personaje.json").path)
            && FileManager.default.fileExists(atPath: dir.appendingPathComponent("personaje.bin").path)
    }

    /// Suelta de la caché el modelo de otra carpeta (modelRoot) al cerrar la vista que lo usaba.
    static func release(modelRoot: URL, race: String) {
        CharacterModelCache.remove(race: cacheKey(modelRoot: modelRoot, race: race))
    }

    /// Idle según el tono, como visualToneIdleAnimation del AudienceCharacterController (NEUTRAL usa el friendly).
    static func tone(label: String, atWar: Bool) -> String {
        let t = label.lowercased()
        if ["afraid", "fear", "terror"].contains(where: { t.contains($0) }) { return "afraid" }
        if atWar || ["hat", "hostil", "tense", "guard", "uneas", "threat"].contains(where: { t.contains($0) }) { return "hostile" }
        return "friendly"
    }

    final class Coordinator {
        var key = ""                             // raza|tono|modo pedidos: un armado tardío no se instala si ya no es el vigente
        fileprivate var built: CharacterBuilt?   // escena instalada: si solo cambia el tono se reutiliza su geometría
        var spoken: Int?                         // última frase actuada (CharacterSpeech.id)
        var speech: CharacterSpeech?             // la frase vigente y el tono, para actuarla también al terminar el armado
        var tone = "friendly"
        var reduceAnimations = false
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> CharacterSCNView {
        let v = CharacterSCNView(frame: .zero, options: [SCNView.Option.preferredRenderingAPI.rawValue: SCNRenderingAPI.metal.rawValue])
        v.backgroundColor = .clear
        v.antialiasingMode = .multisampling4X
        v.preferredFramesPerSecond = 30   // los clips vienen a 30 fps
        v.applyRenderingMode(staticPose: reduceAnimations)
        v.delegate = v
        context.coordinator.speech = speech
        context.coordinator.tone = ProcessInfo.processInfo.environment["MOO_DIPLO_3D_TONE"] ?? tone
        context.coordinator.reduceAnimations = reduceAnimations
        load(into: v, context: context)
        return v
    }

    func updateNSView(_ v: CharacterSCNView, context: Context) {
        context.coordinator.speech = speech
        context.coordinator.tone = ProcessInfo.processInfo.environment["MOO_DIPLO_3D_TONE"] ?? tone
        context.coordinator.reduceAnimations = reduceAnimations
        load(into: v, context: context)
        Self.speak(v, context.coordinator)
    }

    static func dismantleNSView(_ v: CharacterSCNView, coordinator: Coordinator) {
        coordinator.key = ""
        coordinator.built = nil
        v.send(pose: nil)
        v.isPlaying = false
        v.rendersContinuously = false
        v.scene = nil
    }

    /// Actúa la frase nueva: su clip de habla una vez y después el idle del tono. Sin modelo todavía, espera al armado.
    private static func speak(_ v: CharacterSCNView, _ c: Coordinator) {
        guard !c.reduceAnimations, let s = c.speech, s.id != c.spoken, let b = c.built else { return }
        c.spoken = s.id
        let tone = c.tone
        let key = s.state.lowercased()
        guard let clip = b.model.clip(key) else {
            fputs("[3d] \(b.race): sin clip de habla \(s.state)\n", stderr)
            return
        }
        let now = CACurrentMediaTime()
        let start = s.startedAt ?? now
        let elapsed = max(0, now - start)
        if elapsed >= clip.duration {
            fputs("[3d] \(b.race): habla \(s.state) omitida (ya transcurrieron \(String(format: "%.1f", elapsed)) s de \(String(format: "%.1f", clip.duration)) s)\n", stderr)
            return
        }
        // Comando con generación: la pose se arma y se consume en el hilo de render (CharacterSCNView.step), y la vuelta
        // al idle solo vale mientras no llegue otro comando (otra frase o un cambio de tono la reemplazan completa).
        // En Investigación / Investigación completada, los clips de habla no deben pisar la cámara del tono vigente
        // (Shot_CAM_CTRL cambia entre research, discover y los gestos genéricos, haciendo que el asesor salte al hablar).
        let lockCamTone: String? = (tone == "research" || tone == "discover") ? tone : nil
        v.send(
            pose: { b.pose(clip: key, loop: false, start: start, cameraFromTone: lockCamTone) ?? b.pose(tone: tone) },
            after: { b.pose(tone: tone) }
        )
        let rem = clip.duration - elapsed
        fputs("[3d] \(b.race): habla \(s.state) (\(String(format: "%.1f", clip.duration)) s\(elapsed > 0.05 ? ", desde \(String(format: "%.1f", elapsed)) s, restan \(String(format: "%.1f", rem)) s" : ""))\n", stderr)
    }

    /// El hilo principal solo instala: la lectura, la validación, las geometrías y los morphs se preparan en segundo
    /// plano (CharacterModelCache) y la escena se arma y se prepara (texturas, shaders) antes de ponerla en la vista.
    private func load(into v: CharacterSCNView, context: Context) {
        // Solo para pruebas: MOO_DIPLO_3D_RACE / MOO_DIPLO_3D_TONE fuerzan otra raza u otro idle
        let env = ProcessInfo.processInfo.environment
        let race = (env["MOO_DIPLO_3D_RACE"] ?? raceFolder).lowercased(), tone = env["MOO_DIPLO_3D_TONE"] ?? tone
        let c = context.coordinator
        let reduceAnimations = reduceAnimations
        let key = "\(race)|\(tone)|\(bust)|\(room)|\(raceSelection)|\(reduceAnimations)"
        guard c.key != key else { return }
        c.key = key
        let t0 = CACurrentMediaTime()

        // Misma raza y mismo armado (busto, sala, modo estático), otro tono: se cambia solo el idle sobre la geometría ya armada
        if let b = c.built, b.race == race, b.bust == bust, b.room == room,
           b.raceSelection == raceSelection, b.reduceAnimations == reduceAnimations {
            if reduceAnimations {
                _ = b.pose(tone: tone)
                configure?(b.scene)
                v.send(pose: nil)
                v.applyRenderingMode(staticPose: true)
                v.requestSingleFrame()
            } else {
                v.send(pose: { b.pose(tone: tone) })
            }
            fputs("[3d] \(race) \(tone): idle cambiado en \(Int((CACurrentMediaTime() - t0) * 1000)) ms (geometría reutilizada)\n", stderr)
            return
        }

        if let busts {
            // Un acierto se instala en este mismo cuadro; si no, queda el fondo neutro hasta que el busto esté listo
            if !busts.has(race) { v.send(pose: nil); v.scene = nil; c.built = nil }
            busts.request(race, dir: (modelRoot ?? Self.root).appendingPathComponent(race), tone: tone, in: v, urgent: true) { [onFailure, onReady] built in
                guard c.key == key else { return }
                guard let built else {
                    fputs("[3d] \(race): el modelo no se pudo armar; se usa el retrato 2D\n", stderr)
                    Self.broken.insert(Self.cacheKey(race: race))
                    onFailure?()
                    return
                }
                v.send(pose: { built.pose(tone: tone) })
                v.scene = built.scene
                v.pointOfView = built.camera
                v.fovLens = built.fovLens
                c.built = built
                if reduceAnimations {   // sin bucle de render nadie consume la pose de arriba
                    _ = built.pose(tone: tone)
                    v.applyRenderingMode(staticPose: true)
                    v.requestSingleFrame()
                }
                fputs("[3d] \(race) \(tone): busto listo en \(Int((CACurrentMediaTime() - t0) * 1000)) ms\n", stderr)
                DispatchQueue.main.async { onReady?() }   // no se cambia estado de SwiftUI dentro de updateNSView
                busts.preload(in: v)
            }
            return
        }

        v.send(pose: nil)
        v.fovLens = nil
        v.scene = nil
        v.applyRenderingMode(staticPose: reduceAnimations)
        c.built = nil
        let onFailure = onFailure, onReady = onReady, bust = bust, centerX = centerX, room = room, raceSelection = raceSelection, configure = configure
        let modelDir = (modelRoot ?? Self.root).appendingPathComponent(race)
        // La caché distingue la carpeta: el Mentat meklar no es el líder meklar
        let cacheKey = Self.cacheKey(modelRoot: modelRoot, race: race)
        DispatchQueue.global(qos: .userInitiated).async {
            let built = CharacterModelCache.model(race: cacheKey, dir: modelDir)
                .flatMap { CharacterSceneBuilder.build($0, race: race, room: room, raceSelection: raceSelection) }
            if let built {
                CharacterSceneBuilder.applyAiHoloIfPresent(built)
                if bust { CharacterSceneBuilder.frameBust(built, size: Self.bustSize, tone: tone) }
                if let centerX { CharacterSceneBuilder.center(built, screenX: centerX) }
            }
            built?.reduceAnimations = reduceAnimations
            let pose = built?.pose(tone: tone)
            if let built { configure?(built.scene) }
            DispatchQueue.main.async {
                guard c.key == key else { return }   // se pidió otra raza u otro tono mientras se armaba
                guard let built, let pose else {
                    fputs("[3d] \(race): el modelo no se pudo armar; se usa el retrato 2D\n", stderr)
                    Self.broken.insert(cacheKey)
                    onFailure?()
                    return
                }
                // Sube texturas y compila shaders fuera del hilo principal antes de mostrarla
                v.prepare([built.scene]) { _ in
                    DispatchQueue.main.async {
                        guard c.key == key else { return }
                        v.send(pose: reduceAnimations ? nil : { pose })
                        built.scene.isPaused = reduceAnimations
                        v.scene = built.scene
                        v.pointOfView = built.camera
                        v.fovLens = built.fovLens
                        v.applyRenderingMode(staticPose: reduceAnimations)
                        c.built = built
                        onReady?()
                        fputs("[3d] \(race) \(tone): escena lista en \(Int((CACurrentMediaTime() - t0) * 1000)) ms (en segundo plano)\(room ? ", con sala (\(built.roomNodes) mallas)" : "")\(reduceAnimations ? ", pose fija" : "")\n", stderr)
                        if reduceAnimations {
                            v.requestSingleFrame()
                        } else {
                            Self.speak(v, c)   // la frase que llegó mientras se armaba
                        }
                    }
                }
            }
        }
    }
}

/// SCNView que mueve el esqueleto en cada cuadro y también justo antes de un snapshot
/// (la captura sin pantalla de HeadlessCapture usa snapshot(), y ahí no corre el ciclo de render).
final class CharacterSCNView: SCNView, SCNSceneRendererDelegate {
    /// Un comando de pose desde el hilo principal: cómo armarla (se ejecuta en `step`) y a qué vuelve al terminar un clip
    /// que no va en bucle. La generación distingue el orden de los pedidos.
    private struct Command {
        let gen: Int
        let pose: (() -> CharacterPose?)?
        let after: (() -> CharacterPose?)?
    }
    /// La pose vigente, su continuación y los comandos pendientes viven detrás de este candado. SwiftUI (hilo principal)
    /// solo encola con `send`; armar la pose (que reinicia nodos y pesos) y volver al idle ocurre en `step`, o sea en el
    /// delegado de render o en snapshot(), nunca los dos a la vez.
    private let stateLock = NSLock()
    private var pose: CharacterPose?
    /// Idle que sigue al clip de habla (que no va en bucle): se arma al terminar el clip.
    private var after: (() -> CharacterPose?)?
    private var pending: Command?
    private var nextGen = 0
    private var _fovLens: (node: SCNNode, factor: Double)?
    private var _staticPose = false

    /// FOVToCamera de la sala (Mrrshan, Klackon): el campo de visión sigue a la altura de un nodo animado («Lens»).
    var fovLens: (node: SCNNode, factor: Double)? {
        get { stateLock.withLock { _fovLens } }
        set { stateLock.withLock { _fovLens = newValue } }
    }

    /// Alterna entre render continuo a 30 fps y modo estático (pose fija sin bucle de render).
    func applyRenderingMode(staticPose: Bool) {
        stateLock.withLock { _staticPose = staticPose }
        scene?.isPaused = staticPose
        rendersContinuously = !staticPose
        isPlaying = !staticPose
    }

    /// Solicita un único cuadro en modo estático (al terminar de cargar el modelo o cambiar tamaño/datos).
    func requestSingleFrame() {
        stateLock.withLock { applyFov() }
        SCNTransaction.flush()
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed && !rendersContinuously && scene != nil {
            requestSingleFrame()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && !rendersContinuously && scene != nil {
            requestSingleFrame()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if window != nil && !rendersContinuously && scene != nil {
            requestSingleFrame()
        }
    }

    /// Pide una pose nueva (nil: ninguna). El último comando reemplaza a los que aún no se consumieron, y a la
    /// continuación de la pose anterior, así que una vuelta a reposo ya pendiente no pisa la frase nueva.
    func send(pose make: (() -> CharacterPose?)?, after: (() -> CharacterPose?)? = nil) {
        stateLock.withLock {
            nextGen += 1
            pending = Command(gen: nextGen, pose: make, after: after)
        }
    }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        step(CACurrentMediaTime())
    }

    /// Un cuadro: primero el comando pendiente (si lo hay, descarta la vuelta a reposo anterior); si no, la vuelta a reposo
    /// de un clip terminado. Después aplica la pose y el campo de visión.
    private func step(_ t: CFTimeInterval) {
        stateLock.lock(); defer { stateLock.unlock() }
        if _staticPose {
            pending = nil
            after = nil
            pose = nil
            applyFov()
            return
        }
        if let c = pending {
            pending = nil
            after = c.after
            pose = c.pose?()
        } else if let p = pose, !p.loop, p.finished(at: t), let next = after {
            after = nil
            pose = next()
        }
        pose?.apply(at: t)
        applyFov()
    }

    /// Se llama con el candado tomado.
    private func applyFov() {
        guard let f = _fovLens else { return }
        pointOfView?.camera?.fieldOfView = Double(f.node.simdPosition.y) * f.factor
    }

    override func snapshot() -> NSImage {
        // SCNView.snapshot() devuelve el último cuadro si el ciclo de render está detenido (pantalla dormida):
        // se dibuja con un SCNRenderer propio en el instante actual.
        step(CACurrentMediaTime())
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

/// Idle muestreado a 30 fps (personaje.bin): en cada instante interpola entre los dos cuadros vecinos, en bucle.
final class CharacterPose {
    struct Track {
        let node: SCNNode
        let kind: String   // t | r | s | w (peso de blendshape)
        let morph: Int
        let data: [Float]
        let width: Int

        /// Aplica la mezcla de los cuadros a y b con peso f.
        func apply(_ a: Int, _ b: Int, _ f: Float) {
            let i = a * width, j = b * width
            switch kind {
            case "w":
                node.morpher?.setWeight(CGFloat(data[i] + (data[j] - data[i]) * f), forTargetAt: morph)
            case "r":
                let qa = simd_quatf(ix: data[i], iy: data[i + 1], iz: data[i + 2], r: data[i + 3])
                let qb = simd_quatf(ix: data[j], iy: data[j + 1], iz: data[j + 2], r: data[j + 3])
                node.simdOrientation = simd_slerp(qa, qb, f)
            default:
                let va = SIMD3(data[i], data[i + 1], data[i + 2]), vb = SIMD3(data[j], data[j + 1], data[j + 2])
                let v = va + (vb - va) * f
                if kind == "t" { node.simdPosition = v } else { node.simdScale = v }
            }
        }
    }

    let tracks: [Track]
    let frames: Int
    let duration: Double
    /// false: el clip de habla se queda en su último cuadro hasta que la vista pone el idle (CharacterSCNView.after).
    let loop: Bool
    private let start: CFTimeInterval

    init(tracks: [Track], frames: Int, duration: Double, loop: Bool = true, start: CFTimeInterval = CACurrentMediaTime()) {
        self.tracks = tracks
        self.frames = frames
        self.duration = duration
        self.loop = loop
        self.start = start
    }

    func finished(at time: CFTimeInterval) -> Bool { time - start >= duration }

    func apply(at time: CFTimeInterval) {
        guard frames > 1, !tracks.isEmpty else { return }
        let t = max(0, time - start)
        let phase = (loop ? t.truncatingRemainder(dividingBy: duration) : min(t, duration)) / duration * Double(frames - 1)
        let a = min(Int(phase), frames - 1), b = min(a + 1, frames - 1)
        let f = Float(phase - Double(a))
        for t in tracks { t.apply(a, b, f) }
    }
}

// MARK: - Formato de personaje.json

private struct PJ: Decodable {
    struct Node: Decodable { let name: String; let parent: Int; let t: [Float]; let r: [Float]; let s: [Float]; let active: Bool }
    struct Camera: Decodable {
        let node: Int; let fov: Double; let near: Double; let far: Double
        let fovNode: Int?; let fovFactor: Double?   // FOVToCamera: fov = nodes[fovNode].y × fovFactor (solo en la sala)
        let clearFlags: Int?; let background: [CGFloat]?   // color de fondo de la cámara (la sala lo usa)
    }
    struct Light: Decodable {
        let type: String; let color: [CGFloat]; let intensity: CGFloat; let range: CGFloat; let spotAngle: CGFloat
        let t: [Float]; let r: [Float]
    }
    struct Sub: Decodable { let indices: Int; let count: Int; let material: Int }
    struct Morph: Decodable { let name: String; let count: Int; let indices: Int; let dpos: Int; let dnor: Int }
    struct Mesh: Decodable {
        let name: String; let node: Int; let vertexCount: Int
        let positions: Int; let normals: Int?; let uv: Int?; let tangents: Int?
        let boneWeights: Int; let boneIndices: Int; let bones: [Int]; let bindPoses: Int
        let submeshes: [Sub]; let morphs: [Morph]
    }
    struct Material: Decodable {
        let name: String; let shader: String
        let diffuse: String?; let normal: String?; let emissive: String?; let specular: String?
        let color: [CGFloat]; let emissiveFactor: CGFloat
        let rimColor: [CGFloat]; let rimFactor: CGFloat; let rimPower: CGFloat
        let specularColor: [CGFloat]; let specularFactor: CGFloat; let diffuseFactor: CGFloat
        let subSurfaceColor: [CGFloat]; let subSurfaceFactor: CGFloat
        let transparent: Bool
        // Propiedades completas para UnityShading (extraer_personajes.material_props)
        let shaderPath: String?; let floats: [String: Double]?; let colors: [String: [Double]]?; let tex: [String: Tex]?
        let queue: Int?   // cola de render (materiales de la sala)
    }
    struct Tex: Decodable {
        let path: String; let scale: [Double]?; let offset: [Double]?; let wrap: Int?
    }
    /// Malla sin skinning del líder o de la sala, colgada de su nodo.
    struct Prop: Decodable {
        let name: String; let node: Int; let vertexCount: Int
        let positions: Int; let normals: Int?; let uv: Int?; let uv3: Int?
        let submeshes: [Sub]
    }
    struct Track: Decodable { let node: Int?; let mesh: Int?; let morph: Int?; let kind: String; let off: Int?; let const: [Float]? }
    struct Clip: Decodable { let name: String; let frames: Int; let duration: Double; let tracks: [Track] }
    let nodes: [Node]; let camera: Camera?; let lights: [Light]
    let root: Int?   // nodo con Animator (las luces de seleccion.json van en su espacio)
    let meshes: [Mesh]; let materials: [Material]; let clips: [String: Clip]
    let props: [Prop]?
    /// Sala de la presentación (Mrrshan, Klackon): sus mallas, sus luces y el nodo de la sala normal que reemplaza
    struct Intro: Decodable { let normal: Int; let props: [Prop]; let lights: [Light] }
    let intro: Intro?
    /// RenderSettingsApply de la sala: ambiente plano de cada raza y niebla (lineal en el Trilarian)
    struct Scene: Decodable {
        let fog: Bool; let fogMode: Int; let fogColor: [Float]; let fogStart: Float; let fogEnd: Float; let ambient: [Float]?
    }
    let scene: Scene?
}

// MARK: - Datos inmutables del modelo (se leen y validan en segundo plano)

/// Modelo dañado: un rango del .bin o un índice que no corresponde.
private struct CharacterModelError: Error, CustomStringConvertible { let description: String }

/// Personaje listo para armar: buffers ya copiados del .bin, validados y con los morphs expandidos. No cambia después
/// de leerse, así que se comparte entre audiencias (CharacterModelCache) y entre hilos.
private final class CharacterModel: @unchecked Sendable {
    struct Mesh {
        let name: String; let node: Int; let vertexCount: Int
        let positions: Data; let normals: Data?; let uv: Data?; let tangents: Data?
        let boneWeights: Data; let boneIndices: Data; let bones: [Int]; let bindPoses: [simd_float4x4]
        let submeshes: [(indices: Data, count: Int, material: Int)]
        let morphs: [(name: String, dpos: Data, dnor: Data)]
    }
    struct Track { let node: Int?; let mesh: Int?; let morph: Int; let kind: String; let data: [Float]; let width: Int; let isConst: Bool }
    struct Clip { let frames: Int; let duration: Double; let tracks: [Track] }
    struct Prop {
        let name: String; let node: Int; let vertexCount: Int
        let positions: Data; let normals: Data?; let uv: Data?; let uv3: Data?
        let submeshes: [(indices: Data, count: Int, material: Int)]
    }

    let nodes: [PJ.Node]
    let camera: PJ.Camera
    let scene: PJ.Scene?
    let lights: [PJ.Light]
    let intro: (normal: Int, props: [Prop], lights: [PJ.Light])?
    let animatorNode: Int?
    let materials: [PJ.Material]
    let meshes: [Mesh]
    let clips: [String: Clip]
    let props: [Prop]
    let dir: URL
    /// Texturas decodificadas al pedirlas y guardadas (nil = falta o no se pudo leer): la selección de raza y Races
    /// no decodifican las de la sala de audiencia.
    private var texCache: [String: CGImage?] = [:]
    func texture(_ rel: String) -> CGImage? {
        lock.withLock {
            if let c = texCache[rel] { return c }
            let url = dir.appendingPathComponent(rel) as CFURL
            let img = CGImageSourceCreateWithURL(url, nil).flatMap {
                CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            }
            texCache[rel] = .some(img)
            return img
        }
    }
    /// Clips de habla (002_friendly_hello…): se decodifican al pedirlos; los idles van en `clips` desde el principio.
    private let rawClips: [String: PJ.Clip]
    private let bin: Data
    private let lock = NSLock()
    private var decoded: [String: Clip] = [:]

    /// Clip por clave (tono o estado de habla en minúsculas); nil si no existe o está dañado.
    func clip(_ key: String) -> Clip? {
        if let c = clips[key] { return c }
        return lock.withLock {
            if let c = decoded[key] { return c }
            if key.hasPrefix(Self.councilPrefix) { loadCouncil(key); return decoded[key] }
            guard let raw = rawClips[key], let c = try? Self.decode(raw, name: key, bin: bin, meshes: meshes, nodeCount: nodes.count)
            else { return nil }
            decoded[key] = c
            return c
        }
    }

    /// Gestos del Consejo Galáctico (tools/extraer_consejo.py), «council:<raza>:<gesto>»: los de la raza de la voz sobre este
    /// modelo, porque un mod deriva el suyo del de otra raza. Las pistas vienen por ruta y nombre; las de piezas
    /// que este modelo no tiene se saltan, y si le faltan huesos de verdad el clip no se usa.
    static let councilPrefix = "council:"
    fileprivate struct CouncilPack: Decodable {
        struct Track: Decodable { let node: String?; let mesh: String?; let morph: String?; let kind: String; let off: Int?; let const: [Float]? }
        struct Clip: Decodable { let name: String; let frames: Int; let duration: Double; let tracks: [Track] }
        let clips: [String: Clip]
    }
    /// Lee de una vez todos los gestos de la raza. Con el candado tomado.
    private func loadCouncil(_ key: String) {
        let parts = key.split(separator: ":")
        guard parts.count == 3, !councilRead.contains(String(parts[1])) else { return }
        councilRead.insert(String(parts[1]))
        let file = URL(fileURLWithPath: MooPaths.extracted).appendingPathComponent("consejo/\(parts[1])")
        guard let bin = try? Data(contentsOf: file.appendingPathExtension("bin"), options: .mappedIfSafe),
              let json = try? Data(contentsOf: file.appendingPathExtension("json")),
              let pack = try? JSONDecoder().decode(CouncilPack.self, from: json) else { return }
        // Ruta de cada nodo desde el Animator (como las del paquete)
        var paths: [String: Int] = [:], own = [String?](repeating: nil, count: nodes.count)
        for (i, n) in nodes.enumerated() {
            own[i] = i == animatorNode ? "" : n.parent >= 0 ? own[n.parent].map { $0.isEmpty ? n.name : "\($0)/\(n.name)" } : nil
            if let path = own[i] { paths[path] = paths[path] ?? i }
        }
        for (name, c) in pack.clips {
            let tracks: [PJ.Track] = c.tracks.compactMap { t in
                if let path = t.node { return paths[path].map { PJ.Track(node: $0, mesh: nil, morph: nil, kind: t.kind, off: t.off, const: t.const) } }
                guard let mi = meshes.firstIndex(where: { $0.name == t.mesh }),
                      let ki = meshes[mi].morphs.firstIndex(where: { $0.name == t.morph }) else { return nil }
                return PJ.Track(node: nil, mesh: mi, morph: ki, kind: t.kind, off: t.off, const: t.const)
            }
            let bones = tracks.filter { $0.node != nil }.count, wanted = c.tracks.filter { $0.node != nil }.count
            guard bones * 10 >= wanted * 9 else { fputs("[3d] \(dir.lastPathComponent): \(parts[1])/\(name) no calza (\(bones) de \(wanted) pistas)\n", stderr); continue }
            decoded["council:\(parts[1]):\(name)"] = try? Self.decode(
                PJ.Clip(name: c.name, frames: c.frames, duration: c.duration, tracks: tracks), name: name, bin: bin, meshes: meshes, nodeCount: nodes.count)
        }
    }
    private var councilRead: Set<String> = []

    /// Pistas de un clip, comprobando cada rango del .bin y cada destino.
    private static func decode(_ c: PJ.Clip, name: String, bin: Data, meshes: [Mesh], nodeCount: Int) throws -> Clip {
        func check(_ ok: Bool, _ what: @autoclosure () -> String) throws {
            if !ok { throw CharacterModelError(description: what()) }
        }
        try check(c.frames >= 1 && c.frames <= 100_000, "clip \(name): \(c.frames) cuadros")
        var tracks: [Track] = []
        for tr in c.tracks {
            guard let width = ["w": 1, "r": 4, "t": 3, "s": 3][tr.kind] else { continue }
            if let mi = tr.mesh { try check(meshes.indices.contains(mi), "clip \(name): malla \(mi)") }
            else if let ni = tr.node { try check(ni >= 0 && ni < nodeCount, "clip \(name): nodo \(ni)") }
            else { continue }
            let morph = tr.morph ?? 0
            if tr.kind == "w" {
                // Peso de un blendshape: solo en mallas con morphs y con un índice de destino que exista
                guard let mi = tr.mesh, !meshes[mi].morphs.isEmpty else { continue }
                try check(morph >= 0 && morph < meshes[mi].morphs.count, "clip \(name): morph \(morph)")
            }
            let data: [Float]
            if let k = tr.const {
                try check(k.count >= width, "clip \(name): pista constante corta")
                data = k
            } else {
                let off = tr.off ?? 0, n = c.frames * width
                try check(off >= 0 && n <= bin.count / 4 && off <= bin.count - n * 4, "clip \(name): pista fuera del .bin")
                data = bin.subdata(in: off..<(off + n * 4)).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            }
            tracks.append(Track(node: tr.node, mesh: tr.mesh, morph: morph, kind: tr.kind, data: data, width: width,
                                isConst: tr.const != nil))
        }
        return Clip(frames: c.frames, duration: max(c.duration, 0.001), tracks: tracks)
    }

    /// Lee personaje.json y personaje.bin comprobando cada rango e índice antes de usarlo.
    /// `speech`: con los clips de habla de la audiencia, que el Consejo no usa.
    init(dir: URL, speech: Bool = true) throws {
        let pj = try JSONDecoder().decode(PJ.self, from: Data(contentsOf: dir.appendingPathComponent("personaje.json")))
        let bin = try Data(contentsOf: dir.appendingPathComponent("personaje.bin"), options: .mappedIfSafe)   // 15–40 MB que solo se leen a trozos
        func check(_ ok: Bool, _ what: @autoclosure () -> String) throws {
            if !ok { throw CharacterModelError(description: what()) }
        }
        /// `count` elementos de `stride` bytes desde `off`, sin salirse del .bin (ni desbordar la multiplicación).
        func bytes(_ off: Int, _ count: Int, _ stride: Int) throws -> Data {
            try check(off >= 0 && count >= 0 && count <= bin.count / stride && off <= bin.count - count * stride,
                      "rango \(off)+\(count)×\(stride) fuera del .bin (\(bin.count) bytes)")
            return bin.subdata(in: off..<(off + count * stride))
        }
        func array<T>(_ d: Data, _ type: T.Type) -> [T] {
            d.withUnsafeBytes { Array($0.bindMemory(to: T.self)) }
        }
        func floats(_ off: Int, _ n: Int) throws -> [Float] { array(try bytes(off, n, 4), Float.self) }

        // Nodos: cada padre va antes que su hijo (el armado los cuelga en orden)
        for (i, n) in pj.nodes.enumerated() {
            try check(n.parent >= -1 && n.parent < i && n.t.count >= 3 && n.r.count >= 4 && n.s.count >= 3, "nodo \(i) inválido")
        }
        guard let cam = pj.camera else { throw CharacterModelError(description: "sin cámara") }
        try check(pj.nodes.indices.contains(cam.node), "cámara en el nodo \(cam.node)")
        for (i, l) in pj.lights.enumerated() {
            try check(l.color.count >= 3 && l.t.count >= 3 && l.r.count >= 4, "luz \(i) inválida")
        }
        for m in pj.materials {
            try check(m.color.count >= 4 && m.rimColor.count >= 3 && m.specularColor.count >= 3
                      && (m.subSurfaceFactor <= 0 || m.subSurfaceColor.count >= 3), "material \(m.name) inválido")
        }

        var meshes: [Mesh] = []
        for m in pj.meshes {
            let n = m.vertexCount
            try check(n > 0 && pj.nodes.indices.contains(m.node) && !m.bones.isEmpty
                      && m.bones.allSatisfy { pj.nodes.indices.contains($0) }, "malla \(m.name) inválida")
            // Unity tiene la V hacia arriba; SceneKit la cuenta desde arriba de la imagen
            var uv: Data?
            if let o = m.uv {
                var f = try floats(o, n * 2)
                for i in stride(from: 1, to: f.count, by: 2) { f[i] = 1 - f[i] }
                uv = f.withUnsafeBufferPointer { Data(buffer: $0) }
            }
            let boneIndices = try bytes(m.boneIndices, n, 8)
            try check(array(boneIndices, UInt16.self).allSatisfy { Int($0) < m.bones.count }, "malla \(m.name): hueso fuera de rango")
            let bind = try floats(m.bindPoses, m.bones.count * 16)
            let bindPoses = (0..<m.bones.count).map { b in
                let c = { (i: Int) in SIMD4<Float>(bind[b * 16 + i * 4], bind[b * 16 + i * 4 + 1], bind[b * 16 + i * 4 + 2], bind[b * 16 + i * 4 + 3]) }
                return simd_float4x4(columns: (c(0), c(1), c(2), c(3)))
            }
            let submeshes = try m.submeshes.map { sm in
                let idx = try bytes(sm.indices, sm.count, 4)
                try check(pj.materials.indices.contains(sm.material)
                          && array(idx, UInt32.self).allSatisfy { Int($0) < n }, "malla \(m.name): índice de vértice o material fuera de rango")
                return (indices: idx, count: sm.count, material: sm.material)
            }
            let morphs = try m.morphs.map { mo in
                let idx = array(try bytes(mo.indices, mo.count, 4), UInt32.self)
                let p = try floats(mo.dpos, mo.count * 3), q = try floats(mo.dnor, mo.count * 3)
                var dp = [Float](repeating: 0, count: n * 3), dn = dp
                for (k, vi) in idx.enumerated() where Int(vi) < n {
                    for c in 0..<3 { dp[Int(vi) * 3 + c] = p[k * 3 + c]; dn[Int(vi) * 3 + c] = q[k * 3 + c] }
                }
                return (name: mo.name, dpos: dp.withUnsafeBufferPointer { Data(buffer: $0) }, dnor: dn.withUnsafeBufferPointer { Data(buffer: $0) })
            }
            meshes.append(Mesh(name: m.name, node: m.node, vertexCount: n,
                               positions: try bytes(m.positions, n, 12),
                               normals: try m.normals.map { try bytes($0, n, 12) },
                               uv: uv,
                               tangents: try m.tangents.map { try bytes($0, n, 16) },
                               boneWeights: try bytes(m.boneWeights, n, 16), boneIndices: boneIndices,
                               bones: m.bones, bindPoses: bindPoses, submeshes: submeshes, morphs: morphs))
        }

        // Idles al leer (el primer cuadro sale con ellos); los de habla, al pedirlos (CharacterModel.clip)
        var clips: [String: Clip] = [:]
        for (name, c) in pj.clips where ["friendly", "hostile", "afraid", "research", "discover"].contains(name) || pj.clips.count <= 3 {
            clips[name] = try Self.decode(c, name: name, bin: bin, meshes: meshes, nodeCount: pj.nodes.count)
        }

        // Mallas rígidas (sala y piezas del líder)
        func rigid(_ p: PJ.Prop) throws -> Prop {
            let n = p.vertexCount
            try check(n > 0 && pj.nodes.indices.contains(p.node), "malla rígida \(p.name) inválida")
            func flipV(_ o: Int?) throws -> Data? {
                guard let o else { return nil }
                var f = try floats(o, n * 2)
                for i in stride(from: 1, to: f.count, by: 2) { f[i] = 1 - f[i] }
                return f.withUnsafeBufferPointer { Data(buffer: $0) }
            }
            let subs = try p.submeshes.map { sm in
                let idx = try bytes(sm.indices, sm.count, 4)
                try check(pj.materials.indices.contains(sm.material)
                          && array(idx, UInt32.self).allSatisfy { Int($0) < n }, "malla rígida \(p.name): índice fuera de rango")
                return (indices: idx, count: sm.count, material: sm.material)
            }
            return Prop(name: p.name, node: p.node, vertexCount: n, positions: try bytes(p.positions, n, 12),
                        normals: try p.normals.map { try bytes($0, n, 12) }, uv: try flipV(p.uv), uv3: try flipV(p.uv3),
                        submeshes: subs)
        }
        let props = try (pj.props ?? []).map(rigid)
        if let i = pj.intro {
            try check(pj.nodes.indices.contains(i.normal) && i.lights.allSatisfy { $0.color.count >= 3 && $0.t.count >= 3 && $0.r.count >= 4 },
                      "sala de la presentación inválida")
            intro = (normal: i.normal, props: try i.props.map(rigid), lights: i.lights)
        } else {
            intro = nil
        }

        nodes = pj.nodes
        camera = cam
        scene = pj.scene
        lights = pj.lights
        animatorNode = pj.root
        materials = pj.materials
        self.meshes = meshes
        self.clips = clips
        self.props = props
        self.dir = dir
        rawClips = speech ? pj.clips : [:]
        self.bin = bin
    }
}

/// Caché acotada de modelos leídos (las últimas 3 razas): reabrir una audiencia no vuelve a leer ni a decodificar nada.
private enum CharacterModelCache {
    static let capacity = 3
    private static let lock = NSLock()
    private static var models: [(race: String, model: CharacterModel)] = []

    /// Suelta un modelo (el asesor de investigación al cerrar su pantalla).
    static func remove(race: String) {
        lock.withLock { models.removeAll { $0.race == race } }
    }

    /// Del caché o del disco; se llama fuera del hilo principal. nil si falta o está dañado.
    /// Con `keep` en falso no se guarda: vive lo que quien lo pidió.
    static func model(race: String, dir: URL, keep: Bool = true) -> CharacterModel? {
        if let hit = lock.withLock({ () -> CharacterModel? in
            guard let i = models.firstIndex(where: { $0.race == race }) else { return nil }
            let e = models.remove(at: i)
            models.append(e)   // al final: el más reciente
            return e.model
        }) { return hit }
        let model: CharacterModel
        do {
            model = try CharacterModel(dir: dir, speech: keep)
        } catch {
            fputs("[3d] \(race): modelo dañado o ilegible: \(error)\n", stderr)
            return nil
        }
        guard keep else { return model }
        lock.withLock {
            models.removeAll { $0.race == race }
            models.append((race, model))
            if models.count > capacity { models.removeFirst(models.count - capacity) }
        }
        return model
    }
}

/// Races: bustos armados y ya subidos a la GPU. Vive lo que la pantalla y guarda `capacity` como mucho: el elegido y los más
/// cercanos en la lista. Todo en el hilo principal salvo el armado.
final class CharacterBusts {
    let capacity: Int
    let size: CGSize
    /// Tamaño respecto del busto de Races.
    let scale: CGFloat
    /// Idle con que se arma y se encuadra cada carpeta (el Consejo usa los suyos).
    var tone: (String) -> String = { _ in "friendly" }
    /// Si sus modelos quedan además en CharacterModelCache al cerrar la pantalla.
    private let keepsModels: Bool
    init(capacity: Int = 6, size: CGSize = DiplomacyCharacter3D.bustSize, scale: CGFloat = 1, keepsModels: Bool = true) {
        self.capacity = capacity
        self.keepsModels = keepsModels
        self.size = size
        self.scale = scale
    }
    /// Razas conocidas con modelo, de la elegida a la más lejana en la lista.
    var wanted: [String] = []
    private var ready: [String: CharacterBuilt] = [:]
    private var waiting: [String: [(CharacterBuilt?) -> Void]] = [:]
    private let quiet = DispatchQueue(label: "moo.bustos", qos: .utility)

    func has(_ folder: String) -> Bool { ready[folder.lowercased()] != nil }
    /// Suelta los que ya no se buscan; el que está en pantalla lo retiene su vista hasta que entra otro.
    func prune() { ready = ready.filter { wanted.contains($0.key) } }

    /// `urgent`: el que se está mirando. Uno que ya se venía armando no se arma dos veces.
    fileprivate func request(_ race: String, dir: URL, tone: String, in v: CharacterSCNView, urgent: Bool, done: @escaping (CharacterBuilt?) -> Void) {
        if let b = ready[race] { done(b); return }
        if waiting[race] != nil { waiting[race]!.append(done); return }
        waiting[race] = [done]
        let finish: (CharacterBuilt?) -> Void = { [weak self] built in
            guard let self else { return }
            // El Consejo no guarda uno que dejó de buscarse mientras se armaba (se saltó la votación)
            if keepsModels || wanted.contains(race) { ready[race] = built }
            // Primero los que ya no se buscan; al revés, el recién armado saldría enseguida y se armaría sin fin
            for old in ready.keys.filter({ !self.wanted.contains($0) }) + wanted.reversed() where ready.count > capacity && old != wanted.first && old != race { ready[old] = nil }
            for f in waiting.removeValue(forKey: race) ?? [] { f(built) }
        }
        let size = size, scale = scale, keepsModels = keepsModels
        (urgent ? DispatchQueue.global(qos: .userInitiated) : quiet).async {
            let built = CharacterModelCache.model(race: DiplomacyCharacter3D.cacheKey(race: race), dir: dir, keep: keepsModels).flatMap { CharacterSceneBuilder.build($0, race: race) }
            if let built {
                CharacterSceneBuilder.applyAiHoloIfPresent(built)
                CharacterSceneBuilder.frameBust(built, size: size, tone: tone, scale: scale)
            }
            DispatchQueue.main.async {
                guard let built else { finish(nil); return }
                v.prepare([built.scene]) { _ in DispatchQueue.main.async { finish(built) } }
            }
        }
    }

    /// Arma de a uno los que faltan, sin competir con uno que se espera.
    fileprivate func preload(in v: CharacterSCNView) {
        guard waiting.isEmpty, let next = wanted.prefix(capacity).first(where: { ready[$0] == nil && !DiplomacyCharacter3D.isBroken(race: $0) }) else { return }
        request(next, dir: DiplomacyCharacter3D.root.appendingPathComponent(next), tone: tone(next), in: v, urgent: false) { [weak self, weak v] built in
            if built == nil { DiplomacyCharacter3D.broken.insert(DiplomacyCharacter3D.cacheKey(race: next)) }
            if let v { self?.preload(in: v) }
        }
    }
}

// MARK: - Armado de la escena SceneKit

/// Escena armada de una raza. La geometría no depende del tono: un cambio de tono solo crea otro CharacterPose.
fileprivate final class CharacterBuilt {
    let race: String
    let scene: SCNScene
    let camera: SCNNode
    let nodes: [SCNNode]
    let meshNodes: [SCNNode]
    var bust = false
    let room: Bool
    var raceSelection = false
    var reduceAnimations = false
    var roomNodes = 0
    var fovLens: (node: SCNNode, factor: Double)?
    /// Escala en el mundo que la cámara tenía al armar la escena; `pose` la mantiene en todos los clips.
    var cameraScale: Float?
    /// FOVToCamera: pone la sala y las luces de la presentación (true) o las normales (false).
    var showIntro: ((Bool) -> Void)?
    fileprivate let model: CharacterModel

    fileprivate init(model: CharacterModel, race: String, scene: SCNScene, camera: SCNNode, nodes: [SCNNode], meshNodes: [SCNNode],
                     room: Bool) {
        self.model = model
        self.race = race
        self.scene = scene
        self.camera = camera
        self.nodes = nodes
        self.meshNodes = meshNodes
        self.room = room
    }

    /// Idle del tono en bucle (o el primero que haya). Vuelve antes a la pose de reposo, para que no queden huesos ni
    /// blendshapes del idle anterior. Las pistas constantes fijan la pose; las variables las aplica CharacterPose
    /// cuadro a cuadro (también la cámara, que en varios prefabs la mueve el clip).
    func pose(tone: String) -> CharacterPose {
        let key: String? = model.clip(tone) != nil ? tone : model.clips["friendly"] != nil ? "friendly" : model.clips.keys.first
        return pose(clip: key ?? "", loop: true) ?? CharacterPose(tracks: [], frames: 1, duration: 1)
    }

    /// Pose de un clip cualquiera (idle o de habla); nil si el modelo no lo trae.
    /// Con `cameraFromTone`, las pistas de los nodos de cámara (ancestros de `camera` salvo la raíz del personaje)
    /// se toman de ese tono en lugar del clip de habla, para que el asesor no cambie de encuadre al hablar.
    func pose(clip key: String, loop: Bool, start: CFTimeInterval = CACurrentMediaTime(), cameraFromTone: String? = nil) -> CharacterPose? {
        guard let clip = model.clip(key) else { return nil }
        showIntro?(key == "001_neutral_introduction")
        for (node, n) in zip(nodes, model.nodes) {
            node.simdPosition = SIMD3(n.t[0], n.t[1], n.t[2])
            node.simdOrientation = simd_quatf(ix: n.r[0], iy: n.r[1], iz: n.r[2], r: n.r[3])
            node.simdScale = SIMD3(n.s[0], n.s[1], n.s[2])
        }
        for node in meshNodes {
            if let m = node.morpher { for i in m.targets.indices { m.setWeight(0, forTargetAt: i) } }
        }
        var lockedCamNodes = Set<Int>()
        var camClip: CharacterModel.Clip? = nil
        if let camTone = cameraFromTone, let cc = model.clip(camTone) {
            camClip = cc
            let rootIdx = model.animatorNode ?? 0
            if var idx = nodes.firstIndex(where: { $0 === camera }) {
                while idx >= 0 && idx != rootIdx && idx < model.nodes.count {
                    lockedCamNodes.insert(idx)
                    idx = model.nodes[idx].parent
                }
            }
            for (i, n) in model.nodes.enumerated() where i != rootIdx && n.name.localizedCaseInsensitiveContains("CAM") {
                lockedCamNodes.insert(i)
            }
        }
        var pistas: [CharacterPose.Track] = []
        for tr in clip.tracks {
            if let ni = tr.node, lockedCamNodes.contains(ni) { continue }
            let target = tr.mesh.map { meshNodes[$0] } ?? nodes[tr.node!]
            let track = CharacterPose.Track(node: target, kind: tr.kind, morph: tr.morph, data: tr.data, width: tr.width)
            if tr.isConst { track.apply(0, 0, 0) } else { pistas.append(track) }
        }
        if let camClip, !lockedCamNodes.isEmpty {
            for tr in camClip.tracks {
                guard let ni = tr.node, lockedCamNodes.contains(ni) else { continue }
                let target = nodes[ni]
                let track = CharacterPose.Track(node: target, kind: tr.kind, morph: tr.morph, data: tr.data, width: tr.width)
                if tr.isConst { track.apply(0, 0, 0) } else { pistas.append(track) }
            }
        }
        let pose = CharacterPose(tracks: pistas, frames: clip.frames, duration: clip.duration, loop: loop, start: start)
        pose.apply(at: CACurrentMediaTime())
        // Unity ignora la escala de la cámara y SceneKit mide con ella los planos de recorte y la niebla, fijados al armar.
        // Un clip que la cambia (Psilon al aceptar un trato: ×45) dejaría fuera al líder y a la sala.
        if let k = cameraScale {
            let now = camera.worldScale
            if now > 1e-4, abs(now / k - 1) > 1e-3 { camera.simdScale *= k / now }
        }
        return pose
    }
}

private extension SCNNode {
    var worldScale: Float {
        let x = simdWorldTransform.columns.0
        return simd_length(SIMD3(x.x, x.y, x.z))
    }
}

private enum CharacterSceneBuilder {
    /// Factor de intensidad Unity → SceneKit (1.0 de Unity ≈ 1000 lúmenes de SceneKit), ajustado a ojo contra la referencia.
    static let lightScale: CGFloat = 450

    private struct AiHoloConfig: Decodable {
        let rimColor: [Double]?
        let rimStrength: Double?
        let scanlineStrength: Double?
        let tintMix: Double?
        let alpha: Double?
    }

    /// Efecto opcional de IA holográfica sobre las mallas del personaje (solo si la carpeta trae `ai_holo.json`).
    fileprivate static func applyAiHoloIfPresent(_ b: CharacterBuilt) {
        let url = b.model.dir.appendingPathComponent("ai_holo.json")
        guard let data = try? Data(contentsOf: url),
              let cfg = try? JSONDecoder().decode(AiHoloConfig.self, from: data) else { return }
        let rc = (cfg.rimColor?.count ?? 0) >= 3 ? cfg.rimColor! : [1.0, 0.78, 0.28]
        let rimStr = cfg.rimStrength ?? 0.95
        let scanStr = cfg.scanlineStrength ?? 0.14
        let tintMix = cfg.tintMix ?? 0.22
        let baseAlpha = cfg.alpha ?? 0.88
        let snippet = """

            // IA holográfica: borde Fresnel dorado, líneas de escaneo finas y leve translucidez sintética
            float3 aiG = pow(max(_output.color.rgb, 0.0), 1.0 / 2.2);
            float aiL = dot(aiG, float3(0.30, 0.59, 0.11));
            float aiRim = pow(1.0 - saturate(dot(_surface.normal, _surface.view)), 2.1);
            float aiScan = 0.5 + 0.5 * sin(_surface.position.y * 420.0);
            float3 aiTint = mix(float3(0.10, 0.08, 0.04), float3(\(String(format: "%.3f, %.3f, %.3f", rc[0], rc[1], rc[2]))), saturate(aiL * 1.45));
            float3 aiCol = mix(aiG, aiTint, \(String(format: "%.3f", tintMix)));
            aiCol *= (1.0 - \(String(format: "%.3f", scanStr)) * (1.0 - aiScan));
            aiCol += float3(\(String(format: "%.3f, %.3f, %.3f", rc[0], rc[1], rc[2]))) * (aiRim * \(String(format: "%.3f", rimStr)) + aiScan * 0.045);
            float aiA = saturate(mix(\(String(format: "%.3f", baseAlpha)), 1.0, aiRim)) * _output.color.a;
            _output.color = float4(pow(saturate(aiCol), 2.2) * aiA, aiA);
            """
        var seen = Set<ObjectIdentifier>()
        for node in b.meshNodes {
            for mat in node.geometry?.materials ?? [] where seen.insert(ObjectIdentifier(mat)).inserted {
                let frag = mat.shaderModifiers?[.fragment] ?? ""
                mat.shaderModifiers = (mat.shaderModifiers ?? [:]).merging([.fragment: frag + snippet]) { $1 }
            }
        }
    }

    /// Partida nueva: el plano de audiencia deja a varios líderes corridos a un lado. Desplaza la proyección (no el nodo, que el
    /// idle puede animar) para que el cuello (head1_neck) caiga en `screenX`; la caja de los huesos queda de respaldo.
    fileprivate static func center(_ b: CharacterBuilt, screenX: CGFloat) {
        guard let cam = b.camera.camera else { return }
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        // Huesos de las mallas visibles, ya en la pose del idle (la geometría con skinning no está en el espacio del mundo)
        for n in b.meshNodes where !n.isHidden {
            for bone in n.skinner?.bones ?? [] {
                lo = simd_min(lo, bone.simdWorldPosition)
                hi = simd_max(hi, bone.simdWorldPosition)
            }
        }
        let neck = b.nodes.first { $0.name == "head1_neck" }?.simdWorldPosition
        guard neck != nil || lo.x <= hi.x else { return }
        let p = b.camera.simdConvertPosition(neck ?? (lo + hi) / 2, from: nil)
        let (x, y, z) = (CGFloat(p.x), CGFloat(p.y), CGFloat(p.z))
        var m = cam.projectionTransform(withViewportSize: Moo.design)
        let w = x * m.m14 + y * m.m24 + z * m.m34 + m.m44
        guard abs(w) > 1e-6 else { return }
        let ndc = (x * m.m11 + y * m.m21 + z * m.m31 + m.m41) / w
        let target = screenX / Moo.design.width * 2 - 1
        m.m31 += (ndc - target) * w / -z
        cam.projectionTransform = m
    }

    /// Encuadre de Races. El plano de audiencia deja a cada líder en otro lugar (Psilon a la izquierda): recorta la proyección
    /// (no el nodo, que el idle puede animar) para que la cabeza (head1_head, presente en las 15 razas) caiga en el mismo
    /// punto del panel; la caja de los huesos queda de respaldo, porque colas y alas la corren hacia un lado.
    /// Acercamiento sobre el plano de la audiencia: las cabezas miden muy distinto entre razas.
    private static let bustZoom: [String: CGFloat] = [
        "psilon": 1.3, "silicoid": 1.2, "gnolam": 1.6, "klackon": 1.7, "bulrathi": 1.55, "antaran": 1.75, "trilarian": 1.8, "meklar": 1.65, "sakkra": 1.8, "mrrshan": 2.8
    ]

    fileprivate static func onHead(_ n: SCNNode) -> Bool {
        sequence(first: n, next: \.parent).contains { $0.name == "head1_head" }
    }

    fileprivate static func frameBust(_ b: CharacterBuilt, size: CGSize, tone: String, scale: CGFloat = 1) {
        b.bust = true
        guard let cam = b.camera.camera else { return }
        func headDepth() -> CGFloat? {
            // En el mundo: varias cámaras traen escala, y no la misma en los dos juegos de clips
            b.nodes.first { $0.name == "head1_head" }.map { CGFloat(simd_dot($0.simdWorldPosition - b.camera.simdWorldPosition, simd_normalize(b.camera.simdWorldFront))) }
        }
        // Los gestos del Consejo ponen al líder más cerca o más lejos que la audiencia: se compensa, para que la cabeza mida lo mismo
        var near: CGFloat = 1
        if tone.hasPrefix(CharacterModel.councilPrefix) {
            b.pose(tone: "friendly").apply(at: 0)
            near = 1 / (headDepth() ?? 1)
            b.pose(tone: tone).apply(at: 0)
            near *= headDepth() ?? 1
        } else {
            b.pose(tone: tone).apply(at: 0)
        }
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for n in b.meshNodes where !n.isHidden {
            for bone in n.skinner?.bones ?? [] {
                lo = simd_min(lo, bone.simdWorldPosition)
                hi = simd_max(hi, bone.simdWorldPosition)
            }
        }
        let head = b.nodes.first { $0.name == "head1_head" }?.simdWorldPosition
        guard head != nil || lo.x <= hi.x else { return }
        let p = b.camera.simdConvertPosition(head ?? (lo + hi) / 2, from: nil)
        let (x, y, z) = (CGFloat(p.x), CGFloat(p.y), CGFloat(p.z))
        var m = cam.projectionTransform(withViewportSize: Moo.design)
        let w = x * m.m14 + y * m.m24 + z * m.m34 + m.m44
        guard abs(w) > 1e-6 else { return }
        let zoom = 0.76 * scale * near * (bustZoom[b.race] ?? 2.0)   // hombros a la vista, como en la maqueta, y la cara sobre el nombre
        let sx = Moo.design.width * zoom / size.width, sy = Moo.design.height * zoom / size.height
        // Recorte: x' = sx·x + dx·w, con dx tal que la cabeza quede en el punto elegido (en NDC)
        let dx = 0 - sx * (x * m.m11 + y * m.m21 + z * m.m31 + m.m41) / w
        let dy = 0.22 - sy * (x * m.m12 + y * m.m22 + z * m.m32 + m.m42) / w
        m.m11 = sx * m.m11 + dx * m.m14; m.m12 = sy * m.m12 + dy * m.m14
        m.m21 = sx * m.m21 + dx * m.m24; m.m22 = sy * m.m22 + dy * m.m24
        m.m31 = sx * m.m31 + dx * m.m34; m.m32 = sy * m.m32 + dy * m.m34
        m.m41 = sx * m.m41 + dx * m.m44; m.m42 = sy * m.m42 + dy * m.m44
        cam.projectionTransform = m
    }

    /// Shaders que UnityShading emula (todas las variantes toon, el vidrio y Standard); el resto sigue con el material
    /// aproximado de SceneKit (córneas Moo_SimpleSpecular).
    private static func emulated(_ path: String?) -> Bool {
        guard let path else { return false }
        return UnityShading.handles(path)
    }

    /// seleccion.json (extraer_personajes.extraer_seleccion): luces del emperador en la selección de raza, en el espacio del
    /// nodo con Animator, y el ambiente plano de la escena del menú.
    private struct SeleccionJSON: Decodable {
        struct Luz: Decodable {
            let type: String; let color: [CGFloat]; let intensity: CGFloat; let range: CGFloat; let spotAngle: CGFloat
            let t: [Float]; let r: [Float]
        }
        let lights: [Luz]
        let ambient: [Float]?
    }

    /// Arma la escena con datos ya validados; se llama fuera del hilo principal.
    /// `stage`: las luces y el ambiente de otra escena donde se pone al líder (VictoryLeader).
    static func build(_ md: CharacterModel, race: String, room: Bool = false,
                      raceSelection: Bool = false, stage: (lights: [PJ.Light], ambient: SIMD3<Float>)? = nil) -> CharacterBuilt? {
        let scene = SCNScene()
        scene.background.contents = NSColor.clear
        if room {
            // Cámara del prefab: Skybox sin material (1) o color sólido (2) dejan su color de fondo (Bulrathi: negro)
            let bg = md.camera.background ?? [0, 0, 0]
            scene.background.contents = bg.count >= 3 && [1, 2].contains(md.camera.clearFlags ?? 1)
                ? NSColor(srgbRed: bg[0], green: bg[1], blue: bg[2], alpha: 1) : NSColor.black
        }

        // Nodos (jerarquía del prefab hasta el Animator y todo el esqueleto)
        var nodes: [SCNNode] = []
        for n in md.nodes {
            let node = SCNNode()
            node.name = n.name
            node.simdPosition = SIMD3(n.t[0], n.t[1], n.t[2])
            node.simdOrientation = simd_quatf(ix: n.r[0], iy: n.r[1], iz: n.r[2], r: n.r[3])
            node.simdScale = SIMD3(n.s[0], n.s[1], n.s[2])
            (n.parent >= 0 ? nodes[n.parent] : scene.rootNode).addChildNode(node)
            nodes.append(node)
        }

        // Cámara del plano
        let cam = md.camera
        let camera = SCNCamera()
        camera.fieldOfView = cam.fov
        camera.projectionDirection = .vertical
        camera.zNear = cam.near
        camera.zFar = cam.far
        nodes[cam.node].camera = camera

        // Selección de raza: luces del prefab RaceSelection, del espacio de su Animator al del Animator de la audiencia
        var lights = stage?.lights ?? md.lights
        var selAmbient = stage?.ambient
        if raceSelection, let a = md.animatorNode, nodes.indices.contains(a),
           let sel = try? JSONDecoder().decode(SeleccionJSON.self, from: Data(contentsOf: md.dir.appendingPathComponent("seleccion.json"))),
           !sel.lights.isEmpty {
            let w = nodes[a].simdWorldTransform
            let wr = simd_quatf(w)
            let esc = CGFloat(simd_length(SIMD3(w.columns.0.x, w.columns.0.y, w.columns.0.z)))   // alcance en unidades del Animator
            lights = sel.lights.map { l in
                let p = w * SIMD4(l.t[0], l.t[1], l.t[2], 1)
                let q = wr * simd_quatf(ix: l.r[0], iy: l.r[1], iz: l.r[2], r: l.r[3])
                return PJ.Light(type: l.type, color: l.color, intensity: l.intensity, range: l.range * esc, spotAngle: l.spotAngle,
                                t: [p.x, p.y, p.z], r: [q.imag.x, q.imag.y, q.imag.z, q.real])
            }
            selAmbient = sel.ambient.flatMap { $0.count >= 3 ? SIMD3($0[0], $0[1], $0[2]) : nil }
            fputs("[3d] \(race): luces de la selección de raza (\(lights.count))\n", stderr)
        }

        // Luces del prefab que alumbran al líder, más un ambiente suave (el del nivel no viene en el prefab)
        for l in lights {
            let light = SCNLight()
            switch l.type {
            case "directional": light.type = .directional
            case "spot": light.type = .spot
            default: light.type = .omni
            }
            light.color = NSColor(srgbRed: l.color[0], green: l.color[1], blue: l.color[2], alpha: 1)
            light.intensity = l.intensity * lightScale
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
        let amb = SCNNode()
        amb.light = SCNLight()
        amb.light!.type = .ambient
        amb.light!.color = NSColor(srgbRed: 0.45, green: 0.55, blue: 0.70, alpha: 1)
        amb.light!.intensity = 220
        scene.rootNode.addChildNode(amb)

        // Materiales
        func tex(_ rel: String?) -> CGImage? { rel.flatMap { md.texture($0) } }
        // Toon del juego en espacio Gamma (UnityShading), con las luces del prefab y el ambiente plano 0.2 de Unity
        let usLights = lights.map(RoomShading.light)
        // En la sala, el ambiente plano que RenderSettingsApply fija al abrir la audiencia (el toon lo toma de unity_SH);
        // sin sala (Races, selección de raza) el 0.2 de siempre
        let ambient: SIMD3<Float> = room ? md.scene?.ambient.flatMap { $0.count >= 3 ? SIMD3($0[0], $0[1], $0[2]) : nil }
            ?? SIMD3(repeating: 0.2) : selAmbient ?? SIMD3(repeating: 0.2)
        // Los materiales se arman al pedirlos (memo por índice): solo los que usan las mallas del líder y, con sala, las de
        // la sala. Antes se creaban todos los del modelo (y sus texturas Metal) aunque la presentación no los dibujara.
        var made: [Int: SCNMaterial] = [:]
        func material(_ i: Int) -> SCNMaterial {
            if let m = made[i] { return m }
            let m = makeMaterial(md.materials[i])
            made[i] = m
            return m
        }
        func makeMaterial(_ m: PJ.Material) -> SCNMaterial {
            if emulated(m.shaderPath),
               let um = UnityShading.material(
                name: m.name,
                props: UnityShading.Props(shaderPath: m.shaderPath ?? "", floats: m.floats ?? [:], colors: m.colors ?? [:],
                                          tex: (m.tex ?? [:]).mapValues { $0.path }, mainScale: SIMD2(1, 1), mainOffset: SIMD2(0, 0)),
                // Como textura y no como CGImage: SceneKit se queda con las imágenes ya sueltas (4 MB cada una)
                root: md.dir, normal: m.normal.flatMap { UnityShading.texture(md.dir.appendingPathComponent($0)) }, lights: usLights, layer: 0, ambient: ambient) {
                return um
            }
            let mat = SCNMaterial()
            mat.name = m.name
            mat.lightingModel = .blinn
            mat.diffuse.contents = tex(m.diffuse) ?? NSColor(srgbRed: m.color[0], green: m.color[1], blue: m.color[2], alpha: 1)
            // _Color solo como tinte (normalizado): el toon del juego lo compensa con _DiffuseFactor y su rampa
            let cmax = max(m.color[0], m.color[1], m.color[2], 0.001)
            mat.multiply.contents = NSColor(srgbRed: m.color[0] / cmax, green: m.color[1] / cmax, blue: m.color[2] / cmax, alpha: 1)
            if let n = tex(m.normal) { mat.normal.contents = n }
            // _white es la textura por defecto de Unity (sin mapa emisivo): no ilumina
            if m.emissive?.hasSuffix("/_white.png") == false, let e = tex(m.emissive) {
                mat.emission.contents = e
                mat.emission.intensity = min(1, m.emissiveFactor * 2)
            }
            mat.specular.contents = tex(m.specular) ?? NSColor(srgbRed: m.specularColor[0], green: m.specularColor[1], blue: m.specularColor[2], alpha: 1)
            mat.specular.intensity = m.specularFactor * 0.5
            mat.shininess = 1.0
            for p in [mat.diffuse, mat.normal, mat.emission, mat.specular] {
                p.wrapS = .repeat
                p.wrapT = .repeat
                p.mipFilter = .linear
            }
            if m.transparent {
                mat.blendMode = .alpha
                mat.transparencyMode = .aOne
                mat.writesToDepthBuffer = false
                if m.diffuse == nil { mat.transparency = m.color[3] }
            }
            if m.shader == "Moo_SimpleSpecular" {
                // Córnea: en el juego solo pone el brillo sobre el ojo; se suma sin velar el iris
                mat.diffuse.contents = NSColor.black
                mat.multiply.contents = NSColor.white
                mat.blendMode = .add
                mat.specular.contents = NSColor.white
                mat.specular.intensity = 0.8
            }
            // Borde iluminado (rim) del shader toon del juego, acotado al contorno; los *_CutOut descartan por alfa
            let cutout = m.shader.contains("CutOut") ? "if (_output.color.a < 0.5) discard_fragment();\n" : ""
            // y la dispersión subsuperficial (piel) como un tinte cálido sobre el difuso
            let sss = m.subSurfaceFactor > 0 ? m.subSurfaceColor : [0, 0, 0, 1]
            if m.rimFactor > 0 || m.subSurfaceFactor > 0 {
                mat.shaderModifiers = [.fragment: """
                    #pragma arguments
                    float3 rimColor;
                    float rimPower;
                    float rimFactor;
                    float3 sssColor;
                    #pragma body
                    \(cutout)float rim = pow(1.0 - saturate(dot(_surface.normal, _surface.view)), max(rimPower, 1.0) * 2.5);
                    _output.color.rgb += rimColor * rim * rimFactor * 0.25 + sssColor * _surface.diffuse.rgb * 0.45;
                    """]
                mat.setValue(NSValue(scnVector3: SCNVector3(sss[0], sss[1], sss[2])), forKey: "sssColor")
                mat.setValue(NSValue(scnVector3: SCNVector3(m.rimColor[0], m.rimColor[1], m.rimColor[2])), forKey: "rimColor")
                mat.setValue(NSNumber(value: Float(m.rimPower)), forKey: "rimPower")
                mat.setValue(NSNumber(value: Float(min(m.rimFactor, 2.5))), forKey: "rimFactor")
            } else if !cutout.isEmpty {
                mat.shaderModifiers = [.fragment: cutout]
            }
            return mat
        }

        // Mallas con skinning y blendshapes. La geometría cuelga de la raíz con identidad: el skinner deja los vértices
        // en el espacio del esqueleto (mundo del prefab), igual que el SkinnedMeshRenderer de Unity.
        var meshNodes: [SCNNode] = []
        for m in md.meshes {
            let n = m.vertexCount
            var sources = [SCNGeometrySource(data: m.positions, semantic: .vertex, vectorCount: n,
                                             usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                             dataOffset: 0, dataStride: 12)]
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
            let elements = m.submeshes.map {
                SCNGeometryElement(data: $0.indices, primitiveType: .triangles, primitiveCount: $0.count / 3, bytesPerIndex: 4)
            }
            let geo = SCNGeometry(sources: sources, elements: elements)
            geo.materials = m.submeshes.map { material($0.material) }

            let node = SCNNode(geometry: geo)
            node.name = m.name
            node.isHidden = !md.nodes[m.node].active

            if !m.morphs.isEmpty {
                let morpher = SCNMorpher()
                morpher.calculationMode = .additive
                morpher.targets = m.morphs.map { mo in
                    let t = SCNGeometry(sources: [(mo.dpos, SCNGeometrySource.Semantic.vertex), (mo.dnor, .normal)].map {
                        SCNGeometrySource(data: $0.0, semantic: $0.1, vectorCount: n, usesFloatComponents: true,
                                          componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
                    }, elements: elements)
                    t.name = mo.name
                    return t
                }
                node.morpher = morpher
            }

            let inv = m.bindPoses.map { NSValue(scnMatrix4: SCNMatrix4($0)) }
            let weights = SCNGeometrySource(data: m.boneWeights, semantic: .boneWeights, vectorCount: n,
                                            usesFloatComponents: true, componentsPerVector: 4, bytesPerComponent: 4,
                                            dataOffset: 0, dataStride: 16)
            let indices = SCNGeometrySource(data: m.boneIndices, semantic: .boneIndices, vectorCount: n,
                                            usesFloatComponents: false, componentsPerVector: 4, bytesPerComponent: 2,
                                            dataOffset: 0, dataStride: 8)
            let skinner = SCNSkinner(baseGeometry: geo, bones: m.bones.map { nodes[$0] },
                                     boneInverseBindTransforms: inv, boneWeights: weights, boneIndices: indices)
            skinner.skeleton = scene.rootNode
            node.skinner = skinner
            scene.rootNode.addChildNode(node)
            meshNodes.append(node)
        }

        let built = CharacterBuilt(model: md, race: race, scene: scene, camera: nodes[cam.node], nodes: nodes, meshNodes: meshNodes,
                                   room: room)
        built.raceSelection = raceSelection
        // En varios prefabs Shot_CAM_CTRL tiene escala (Alkari: 11.56). Unity la ignora para los planos de recorte;
        // SceneKit los mide en el espacio local de la cámara, así que se dividen por esa escala (con la pose del idle puesta).
        _ = built.pose(tone: "friendly")
        let scale = max(nodes[cam.node].worldScale, 0.0001), k = Double(scale)
        built.cameraScale = scale
        camera.zNear = cam.near / k
        camera.zFar = cam.far / k
        // Lo que cuelga de la cabeza es parte del líder (el ojo ciego de Bulrathi): va también sin la sala
        let props = room ? md.props : md.props.filter { onHead(nodes[$0.node]) }
        let propNodes = RoomShading.build(props, md, nodes: nodes, camera: nodes[cam.node], unityMaterial: material)
        if room { built.roomNodes = propNodes }
        if room, let intro = md.intro {
            _ = RoomShading.build(intro.props, md, nodes: nodes, camera: nodes[cam.node], unityMaterial: material)
            let normal = nodes[intro.normal], introNodes = intro.props.map { nodes[$0.node] }
            let toon = made.values.filter { $0.value(forKey: "usL0P") != nil }
            let normalLights = UnityShading.lightUniforms(usLights, layer: 0)
            let introLights = UnityShading.lightUniforms(intro.lights.map(RoomShading.light), layer: 0)
            built.showIntro = { on in
                normal.isHidden = on
                for n in introNodes { n.isHidden = !on }
                for (k, v) in on ? introLights : normalLights {
                    let v = NSValue(scnVector4: SCNVector4(CGFloat(v.x), CGFloat(v.y), CGFloat(v.z), CGFloat(v.w)))
                    for m in toon { m.setValue(v, forKey: k) }
                }
            }
            built.showIntro?(false)
        }
        if room, let n = cam.fovNode, let f = cam.fovFactor, nodes.indices.contains(n) { built.fovLens = (nodes[n], f) }
        // Niebla lineal de la sala (fogMode 1) sobre el líder: los shaders toon del juego la aplican (variantes FOG_*).
        // Las distancias van en el espacio de la cámara de SceneKit, que incluye su escala k.
        if room, let sc = md.scene, sc.fog, sc.fogMode == 1, sc.fogColor.count >= 3 {
            let rgb = sc.fogColor.prefix(3).reduce(0) { $0 * 256 + Int((min(max($1, 0), 1) * 255).rounded()) }
            for m in made.values {
                guard let f5 = (m.value(forKey: "usF5") as? NSValue)?.scnVector4Value,
                      let amb = (m.value(forKey: "usAmbient") as? NSValue)?.scnVector4Value else { continue }   // solo el toon
                m.setValue(NSValue(scnVector4: SCNVector4(f5.x, f5.y, CGFloat(Double(sc.fogStart) / k), CGFloat(Double(sc.fogEnd) / k))),
                           forKey: "usF5")
                m.setValue(NSValue(scnVector4: SCNVector4(amb.x, amb.y, amb.z, CGFloat(rgb))), forKey: "usAmbient")
            }
        }
        return built
    }
}

// MARK: - Sala de audiencia (resto de race_<raza>_audience)

/// Mallas de la sala con los shaders del juego, a partir de su GLSL (casi todo es pintura con la luz horneada: Unlit,
/// partículas aditivas y alfa, niebla animada y hologramas de fondo). Como UnityShading, la cuenta va en gamma sobre las
/// texturas crudas y pasa a lineal al final; la mezcla con lo de atrás la hace SceneKit (en lineal, no en gamma como el
/// juego: los brillos aditivos quedan algo más intensos). El orden de los transparentes sigue a Unity: cola de render y,
/// dentro de ella, de lejos a cerca.
private enum RoomShading {
    enum Kind { case opaque, cutout, alpha, particleAlpha, additive, animatedMask, airDust, fog, hologram, screens, multiply, lit, toon }

    static func kind(_ sp: String) -> Kind {
        switch sp {
        case "Unlit/Texture", "Unlit/TextureNoFog": return .opaque
        case "Unlit/Transparent Cutout": return .cutout
        case "Unlit/Transparent", "Unlit/Transparent Fog Off", "Moo/Diplomacy Darlok Back Door", "Transparent/Diffuse FADE": return .alpha
        case "Particles/Additive", "Moo/Tactical Ships Add Lights": return .additive
        case "Particles/Additive + Animated Mask": return .animatedMask
        case "Particles/Additive + Air Dust": return .airDust
        case "Moo/Diplomacy Fog": return .fog
        case "Moo/Diplomacy Background Hologram": return .hologram
        case "Moo/Diplomacy Screens": return .screens
        case "Particles/Multiply": return .multiply
        default:
            if sp.hasPrefix("Particles/Alpha Blended") { return .particleAlpha }
            if sp.contains("ToonShader") { return .toon }
            return .lit
        }
    }

    static func light(_ l: PJ.Light) -> UnityShading.Light {
        UnityShading.Light(type: l.type, color: l.color, intensity: l.intensity, range: l.range, spotAngle: l.spotAngle,
                           cullingMask: -1, t: l.t, r: l.r)
    }

    /// Cuelga cada malla de su nodo y devuelve cuántas quedaron. `unityMaterial`: los materiales ya armados del modelo
    /// (el toon de la sala, como los anillos Psilon, usa UnityShading igual que el líder).
    static func build(_ props: [CharacterModel.Prop], _ md: CharacterModel, nodes: [SCNNode], camera: SCNNode,
                      unityMaterial: (Int) -> SCNMaterial) -> Int {
        let usLights = md.lights.map(light)
        var cache: [Int: (mat: SCNMaterial, transparent: Bool)] = [:]
        func material(_ i: Int) -> (mat: SCNMaterial, transparent: Bool) {
            if let m = cache[i] { return m }
            let m = md.materials[i]
            let k = kind(m.shaderPath ?? m.shader)
            let r: (SCNMaterial, Bool)
            switch k {
            case .toon: r = (unityMaterial(i), false)
            case .lit: r = (litMaterial(m, md, lights: usLights), false)
            default: r = (unlitMaterial(m, k, md), ![.opaque, .cutout].contains(k))
            }
            cache[i] = r
            return r
        }

        var transparentes: [(node: SCNNode, queue: Int, dist: Float)] = []
        let camPos = camera.simdWorldPosition
        var count = 0
        for p in props {
            let n = p.vertexCount
            var sources = [SCNGeometrySource(data: p.positions, semantic: .vertex, vectorCount: n, usesFloatComponents: true,
                                             componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)]
            if let d = p.normals {
                sources.append(SCNGeometrySource(data: d, semantic: .normal, vectorCount: n, usesFloatComponents: true,
                                                 componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12))
            }
            // Canal 0: UV; canal 1: el tercer juego de UV (máscara animada) o, si no hay, otra vez el primero
            for d in [p.uv, p.uv3 ?? p.uv].compactMap({ $0 }) {
                sources.append(SCNGeometrySource(data: d, semantic: .texcoord, vectorCount: n, usesFloatComponents: true,
                                                 componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: 8))
            }
            let elements = p.submeshes.map {
                SCNGeometryElement(data: $0.indices, primitiveType: .triangles, primitiveCount: $0.count / 3, bytesPerIndex: 4)
            }
            let geo = SCNGeometry(sources: sources, elements: elements)
            let mats = p.submeshes.map { material($0.material) }
            geo.materials = mats.map(\.mat)
            let node = nodes[p.node]
            node.geometry = geo
            // El paisaje de Gnolam no llega a los bordes en una ventana 16:9 (pivote: la pose reescribe la escala del nodo)
            if p.name == "Gnolam_Background_B" { node.pivot = SCNMatrix4MakeScale(1 / 1.12, 1, 1) }
            count += 1
            if mats.contains(where: \.transparent) {
                let queue = p.submeshes.map { md.materials[$0.material].queue ?? 3000 }.max() ?? 3000
                let (c, _) = node.boundingSphere
                let w = node.simdConvertPosition(SIMD3(Float(c.x), Float(c.y), Float(c.z)), to: nil)
                transparentes.append((node, queue, simd_distance(w, camPos)))
            }
        }
        // Como Unity: por cola y, dentro de ella, de lejos a cerca; después de todo lo opaco (el líder va en 0)
        for (i, t) in transparentes.sorted(by: { ($0.queue, -$0.dist) < ($1.queue, -$1.dist) }).enumerated() {
            t.node.renderingOrder = 3000 + i
        }
        return count
    }

    /// Diffuse, Bumped Specular, naves Marmoset, Standard y el toon viejo del trono Sakkra: difuso con las luces del
    /// prefab (la versión Standard de UnityShading), con su _MainTex y su _Color.
    private static func litMaterial(_ m: PJ.Material, _ md: CharacterModel, lights: [UnityShading.Light]) -> SCNMaterial {
        let main = m.tex?["_MainTex"]
        let props = UnityShading.Props(shaderPath: "Standard", floats: ["_Metallic": 0, "_Glossiness": 0.3],
                                       colors: ["_Color": m.colors?["_Color"] ?? [1, 1, 1, 1]],
                                       tex: main.map { ["_MainTex": $0.path] } ?? [:],
                                       mainScale: SIMD2(Float(main?.scale?.first ?? 1), Float(main?.scale?.last ?? 1)),
                                       mainOffset: SIMD2(Float(main?.offset?.first ?? 0), Float(main?.offset?.last ?? 0)))
        let amb = md.scene?.ambient.flatMap { $0.count >= 3 ? SIMD3($0[0], $0[1], $0[2]) : nil } ?? SIMD3(repeating: 0.2)
        let mat = UnityShading.material(name: m.name, props: props, root: md.dir, normal: nil, lights: lights, layer: 0,
                                        ambient: amb) ?? SCNMaterial()
        mat.isDoubleSided = true
        return mat
    }

    private static func unlitMaterial(_ m: PJ.Material, _ k: Kind, _ md: CharacterModel) -> SCNMaterial {
        let mat = SCNMaterial()
        mat.name = m.name
        mat.lightingModel = .constant
        mat.isDoubleSided = true
        func tex(_ key: String) -> MTLTexture? { m.tex?[key].flatMap { UnityShading.texture(md.dir.appendingPathComponent($0.path)) } }
        func col(_ key: String, _ d: [Double]) -> NSValue {
            let v = m.colors?[key] ?? d
            return NSValue(scnVector4: SCNVector4(v[0], v[1], v[2], v.count > 3 ? v[3] : 1))
        }
        func f(_ key: String, _ d: Double) -> CGFloat { CGFloat(m.floats?[key] ?? d) }
        func v4(_ key: String, _ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) {
            mat.setValue(NSValue(scnVector4: SCNVector4(a, b, c, d)), forKey: key)
        }
        // _MainTex cruda (gamma), con su _MainTex_ST como en UnityShading
        let main = m.tex?["_MainTex"]
        mat.diffuse.contents = tex("_MainTex") ?? NSColor.white
        let sx = main?.scale?.first ?? 1, sy = main?.scale?.last ?? 1, ox = main?.offset?.first ?? 0, oy = main?.offset?.last ?? 0
        var st = SCNMatrix4Identity
        st.m11 = CGFloat(sx); st.m22 = CGFloat(sy); st.m41 = CGFloat(ox); st.m42 = CGFloat(1 - sy - oy)
        mat.diffuse.contentsTransform = st
        let clamp = main?.wrap == 1
        mat.diffuse.wrapS = clamp ? .clamp : .repeat
        mat.diffuse.wrapT = clamp ? .clamp : .repeat
        mat.diffuse.mipFilter = .linear
        mat.setValue(col("_TintColor", [0.5, 0.5, 0.5, 0.5]), forKey: "rmTint")
        mat.setValue(col("_RimColor", [1, 1, 1, 1]), forKey: "rmRim")

        var args = "float4 rmTint;\nfloat4 rmRim;\nfloat4 rmF0;\nfloat4 rmF1;\n"
        var body: String
        switch k {
        case .opaque:
            body = "float3 col = m.rgb; float a = 1.0;"
        case .cutout:
            v4("rmF0", f("_Cutoff", 0.5), 0, 0, 0)
            body = "if (m.a < rmF0.x) discard_fragment();\nfloat3 col = m.rgb; float a = 1.0;"
        case .alpha:
            v4("rmF0", f("_Transparency", 1), 0, 0, 0)
            body = "float3 col = m.rgb; float a = m.a * (rmF0.x > 0.0 ? rmF0.x : 1.0);"
        case .particleAlpha:
            body = "float4 c = 2.0 * rmTint * m; float3 col = c.rgb; float a = saturate(c.a);"
        case .additive:
            body = "float4 c = 2.0 * rmTint * m; float3 col = c.rgb * saturate(c.a); float a = 1.0;"
        case .animatedMask:
            // TEXCOORD1 = (uv3.x, uv3.y + _Time.z · _Speed) con _MainTex_ST; máscara a _MaskScale
            mat.ambientOcclusion.contents = tex("_AnimatedMask") ?? NSColor.white
            mat.ambientOcclusion.mappingChannel = 1
            mat.lightingModel = .lambert
            mat.setValue(SCNMaterialProperty(contents: tex("_AnimatedMask") as Any), forKey: "rmMask")
            v4("rmF0", f("_Speed", 1), f("_MaskScale", 1), 0, 0)
            args += "texture2d<float> rmMask;\n"
            body = """
                float2 u3 = float2(_surface.ambientOcclusionTexcoord.x, 1.0 - _surface.ambientOcclusionTexcoord.y);
                u3.y += 2.0 * t * rmF0.x;
                float4 mk = rmMask.sample(rmS, U(u3 * rmF0.y));
                float4 c = 2.0 * rmTint * m * mk; float3 col = c.rgb * saturate(c.a); float a = 1.0;
                """
        case .airDust:
            mat.setValue(SCNMaterialProperty(contents: tex("_AnimatedMask") as Any), forKey: "rmMask")
            mat.setValue(SCNMaterialProperty(contents: tex("_DistortMask") as Any), forKey: "rmDist")
            v4("rmF0", f("_Speed", 1), f("_MaskScale", 1), f("_Speed2", 1), f("_MaskScale2", 1))
            v4("rmF1", f("_DistortionFactor", 1), f("_UVXScale", 1), 0, 0)
            args += "texture2d<float> rmMask;\ntexture2d<float> rmDist;\n"
            body = """
                float2 a1 = float2(uv.x * rmF1.y, uv.y + 2.0 * t * rmF0.x);
                float2 a2 = float2(uv.x * rmF1.y, uv.y + 2.0 * t * rmF0.z);
                float3 dd = ((rmDist.sample(rmS, U(uv)) + rmDist.sample(rmS, U(a1))) * rmF1.x).xyz;
                float4 mk = rmMask.sample(rmS, U(a1 * rmF0.y + dd.x)) + rmMask.sample(rmS, U(a2 * rmF0.w + dd.y));
                float4 c = 2.0 * rmTint * m * mk; float3 col = c.rgb * saturate(c.a); float a = 1.0;
                """
        case .fog:
            mat.setValue(SCNMaterialProperty(contents: tex("_Noise") as Any), forKey: "rmNoise")
            v4("rmF0", f("_Speed", 0), 0, 0, 0)
            args += "texture2d<float> rmNoise;\n"
            body = """
                float4 tm = float4(t / 20.0, t, 2.0 * t, 3.0 * t) * rmF0.x;
                float2 an = float2(uv.x + 0.5 + tm.x, (uv.y + 0.5 + tm.x * 0.85) * -0.9);
                float4 nz = rmNoise.sample(rmS, U(an)) + rmNoise.sample(rmS, U(uv - tm.xy));
                float4 c = 2.0 * rmTint * nz * m; float3 col = c.rgb * saturate(c.a); float a = 1.0;
                """
        case .hologram, .screens:
            mat.setValue(SCNMaterialProperty(contents: tex("_HologramTex") as Any), forKey: "rmHolo")
            v4("rmF0", f("_TextureFactor", 1), f("_HologramMultiplier", 1), f("_HologramHeight", 1), f("_Speed", 1))
            v4("rmF1", f("_RimIntensity", 1), f("_RimPower", 3), f("_ColorIntensity", 1), 0)
            args += "texture2d<float> rmHolo;\n"
            let screens = k == .screens
            body = """
                float4 mt = m * rmF0.x;
                float2 tt = float2(t / 20.0, t) * rmF0.w;
                float2 u2 = uv * rmF0.z + tt;
                float g = mt.r + mt.g + mt.b\(screens ? " + rmHolo.sample(rmS, U((uv * rmF0.z + tt * 50.0) * 0.015)).b * (rmF1.z * 2.0)" : "");
                float h = rmHolo.sample(rmS, U(u2)).r + rmHolo.sample(rmS, U(u2 * 0.5)).g * rmF0.y;
                float4 c = 2.0 * mix(\(screens ? "rmTint * g, mt" : "rmTint * g * mt.r, mt * g"), float4(0.1)) + h * g\(screens ? "" : " * mt.r");
                float3 col = c.rgb * \(screens ? "0.65" : "(0.65 * mt.rgb)");
                col *= 1.0 - rmRim.rgb * rmF1.x * pow(1.0 - saturate(dot(normalize(_surface.view), normalize(_surface.normal))), rmF1.y);
                float a = 1.0;
                """
        case .multiply:
            body = "float3 col = mix(float3(1.0), m.rgb, m.a); float a = 1.0;"
        case .lit, .toon:
            body = "float3 col = m.rgb; float a = 1.0;"
        }

        let additive: Set<Kind> = [.additive, .animatedMask, .airDust, .fog, .hologram, .screens]
        switch k {
        case .opaque, .cutout, .lit, .toon:
            mat.blendMode = .replace
        case .multiply:
            mat.blendMode = .multiply
            mat.writesToDepthBuffer = false
        default:
            mat.blendMode = additive.contains(k) ? .add : .alpha
            mat.writesToDepthBuffer = false
        }
        // Coordenadas como las de Unity (V hacia arriba) para las cuentas; U() vuelve a las de la textura
        mat.shaderModifiers = [.fragment: """
            #pragma arguments
            \(args)
            #pragma body
            constexpr sampler rmS(filter::linear, mip_filter::linear, address::repeat);
            #define U(p) float2((p).x, 1.0 - (p).y)
            float t = scn_frame.time;
            float2 uv = U(_surface.diffuseTexcoord);
            float4 m = _surface.diffuse;
            \(body)
            col = saturate(col);
            col = select(pow((col + 0.055) / 1.055, 2.4), col / 12.92, col <= 0.04045);
            _output.color = \(additive.contains(k) || k == .multiply ? "float4(col, 1.0)" : "float4(col * a, a)");
            """]
        return mat
    }
}

/// Retrato con fondo transparente para sacar de aquí los retratos 2D de la raza de un mod:
///   MOO_RENDER_PORTRAIT="<carpeta del modelo>|<tono>|<alto en puntos, 900 = encuadre del juego>|<salida.png>[|seleccion][|holo][|sala][|busto][|t=<segundo del clip>]"
/// `sala` deja la sala y su luz: es la audiencia tal como se ve (hoja de contacto de los líderes). `busto` es el encuadre de Races.
/// Dibuja el primer cuadro del idle a 2880 px de ancho (el alto crece sin cambiar la escala) y sale sin abrir ventana.
enum CharacterPortrait {
    static func renderIfRequested() {
        guard let spec = ProcessInfo.processInfo.environment["MOO_RENDER_PORTRAIT"] else { return }
        let p = spec.components(separatedBy: "|")
        guard p.count >= 4, let height = Double(p[2]) else { fputs("[retrato] formato inválido\n", stderr); exit(2) }
        let dir = URL(fileURLWithPath: p[0]), race = dir.lastPathComponent
        guard let model = CharacterModelCache.model(race: dir.path, dir: dir),
              let b = CharacterSceneBuilder.build(model, race: race, room: p.contains("sala"), raceSelection: p.contains("seleccion")),
              let cam = b.camera.camera else { fputs("[retrato] no se pudo armar \(dir.path)\n", stderr); exit(1) }
        if p.contains("holo") { CharacterSceneBuilder.applyAiHoloIfPresent(b) }
        let shown = b.pose(tone: p[1])
        let at = CACurrentMediaTime() + (p.first { $0.hasPrefix("t=") }.flatMap { Double($0.dropFirst(2)) } ?? -1)
        shown.apply(at: at)
        // El Mentat trae el pedestal del proyector y su fondo: en el retrato solo va el personaje
        let own = Set(b.meshNodes.map { ObjectIdentifier($0) })
        if !p.contains("sala") {
            b.scene.rootNode.enumerateHierarchy { n, _ in if n.geometry != nil, !own.contains(ObjectIdentifier(n)), !CharacterSceneBuilder.onHead(n) { n.isHidden = true } }
        }
        if let f = b.fovLens { cam.fieldOfView = Double(f.node.simdPosition.y) * f.factor }
        cam.fieldOfView = atan(tan(cam.fieldOfView * .pi / 360) * height / 900) * 360 / .pi
        let r = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        r.scene = b.scene
        r.pointOfView = b.camera
        var size = CGSize(width: 2880, height: height * 2)
        if p.contains("busto") {
            CharacterSceneBuilder.frameBust(b, size: DiplomacyCharacter3D.bustSize, tone: p[1])
            size = DiplomacyCharacter3D.bustSize
            shown.apply(at: at)   // el encuadre dejó el primer cuadro
        }
        SCNTransaction.flush()
        let img = r.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]),
              (try? png.write(to: URL(fileURLWithPath: p[3]))) != nil else { fputs("[retrato] sin imagen\n", stderr); exit(1) }
        exit(0)
    }
}

// MARK: - Emperador de las cinemáticas de victoria

/// El líder de la audiencia puesto en la escena de una cinemática (Screens/VictoryCinematicView.swift): con las luces de esa
/// escena, la pose de reposo y las mallas visibles de su prefab y los clips que ahí actúa (tools/extraer_victoria.py lideres).
final class VictoryLeader {
    private struct Stage: Decodable {
        struct State: Decodable { let clip: String; let speed: Double; let loop: Bool; let exit: Double?; let blend: Double }
        struct Leader: Decodable { let states: [State] }
        let lights: [PJ.Light]
        let leader: Leader
    }
    private struct Pack: Decodable {
        struct Rest: Decodable { let paths: [String]; let off: Int }
        let rest: [String: Rest]
        let visible: [String: [String: Bool]]
    }

    let scene: SCNScene
    /// Mallas con vidrio, que se dibujan entre los transparentes del escenario.
    let glass: [SCNNode]
    var materials: [SCNMaterial] { built.meshNodes.flatMap { $0.geometry?.materials ?? [] } }
    private let built: CharacterBuilt
    /// Cada estado del Animator con sus pistas ya apuntadas a los nodos: el inicial y su sucesor, si lo hay.
    private var states: [(state: Stage.State, frames: Int, duration: Double, tracks: [CharacterPose.Track])] = []

    /// `stage`: el json de la escena; `race`: la raza base (sus clips); `model`: carpeta del modelo. `mount` pone el nodo del
    /// emperador en la escena nueva y devuelve los del prefab que cuelgan de él por ruta (la cadena de la cámara, que también animan los clips).
    init?(stage json: Data, type: String, race: String, model: String, ambient: SIMD3<Float>, mount: (SCNScene) -> (node: SCNNode, paths: [String: SCNNode])?) {
        let file = URL(fileURLWithPath: MooPaths.extracted).appendingPathComponent("victoria/lideres/\(race)")
        guard let stage = try? JSONDecoder().decode(Stage.self, from: json),
              let packData = try? Data(contentsOf: file.appendingPathExtension("json")),
              let bin = try? Data(contentsOf: file.appendingPathExtension("bin"), options: .mappedIfSafe),
              let pack = try? JSONDecoder().decode(Pack.self, from: packData),
              let clips = try? JSONDecoder().decode(CharacterModel.CouncilPack.self, from: packData).clips,
              let rest = pack.rest[type],
              let md = CharacterModelCache.model(race: "victory/\(model)", dir: DiplomacyCharacter3D.root.appendingPathComponent(model), keep: false),
              let animator = md.animatorNode,
              let b = CharacterSceneBuilder.build(md, race: model, stage: (stage.lights, ambient)),
              let place = mount(b.scene) else { return nil }
        CharacterSceneBuilder.applyAiHoloIfPresent(b)
        func floats(_ off: Int, _ n: Int) -> [Float]? {
            guard off >= 0, n >= 0, off <= bin.count - n * 4 else { return nil }
            return bin.subdata(in: off..<(off + n * 4)).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }

        // Nodos por ruta desde el Animator, que son los nombres de las pistas
        var paths: [String: [SCNNode]] = place.paths.mapValues { [$0] }
        var own = [String?](repeating: nil, count: md.nodes.count)
        for (i, n) in md.nodes.enumerated() where i != animator && n.parent >= 0 {
            own[i] = n.parent == animator ? n.name : own[n.parent].map { "\($0)/\(n.name)" }
            if let path = own[i] { paths[path, default: []].append(b.nodes[i]) }
        }
        let root = b.nodes[animator]
        // No se cuelga del nodo de la escena: SceneKit deforma mal las mallas si el esqueleto cambia de padre
        root.simdWorldTransform = place.node.simdWorldTransform
        guard let pose = floats(rest.off, rest.paths.count * 10) else { return nil }
        for (i, path) in rest.paths.enumerated() {
            let v = pose[(i * 10)..<(i * 10 + 10)].map { $0 }
            for n in paths[path] ?? [] {
                n.simdPosition = SIMD3(v[0], v[1], v[2])
                n.simdOrientation = simd_quatf(ix: v[3], iy: v[4], iz: v[5], r: v[6])
                n.simdScale = SIMD3(v[7], v[8], v[9])
            }
        }
        for n in b.meshNodes { if let on = n.name.flatMap({ pack.visible[type]?[$0] }) { n.isHidden = !on } }

        for state in stage.leader.states {
            guard let c = clips[state.clip] else { return nil }
            var tracks: [CharacterPose.Track] = [], bones = 0, found = 0
            for t in c.tracks {
                guard let width = ["w": 1, "r": 4, "t": 3, "s": 3][t.kind],
                      let data = t.const ?? floats(t.off ?? -1, c.frames * width), data.count >= width else { continue }
                if let path = t.node {
                    bones += 1
                    if paths[path] != nil { found += 1 }
                    for n in paths[path] ?? [] { tracks.append(.init(node: n, kind: t.kind, morph: 0, data: data, width: width)) }
                } else if let mi = md.meshes.firstIndex(where: { $0.name == t.mesh }),
                          let ki = md.meshes[mi].morphs.firstIndex(where: { $0.name == t.morph }) {
                    tracks.append(.init(node: b.meshNodes[mi], kind: t.kind, morph: ki, data: data, width: width))
                }
            }
            guard found * 10 >= bones * 9 else { fputs("[victoria] \(model): \(state.clip) no calza (\(found) de \(bones) pistas)\n", stderr); return nil }
            states.append((state, c.frames, max(c.duration, 0.001), tracks))
        }
        guard !states.isEmpty else { return nil }
        built = b
        scene = b.scene
        glass = b.meshNodes.filter { !$0.isHidden && $0.geometry?.materials.contains { !$0.writesToDepthBuffer } == true }
    }

    /// Pose del instante `t` de la cinemática: el primer estado y, a su salida, el siguiente con su mezcla.
    func apply(_ t: Double) {
        let a = states[0]
        guard states.count > 1, let exit = a.state.exit else { play(0, t, 1); return }
        let out = exit * a.duration / a.state.speed, blend = max(a.state.blend / a.state.speed, 0.001)
        if t < out + blend { play(0, t, 1) }
        if t > out { play(1, t - out, Float(min((t - out) / blend, 1))) }
    }

    /// Aplica un estado con peso `w` sobre lo que ya esté puesto.
    private func play(_ i: Int, _ t: Double, _ w: Float) {
        let s = states[i], u = t * s.state.speed
        let phase = (s.state.loop ? u.truncatingRemainder(dividingBy: s.duration) : min(u, s.duration)) / s.duration * Double(s.frames - 1)
        let a = min(Int(phase), s.frames - 1), b = min(a + 1, s.frames - 1), f = Float(phase - Double(a))
        for tr in s.tracks {
            let n = tr.node, p = n.simdPosition, q = n.simdOrientation, e = n.simdScale
            let m = tr.kind == "w" && w < 1 ? Float(n.morpher?.weight(forTargetAt: tr.morph) ?? 0) : 0
            if tr.data.count == tr.width { tr.apply(0, 0, 0) } else { tr.apply(a, b, f) }
            guard w < 1 else { continue }
            switch tr.kind {
            case "w": n.morpher?.setWeight(CGFloat(m + (Float(n.morpher?.weight(forTargetAt: tr.morph) ?? 0) - m) * w), forTargetAt: tr.morph)
            case "r": n.simdOrientation = simd_slerp(q, n.simdOrientation, w)
            case "t": n.simdPosition = simd_mix(p, n.simdPosition, SIMD3(repeating: w))
            default: n.simdScale = simd_mix(e, n.simdScale, SIMD3(repeating: w))
            }
        }
    }
}
