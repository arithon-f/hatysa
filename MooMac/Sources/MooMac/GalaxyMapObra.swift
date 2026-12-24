import AppKit
import SceneKit
import simd

// MARK: - Obras de la Space Factory en el mapa
// El original pone un andamio fijo (fleeticon_build_in_prog) con chispas (fleeticon_BuildingActive) y al terminar cambia de
// golpe al modelo de la raza. Aquí la estructura se arma a la vista: lo construido llega hasta un corte que sube con el
// progreso, lo que falta se ve como holograma, el andamio va montado sobre el corte y saltan chispas donde se suelda.
// Al empezar la obra, al avanzar un turno y al terminar hay una animación corta, que espera a que el mapa se vea.

@MainActor
final class ObraFX {
    static let shared = ObraFX()
    enum Tipo { case inicio, avance, termino }
    private struct Paso { let tipo: Tipo; let obra: MpDevelopmentDto; let desde: Float; let hacia: Float; var empieza: TimeInterval? }
    /// Cómo se ve una obra en un instante. `destello`: avance 0…1 de la onda de luz, nil si no hay.
    struct Cuadro { var corte: Float; var fantasma: Float = 1; var andamio: Float = 1; var chispas: Float = 0; var luces: Float = 0; var destello: Float? }

    private var pasos: [Int: Paso] = [:]
    private var session = -1
    private static let demora: TimeInterval = 0.45
    /// En cada nodo con obra: su centro, dónde se suelda ahora (pt de la vista del mapa) y con qué fuerza. Ahí va el rayo de la
    /// Space Factory.
    var soldando: [Int: (centro: CGPoint, punto: CGPoint, fuerza: Double)] = [:]

