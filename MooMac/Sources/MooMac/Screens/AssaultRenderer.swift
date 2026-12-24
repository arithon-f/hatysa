import AppKit
import MetalKit
import simd

// MARK: - Dibujo del bombardeo y la invasión
//
// Un solo pase de Metal: el planeta lo pone PlanetSpinRenderer; encima van cuadros con las texturas de las explosiones, el humo y el
// escudo del original (tools/extraer_asalto.py). Lo que está pegado al suelo (quemaduras, ondas, luz) se proyecta en la esfera, así que
// se aplasta hacia el borde y gira con ella. Las estructuras de nodo son su modelo 3D, dibujado aparte y puesto como un cuadro más.

/// Un cuadro, en píxeles (origen arriba a la izquierda). Mismo layout que FX en Metal.
struct FXQuad {
    enum Kind: UInt32 { case sprite, decal, streak, shield, glow, art, veil }
    var center = SIMD2<Float>(), half = SIMD2<Float>()
    var rot: Float = 0
    var tex: UInt32 = 0
    var kind: UInt32 = 0
    /// 1 = luz (se suma), 0 = tapa lo de atrás.
    var add: Float = 1
    var color = SIMD4<Float>(1, 1, 1, 1)
    /// Decal: normal de la superficie y radio angular. Escudo: fuerza, avance de la caída (−1 si está en pie) y cuántos golpes.
    var dir = SIMD4<Float>()
    /// Esfera donde se apoya: centro y radio; el cuarto, la fase del giro (velo).
    var ball = SIMD4<Float>()
}

/// Capas de la textura de máscaras, en el orden en que se cargan. El shader nombra tres por número: 3 destello, 8 ruido y 9 daño.
enum FXMask: UInt32, CaseIterable {
    case fire, puff, wave, flare, wisp, smoke, hex, ripple, noise, damage
    var file: String {
        switch self {
        case .fire: "Explosion_FX_D_2"
        case .puff: "Explosion_FX_D_1"
        case .wave: "Explosion_Wave_FX_D_1"
        case .flare: "Explosion_Flare_FX_D_2"
        case .wisp: "Smoke_B"
        case .smoke: "Smoke_C"
        case .hex: "PlanetShield_pattern_A"
        case .ripple: "Shield_Impact_Wave_FX_1"
        case .noise: "Smoke_Noise_1"
        case .damage: "Damage_Texture_1_D"
        }
    }
    /// Sin textura: un disco suave.
    static let disc: UInt32 = 99
}

