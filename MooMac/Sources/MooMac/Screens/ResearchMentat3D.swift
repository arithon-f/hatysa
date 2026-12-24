import SceneKit
import SwiftUI

/// Asesor de investigación (el «Mentat» de la raza propia) en 3D, con el escenario de la pantalla de Investigación del juego:
/// el fondo ResearchView_background y el proyector holográfico (level19, «StageD - Research View»). Lo extrae
/// tools/extraer_mentat.py a ~/Builds/MOO2016/extracted/mentats/<raza>/ y lo dibuja DiplomacyCharacter3D con la cámara del
/// prefab: en Investigación el idle 54_Research_Idle (asesor a la izquierda) y en Investigación completada 53_Discover_Idle
/// (asesor a la derecha y el proyector al centro), como MentatVisual.OnCameraPreRenderer.
/// Cada frase de AdvisorVoice actúa el clip del mismo número que su sonido («42 possitive 1» → 42_Possitive_1).
/// El modelo se lee al abrir la pantalla y se suelta al cerrarla; bajo un menú opaco (mapaTapado) no se dibuja.
struct ResearchMentat3D: View {
    @ObservedObject var store: GameStore
    /// Investigación completada (DiscoverPos); si no, Research Management.
    let discover: Bool
    /// Investigación: solo cabeza y hombros, para un recuadro chico (el proyector queda fuera y sin animar).
    var bust = false
    /// El modelo 3D falló al armarse: la vista padre vuelve al retrato 2D.
    var onFailure: (() -> Void)? = nil

    private struct ActiveSpeech {
        let id: Int
        let state: String
        let duration: Double
        var startedAt: CFTimeInterval
        var pausedAt: Double?
    }

    @AppStorage(MooAnim.reducirKey) private var reduceAnimationsPref = false
    @State private var speech: CharacterSpeech?
    @State private var speechId = 0
    @State private var activeSpeech: ActiveSpeech?
    @State private var failed = false

    static let root = URL(fileURLWithPath: MooPaths.extracted).appendingPathComponent("mentats")

    /// Hay Mentat extraído (y sano) para la raza (MOO_MENTAT_3D=0 vuelve al retrato 2D).
    static func available(_ race: String) -> Bool {
        guard ProcessInfo.processInfo.environment["MOO_MENTAT_3D"] != "0" else { return false }
        let normalized = race.lowercased()
        if DiplomacyCharacter3D.isBroken(modelRoot: root, race: normalized) { return false }
        if let hit = availableCache[normalized] { return hit }   // se consulta en cada cuadro de la pantalla completada
        let dir = root.appendingPathComponent(normalized)
        let ok = ["personaje.json", "personaje.bin", "proyector.json"].allSatisfy {
            FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
        }
        availableCache[normalized] = ok
        return ok
    }
    private static var availableCache: [String: Bool] = [:]

    private var race: String { store.snapshot?.player.effectiveAdvisorAssetFolder.lowercased() ?? "meklar" }
    private var reducedAnimations: Bool {
        _ = reduceAnimationsPref
        return MooAnim.disabled()
    }