    func snapshotChanged(old: GalaxySnapshot?, new: GalaxySnapshot?, session s: Int) {
        guard let old, let new, s == session, !MooAnim.disabled() else { session = s; pasos = [:]; return }
        // Lo que no se alcanzó a ver en su turno ya no se muestra
        if new.turn != old.turn { pasos = [:] }
        let antes = Dictionary((old.map?.developments ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for d in new.map?.developments ?? [] {
            guard let o = antes[d.id] else {
                if d.isOwn, !d.completed { pasos[d.id] = Paso(tipo: .inicio, obra: d, desde: 0, hacia: d.progress) }
                continue
            }
            guard !o.completed else { continue }
            if d.completed {
                pasos[d.id] = Paso(tipo: .termino, obra: o, desde: Self.progreso(o), hacia: 1)
            } else if d.progress > o.progress {
                pasos[d.id] = Paso(tipo: .avance, obra: d, desde: o.progress, hacia: d.progress)
            }
        }
        if !pasos.isEmpty { fputs("[obra] \(pasos.map { "\($0.value.tipo) \($0.key)" }.sorted())\n", stderr) }
    }

    /// Las obras ajenas no revelan su avance: se ven a la mitad.
    private static func progreso(_ d: MpDevelopmentDto) -> Float { d.isOwn ? min(1, max(0, d.progress)) : 0.5 }

    /// La obra que hay que dibujar en lugar del modelo terminado, o nil si ya no queda nada que animar.
    func obra(_ d: MpDevelopmentDto) -> MpDevelopmentDto? {
        if !d.completed { return d }
        return pasos[d.id].flatMap { $0.tipo == .termino ? $0.obra : nil }
    }

    /// `alaVista`: el mapa está libre de pantallas y el sistema en cuadro.
    func cuadro(_ d: MpDevelopmentDto, alaVista: Bool) -> Cuadro {
        if let v = Self.demo { return Self.cuadroDemo(v) }
        let quieta = Cuadro(corte: Self.progreso(d), chispas: d.building && !MooAnim.disabled() ? 1 : 0)
        guard var p = pasos[d.id] else { return d.completed ? Self.cuadro(.termino, Self.dura(.termino), 1, 1, false) : quieta }
        let ahora = ProcessInfo.processInfo.systemUptime
        if p.empieza == nil, alaVista { p.empieza = ahora + Self.demora; pasos[d.id] = p }
        let t = p.empieza.map { Float(ahora - $0) } ?? -1
        if t >= Self.dura(p.tipo) || MooAnim.disabled() { pasos[d.id] = nil; return cuadro(d, alaVista: alaVista) }
        return Self.cuadro(p.tipo, max(0, t), p.desde, p.hacia, p.obra.building)
    }

    private static func dura(_ t: Tipo) -> Float { t == .inicio ? 1.6 : t == .avance ? 1.4 : 2.6 }

    private static func cuadro(_ tipo: Tipo, _ t: Float, _ desde: Float, _ hacia: Float, _ activa: Bool) -> Cuadro {
        func s(_ a: Float, _ b: Float) -> Float { GalaxyLayout.smoothstep(a, b, t) }
        switch tipo {
        case .inicio:
            // El andamio se despliega con un destello y el holograma aparece alrededor
            return Cuadro(corte: hacia, fantasma: s(0.35, 1.3), andamio: s(0, 0.55), chispas: activa ? s(0.7, 1.1) : 0, destello: t < 0.8 ? t / 0.8 * 0.6 : nil)
        case .avance:
            return Cuadro(corte: desde + (hacia - desde) * s(0, 1.2), chispas: activa ? 1 + 0.8 * s(0, 0.2) * (1 - s(1, 1.4)) : 0)
        case .termino:
            // El corte llega arriba, el andamio se va y las luces se encienden con una onda
            return Cuadro(corte: desde + (1 - desde) * s(0, 1.2), fantasma: 1 - s(0.9, 1.2), andamio: 1 - s(1.15, 1.6),
                          chispas: 1.6 * (1 - s(1.05, 1.3)), luces: s(1.5, 2.2), destello: t > 1.2 ? min(1, (t - 1.2) / 1.3) : nil)
        }
    }

    /// MOO_DEMO_OBRA_FILE=<archivo con 0…1>: toda obra se dibuja en ese punto de un recorrido completo (tiras de cuadros).
    private nonisolated static let demoFile = ProcessInfo.processInfo.environment["MOO_DEMO_OBRA_FILE"]
    nonisolated static var demo: Float? { demoFile.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }.flatMap { Float($0.trimmingCharacters(in: .whitespacesAndNewlines)) } }
    private static func cuadroDemo(_ v: Float) -> Cuadro {
        if v < 0.2 { return cuadro(.inicio, v / 0.2 * 1.6, 0, 0.1, true) }
        if v < 0.65 { return Cuadro(corte: 0.1 + (v - 0.2) / 0.45 * 0.75, chispas: 1) }
        return cuadro(.termino, (v - 0.65) / 0.35 * 2.6, 0.85, 1, true)
    }
}

/// Nodo de una obra: el modelo final cortado a la altura del progreso, el holograma de lo que falta (o el modelo anterior, en una
/// mejora), el andamio del original, las chispas y la onda del término.
@MainActor
final class ObraNodo {
    let root = SCNNode()
    var dev: MpDevelopmentDto
    private var cortes: [SCNMaterial] = []      // lo construido: se ve bajo el corte
    private var restos: [SCNMaterial] = []      // holograma o modelo anterior: se ve sobre el corte
    private var luces: [SCNNode] = []
    private var fantasma: SCNNode?
    private let andamio = SCNNode()
    private var chorros: [(nodo: SCNNode, material: SCNMaterial, brillo: SCNNode)] = []
    private let destello: SCNNode, anillo: SCNNode
    /// Vértices del modelo ordenados por altura: las chispas saltan de los que están en el corte.
    private var puntos: [SIMD3<Float>] = []
    /// Dónde se suelda ahora, en el mundo de la escena, y con qué fuerza.
    private(set) var soldando = (punto: SIMD3<Float>.zero, fuerza: Float(0))