private let assaultShaders = """
#include <metal_stdlib>
using namespace metal;

struct FX { float2 center; float2 size; float rot; uint tex; uint kind; float add; float4 color; float4 dir; float4 ball; };
struct FXView { float2 viewport; float time; float pad; };
struct FXOut { float4 pos [[position]]; float2 uv; uint inst [[flat]]; };

vertex FXOut fx_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant FX *fx [[buffer(0)]], constant FXView &view [[buffer(1)]]) {
    float2 c = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
    FX f = fx[iid];
    float a = f.kind == 1u ? 0.0 : f.rot, cs = cos(a), sn = sin(a);
    float2 p = c * f.size;
    p = f.center + float2(p.x * cs - p.y * sn, p.x * sn + p.y * cs);
    FXOut o;
    o.pos = float4(p.x / view.viewport.x * 2.0 - 1.0, 1.0 - p.y / view.viewport.y * 2.0, 0.0, 1.0);
    o.uv = c;
    o.inst = iid;
    return o;
}

// Dos salidas: el alfa que tapa lo de atrás (`cover`) y el que queda en la vista. La luz sumada también deja alfa: sobre el espacio
// vacío la vista es transparente y sin alfa el fuego se recortaría.
struct FXColor { float4 color [[color(0), index(0)]]; float4 cover [[color(0), index(1)]]; };
static FXColor paint(float3 rgb, float cover) { return { float4(rgb, saturate(max(cover, max(rgb.r, max(rgb.g, rgb.b))))), float4(cover) }; }

fragment FXColor fx_fragment(FXOut in [[stage_in]], constant FX *fx [[buffer(0)]], constant FXView &view [[buffer(1)]], constant float4 *hits [[buffer(2)]],
                            texture2d_array<float> masks [[texture(0)]], texture2d<float> art [[texture(1)]]) {
    constexpr sampler clampS(filter::linear, mip_filter::linear, address::clamp_to_zero);
    constexpr sampler wrapS(filter::linear, mip_filter::linear, address::repeat);
    FX f = fx[in.inst];
    float m = 0.0;
    float3 rgb = f.color.rgb;
    if (f.kind == 0u) {
        m = masks.sample(clampS, in.uv * 0.5 + 0.5, f.tex).r * (f.tex == 3u ? 1.0 : smoothstep(1.0, 0.8, length(in.uv)));   // sin las esquinas del cuadro
    } else if (f.kind == 1u) {
        // Pegado a la esfera: coordenadas en el plano tangente del punto
        float2 d = (in.pos.xy - f.ball.xy) / f.ball.z;
        float r2 = dot(d, d);
        if (r2 >= 1.0) { discard_fragment(); }
        float3 N = float3(d, sqrt(max(0.0, 1.0 - r2))), n = f.dir.xyz;
        float3 t1 = normalize(cross(abs(n.y) < 0.95 ? float3(0, 1, 0) : float3(1, 0, 0), n)), t2 = cross(n, t1);
        float2 q = float2(dot(N, t1), dot(N, t2)) / sin(f.dir.w);
        float cs = cos(f.rot), sn = sin(f.rot);
        q = float2(q.x * cs - q.y * sn, q.x * sn + q.y * cs);
        float r = length(q);
        float t = f.tex == 99u ? 0.0 : masks.sample(clampS, q * 0.5 + 0.5, f.tex).r;
        m = f.tex == 99u ? pow(max(0.0, 1.0 - r), 1.6) : t;
        m *= step(0.0, dot(N, n)) * smoothstep(0.0, 0.16, N.z);
    } else if (f.kind == 2u) {
        // Estela: cabeza a la derecha, cola que se apaga
        float x = in.uv.x * 0.5 + 0.5, y = in.uv.y;
        m = pow(x, 1.7) * exp(-y * y * 5.0) * smoothstep(1.0, 0.94, x);
        rgb = mix(rgb, float3(1.0), 0.75 * pow(x, 5.0) * exp(-y * y * 16.0));
    } else if (f.kind == 3u) {
        // Escudo planetario (Moo_Shield2): panal en la esfera, más visible hacia el borde y donde acaba de pegar una bomba
        float2 d = (in.pos.xy - f.ball.xy) / f.ball.z;
        float r = length(d);
        if (r >= 1.0) { float g = exp(-(r - 1.0) * 55.0) * 0.30 * f.dir.x; return paint(rgb * g * f.color.a, 0.0); }
        float3 N = float3(d, sqrt(1.0 - r * r));
        float2 p = N.xy / (1.0 + N.z);
        float cell = masks.sample(wrapS, p * 2.6 + view.time * float2(0.006, 0.004), f.tex).r;
        float lines = smoothstep(0.62, 0.30, cell), fres = pow(1.0 - N.z, 2.2);
        float lit = 0.0;
        for (int i = 0; i < int(f.dir.z); i++) {
            float ang = acos(clamp(dot(N, hits[i].xyz), -1.0, 1.0)), age = hits[i].w;
            float x = (ang - age * 1.15) / 0.09;
            lit += (lines * 1.1 + 0.30) * (exp(-x * x) * 0.75 * exp(-age * 3.4) + exp(-ang * ang * 26.0) * 1.3 * exp(-age * 4.5));
        }
        m = (fres * 0.55 + lines * (0.05 + 0.30 * fres)) * f.dir.x + min(lit, 1.6);
        if (f.dir.y >= 0.0) {   // se cae: el panal se deshace desde los huecos
            float n = masks.sample(wrapS, p * 0.55, 8).r, k = f.dir.y * 1.1;
            m = (m + 0.35 * lines) * step(k, n) + smoothstep(0.10, 0.0, abs(n - k)) * (1.0 - f.dir.y) * 0.9;
        }
        rgb = mix(rgb, float3(1.0), clamp(lit * 0.55, 0.0, 0.8));
    } else if (f.kind == 4u) {
        float r = length(in.uv);
        m = pow(max(0.0, 1.0 - r), 2.0);
        rgb = mix(rgb, float3(1.0), pow(max(0.0, 1.0 - r), 5.0) * 0.85);
    } else if (f.kind == 5u) {
        // Imagen premultiplicada: nave o estructura. `dir.x` la aclara (fogonazo), `dir.y` la espeja
        float4 c = art.sample(clampS, float2(f.dir.y > 0.0 ? 0.5 - in.uv.x * 0.5 : in.uv.x * 0.5 + 0.5, in.uv.y * 0.5 + 0.5));
        return paint((c.rgb * rgb + c.a * f.dir.x) * f.color.a, c.a * f.color.a);
    } else {
        // Velo de polvo sobre todo el planeta
        float2 d = (in.pos.xy - f.ball.xy) / f.ball.z;
        float r2 = dot(d, d);
        if (r2 >= 1.0) { discard_fragment(); }
        float z = sqrt(1.0 - r2), lon = atan2(d.x, z) + f.ball.w;
        float2 st = float2(lon / 3.14159, asin(d.y) / 3.14159);
        float n = masks.sample(wrapS, st * 1.5, 8, level(1.0)).r * 0.6 + masks.sample(wrapS, st * 3.7 + 0.3, 8, level(0.0)).r * 0.4;
        m = smoothstep(0.28, 0.62, n) * smoothstep(0.0, 0.25, z);
        rgb *= 0.35 + 0.95 * max(0.0, dot(float3(d, z), float3(-0.58, -0.58, 0.57)));
    }
    m *= f.color.a;
    return paint(rgb * m, m * (1.0 - f.add));
}

// Modelo de la estructura atacada

struct MVert { packed_float3 pos; packed_float3 nor; packed_float2 uv; float chunk; };
struct MView { float4x4 model; float4 center; float4 wreck; float4 look; float4 chunks[12]; };   // wreck: avance de la rotura, daño, calor, tiempo
struct MOut { float4 pos [[position]]; float3 nor; float3 view; float3 local; float2 uv; };

static float3x3 spin(float3 a, float t) {
    float c = cos(t), s = sin(t), k = 1.0 - c;
    return float3x3(float3(c + a.x * a.x * k, a.y * a.x * k + a.z * s, a.z * a.x * k - a.y * s),
                    float3(a.x * a.y * k - a.z * s, c + a.y * a.y * k, a.z * a.y * k + a.x * s),
                    float3(a.x * a.z * k + a.y * s, a.y * a.z * k - a.x * s, c + a.z * a.z * k));
}

vertex MOut model_vertex(uint vid [[vertex_id]], constant MVert *v [[buffer(0)]], constant MView &u [[buffer(1)]]) {
    MVert a = v[vid];
    float3 p = float3(a.pos), n = float3(a.nor), local = p;
    if (u.wreck.x > 0.0) {   // cada pedazo se aleja del centro, girando
        float4 c = u.chunks[int(a.chunk)];
        float3 out = normalize(c.xyz - u.center.xyz + float3(0.001, 0.002, 0.0));
        float3x3 r = spin(normalize(float3(c.w - 0.5, 0.6, 0.5 - c.w * 0.7)), u.wreck.x * (0.7 + c.w * 1.5));
        p = r * (p - c.xyz) + c.xyz + out * u.wreck.x * (0.25 + 0.6 * c.w) * u.center.w;
        n = r * n;
    }
    float4 q = u.model * float4(p, 1.0);
    MOut o;
    float w = 1.0 - q.z * 0.16;
    o.pos = float4(q.xy, (0.5 - q.z * 0.16) * w, w);
    o.nor = (u.model * float4(n, 0.0)).xyz;
    o.view = q.xyz;
    o.local = local / u.center.w;
    o.uv = a.uv;
    return o;
}

fragment float4 model_fragment(MOut in [[stage_in]], bool front [[front_facing]], constant MView &u [[buffer(1)]], texture2d<float> diffuse [[texture(0)]],
                               texture2d<float> illum [[texture(1)]], texture2d<float> bump [[texture(2)]], texture2d_array<float> masks [[texture(3)]]) {
    constexpr sampler s(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    float3 base = diffuse.sample(s, in.uv).rgb;
    if (u.look.x > 1.5) { return float4(base, max(base.r, max(base.g, base.b))) * u.look.y; }   // luces de posición: se suman
    float3 N = normalize(in.nor);
    if (N.z < 0.0) { N = -N; }
    if (!is_null_texture(bump)) {
        float3 dp1 = dfdx(in.view), dp2 = dfdy(in.view);
        float2 du1 = dfdx(in.uv), du2 = dfdy(in.uv);
        float3 T = cross(dp2, N) * du1.x + cross(N, dp1) * du2.x, B = cross(dp2, N) * du1.y + cross(N, dp1) * du2.y;
        float k = 1.0 / sqrt(max(max(dot(T, T), dot(B, B)), 1e-12));
        float3 t = bump.sample(s, in.uv).xyz * 2.0 - 1.0;
        N = normalize(T * k * t.x - B * k * t.y + N * max(t.z, 0.2));
    }
    const float3 L = normalize(float3(-0.58, 0.58, 0.57));
    float ndl = dot(N, L), lum = dot(base, float3(0.33));
    float3 col = base * (0.10 + 1.02 * max(0.0, ndl) + float3(0.10, 0.13, 0.18) * (0.6 + 0.4 * N.y));
    col += pow(max(0.0, dot(N, normalize(L + float3(0, 0, 1)))), 30.0) * 0.30 * lum;
    col += pow(1.0 - max(0.0, N.z), 3.0) * float3(0.20, 0.27, 0.36) * (0.45 + 0.55 * max(0.0, ndl));
    if (!is_null_texture(illum)) {
        float3 e = illum.sample(s, in.uv).rgb;
        // Estructuras: el rojo marca lo que brilla, con su propio color. Estaciones: ventanas en verde y azul
        col += u.look.x > 0.5 ? (e.g + e.b) * float3(0.45, 0.85, 1.0) + e.r * float3(0.9, 0.45, 0.2) : e.r * base * 0.9;
    }
    // Daño: manchas del original que crecen, con el borde encendido
    float3 an = abs(in.local);
    float2 at = an.x > an.z ? in.local.zy : in.local.xy;
    float burn = masks.sample(s, at * 0.55 + 0.5, 9).r, noise = masks.sample(s, at * 0.8, 8).r;
    float scorch = smoothstep(0.25, 0.7, burn) * u.wreck.y;
    col *= 1.0 - 0.8 * scorch;
    float edge = smoothstep(0.08, 0.3, burn) * (1.0 - smoothstep(0.3, 0.75, burn));
    col += float3(1.0, 0.36, 0.08) * edge * u.wreck.z * (0.7 + 0.3 * sin(u.wreck.w * 9.0 + noise * 30.0));
    col += float3(1.0, 0.42, 0.10) * smoothstep(0.35, 0.75, noise) * max(0.0, u.wreck.z - 1.0);
    return float4(col, 1.0) * u.look.y;
}
"""