    var body: some View {
        let race = race
        let reduced = reducedAnimations
        ZStack {
            if !store.mapaTapado && !failed {
                DiplomacyCharacter3D(
                    raceFolder: race,
                    tone: discover ? "discover" : "research",
                    onFailure: {
                        failed = true
                        onFailure?()
                    },
                    room: true,
                    speech: speech,
                    modelRoot: Self.root,
                    reduceAnimations: reduced,
                    configure: {
                        ResearchProjector.configure($0, dir: Self.root.appendingPathComponent(race), animated: !reduced && !bust)
                        if bust { Self.frameBust($0, race: race) }
                    }
                )
                .allowsHitTesting(false)
                .onDisappear { DiplomacyCharacter3D.release(modelRoot: Self.root, race: race) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .onAppear { act(race: race, reduced: reduced) }
        .onReceive(NotificationCenter.default.publisher(for: AdvisorVoice.spoke)) { _ in act(race: race, reduced: reduced) }
        .onChange(of: store.mapaTapado) { _, covered in
            let now = CACurrentMediaTime()
            if covered {
                if var active = activeSpeech {
                    let elapsed = now - active.startedAt
                    if elapsed < active.duration {
                        active.pausedAt = elapsed
                        activeSpeech = active
                    } else {
                        activeSpeech = nil
                    }
                }
                speech = nil
            } else {
                if var active = activeSpeech {
                    if let pausedAt = active.pausedAt {
                        if pausedAt < active.duration {
                            active.startedAt = now - pausedAt
                            active.pausedAt = nil
                            activeSpeech = active
                        } else {
                            activeSpeech = nil
                        }
                    } else if now - active.startedAt >= active.duration {
                        activeSpeech = nil
                    }
                }
                if !reduced, let active = activeSpeech, now - active.startedAt < active.duration {
                    speech = CharacterSpeech(id: active.id, state: active.state, startedAt: active.startedAt)
                } else {
                    speech = nil
                }
            }
        }
        .onChange(of: store.sessionGeneration) { _, _ in
            activeSpeech = nil
            speech = nil
        }
        .onChange(of: race) { _, _ in
            failed = false
            activeSpeech = nil
            speech = nil
        }
        .onChange(of: reduced) { _, isReduced in
            if isReduced {
                speech = nil
            } else if !store.mapaTapado, let active = activeSpeech, active.pausedAt == nil {
                let now = CACurrentMediaTime()
                if now - active.startedAt < active.duration {
                    speech = CharacterSpeech(id: active.id, state: active.state, startedAt: active.startedAt)
                } else {
                    activeSpeech = nil
                }
            }
        }
    }

    /// Actúa el último gesto del asesor, desde donde vaya.
    private func act(race: String, reduced: Bool) {
        guard let (sound, start) = AdvisorVoice.shared.gesture, let info = Self.clipInfo(for: sound, race: race),
              CACurrentMediaTime() - start < info.duration else { return }
        speechId += 1
        activeSpeech = ActiveSpeech(id: speechId, state: info.name, duration: info.duration, startedAt: start, pausedAt: nil)
        speech = !store.mapaTapado && !reduced ? CharacterSpeech(id: speechId, state: info.name, startedAt: start) : nil
    }

    /// Acerca la proyección de la cámara del prefab al cuello en la pose del idle, sin mover nodos (dos razas no tienen head1_neck).
    private static func frameBust(_ scene: SCNScene, race: String, viewport: CGSize = CGSize(width: 230, height: 200)) {
        guard let node = scene.rootNode.childNodes(passingTest: { n, _ in n.camera != nil }).first, let cam = node.camera,
              let neck = ["head1_neck", "neckPlate_jnt", "EyeFGlow"].lazy.compactMap({ scene.rootNode.childNode(withName: $0, recursively: true) }).first else { return }
        let p = node.simdConvertPosition(neck.simdWorldPosition, from: nil)
        let (x, y, z) = (CGFloat(p.x), CGFloat(p.y), CGFloat(p.z))
        let (zoom, height): (CGFloat, CGFloat) = bustFraming[race] ?? AssetCatalog.modFraming("mentats/" + race) ?? (2.4, -0.25)
        var m = cam.projectionTransform(withViewportSize: viewport)
        m.m11 *= zoom
        m.m22 *= zoom
        m.m31 = -x * m.m11 / z
        m.m32 = (-height * z - y * m.m22) / z
        cam.projectionTransform = m
    }
    /// Acercamiento y altura del cuello en el recuadro (−1 abajo, 1 arriba), a ojo por raza: las cabezas miden muy distinto.
    private static let bustFraming: [String: (CGFloat, CGFloat)] = [
        "alkari": (2.1, -0.25), "elerian": (3, -0.2), "gnolam": (2.1, -0.25), "human": (3, -0.3), "meklar": (1.9, 0),
        "psilon": (2, -0.35), "terran": (3, -0.25), "trilarian": (2.2, -0.2)]

    /// Clip del Mentat cuyo número es el del sonido del evento (mentat.json lista los clips en minúsculas).
    private static var clipCache: [String: [(name: String, duration: Double)]] = [:]
    private static func clipInfo(for sound: String, race: String) -> (name: String, duration: Double)? {
        let num = (sound.split(separator: "/").last ?? "").split(separator: " ").first.map(String.init) ?? ""
        if clipCache[race] == nil {
            let url = root.appendingPathComponent(race).appendingPathComponent("mentat.json")
            let json = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let clips = (json?["clips"] as? [String: Any]) ?? [:]
            clipCache[race] = clips.keys.sorted().map { key in
                let dur = (clips[key] as? [String: Any])?["duration"] as? Double ?? 0
                return (name: key, duration: dur)
            }
        }
        return clipCache[race]?.first { $0.name.hasPrefix(num + "_") && !$0.name.contains("idle") }
    }
    static func clip(for sound: String, race: String) -> String? {
        clipInfo(for: sound, race: race)?.name
    }
}

/// Proyector holográfico («tubo») de level19 sobre la escena del Mentat: los planos del holograma con su brillo aditivo
/// (Character_Hologram_Add, aproximado), su clip Discover_Hologram_Idle y las chispas del haz (Particles_littleRays),
/// emuladas con SCNParticleSystem y la textura del juego. El pedestal lleva el toon del juego con las luces del nivel.
enum ResearchProjector {
    private struct Proyector: Decodable {
        struct Particle: Decodable { let name: String; let tex: [String: String] }
        struct Light: Decodable { let name: String; let type: String; let color: [Float]; let intensity: Float; let range: Float }
        struct Track: Decodable { let node: Int?; let kind: String?; let data: [[Float]] }
        struct Clip: Decodable { let duration: Double; let tracks: [Track] }
        let particles: [Particle]
        let lights: [Light]
        let clip: Clip?
        let nodes: [String: Int]
    }

    static func configure(_ scene: SCNScene, dir: URL, animated: Bool = !MooAnim.disabled()) {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("proyector.json")),
              let p = try? JSONDecoder().decode(Proyector.self, from: data) else {
            fputs("[mentat] sin proyector.json en \(dir.path)\n", stderr)
            return
        }
        let byIndex = Dictionary(p.nodes.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        func node(_ name: String) -> SCNNode? { scene.rootNode.childNode(withName: name, recursively: true) }

        // Materiales del proyector en personaje.json (por la malla rígida que los usa)
        let pj = (try? Data(contentsOf: dir.appendingPathComponent("personaje.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let mats = pj["materials"] as? [[String: Any]] ?? []
        func material(of prop: String) -> [String: Any]? {
            let pr = (pj["props"] as? [[String: Any]])?.first { $0["name"] as? String == prop }
            let i = ((pr?["submeshes"] as? [[String: Any]])?.first?["material"] as? Int) ?? -1
            return mats.indices.contains(i) ? mats[i] : nil
        }
        func texPath(_ m: [String: Any]?, _ key: String) -> String? { ((m?["tex"] as? [String: Any])?[key] as? [String: Any])?["path"] as? String }

        // Planos del holograma (Character_Hologram_Add): brillo aditivo cian de su textura, con su _TextureFactor
        for (name, _) in p.nodes where name.hasPrefix("Plane0") {
            guard let geo = node(name)?.geometry, let m = material(of: name) else { continue }
            let tf = CGFloat(((m["floats"] as? [String: Any])?["_TextureFactor"] as? Double) ?? 0.1)
            let k = min(1, tf * 6)
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.diffuse.contents = texPath(m, "_MainTex").flatMap { NSImage(contentsOf: dir.appendingPathComponent($0)) }
            mat.diffuse.wrapS = .clamp
            mat.diffuse.wrapT = .clamp
            mat.multiply.contents = NSColor(srgbRed: 0.30 * k, green: 0.82 * k, blue: 1.0 * k, alpha: 1)
            mat.blendMode = .add
            mat.writesToDepthBuffer = false
            mat.isDoubleSided = true
            geo.materials = [mat]
        }

        // ColorElements del prefab: brillos falsos (Particles/Alpha Blended) que el juego mezcla en gamma; en lineal lavan al
        // Mentat de cian (frente a 36_research_complete.png), así que no se dibujan
        scene.rootNode.childNodes { n, _ in n.name?.hasPrefix("ColorElements") == true }.forEach { $0.isHidden = true }

        // Pedestal: el toon del juego con las luces del nivel (las del Mentat excluyen su capa 8)
        if let ped = node("Holographic_Proj"), let m = material(of: "Holographic_Proj") {
            let lights: [UnityShading.Light] = p.lights.compactMap { l in
                guard let n = node(l.name) else { return nil }
                let q = n.simdWorldOrientation, t = n.simdWorldPosition
                return UnityShading.Light(type: l.type, color: l.color.map { CGFloat($0) }, intensity: CGFloat(l.intensity),
                                          range: CGFloat(l.range), spotAngle: 30, cullingMask: -1,
                                          t: [t.x, t.y, t.z], r: [q.imag.x, q.imag.y, q.imag.z, q.real])
            }
            let tex = (m["tex"] as? [String: [String: Any]] ?? [:]).compactMapValues { $0["path"] as? String }
            let props = UnityShading.Props(shaderPath: m["shaderPath"] as? String ?? "", floats: m["floats"] as? [String: Double] ?? [:],
                                           colors: m["colors"] as? [String: [Double]] ?? [:], tex: tex,
                                           mainScale: SIMD2(1, 1), mainOffset: SIMD2(0, 0))
            let normal = (m["normal"] as? String).flatMap { NSImage(contentsOf: dir.appendingPathComponent($0)) }
                .flatMap { $0.cgImage(forProposedRect: nil, context: nil, hints: nil) }
            if let um = UnityShading.material(name: "Holographic_Proj", props: props, root: dir, normal: normal, lights: lights,
                                              layer: 0, ambient: SIMD3(repeating: 0.2)) {
                ped.geometry?.materials = [um]
            }
        }

        // Clip del proyector (anillos que giran y crecen ~6 veces sobre su escala de reposo), en bucle; con las animaciones
        // reducidas se fija directamente el primer cuadro sin crear bucles de animación.
        if let clip = p.clip, clip.duration > 0 {
            for tr in clip.tracks {
                guard let i = tr.node, let kind = tr.kind, let name = byIndex[i], let n = node(name), tr.data.count > 1 else { continue }
                if !animated {
                    let first = tr.data[0]
                    switch kind {
                    case "t" where first.count >= 3:
                        n.simdPosition = SIMD3(first[0], first[1], first[2])
                    case "r" where first.count >= 4:
                        n.simdOrientation = simd_quatf(ix: first[0], iy: first[1], iz: first[2], r: first[3])
                    case "s" where first.count >= 3:
                        n.simdScale = SIMD3(first[0], first[1], first[2])
                    default: break
                    }
                    continue
                }
                let a = CAKeyframeAnimation()
                switch kind {
                case "t":
                    a.keyPath = "position"
                    a.values = tr.data.map { NSValue(scnVector3: SCNVector3($0[0], $0[1], $0[2])) }
                case "r":
                    a.keyPath = "orientation"
                    a.values = tr.data.map { NSValue(scnVector4: SCNVector4($0[0], $0[1], $0[2], $0[3])) }
                case "s":
                    a.keyPath = "scale"
                    a.values = tr.data.map { NSValue(scnVector3: SCNVector3($0[0], $0[1], $0[2])) }
                default: continue
                }
                a.duration = clip.duration
                a.repeatCount = .infinity
                a.calculationMode = .linear
                n.addAnimation(SCNAnimation(caAnimation: a), forKey: "proyector-\(kind)")
            }
        }

        guard animated else {
            fputs("[mentat] proyector estático: \(p.clip?.tracks.count ?? 0) pistas fijadas, sin emisor\n", stderr)
            return
        }

        // Chispas finas que suben desde el emisor (Particles_littleRays, con su textura); el haz lo dibuja ResearchHologramStage
        guard let pedestal = node("Holographic_Proj"), let holder = node("Holoproyector") else { return }
        let (lo, hi) = pedestal.boundingBox
        let r = Float(max(hi.x - lo.x, hi.z - lo.z)) * pedestal.simdScale.x / 2   // radio en el espacio de Holoproyector
        let top = pedestal.simdPosition + SIMD3(0, Float(hi.y) * pedestal.simdScale.y, 0)
        let emitter = SCNNode()
        emitter.simdPosition = top
        holder.addChildNode(emitter)
        func tex(_ name: String) -> NSImage? {
            p.particles.first { $0.name == name }?.tex["_MainTex"].flatMap { NSImage(contentsOf: dir.appendingPathComponent($0)) }
        }
        let scale = CGFloat(r) * CGFloat(holder.simdScale.x)   // en unidades del mundo
        let fade = CAKeyframeAnimation()
        fade.values = [0.0, 1.0, 0.6, 0.0]
        fade.keyTimes = [0, 0.15, 0.6, 1]
        let rays = SCNParticleSystem()
        rays.particleImage = tex("Particles_littleRays")
        rays.birthRate = 18
        rays.warmupDuration = 3
        rays.particleLifeSpan = 1.2
        rays.particleLifeSpanVariation = 0.4
        rays.emitterShape = SCNCylinder(radius: scale * 0.6, height: 0.001)
        rays.birthLocation = .volume
        rays.emittingDirection = SCNVector3(0, 1, 0)
        rays.particleVelocity = scale * 1.6
        rays.particleVelocityVariation = scale * 0.6
        rays.particleSize = scale * 0.12
        rays.stretchFactor = 0.08
        rays.particleColor = NSColor(srgbRed: 0.55, green: 0.92, blue: 1.0, alpha: 0.8)
        rays.blendMode = .additive
        rays.isAffectedByGravity = false
        rays.isLightingEnabled = false
        rays.propertyControllers = [.opacity: SCNParticlePropertyController(animation: fade)]
        emitter.addParticleSystem(rays)
        fputs("[mentat] proyector listo: \(p.clip?.tracks.count ?? 0) pistas, radio del haz \(String(format: "%.2f", Double(scale)))\n", stderr)
    }
}