    init(_ d: MpDevelopmentDto, lib: SystemObjectsLibrary, haciaCamara: simd_quatf) {
        dev = d
        destello = lib.glow(tex: "tex/Default-Particle.png", color: [0.75, 0.9, 1, 1], size: 1, pulse: false)
        anillo = SCNNode(geometry: SCNPlane(width: 1, height: 1))
        anillo.geometry?.materials = [Self.materialAnillo]
        if !d.buildingPrefab.isNilOrEmpty, let n = lib.pieza(MapObjects.modelName(d.buildingPrefab!)) {
            puntos = Self.vertices(n)
            cortes = Self.cortar(n, luces: &luces)
            root.addChildNode(n)
            if !d.prefab.isEmpty, let v = lib.instance(MapObjects.modelName(d.prefab)) {
                var suyas: [SCNNode] = []
                restos = Self.cortar(v, luces: &suyas)
                root.addChildNode(v)
            } else {
                let f = n.clone(), m = Self.holograma()
                f.enumerateHierarchy { h, _ in
                    guard let g = h.geometry else { return }
                    if g.firstMaterial?.blendMode == .add { h.isHidden = true; return }
                    let c = g.copy() as! SCNGeometry
                    c.materials = [m]
                    h.geometry = c
                }
                restos = [m]
                root.addChildNode(f)
                fantasma = f
            }
        }
        if let a = lib.pieza("build_in_prog") {
            if puntos.isEmpty { puntos = Self.vertices(a) }
            andamio.addChildNode(a)
        }
        root.addChildNode(andamio)
        for _ in 0..<4 {
            let m = Self.materialChispas()
            let g = Self.chispas.copy() as! SCNGeometry
            g.materials = [m]
            let c = SCNNode(geometry: g), b = lib.glow(tex: "tex/Default-Particle.png", color: [0.75, 0.9, 1, 1], size: 0.34, pulse: false)
            c.addChildNode(b)
            c.renderingOrder = 20
            chorros.append((c, m, b))
        }
        for n in chorros.map(\.nodo) + [anillo] {
            n.simdOrientation = haciaCamara
            root.addChildNode(n)
        }
        root.addChildNode(destello)
    }

    /// Pone la obra en un cuadro. `reloj` en segundos mueve las chispas.
    func poner(_ q: ObraFX.Cuadro, reloj: Double) {
        let bajo = puntos.first?.y ?? 0, alto = puntos.last?.y ?? 0, talla = alto - bajo
        // El corte sube la mitad por altura y la mitad por cantidad de modelo: en una estación plana, casi todo está al medio
        let porCantidad = puntos.isEmpty ? 0 : puntos[min(puntos.count - 1, Int(q.corte * Float(puntos.count)))].y
        let y = q.corte >= 1 ? alto + 0.02 : bajo + talla * 0.03 + ((bajo + talla * q.corte + porCantidad) / 2 - bajo) * 0.96
        let m = root.simdWorldTransform, escala = simd_length(m.columns.1)
        guard escala > 0.0001 else { return }
        // Plano del corte en el mundo; la altura queda en unidades del borde al rojo
        let arriba = SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z) / escala, borde = max(1.2, 0.055 * min(1, talla) * escala)
        let en = m * SIMD4(0, y, 0, 1), n = arriba / borde, w = -simd_dot(n, SIMD3(en.x, en.y, en.z))
        for c in cortes { c.setValue(NSValue(scnVector4: SCNVector4(n.x, n.y, n.z, w)), forKey: "plano") }
        for r in restos { r.setValue(NSValue(scnVector4: fantasma == nil ? SCNVector4(-n.x, -n.y, -n.z, -w) : SCNVector4(n.x, n.y, n.z, w)), forKey: "plano") }
        fantasma?.opacity = CGFloat(q.fantasma) * (0.86 + 0.14 * sin(reloj * 2.4))
        fantasma?.isHidden = q.fantasma < 0.01
        for l in luces { l.opacity = CGFloat(q.luces); l.isHidden = q.luces < 0.01 }

        andamio.isHidden = q.andamio < 0.01
        andamio.simdPosition = SIMD3(0, cortes.isEmpty ? 0 : y + 0.10 + (1 - q.andamio) * q.corte * 0.5, 0)
        andamio.simdScale = SIMD3(repeating: q.andamio)
        andamio.simdEulerAngles.y = Float(reloj.truncatingRemainder(dividingBy: 40) / 40 * 2 * .pi)