/// Un modelo del juego listo para dibujar: triángulos sueltos en el espacio de su raíz, por pieza y material.
final class AssaultModel {
    struct Part { let vertices: MTLBuffer; let count: Int; let diffuse: MTLTexture; let illum, bump: MTLTexture?; let style: Float; let spins: [(at: simd_float4x4, axis: SIMD3<Float>, speed: Float)] }
    let parts: [Part]
    let center: SIMD3<Float>
    let radius: Float
    let chunks: [SIMD4<Float>]

    init(parts: [Part], center: SIMD3<Float>, radius: Float, chunks: [SIMD4<Float>]) { self.parts = parts; self.center = center; self.radius = radius; self.chunks = chunks }

    // Mismo formato en extracted/asalto/modelos.json y extracted/objetos_sistema/objetos.json
    fileprivate struct Prefab: Decodable { let nodes: [Node]; let meshes: [Mesh]; let materials: [Material] }
    fileprivate struct Node: Decodable { let parent: Int; let t, r, s: [Float]; let rot: [Float]? }
    fileprivate struct Mesh: Decodable { let node: Int; let vertexCount: Int; let positions: Int; let normals, uv: Int?; let submeshes: [Sub] }
    fileprivate struct Sub: Decodable { let indices: Int; let count: Int; let material: Int }
    fileprivate struct Material: Decodable { let shader: String; let diffuse, illum, normal, tex: String? }
    fileprivate struct Objects: Decodable { let prefabs: [String: Prefab] }