        soldando = (root.simdWorldPosition, 0)
        let desde = puntos.partitionIndex { $0.y >= y - 0.09 * talla }, hasta = puntos.partitionIndex { $0.y >= y + 0.02 * talla }
        for (i, c) in chorros.enumerated() {
            // Cada soplete trabaja un punto del corte durante casi un segundo y pasa a otro
            let u = reloj / 0.85 + Double(i) * 0.27, vuelta = Int(u.rounded(.down)), fase = Float(u - u.rounded(.down))
            let fuerza = q.chispas * pow(sin(.pi * fase), 0.5) * (i > 1 && q.chispas <= 1 ? 0.6 : 1)
            c.nodo.isHidden = fuerza < 0.02
            guard fuerza >= 0.02, !puntos.isEmpty else { continue }
            let azar = abs((vuelta &* 7919 &+ i &* 104_729) % 9973)
            let p = hasta > desde ? puntos[desde + azar % (hasta - desde)] : puntos[azar % puntos.count]
            c.nodo.simdPosition = p
            c.material.setValue(NSValue(scnVector4: SCNVector4(Float(reloj.truncatingRemainder(dividingBy: 600)), min(1.5, fuerza), 0, 0)), forKey: "chorro")
            c.brillo.opacity = CGFloat(min(1, fuerza) * (0.7 + 0.3 * Float(sin(reloj * 47 + Double(i) * 2))))
            if i == 0 { let q = m * SIMD4(p, 1); soldando = (SIMD3(q.x, q.y, q.z), min(1, fuerza)) }
        }

        let d = q.destello ?? 1
        destello.isHidden = d >= 1
        anillo.isHidden = d >= 1
        let centro = SIMD3(0, bajo + talla * 0.5, 0)
        destello.simdPosition = centro
        destello.simdScale = SIMD3(repeating: 1 + 2.6 * d.squareRoot())
        destello.opacity = CGFloat(pow(1 - d, 1.6))
        anillo.simdPosition = centro
        anillo.simdScale = SIMD3(repeating: 0.4 + 2.6 * (1 - pow(1 - d, 3)))
        anillo.opacity = CGFloat(1 - d)
    }

    // MARK: Piezas

    private static func vertices(_ n: SCNNode) -> [SIMD3<Float>] {
        var out: [SIMD3<Float>] = []
        n.enumerateHierarchy { h, _ in
            guard let g = h.geometry, g.firstMaterial?.blendMode != .add, let s = g.sources(for: .vertex).first else { return }
            let m = n.simdConvertTransform(matrix_identity_float4x4, from: h)
            s.data.withUnsafeBytes { b in
                for i in stride(from: 0, to: s.vectorCount, by: max(1, s.vectorCount / 1500)) {
                    let o = i * s.dataStride + s.dataOffset
                    func f(_ k: Int) -> Float { b.loadUnaligned(fromByteOffset: o + k * 4, as: Float.self) }
                    let p = m * SIMD4(f(0), f(1), f(2), 1)
                    out.append(SIMD3(p.x, p.y, p.z))
                }
            }
        }
        return out.sorted { $0.y < $1.y }
    }

    /// Materiales propios de la obra que solo se ven bajo el plano, con el borde todavía al rojo. Las piezas de luz van aparte.
    private static func cortar(_ n: SCNNode, luces: inout [SCNNode]) -> [SCNMaterial] {
        var copias: [ObjectIdentifier: SCNMaterial] = [:], aparte: [SCNNode] = []
        n.enumerateHierarchy { h, _ in
            guard let g = h.geometry else { return }
            if g.firstMaterial?.blendMode == .add { aparte.append(h); return }
            let c = g.copy() as! SCNGeometry
            c.materials = g.materials.map { m in
                if let k = copias[ObjectIdentifier(m)] { return k }
                let k = m.copy() as! SCNMaterial
                k.isDoubleSided = true   // por el corte se ve el interior
                k.shaderModifiers = (m.shaderModifiers ?? [:]).merging([.surface: """
                    #pragma arguments
                    float4 plano;
                    #pragma body
                    float4 enMundo = scn_frame.inverseViewTransform * float4(_surface.position, 1.0);
                    float alto = dot(enMundo.xyz, plano.xyz) + plano.w;
                    if (alto > 0.0) discard_fragment();
                    float rojo = saturate(1.0 + alto);
                    _surface.emission.rgb += rojo * rojo * float3(1.0, 0.46, 0.14) + pow(rojo, 6.0) * float3(0.6, 0.6, 0.5);
                    """]) { a, _ in a }
                copias[ObjectIdentifier(m)] = k
                return k
            }
            h.geometry = c
        }
        luces += aparte
        return Array(copias.values)
    }