    fileprivate static func build(_ pf: Prefab, bin: Data, texture: (Material) -> (MTLTexture, MTLTexture?, MTLTexture?)?, device: MTLDevice) -> AssaultModel? {
        var world: [simd_float4x4] = [], spins: [[(at: simd_float4x4, axis: SIMD3<Float>, speed: Float)]] = []
        for (i, n) in pf.nodes.enumerated() {
            let q = simd_quatf(ix: n.r[0], iy: n.r[1], iz: n.r[2], r: n.r[3])
            var m = simd_float4x4(q)
            if i > 0 { m.columns.3 = SIMD4(n.t[0], n.t[1], n.t[2], 1) }   // la raíz trae la posición en su escena
            let up = n.parent >= 0 ? world[n.parent] : matrix_identity_float4x4
            var chain = n.parent >= 0 ? spins[n.parent] : []
            m = up * m
            // Mano izquierda a derecha: se invierten X e Y del eje de AutoRotate
            if let v = n.rot, simd_length(SIMD3(v[0], v[1], v[2])) > 0.01 {
                let a = SIMD3(-v[0], -v[1], v[2])
                chain.append((m, simd_normalize(a), simd_length(a) * .pi / 180))
            }
            spins.append(chain)
            world.append(m * simd_float4x4(diagonal: SIMD4(i > 0 ? SIMD3(n.s[0], n.s[1], n.s[2]) : SIMD3(repeating: 1), 1)))
        }
        func floats(_ at: Int, _ n: Int) -> [Float] { bin.withUnsafeBytes { Array($0.loadUnaligned(from: at, count: n)) } }
        struct Tri { var p: [SIMD3<Float>]; var n: [SIMD3<Float>]; var uv: [SIMD2<Float>] }
        var soups: [(tris: [Tri], mat: Int, node: Int)] = []
        var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
        for m in pf.meshes {
            let pos = floats(m.positions, m.vertexCount * 3), nor = m.normals.map { floats($0, m.vertexCount * 3) }, uv = m.uv.map { floats($0, m.vertexCount * 2) }
            let w = world[m.node], nm = simd_float3x3(SIMD3(w.columns.0.x, w.columns.0.y, w.columns.0.z), SIMD3(w.columns.1.x, w.columns.1.y, w.columns.1.z), SIMD3(w.columns.2.x, w.columns.2.y, w.columns.2.z))
            for s in m.submeshes where s.material < pf.materials.count {
                let idx: [UInt32] = bin.withUnsafeBytes { Array($0.loadUnaligned(from: s.indices, count: s.count)) }
                let glow = pf.materials[s.material].shader.contains("Lights")
                var tris: [Tri] = []
                for k in stride(from: 0, to: idx.count - 2, by: 3) {
                    var t = Tri(p: [], n: [], uv: [])
                    for j in 0..<3 {
                        let i = Int(idx[k + j]), p4 = w * SIMD4(pos[i * 3], pos[i * 3 + 1], pos[i * 3 + 2], 1)
                        let p = SIMD3(p4.x, p4.y, p4.z)
                        if !glow { lo = simd_min(lo, p); hi = simd_max(hi, p) }
                        t.p.append(p)
                        t.n.append(nor.map { simd_normalize(nm * SIMD3($0[i * 3], $0[i * 3 + 1], $0[i * 3 + 2])) } ?? SIMD3(0, 1, 0))
                        t.uv.append(uv.map { SIMD2($0[i * 2], 1 - $0[i * 2 + 1]) } ?? .zero)   // Unity cuenta la v desde abajo
                    }
                    tris.append(t)
                }
                soups.append((tris, s.material, m.node))
            }
        }
        guard lo.x < hi.x else { return nil }
        let center = (lo + hi) / 2, radius = simd_length(hi - lo) / 2
        // Doce pedazos: cada triángulo va con el punto más cercano de doce bien repartidos
        let all = soups.filter { !pf.materials[$0.mat].shader.contains("Lights") }.flatMap { $0.tris.map { ($0.p[0] + $0.p[1] + $0.p[2]) / 3 } }
        var seeds = [all[0]]
        while seeds.count < 12, let far = all.max(by: { a, b in seeds.map { simd_distance_squared($0, a) }.min()! < seeds.map { simd_distance_squared($0, b) }.min()! }) { seeds.append(far) }
        var parts: [Part] = []
        for s in soups {
            let mat = pf.materials[s.mat]
            guard let tex = texture(mat) else { continue }
            var out: [Float] = []
            out.reserveCapacity(s.tris.count * 27)
            for t in s.tris {
                let c = (t.p[0] + t.p[1] + t.p[2]) / 3
                let chunk = Float(seeds.indices.min { simd_distance_squared(seeds[$0], c) < simd_distance_squared(seeds[$1], c) }!)
                for j in 0..<3 { out += [t.p[j].x, t.p[j].y, t.p[j].z, t.n[j].x, t.n[j].y, t.n[j].z, t.uv[j].x, t.uv[j].y, chunk] }
            }
            guard !out.isEmpty, let buf = device.makeBuffer(bytes: out, length: out.count * 4) else { continue }
            let additive = mat.shader.contains("Lights") || mat.shader.contains("Additive") || mat.shader.contains("Lasers")
            parts.append(Part(vertices: buf, count: out.count / 9, diffuse: tex.0, illum: tex.1, bump: tex.2, style: additive ? 2 : mat.shader.contains("Marmoset") ? 1 : 0, spins: spins[s.node]))
        }
        return AssaultModel(parts: parts.sorted { $0.style < $1.style }, center: center, radius: radius, chunks: seeds.enumerated().map { SIMD4($1, Float(($0 * 37) % 12) / 11) })
    }
}