    private static func holograma() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.blendMode = .add
        m.writesToDepthBuffer = false
        m.shaderModifiers = [.fragment: """
            #pragma arguments
            float4 plano;
            #pragma body
            float4 enMundo = scn_frame.inverseViewTransform * float4(_surface.position, 1.0);
            float alto = dot(enMundo.xyz, plano.xyz) + plano.w;
            if (alto <= 0.0) discard_fragment();
            float canto = 1.0 - abs(dot(normalize(_surface.normal), normalize(_surface.view)));
            float luz = (0.10 + 0.75 * canto * canto) * (0.75 + 0.25 * sin(alto * 5.0)) * _output.color.a;
            float3 c = float3(0.30, 0.72, 1.0) * luz;
            _output.color = float4(c, max(c.b, c.g));
            """]
        return m
    }

    /// Chispas de fleeticon_BuildingActive en una sola malla: cada una sale del punto, se adelgaza y muere, sin trabajo de CPU.
    private static let chispas: SCNGeometry = {
        var pos: [SCNVector3] = [], uv: [CGPoint] = [], idx: [UInt32] = []
        for i in 0..<26 {
            let a = Double(i) * 2.399963, v = 0.25 + 0.75 * Double((i * 37) % 26) / 26, b = UInt32(pos.count)
            for (x, y) in [(0.0, -1.0), (1, -1), (1, 1), (0, 1)] {
                pos.append(SCNVector3(cos(a) * v, sin(a) * v, Double((i * 11) % 26) / 26))
                uv.append(CGPoint(x: x, y: y))
            }
            idx += [b, b + 1, b + 2, b, b + 2, b + 3]
        }
        return SCNGeometry(sources: [SCNGeometrySource(vertices: pos), SCNGeometrySource(textureCoordinates: uv)],
                           elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }()

    private static func materialChispas() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.blendMode = .add
        m.isDoubleSided = true
        m.writesToDepthBuffer = false
        m.readsFromDepthBuffer = false
        m.shaderModifiers = [
            .geometry: """
                #pragma arguments
                float4 chorro;
                #pragma varyings
                float edad;
                #pragma body
                float3 d = _geometry.position.xyz;
                float2 q = _geometry.texcoords[0];
                float e = fract(chorro.x * 1.7 + d.z);
                float2 n = normalize(d.xy);
                float2 p = d.xy * 0.62 * (e * (1.6 - 0.6 * e)) + n * (q.x - 1.0) * 0.15 * (1.0 - e) + float2(-n.y, n.x) * q.y * 0.014 * (1.0 - e) * chorro.y;
                _geometry.position = float4(p, 0.0, 1.0);
                out.edad = e;
                """,
            .fragment: """
                #pragma arguments
                float4 chorro;
                #pragma varyings
                float edad;
                #pragma body
                float3 c = mix(float3(1.0, 0.97, 0.90), float3(0.10, 0.36, 1.0), saturate(in.edad * 1.5)) * saturate(chorro.y) * (1.0 - in.edad * in.edad) * _output.color.a;
                _output.color = float4(c, max(c.r, max(c.g, c.b)));
                """,
        ]
        return m
    }

    private static let materialAnillo: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.blendMode = .add
        m.writesToDepthBuffer = false
        m.readsFromDepthBuffer = false
        m.shaderModifiers = [.fragment: """
            float r = length(_surface.diffuseTexcoord * 2.0 - 1.0);
            float l = (pow(smoothstep(0.55, 0.95, r), 5.0) * 0.8 + 0.10 * r) * (1.0 - smoothstep(0.95, 1.0, r)) * _output.color.a;
            _output.color = float4(float3(0.55, 0.85, 1.0) * l, l);
            """]
        return m
    }()
}

private extension Optional where Wrapped == String {
    var isNilOrEmpty: Bool { self?.isEmpty ?? true }
}

private extension Array {
    /// Primer índice que cumple `pred` en un arreglo ya ordenado según él.
    func partitionIndex(_ pred: (Element) -> Bool) -> Int {
        var a = 0, b = count
        while a < b { let m = (a + b) / 2; if pred(self[m]) { b = m } else { a = m + 1 } }
        return a
    }
}