private extension UnsafeRawBufferPointer {
    func loadUnaligned<T>(from at: Int, count: Int) -> UnsafeBufferPointer<T> {
        UnsafeBufferPointer(start: baseAddress!.advanced(by: at).assumingMemoryBound(to: T.self), count: count)
    }
}

/// Pipelines y texturas del ataque. Se arma una vez, fuera del hilo principal: mientras tanto solo se ve el planeta.
final class AssaultRenderer: @unchecked Sendable {
    static let size = 512
    let device: MTLDevice
    let masks: MTLTexture
    private let fx, hull: MTLRenderPipelineState
    private let solid, soft: MTLDepthStencilState
    private let loader: MTKTextureLoader

    @MainActor private(set) static var shared: AssaultRenderer?
    @MainActor private static var loading: Task<Void, Never>?
    @MainActor static func prepare() {
        guard shared == nil, loading == nil, let device = PlanetSpinRenderer.shared?.device else { return }
        loading = Task { shared = await Task.detached(priority: .userInitiated) { AssaultRenderer(device) }.value }
    }

    private init?(_ device: MTLDevice) {
        self.device = device
        loader = MTKTextureLoader(device: device)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: Self.size, height: Self.size, mipmapped: true)
        d.textureType = .type2DArray
        d.arrayLength = FXMask.allCases.count
        d.usage = .shaderRead
        guard let masks = device.makeTexture(descriptor: d) else { return nil }
        self.masks = masks
        for m in FXMask.allCases {
            guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: MooPaths.extracted + "/asalto/fx/\(m.file).png") as CFURL, nil), let im = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                fputs("[asalto] falta fx/\(m.file).png: corre tools/extraer_asalto.py\n", stderr)
                return nil
            }
            var side = Self.size, level = 0
            while side > 0 {
                var px = [UInt8](repeating: 0, count: side * side)
                px.withUnsafeMutableBytes {
                    let c = CGContext(data: $0.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
                    c?.interpolationQuality = .high
                    c?.draw(im, in: CGRect(x: 0, y: 0, width: side, height: side))
                }
                masks.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: level, slice: Int(m.rawValue), withBytes: px, bytesPerRow: side, bytesPerImage: side * side)
                side /= 2; level += 1
            }
        }
        do {
            let lib = try device.makeLibrary(source: assaultShaders, options: nil)
            func pipe(_ v: String, _ f: String, samples: Int, depth: Bool) throws -> MTLRenderPipelineState {
                let p = MTLRenderPipelineDescriptor()
                p.vertexFunction = lib.makeFunction(name: v)
                p.fragmentFunction = lib.makeFunction(name: f)
                p.rasterSampleCount = samples
                if depth { p.depthAttachmentPixelFormat = .depth32Float }
                let c = p.colorAttachments[0]!   // salida premultiplicada
                c.pixelFormat = .bgra8Unorm
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = depth ? .oneMinusSourceAlpha : .oneMinusSource1Alpha
                c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                return try device.makeRenderPipelineState(descriptor: p)
            }
            fx = try pipe("fx_vertex", "fx_fragment", samples: 1, depth: false)
            hull = try pipe("model_vertex", "model_fragment", samples: 4, depth: true)
        } catch {
            fputs("[asalto] no compiló el shader: \(error)\n", stderr)
            return nil
        }
        func depth(_ write: Bool) -> MTLDepthStencilState? {
            let s = MTLDepthStencilDescriptor()
            s.depthCompareFunction = .lessEqual
            s.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: s)
        }
        guard let a = depth(true), let b = depth(false) else { return nil }
        solid = a; soft = b
    }

    // MARK: Modelos

    /// «psilon_outpost»: primero los de tamaño completo y, si no hay, el del mapa. Se llama fuera del hilo principal.
    func model(_ name: String) -> AssaultModel? {
        let parts = name.split(separator: "_", maxSplits: 1).map(String.init), type = parts.count == 2 ? parts[1] : name
        let own = MooPaths.extracted + "/asalto/", map = MooPaths.extracted + "/objetos_sistema/"
        let objects = FileManager.default.contents(atPath: map + "objetos.json").flatMap { try? JSONDecoder().decode(AssaultModel.Objects.self, from: $0).prefabs }
        // Los de la raza de un mod solo existen en el juego del mapa, y ya vienen con detalle
        if let d = FileManager.default.contents(atPath: own + "modelos.json"), let all = try? JSONDecoder().decode([String: AssaultModel.Prefab].self, from: d),
           all[name] != nil || objects?[name] == nil || all.keys.contains(where: { $0.hasPrefix(parts[0] + "_") }),
           let pf = all[name] ?? all[type] ?? all["terran_" + type], let bin = FileManager.default.contents(atPath: own + "modelos.bin") {
            return AssaultModel.build(pf, bin: bin, texture: { m in self.texture(m.diffuse.map { own + "tex/" + $0 }).map { ($0, self.texture(m.illum.map { own + "tex/" + $0 }), self.texture(m.normal.map { own + "tex/" + $0 })) } }, device: device)
        }
        guard let all = objects,
              let pf = all[name] ?? all["terran_" + type] ?? all["build_in_prog"], let bin = FileManager.default.contents(atPath: map + "objetos.bin") else { return nil }
        return AssaultModel.build(pf, bin: bin, texture: { m in
            guard let t = m.tex else { return nil }
            return (self.texture(map + t.replacingOccurrences(of: ".png", with: "_rgb.png")) ?? self.texture(map + t)).map { ($0, nil, nil) }
        }, device: device)
    }

    private func texture(_ path: String?) -> MTLTexture? {
        guard let path, FileManager.default.fileExists(atPath: path) else { return nil }
        return try? loader.newTexture(URL: URL(fileURLWithPath: path), options: [.SRGB: false, .generateMipmaps: true])
    }

    /// Imagen de una nave, premultiplicada.
    func art(_ im: CGImage) -> MTLTexture? {
        let w = im.width, h = im.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(im, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: px, bytesPerRow: w * 4)
        return t
    }

    // MARK: Pases

    struct Pose { var yaw: Float = 0, wreck: Float = 0, damage: Float = 0, heat: Float = 0, light: Float = 1, time: Float = 0 }
    private var target: (color: MTLTexture, msaa: MTLTexture, depth: MTLTexture)?

    /// Dibuja el modelo en un cuadro de `side` píxeles y lo devuelve como imagen.
    func draw(_ model: AssaultModel, pose: Pose, side: Int, in cb: MTLCommandBuffer) -> MTLTexture? {
        if target?.color.width != side {
            func make(_ f: MTLPixelFormat, samples: Int) -> MTLTexture? {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: side, height: side, mipmapped: false)
                if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples; d.storageMode = .memoryless; d.usage = .renderTarget } else { d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private }
                return device.makeTexture(descriptor: d)
            }
            guard let c = make(.bgra8Unorm, samples: 1), let m = make(.bgra8Unorm, samples: 4), let z = make(.depth32Float, samples: 4) else { return nil }
            target = (c, m, z)
        }
        guard let target else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target.msaa
        pass.colorAttachments[0].resolveTexture = target.color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = target.depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        let turn = simd_float4x4(simd_quatf(angle: 0.42, axis: SIMD3(1, 0, 0))) * simd_float4x4(simd_quatf(angle: pose.yaw, axis: SIMD3(0, 1, 0)))
        var fit = simd_float4x4(diagonal: SIMD4(SIMD3(repeating: 0.72 / model.radius), 1))
        fit.columns.3 = SIMD4(-model.center * 0.72 / model.radius, 1)
        enc.setRenderPipelineState(hull)
        enc.setFragmentTexture(masks, index: 3)
        for p in model.parts {
            var spin = matrix_identity_float4x4
            for s in p.spins { spin = spin * s.at * simd_float4x4(simd_quatf(angle: s.speed * pose.time, axis: s.axis)) * s.at.inverse }
            // MView: matriz, centro y radio, rotura, aspecto y pedazos
            var u: [SIMD4<Float>] = []
            let m = turn * fit * spin
            u += [m.columns.0, m.columns.1, m.columns.2, m.columns.3, SIMD4(model.center, model.radius), SIMD4(pose.wreck, pose.damage, pose.heat, pose.time),
                  SIMD4(p.style, p.style == 2 ? pose.light * (1 - min(1, pose.wreck * 3)) : pose.light, 0, 0)]
            u += model.chunks
            enc.setDepthStencilState(p.style == 2 ? soft : solid)
            enc.setVertexBuffer(p.vertices, offset: 0, index: 0)
            enc.setVertexBytes(u, length: u.count * 16, index: 1)
            enc.setFragmentBytes(u, length: u.count * 16, index: 1)
            enc.setFragmentTexture(p.diffuse, index: 0)
            enc.setFragmentTexture(p.illum, index: 1)
            enc.setFragmentTexture(p.bump, index: 2)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: p.count)
        }
        enc.endEncoding()
        return target.color
    }

    func encode(_ enc: MTLRenderCommandEncoder, _ quads: [FXQuad], batches: [(start: Int, art: MTLTexture?)], hits: [SIMD4<Float>], viewport: SIMD2<Float>, time: Float) {
        guard !quads.isEmpty, let buf = device.makeBuffer(bytes: quads, length: MemoryLayout<FXQuad>.stride * quads.count) else { return }
        var view = SIMD4<Float>(viewport.x, viewport.y, time, 0)
        let lit = hits.isEmpty ? [SIMD4<Float>()] : hits   // Metal no acepta un arreglo vacío
        enc.setRenderPipelineState(fx)
        enc.setVertexBuffer(buf, offset: 0, index: 0)
        enc.setFragmentBuffer(buf, offset: 0, index: 0)
        enc.setVertexBytes(&view, length: 16, index: 1)
        enc.setFragmentBytes(&view, length: 16, index: 1)
        enc.setFragmentBytes(lit, length: lit.count * 16, index: 2)
        enc.setFragmentTexture(masks, index: 0)
        for (i, b) in batches.enumerated() {
            let end = i + 1 < batches.count ? batches[i + 1].start : quads.count
            guard end > b.start else { continue }
            if let art = b.art { enc.setFragmentTexture(art, index: 1) }
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: end - b.start, baseInstance: b.start)
        }
    }
}
