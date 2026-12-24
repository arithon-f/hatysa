import AppKit
import Combine
import MetalKit
import SwiftUI
import simd

// MARK: - Planetas que rotan sobre su eje (planeta grande de colonia/planeta y globos de la vista de sistema)
// El shader es el mismo cálculo de ColonySwfAssets.renderLitSphere (textura equirectangular, luz desde arriba a la
// izquierda, terminador, brillo especular, borde Fresnel y halo), con un desfase de longitud que avanza con el tiempo.
// El color de cada bioma ya viene en su textura (tools/mundos_nasa.py); la tabla `looks` del shader agrega aire, bruma, lava y relieve.
// Con «#<id del planeta>» al final de la clave (`skin`), cada planeta tiene su inclinación, y cada gigante gaseoso su mundo y sus anillos.
// Velocidad del original: el prefab «Planet» lleva AutoRotate con rotationSpeed (0, 5, 0), o sea 5°/s (72 s por
// vuelta); la superficie del lado visible avanza de derecha a izquierda. En el original los planetas no recorren su
// órbita (OrbitTrailCreator orienta la estela una sola vez hacia la posición fija del planeta); aquí sí, por pedido de
// La posición de cada globo sale de GalaxyLayout.planetPosition (reloj GalaxyOrbit, GalaxyOverlays.swift).

enum PlanetSpin {
    /// MOO_NO_SPIN=1 congela la rotación (capturas reproducibles); también MOO_NO_ANIM=1 o «Reducir animaciones», salvo que
    /// MOO_SPIN=1 (variable de entorno, o `defaults write <bundle> MOO_SPIN -bool true` en la app instalada) la fuerce.
    static let frozenByEnv = ProcessInfo.processInfo.environment["MOO_NO_SPIN"] == "1"
    static let forced = ProcessInfo.processInfo.environment["MOO_SPIN"] == "1" || UserDefaults.standard.bool(forKey: "MOO_SPIN")
    static var frozen: Bool { frozenByEnv || (!forced && MooAnim.disabled()) }
    /// Un menú opaco (principal, Cargar, partida nueva) tapa el mapa: las capas Metal de globos del juego dejan de dibujar hasta volver.
    /// Lo fija ContentView según `GameStore.mapaTapado`; Guardar y Pausa dejan ver el mapa y no lo activan.
    @MainActor static private(set) var covered = false
    /// Una pantalla opaca sobre los menús (como `LoadingOverlayView`) tapa incluso el planeta de portada del menú principal.
    @MainActor private static var menuCoverCount = 0
    @MainActor static var menuCovered: Bool { menuCoverCount > 0 }
    static let coverChanged = Notification.Name("MooPlanetSpinCoverChanged")
    @MainActor static func setCovered(_ value: Bool) {
        guard value != covered else { return }
        covered = value
        NotificationCenter.default.post(name: coverChanged, object: nil)
    }
    @MainActor static func pushMenuCover() {
        let was = menuCovered
        menuCoverCount += 1
        if !was { NotificationCenter.default.post(name: coverChanged, object: nil) }
    }
    @MainActor static func popMenuCover() {
        guard menuCoverCount > 0 else { return }
        menuCoverCount -= 1
        if !menuCovered { NotificationCenter.default.post(name: coverChanged, object: nil) }
    }
    static let degreesPerSecond: Double = 5
    /// Globos del mapa (vista de sistema): a 5°/s un globo de ~33 px avanza ~3 px por segundo y se ve quieto, así que
    /// en el mapa giran a 12°/s (30 s por vuelta). Es una licencia: el planeta grande de colonia sigue a 5°/s, como el prefab.
    static let mapDegreesPerSecond: Double = 12
    /// Origen común de la vista de sistema: todos los globos del mismo bioma giran a la par, como hoy se ven iguales.
    static let appStart = CACurrentMediaTime()
    /// MOO_SPIN_BENCH=1: al capturar (HeadlessCapture) mide 240 cuadros y escribe el costo en stderr (y el del mapa: estrellas y agujeros negros).
    static let bench = ProcessInfo.processInfo.environment["MOO_SPIN_BENCH"] == "1"

    static func phase(since t0: CFTimeInterval, at now: CFTimeInterval = CACurrentMediaTime(),
                      degreesPerSecond: Double = degreesPerSecond) -> Float {
        guard !frozen else { return 0 }
        let period = 360 / degreesPerSecond
        return Float((now - t0).truncatingRemainder(dividingBy: period) / period * 2 * .pi)
    }

    /// Fila de `looks` (shader) según el bioma, por palabra clave como los mapas; 0 = la textura tal cual.
    static func look(_ biomeKey: String) -> UInt32 {
        let keys = ["desert", "arid", "barren", "tundra", "cavern", "swamp", "toxic", "radiat", "inferno", "volcan", "orion", "gas", "cyber", "mountain"]
        return UInt32((keys.firstIndex { biomeKey.contains($0) } ?? -1) + 1)
    }

    // MARK: Un aspecto por planeta

    static func skin(_ biomeKey: String, _ planetId: Int) -> String { "\(biomeKey)#\(planetId)" }

    /// Número fijo 0…1 del planeta de la clave (nil sin «#id»); `salt` da otro independiente.
    private static func dice(_ key: String, _ salt: UInt64) -> Float? {
        guard let i = key.lastIndex(of: "#"), let id = UInt64(key[key.index(after: i)...]) else { return nil }
        var x = (id &+ salt &* 0x9E37_79B9) &* 0xBF58_476D_1CE4_E5B9
        x ^= x >> 31; x = x &* 0x94D0_49BB_1331_11EB; x ^= x >> 29
        return Float(x % 10_000) / 10_000
    }

    /// Cuál de los cuatro gigantes: 1 Júpiter, 2 Saturno, 3 Neptuno, 4 Urano.
    static func giant(_ key: String) -> Int {
        guard key.contains("gas") else { return 0 }
        guard let d = dice(key, 1) else { return 1 }
        return d < 0.32 ? 1 : d < 0.58 ? 2 : d < 0.82 ? 3 : 4
    }

    /// Cuántos mundos distintos hay de cada tipo (VERSIONES en tools/mundos_nasa.py); los demás, dos.
    private static let worlds = ["gaia": 4, "terran": 3, "barren": 3, "dark_swamp": 3, "asteroid": 1]

    /// Textura de la clave: uno de los mundos de su tipo, o el gigante que le tocó. Los planetas de un sistema tienen números
    /// seguidos, así que repartir por el resto evita que dos vecinos salgan iguales. Sin «#id», el primero.
    static func mapName(_ key: String, _ base: String) -> String {
        var v = giant(key)
        if v == 0, let i = key.lastIndex(of: "#"), let id = Int(key[key.index(after: i)...]) { v = id % (worlds[base] ?? 2) + 1 }
        return v > 1 ? "\(base)_\(v)" : base
    }

    /// Anillos: 0 = sin ellos; 1 claros como los de Saturno; 2 tenues y grises como los de Urano.
    static func ring(_ key: String) -> Float {
        switch giant(key) {
        case 2: 1
        case 1: (dice(key, 2) ?? 1) < 0.15 ? 1 : 0
        case 3: (dice(key, 2) ?? 1) < 0.35 ? 2 : 0
        case 4: 2
        default: 0
        }
    }

    /// Qué cara muestra al empezar a girar, en radianes: dos mundos del mismo bioma no se ven iguales.
    static func face(_ key: String) -> Float { (dice(key, 4) ?? 0) * 2 * .pi }

    /// Inclinación del eje en la pantalla, en radianes. Sin «#id», derecho.
    static func tilt(_ key: String) -> Float {
        guard let d = dice(key, 3) else { return 0 }
        let g = giant(key)
        return g == 4 ? 1.15 + d * 0.3 : (d - 0.5) * (g > 0 ? 0.9 : 0.7)   // Urano gira casi acostado
    }

    /// Cuánto agrandar la imagen fija de un planeta para que su disco mida lo de siempre: con anillos ocupa menos del cuadro.
    static func stillScale(_ key: String) -> CGFloat { ring(key) > 0 ? 0.9 / 0.43 : 1 }

    /// Lado de la vista del planeta grande respecto a su cuadro: el resplandor y los anillos se salen del disco.
    static func canvas(_ key: String) -> CGFloat { ring(key) > 0 ? 2.1 : key.lowercased().contains("radiat") ? 1.35 : 1 }

    /// Resplandor de los planetas radiated (0 = sin él): late cada 4 s y queda fijo con las animaciones reducidas.
    static func glow(_ biomeKey: String, at now: CFTimeInterval) -> Float {
        guard biomeKey.lowercased().contains("radiat") else { return 0 }
        guard !frozenByEnv, !MooAnim.disabled() else { return 0.9 }
        return Float(0.8 + 0.2 * sin(now.truncatingRemainder(dividingBy: 4) / 4 * 2 * .pi))
    }
}

/// Lo último presentado por una vista, para no volver a dibujar un cuadro igual (rotación congelada o sin globos).
struct SpinFrame: Equatable {
    let insts: [SpinInstance]
    let texs: [ObjectIdentifier]
}

/// Un globo a dibujar, en píxeles del drawable (origen arriba a la izquierda). Mismo layout que SpinInstance en Metal.
struct SpinInstance: Equatable {
    var center: SIMD2<Float>
    var radius: Float          // radio del disco
    var phase: Float
    var atm: SIMD3<Float>
    var alpha: Float
    var flags: UInt32          // 1 = textura libre, 2 = bioma con nubes/agua, bits 8… = fila de `looks`
    var reach: Float = 1 / 0.9 // hasta dónde llega el halo, en radios
    var glow: Float = 0        // resplandor radiactivo (PlanetSpin.glow)
    var tilt: Float = 0        // PlanetSpin.tilt
    var ring: Float = 0        // PlanetSpin.ring
}

private let spinShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct SpinInstance { float2 center; float radius; float phase; float3 atm; float alpha; uint flags; float reach; float glow; float tilt; float ring; };
// Aspecto por bioma: `atm` = fuerza de la atmósfera, `haze` = bruma que vela el borde, `lava` = brillo propio de lo encendido
// (se ve de noche), `bump` = relieve que la luz saca de la textura.
struct Look { float atm; float haze; float lava; float bump; };
constant Look looks[15] = {
    { 1.0, 0.00, 0.00, 0.7 },
    { 1.2, 0.45, 0.00, 0.9 },  // desert: bruma de polvo
    { 0.8, 0.10, 0.00, 1.0 },  // arid
    { 0.0, 0.00, 0.00, 1.2 },  // barren: sin aire
    { 1.2, 0.12, 0.00, 0.9 },  // tundra
    { 0.9, 0.00, 0.00, 1.3 },  // cavernous
    { 0.9, 0.25, 0.00, 0.9 },  // swamp
    { 1.1, 0.40, 0.00, 0.8 },  // toxic: bruma ácida
    { 0.0, 0.00, 0.00, 1.6 },  // radiated (vetas y resplandor aparte)
    { 1.2, 0.00, 0.45, 0.8 },  // inferno
    { 0.7, 0.00, 1.10, 1.4 },  // volcanic
    { 1.0, 0.00, 0.00, 1.0 },  // orion
    { 0.55, 0.14, 0.00, 0.0 },  // gigantes gaseosos: puras nubes
    { 0.8, 0.00, 0.90, 0.6 },  // cybernetic: sus luces también se ven de noche
    { 1.0, 0.08, 0.00, 1.3 },  // mountainous
};
constant float3 radGlow = float3(0.52, 0.05, 0.36);   // púrpura rojizo: el verde se confundía con toxic
struct SpinView { float2 viewport; float2 texSize; };
struct SpinOut { float4 pos [[position]]; uint inst [[flat]]; };

vertex SpinOut spin_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                           constant SpinInstance *inst [[buffer(0)]], constant SpinView &view [[buffer(1)]]) {
    float2 corner = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
    SpinInstance s = inst[iid];
    float2 p = s.center + corner * (s.radius * s.reach + 1.0);
    SpinOut o;
    o.pos = float4(p.x / view.viewport.x * 2.0 - 1.0, 1.0 - p.y / view.viewport.y * 2.0, 0.0, 1.0);
    o.inst = iid;
    return o;
}

static float noise_hash(int ix, int iy) {
    uint n = as_type<uint>(ix) * 374761393u + as_type<uint>(iy) * 668265263u;
    n = (n ^ (n >> 13)) * 1274126177u;
    n = n ^ (n >> 16);
    return float(n & 0xFFFFu) / 65535.0;
}

static float value_noise(float x, float y) {
    int xi = int(floor(x)), yi = int(floor(y));
    float xf = x - float(xi), yf = y - float(yi);
    float u = xf * xf * (3.0 - 2.0 * xf), v = yf * yf * (3.0 - 2.0 * yf);
    float a = noise_hash(xi, yi), b = noise_hash(xi + 1, yi), c = noise_hash(xi, yi + 1), d = noise_hash(xi + 1, yi + 1);
    return (a * (1 - u) + b * u) * (1 - v) + (c * (1 - u) + d * u) * v;
}

static float fbm(float x, float y) {
    float val = 0, amp = 0.52, fx = x, fy = y;
    for (int i = 0; i < 4; i++) {
        val += amp * value_noise(fx, fy);
        fx = fx * 2.07 + 13.7;
        fy = fy * 2.03 + 7.1;
        amp *= 0.5;
    }
    return val;
}

// Ruido sobre la esfera (sin costura al girar)
static float noise3(float3 p) {
    float3 i = floor(p), f = p - i;
    f = f * f * (3.0 - 2.0 * f);
    int z = int(i.z) * 57;
    int x = int(i.x), y = int(i.y);
    float a = mix(mix(noise_hash(x, y + z), noise_hash(x + 1, y + z), f.x), mix(noise_hash(x, y + 1 + z), noise_hash(x + 1, y + 1 + z), f.x), f.y);
    z += 57;
    float b = mix(mix(noise_hash(x, y + z), noise_hash(x + 1, y + z), f.x), mix(noise_hash(x, y + 1 + z), noise_hash(x + 1, y + 1 + z), f.x), f.y);
    return mix(a, b, f.z);
}

// Anillos: cuánto tapan a cada distancia (en radios del planeta), con las medidas reales de los de Saturno.
static float ring_density(float rho, float kind, float px) {
    float a = smoothstep(1.24, 1.24 + px, rho) * (1.0 - smoothstep(2.27, 2.27 + px, rho));
    if (a <= 0.0) { return 0.0; }
    float fine = noise_hash(int(floor(rho * 90.0)), 3) * (1.0 - smoothstep(0.004, 0.03, px));
    if (kind > 1.5) {   // Urano y Neptuno: aros finos y oscuros
        float d = 0.10;
        const float3 at = float3(1.62, 1.86, 2.08);
        for (int i = 0; i < 3; i++) { float w = max(0.022, px); d += 0.62 * (0.022 / w) * (1.0 - smoothstep(w * 0.6, w * 1.6, abs(rho - at[i]))); }
        return a * d;
    }
    float d = mix(0.16, 0.92, smoothstep(1.50, 1.56, rho));                             // anillo C, tenue, y B
    d = mix(d, 0.10, smoothstep(1.94 - px, 1.95, rho) * (1.0 - smoothstep(2.02, 2.03 + px, rho)));   // división de Cassini
    d = mix(d, 0.66, smoothstep(2.02, 2.03 + px, rho));                                  // anillo A
    d *= 1.0 - 0.7 * (1.0 - smoothstep(0.010, 0.012 + px, abs(rho - 2.214)));            // hueco de Encke
    return a * d * (0.78 + 0.30 * fine);
}

fragment float4 spin_fragment(SpinOut in [[stage_in]], constant SpinInstance *inst [[buffer(0)]],
                              constant SpinView &view [[buffer(1)]],
                              texture2d<float> tex [[texture(0)]], sampler smp [[sampler(0)]]) {
    SpinInstance s = inst[in.inst];
    float2 d = (in.pos.xy - s.center) / s.radius;
    float r2 = dot(d, d);
    float ct = cos(s.tilt), sn = sin(s.tilt);
    float2 q = float2(d.x * ct + d.y * sn, d.y * ct - d.x * sn);   // ejes del planeta (la luz sigue en los de la pantalla)
    const float lx = -0.58, ly = -0.58, lz = 0.57;
    const float PI = 3.14159265358979;

    // Coordenadas de textura (antes de cualquier rama, para que las derivadas del mipmap sean válidas)
    float nz = sqrt(max(0.0, 1.0 - r2));
    float nx = d.x, ny = d.y;
    float qx = q.x, qy = q.y;
    float uRaw = (atan2(qx, nz) + 0.92 + s.phase) / (2.0 * PI) + 0.5;
    float u = fract(uRaw);
    float lat = asin(clamp(qy, -1.0, 1.0));
    float v = clamp(lat / PI + 0.5, 0.0, 0.999);
    float2 tw = view.texSize;
    float2 st = float2((u * (tw.x - 1.0) + 0.5) / tw.x, (v * (tw.y - 1.0) + 0.5) / tw.y);
    float2 stc = float2((uRaw * (tw.x - 1.0) + 0.5) / tw.x, st.y);   // continua: sin salto en la costura
    float2 gx = dfdx(stc), gy = dfdy(stc);
    float3 c = tex.sample(smp, st, gradient2d(gx, gy)).rgb;

    // Anillos: el punto del plano inclinado que cae en este píxel, con la sombra del planeta encima
    const float tip = 0.34;   // seno de la inclinación hacia la cámara
    float3 L = float3(lx * ct + ly * sn, ly * ct - lx * sn, lz);
    float4 aro = float4(0.0);
    if (s.ring > 0.0) {
        float3 P = float3(q.x, q.y, q.y / tip * sqrt(1.0 - tip * tip));
        float rho = length(float2(q.x, q.y / tip)), px = 1.5 / (s.radius * tip);
        float dens = ring_density(rho, s.ring, min(px, 0.2));
        float along = dot(P, L);
        float sombra = along < 0.0 ? smoothstep(0.96, 1.04, length(P - L * along)) : 1.0;
        float3 tono = s.ring > 1.5 ? float3(0.62, 0.72, 0.78) : mix(float3(0.74, 0.62, 0.48), float3(0.98, 0.90, 0.76), smoothstep(1.4, 1.9, rho));
        aro = float4(tono * (0.06 + 0.98 * sombra), 1.0) * dens * s.alpha;
        if (r2 < 1.0 && q.y < 0.0) { aro = float4(0.0); }   // la mitad de atrás queda tapada por el disco
    }

    Look look = looks[min(s.flags >> 8, 14u)];
    if (r2 >= 1.0) {
        // Halo atmosférico suave fuera del limbo (más intenso del lado iluminado)
        float r = sqrt(r2);
        float dist = r - 1.0;
        if (s.glow > 0.0) {
            // Resplandor radiactivo: parejo alrededor del disco, hasta apagarse en `reach`
            float k = clamp(dist / (s.reach - 1.0), 0.0, 1.0);
            float g = (0.35 * exp(-k * 9.0) + 0.65 * exp(-k * 1.3)) * (1.0 - k) * s.glow * s.alpha;
            return float4(radGlow * g, g);
        }
        if (dist >= 0.11) {
            if (aro.a < 0.004) { discard_fragment(); }
            return aro;
        }
        float falloff = exp(-dist * 38.0);
        float edgeDot = max(0.0, (d.x * lx + d.y * ly) / r);
        float sideBoost = 0.22 + 1.25 * pow(edgeDot, 0.85);
        float a = min(1.0, falloff * sideBoost * 0.90) * s.alpha * min(1.0, look.atm);
        return aro + float4(min(float3(1.0), s.atm * a), a) * (1.0 - aro.a);
    }

    bool libre = (s.flags & 1u) != 0;
    bool hasClouds = (s.flags & 2u) != 0;
    float cr = c.r, cg = c.g, cb = c.b;
    float waterMask = (libre && !hasClouds) ? 0.0 : clamp((cb - max(cr, cg) * 0.85) * 3.8, 0.0, 1.0);
    if (!libre) {
        float detail = fbm(u * 38.0 + 1.3, v * 22.0 + 4.1);
        float relief = 0.78 + detail * 0.48;
        float landMask = 1.0 - waterMask;
        cr = clamp(cr * (waterMask * 0.58 + landMask * relief * 0.92), 0.0, 1.0);
        cg = clamp(cg * (waterMask * 0.78 + landMask * relief * 0.98), 0.0, 1.0);
        cb = clamp(cb * (waterMask * 1.05 + landMask * relief * 0.82), 0.0, 1.0);
    }
    if (hasClouds && !libre) {
        float c1 = fbm(u * 14.0 + v * 3.5, v * 11.0 - u * 2.2);
        float c2 = fbm(u * 29.0 + 7.4, v * 21.0 + 2.8);
        float rawCloud = c1 * 0.68 + c2 * 0.32;
        float cloud = clamp((rawCloud - 0.56) * 3.4, 0.0, 1.0);
        float polarBoost = max(0.0, (-ny - 0.30) * 1.1) * max(0.0, (rawCloud - 0.40) * 2.2);
        float cloudAmt = min(0.92, cloud + polarBoost);
        cr = cr * (1 - cloudAmt) + 0.96 * cloudAmt;
        cg = cg * (1 - cloudAmt) + 0.98 * cloudAmt;
        cb = cb * (1 - cloudAmt) + 1.00 * cloudAmt;
    }

    // Aspecto del bioma
    float3 own = float3(0.0);
    float near = smoothstep(14.0, 60.0, s.radius);   // 0 = globo chico (zoom medio), 1 = detalle completo
    if (look.bump > 0.0) {
        // Relieve: compara la textura con el punto vecino hacia la luz
        float e = mix(3.0, 1.4, smoothstep(100.0, 400.0, s.radius)) * max(length(gx), length(gy)) + 0.0006;
        float2 toward = float2(L.x, L.y * 2.0) * e;
        float3 c2 = tex.sample(smp, float2(fract(st.x + toward.x), clamp(st.y + toward.y, 0.0, 0.999)), gradient2d(gx, gy)).rgb;
        float dl = dot(c - c2, float3(0.299, 0.587, 0.114));
        float k = 1.0 + clamp(dl * 2.2 * look.bump * near, -0.35, 0.45);
        cr *= k; cg *= k; cb *= k;
    }
    if (look.lava > 0.0) {
        float hot = (s.flags >> 8) == 13u ? smoothstep(0.45, 0.80, cb) * smoothstep(0.14, 0.40, cb - cr)
                                          : smoothstep(0.35, 0.85, cr) * smoothstep(0.10, 0.45, cr - cb);
        own = float3(cr, cg, cb) * hot * look.lava;
        if ((s.flags >> 8) == 10u) { own += float3(0.20, 0.05, 0.01) * (1.0 - near); }   // de lejos la lava se promedia en un rescoldo
    }
    if ((s.flags >> 8) == 8u) {
        float lon = atan2(qx, nz) + s.phase, cl = sqrt(max(0.0, 1.0 - qy * qy));
        float3 p3 = float3(cl * sin(lon), qy, cl * cos(lon)) + 7.0;
        // Vetas incandescentes que se ven también en la cara de noche
        float n = noise3(p3 * 3.4) * 0.5 + noise3(p3 * 8.3 + 5.0) * 0.3 + noise3(p3 * 19.0) * 0.2;
        float fine = smoothstep(80.0, 300.0, s.radius);   // el planeta grande muestra las vetas de cerca: más quebradas
        n += fine * ((noise3(p3 * 43.0) - 0.5) * 0.10 + (noise3(p3 * 97.0) - 0.5) * 0.06);
        float ridge = 1.0 - min(1.0, abs(n - 0.5) * 6.0);
        float hot = smoothstep(0.42, 0.72, noise3(p3 * 2.1 + 11.0));
        float vein = hot * (pow(ridge, mix(9.0, 16.0, fine)) * mix(0.95, 0.4 + 0.8 * noise3(p3 * 13.0), fine) + pow(ridge, 2.0) * 0.22) + 0.05;
        own = mix(radGlow * 0.30, mix(radGlow, float3(0.86, 0.42, 0.78), pow(ridge, 9.0) * 0.6) * vein, near) * s.glow;
    }

    float ndotl = nx * lx + ny * ly + nz * lz;
    float lit = max(0.0, ndotl);
    // De lejos la cara de noche se comía medio globo y con él su color: se aclara un poco
    float diffuse = mix(0.24 + 1.10 * pow(lit, 0.70), 0.04 + 1.24 * pow(lit, 0.82), near);
    if (s.ring == 1.0) {
        // Sombra de los anillos sobre las nubes: desde este punto hacia la luz, dónde cruza su plano
        float3 up = float3(0.0, -sqrt(1.0 - tip * tip), tip), N = float3(q, nz);
        float t = -dot(N, up) / dot(L, up);
        if (t > 0.0) { diffuse *= 1.0 - 0.75 * ring_density(length(N + L * t), s.ring, 0.03); }
    }
    float3 h = float3(lx, ly, lz + 1.0);
    float ndoth = max(0.0, dot(float3(nx, ny, nz), h) / length(h));
    float spec = waterMask * pow(ndoth, 22.0) * 0.38;
    float fresnel = pow(1.0 - nz, 3.0);
    float rimLit = clamp(ndotl * 1.3 + 0.25, 0.04, 1.0);
    float rimStrength = fresnel * rimLit * 1.55;
    float3 ground = mix(float3(cr, cg, cb), s.atm, look.haze * pow(1.0 - nz, 1.6));
    float3 col = ground * diffuse + own + spec * float3(0.82, 0.92, 1.0) + s.atm * rimStrength * look.atm;
    col = min(float3(1.0), col + radGlow * s.glow * pow(1.0 - nz, 2.2) * 0.70);

    // Borde suavizado de un píxel
    float edge = min(1.0, (1.0 - sqrt(r2)) * s.radius), edgeAlpha = edge * s.alpha;
    if (s.glow > 0.0) {   // el borde se funde con el resplandor, sin línea oscura entre ambos
        float g = s.glow * s.alpha;
        return mix(float4(radGlow * g, g), float4(col, 1.0) * s.alpha, edge);
    }
    return aro + float4(col * edgeAlpha, edgeAlpha) * (1.0 - aro.a);
}
"""

/// Pipeline, muestreador y texturas (con mipmaps) compartidos por todas las vistas que dibujan planetas giratorios.
@MainActor
final class PlanetSpinRenderer {
    static let shared = PlanetSpinRenderer()

    let device: MTLDevice
    let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private var textures: [String: MTLTexture] = [:]
    private var missing: Set<String> = []

    private init?() {
        guard let dev = MTLCreateSystemDefaultDevice(), let q = dev.makeCommandQueue() else { return nil }
        device = dev
        queue = q
        do {
            let opts = MTLCompileOptions()
            opts.mathMode = .safe   // pow(0, x) y asin del limbo igual que en la CPU
            let lib = try dev.makeLibrary(source: spinShaderSource, options: opts)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: "spin_vertex")
            desc.fragmentFunction = lib.makeFunction(name: "spin_fragment")
            let ca = desc.colorAttachments[0]!
            ca.pixelFormat = .bgra8Unorm
            ca.isBlendingEnabled = true
            ca.sourceRGBBlendFactor = .one          // salida premultiplicada
            ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
            ca.sourceAlphaBlendFactor = .one
            ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            pipeline = try dev.makeRenderPipelineState(descriptor: desc)
        } catch {
            fputs("[planetas] no compiló el shader: \(error)\n", stderr)
            return nil
        }
        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.mipFilter = .linear
        sd.sAddressMode = .repeat
        sd.tAddressMode = .clampToEdge
        sd.maxAnisotropy = 8   // el limbo del planeta grande queda nítido aunque la textura se comprima
        guard let smp = dev.makeSamplerState(descriptor: sd) else { return nil }
        sampler = smp
    }

    /// true si el globo de este bioma en la vista de sistema lo dibuja GalaxyPlanetsSpinOverlay (y el Canvas lo omite).
    static func drawsSystemGlobe(biomeKey: String) -> Bool {
        shared != nil && ColonySwfAssets.shared.hasLibreMap(biomeKey: biomeKey)
    }

    /// Textura del bioma (libre si existe, si no la difusa extraída) y sus banderas para el shader.
    func texture(biomeKey: String) -> (tex: MTLTexture, flags: UInt32)? {
        if let hit = resolved[biomeKey] { return hit }
        let t = load(biomeKey: biomeKey)
        if let t { resolved[biomeKey] = t }
        return t
    }
    private var resolved: [String: (tex: MTLTexture, flags: UInt32)] = [:]   // solo referencias: la textura es una por mundo

    /// Lo que dibuja el mapa de un planeta y no cambia mientras no cambie su bioma.
    struct Globe { let biomeKey: String; let tex: MTLTexture; let flags: UInt32; let atm: SIMD3<Float>; let tilt, ring, face: Float }
    private var globes: [Int: Globe] = [:]

    func globe(_ p: MpPlanetDto) -> Globe? {
        if let g = globes[p.id], g.biomeKey == p.biomeKey { return g }
        let skin = PlanetSpin.skin(p.biomeKey.lowercased(), p.id)
        guard ColonySwfAssets.shared.hasLibreMap(biomeKey: p.biomeKey), let (tex, flags) = texture(biomeKey: skin) else { return nil }
        let a = ColonySwfAssets.atmosphereRGB(for: skin)
        let g = Globe(biomeKey: p.biomeKey, tex: tex, flags: flags, atm: SIMD3(a.0, a.1, a.2), tilt: PlanetSpin.tilt(skin), ring: PlanetSpin.ring(skin), face: PlanetSpin.face(skin))
        globes[p.id] = g
        return g
    }

    private func load(biomeKey: String, small: Bool = false) -> (tex: MTLTexture, flags: UInt32)? {
        let norm = biomeKey.lowercased()
        let flags: UInt32 = (ColonySwfAssets.shared.hasLibreMap(biomeKey: norm) ? 1 : 0)
            | (ColonySwfAssets.hasClouds(norm) ? 2 : 0) | (PlanetSpin.look(norm) << 8)
        let file = ColonySwfAssets.mapFile(biomeKey: norm) + (small ? "@1024" : "")   // los planetas de un mismo mundo comparten textura
        if let t = textures[file] { return (t, flags) }
        let t0 = CACurrentMediaTime()
        guard !missing.contains(file), let bytes = ColonySwfAssets.shared.sphereTexture(biomeKey: norm, small: small) else {
            missing.insert(file)
            return nil
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: bytes.width, height: bytes.height, mipmapped: true)
        d.usage = .shaderRead
        d.storageMode = .private
        if device.supportsFamily(.apple8) { d.compressionType = .lossy }   // la mitad de memoria: hay hasta cuatro mundos por tipo
        guard let t = device.makeTexture(descriptor: d),
              let raw = bytes.data.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: raw, sourceOffset: 0, sourceBytesPerRow: bytes.width * 4, sourceBytesPerImage: 0,
                  sourceSize: MTLSize(width: bytes.width, height: bytes.height, depth: 1),
                  to: t, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        blit.generateMipmaps(for: t)
        blit.endEncoding()
        cb.commit()
        textures[file] = t
        if PlanetSpin.bench {
            fputs(String(format: "[planetas] textura %@: %.0f ms, %.1f MB (%.0f MB en total)\n", (file as NSString).lastPathComponent, (CACurrentMediaTime() - t0) * 1000,
                         Double(t.allocatedSize) / 1e6, Double(textures.values.reduce(0) { $0 + $1.allocatedSize }) / 1e6), stderr)
        }
        return (t, flags)
    }

    /// Dibuja los globos en el orden dado (como el Canvas: por sistema y órbita), con un draw por tramo de la misma textura.
    func encode(_ enc: MTLRenderCommandEncoder, viewport: SIMD2<Float>, items: [(tex: MTLTexture, inst: SpinInstance)]) {
        guard !items.isEmpty else { return }
        var insts = items.map(\.inst)
        guard let buf = device.makeBuffer(bytes: &insts, length: MemoryLayout<SpinInstance>.stride * insts.count) else { return }
        enc.setRenderPipelineState(pipeline)
        enc.setVertexBuffer(buf, offset: 0, index: 0)
        enc.setFragmentBuffer(buf, offset: 0, index: 0)
        enc.setFragmentSamplerState(sampler, index: 0)
        var start = 0
        while start < items.count {
            let tex = items[start].tex
            var end = start + 1
            while end < items.count && items[end].tex === tex { end += 1 }
            var view = SIMD4<Float>(viewport.x, viewport.y, Float(tex.width), Float(tex.height))   // SpinView
            enc.setVertexBytes(&view, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            enc.setFragmentBytes(&view, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: end - start, baseInstance: start)
            start = end
        }
    }

    /// Globo fijo para listas y paneles, igual al del mapa (el disco ocupa el 90 % del cuadro).
    func stillGlobe(biomeKey: String, size: Int) -> CGImage? {
        guard let (tex, flags) = size <= 256 ? load(biomeKey: biomeKey, small: true) : texture(biomeKey: biomeKey) else { return nil }
        let a = ColonySwfAssets.atmosphereRGB(for: biomeKey), half = Float(size) / 2, ring = PlanetSpin.ring(biomeKey)
        let radius = half * (ring > 0 ? 0.43 : 0.9)
        return renderImage(width: size, height: size, items: [(tex, SpinInstance(
            center: SIMD2(half, half), radius: radius, phase: PlanetSpin.face(biomeKey), atm: SIMD3(a.0, a.1, a.2), alpha: 1, flags: flags, reach: half / radius,
            glow: biomeKey.contains("radiat") ? 0.9 : 0, tilt: PlanetSpin.tilt(biomeKey), ring: ring))])
    }

    /// Render offscreen para la captura sin pantalla: imagen sRGB premultiplicada del tamaño en píxeles pedido.
    func renderImage(width w: Int, height h: Int, items: [(tex: MTLTexture, inst: SpinInstance)]) -> CGImage? {
        guard w > 0, h > 0 else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let tex = device.makeTexture(descriptor: d), let cb = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encode(enc, viewport: SIMD2(Float(w), Float(h)), items: items)
        enc.endEncoding()
        if d.storageMode == .managed, let blit = cb.makeBlitCommandEncoder() {
            blit.synchronize(resource: tex)
            blit.endEncoding()
        }
        cb.commit()
        cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Dibuja en el drawable de la vista; no presenta nada si los globos (y sus texturas) son los del cuadro anterior.
    func draw(in view: MTKView, items: [(tex: MTLTexture, inst: SpinInstance)], last: inout SpinFrame?) {
        let frame = SpinFrame(insts: items.map(\.inst), texs: items.map { ObjectIdentifier($0.tex) })
        if let last, last == frame { return }
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cb = queue.makeCommandBuffer(), let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        encode(enc, viewport: SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height)), items: items)
        enc.endEncoding()
        MainActor.assumeIsolated { cb.finish(drawable, in: view) }
        last = frame
    }

    /// MOO_SPIN_BENCH: costo medio por cuadro (CPU de armar y codificar, GPU del pase) en 240 cuadros a 60 fps simulados.
    func bench(_ label: String, width w: Int, height h: Int, build: (CFTimeInterval) -> [(tex: MTLTexture, inst: SpinInstance)]) {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = .private
        guard let tex = device.makeTexture(descriptor: d) else { return }
        var cpu: Double = 0, gpu: Double = 0, count = 0
        let t0 = CACurrentMediaTime()
        _ = build(t0)   // calentamiento: carga de texturas fuera de la medición
        for i in 0..<240 {
            let c0 = CACurrentMediaTime()
            let items = build(t0 + Double(i) / 60)
            count = items.count
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = tex
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            guard let cb = queue.makeCommandBuffer(), let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
            encode(enc, viewport: SIMD2(Float(w), Float(h)), items: items)
            enc.endEncoding()
            cb.commit()
            cpu += CACurrentMediaTime() - c0
            cb.waitUntilCompleted()
            gpu += cb.gpuEndTime - cb.gpuStartTime
        }
        fputs(String(format: "[planetas] bench %@: %d globos, %dx%d px, CPU %.3f ms, GPU %.3f ms por cuadro\n",
                     label, count, w, h, cpu / 240 * 1000, gpu / 240 * 1000), stderr)
    }
}

/// MTKView transparente que no recibe clics (los clics siguen yendo al mapa o a la pantalla de abajo).
final class PassiveSpinMTKView: MTKView {
    var onVisibilityChange: (() -> Void)?
    private(set) var detachedFromWindow = false
    private var seenWindow = false
    /// Options ▸ DISPLAY ▸ FRAME RATE CAP se reaplica al cambiar (el AA no aplica: los globos son Metal sin multimuestreo).
    nonisolated(unsafe) private var prefsObserver: NSObjectProtocol?

    func observeFrameRateCap() {
        guard prefsObserver == nil else { return }
        prefsObserver = NotificationCenter.default.addObserver(forName: MooPrefs.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.preferredFramesPerSecond != MooPrefs.frameRateCap else { return }
                self.preferredFramesPerSecond = MooPrefs.frameRateCap
            }
        }
    }

    deinit {
        if let o = prefsObserver { NotificationCenter.default.removeObserver(o) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layer?.isOpaque = false
        if window != nil {
            seenWindow = true
            detachedFromWindow = false
        } else if seenWindow {
            detachedFromWindow = true
        }
        onVisibilityChange?()
    }
    override func viewDidHide() {
        super.viewDidHide()
        onVisibilityChange?()
    }
    override func viewDidUnhide() {
        super.viewDidUnhide()
        onVisibilityChange?()
    }
}

@MainActor
private func makePassiveView(_ delegate: MTKViewDelegate) -> PassiveSpinMTKView {
    let v = PassiveSpinMTKView(frame: .zero, device: PlanetSpinRenderer.shared?.device)
    v.colorPixelFormat = .bgra8Unorm
    v.colorspace = CGColorSpace(name: CGColorSpace.sRGB)   // como la imagen fija (sRGB), no los valores crudos
    v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    v.preferredFramesPerSecond = MooPrefs.frameRateCap
    v.observeFrameRateCap()
    v.delegate = delegate
    return v
}

/// Con la rotación congelada no hay nada que animar: la vista deja su ciclo de 60 fps y solo dibuja cuando se le pide
/// (cambio de cámara, tamaño, datos o preferencias). Al pausar se pide un cuadro más, que deja los globos en la cara
/// fija (o limpia la capa si ya no hay globos).
@MainActor
final class SpinPause {
    private weak var view: PassiveSpinMTKView?
    private var respectMapCover: Bool
    private var subs: Set<AnyCancellable> = []
    private var lastState: (covered: Bool, frozen: Bool)?

    /// Cubierta si un menú opaco tapa el juego (`respectMapCover`), si una pantalla opaca cubre el menú, o si la vista está oculta/desmontada.
    var isCovered: Bool {
        if respectMapCover && PlanetSpin.covered { return true }
        if PlanetSpin.menuCovered { return true }
        guard let v = view else { return true }
        return v.detachedFromWindow || v.isHiddenOrHasHiddenAncestor
    }

    /// Vigila «Reducir animaciones» (UserDefaults), cobertura, visibilidad y los objetos cuyos cambios mueven o cambian los globos.
    init(view: PassiveSpinMTKView, respectMapCover: Bool = true, watching publishers: [ObservableObjectPublisher] = []) {
        self.view = view
        self.respectMapCover = respectMapCover
        view.onVisibilityChange = { [weak self] in
            self?.sync()
        }
        sync()
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.sync()
            }
            .store(in: &subs)
        NotificationCenter.default.publisher(for: PlanetSpin.coverChanged)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.sync()
            }
            .store(in: &subs)
        for p in publishers {
            // objectWillChange llega antes del cambio: el cuadro se dibuja en la siguiente pasada, ya con el valor nuevo
            p.sink { [weak self] _ in self?.redraw() }.store(in: &subs)
        }
    }

    func setRespectMapCover(_ value: Bool) {
        guard value != respectMapCover else { return }
        respectMapCover = value
        sync()
    }

    func sync() {
        guard let v = view else { return }
        let covered = isCovered
        let frozen = PlanetSpin.frozen
        let shouldPause = frozen || covered
        let stateChanged = lastState?.covered != covered || lastState?.frozen != frozen
        if !stateChanged && v.isPaused == shouldPause && v.enableSetNeedsDisplay == shouldPause { return }
        lastState = (covered, frozen)
        v.enableSetNeedsDisplay = shouldPause
        v.isPaused = shouldPause
        if frozen && !covered { v.needsDisplay = true }
        let label = respectMapCover ? "capa Metal" : "planeta de menú"
        fputs("[planetas] \(label) \(covered ? "en pausa (cubierta u oculta)" : frozen ? "en pausa (rotación congelada)" : "girando a 60 fps")\n", stderr)
    }

    /// Pide un cuadro si la vista está en pausa (si no, ya dibuja sola).
    func redraw() {
        guard let v = view, v.isPaused, !isCovered else { return }
        v.needsDisplay = true
    }
}

// MARK: - Planeta grande (ColonyScreen, PlanetInfoScreen y MenuSpaceBackdrop)

/// Planeta grande que rota: el disco ocupa el 90 % del cuadro y el resto es halo, igual que giantColonyPlanet.
/// Si el bioma no tiene ninguna textura, la imagen de planet_globes fija.
struct SpinningGiantPlanet: View {
    let biomeKey: String
    /// `true` para pantallas del juego (pausa con `mapaTapado`); `false` para el fondo propio del menú principal.
    var pauseWhenMapCovered: Bool = true

    var body: some View {
        if PlanetSpinRenderer.shared?.texture(biomeKey: biomeKey) != nil {
            // El resplandor de un planeta radiated necesita más lienzo que el disco: la vista se sale de su cuadro
            GeometryReader { geo in
                let k = PlanetSpin.canvas(biomeKey)
                let res: CGFloat = k > 2 ? 0.7 : 1   // con anillos la vista es enorme: se dibuja a menos puntos y se amplía, sin pasar de lo que da la textura
                GiantPlanetMetalView(biomeKey: biomeKey, pauseWhenMapCovered: pauseWhenMapCovered)
                    .frame(width: geo.size.width * k * res, height: geo.size.height * k * res)
                    .scaleEffect(1 / res)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
        } else if let img = ColonySwfAssets.shared.giantColonyPlanet(biomeKey: biomeKey) {
            Image(nsImage: img).resizable().interpolation(.high)
        }
    }
}

private struct GiantPlanetMetalView: NSViewRepresentable {
    let biomeKey: String
    let pauseWhenMapCovered: Bool

    func makeCoordinator() -> GiantPlanetCoordinator { GiantPlanetCoordinator() }

    func makeNSView(context: Context) -> PassiveSpinMTKView {
        context.coordinator.biomeKey = biomeKey
        let v = makePassiveView(context.coordinator)
        context.coordinator.pause = SpinPause(view: v, respectMapCover: pauseWhenMapCovered)
        return v
    }

    func updateNSView(_ view: PassiveSpinMTKView, context: Context) {
        context.coordinator.biomeKey = biomeKey
        context.coordinator.pause?.setRespectMapCover(pauseWhenMapCovered)
        context.coordinator.pause?.redraw()
    }

    static func dismantleNSView(_ nsView: PassiveSpinMTKView, coordinator: GiantPlanetCoordinator) {
        nsView.isPaused = true
        nsView.onVisibilityChange = nil
        coordinator.pause = nil
    }
}

final class GiantPlanetCoordinator: NSObject, MTKViewDelegate, OffscreenRenderable {
    var biomeKey = ""
    var pause: SpinPause?
    private let start = CACurrentMediaTime()   // cada vez que se abre, parte de la misma cara de antes
    private var last: SpinFrame?

    @MainActor
    private func items(width: Int, at now: CFTimeInterval = CACurrentMediaTime()) -> [(tex: MTLTexture, inst: SpinInstance)] {
        guard let (tex, flags) = PlanetSpinRenderer.shared?.texture(biomeKey: biomeKey) else { return [] }
        let a = ColonySwfAssets.atmosphereRGB(for: biomeKey.lowercased())
        let half = Float(width) / 2
        let glow = PlanetSpin.glow(biomeKey, at: now)
        let radius = half * 0.9 / Float(PlanetSpin.canvas(biomeKey))
        let inst = SpinInstance(center: SIMD2(half, half), radius: radius, phase: PlanetSpin.face(biomeKey) + PlanetSpin.phase(since: start, at: now),
                                atm: SIMD3(a.0, a.1, a.2), alpha: 1, flags: flags, reach: half / radius, glow: glow,
                                tilt: PlanetSpin.tilt(biomeKey), ring: PlanetSpin.ring(biomeKey))
        return [(tex, inst)]
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        last = nil
        MainActor.assumeIsolated { pause?.redraw() }   // en pausa y visible, el tamaño nuevo pide un cuadro
    }

    func draw(in view: MTKView) {
        MainActor.assumeIsolated {
            PlanetSpinRenderer.shared?.draw(in: view, items: items(width: Int(view.drawableSize.width)), last: &last)
        }
    }

    func renderOffscreen(_ view: MTKView, scale: CGFloat, colorSpace: CGColorSpace) -> CGImage? {
        MainActor.assumeIsolated {
            let w = Int((view.bounds.width * scale).rounded())
            if PlanetSpin.bench { PlanetSpinRenderer.shared?.bench("planeta grande", width: w, height: w) { items(width: w, at: $0) } }
            return PlanetSpinRenderer.shared?.renderImage(width: w, height: w, items: items(width: w))
        }
    }
}

// MARK: - Globos de la vista de sistema (encima de GalaxySystemOverlay, que sigue dibujando halo, órbitas y planetas sin explorar)

struct GalaxyPlanetsSpinOverlay: NSViewRepresentable {
    @ObservedObject var store: GameStore
    @ObservedObject var camera: GalaxyCamera

    func makeCoordinator() -> GalaxyPlanetsSpinCoordinator { GalaxyPlanetsSpinCoordinator(store: store, camera: camera) }

    func makeNSView(context: Context) -> PassiveSpinMTKView {
        let v = makePassiveView(context.coordinator)
        v.presentsWithTransaction = true   // MapLayerSync
        // En pausa, redibuja al mover la cámara o cambiar el snapshot, la pantalla o el tamaño
        context.coordinator.pause = SpinPause(view: v, watching: [store.objectWillChange, camera.objectWillChange])
        return v
    }

    func updateNSView(_ view: PassiveSpinMTKView, context: Context) {
        let c = context.coordinator
        c.pause?.redraw()
        c.sync.update(view, camera: camera, visible: c.pause?.isCovered == false)
    }

    static func dismantleNSView(_ nsView: PassiveSpinMTKView, coordinator: GalaxyPlanetsSpinCoordinator) {
        nsView.isPaused = true
        nsView.onVisibilityChange = nil
        coordinator.pause = nil
    }
}

final class GalaxyPlanetsSpinCoordinator: NSObject, MTKViewDelegate, OffscreenRenderable {
    private weak var store: GameStore?
    private weak var camera: GalaxyCamera?
    private var last: SpinFrame?
    var pause: SpinPause?
    @MainActor let sync = MapLayerSync()

    init(store: GameStore, camera: GalaxyCamera) {
        self.store = store
        self.camera = camera
    }

    /// Los mismos planetas, posiciones, radios y opacidad que GalaxySystemOverlay.drawPlanet, en píxeles.
    @MainActor
    private func items(size: CGSize, scale: CGFloat, at now: CFTimeInterval = CACurrentMediaTime()) -> [(tex: MTLTexture, inst: SpinInstance)] {
        guard let store, let camera, let renderer = PlanetSpinRenderer.shared, store.screen == .galaxy,
              let snap = store.snapshot, let map = snap.map else { return [] }
        let ui = GalaxyLayout.uiScale(for: size)
        let zEff = GalaxyLayout.zEff(zoom: camera.zoom, viewport: size)
        let pFade = GalaxyLayout.midBlend(zEff: zEff)
        guard GalaxyLayout.boundaryBlend(zEff: zEff) > 0.01, pFade > 0.01 else { return [] }
        let starById = Dictionary(snap.stars.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Sistemas en pantalla (mismo filtro que el Canvas), con su orden de dibujo
        var order: [Int: Int] = [:]
        for (i, sys) in map.systems.enumerated() {
            guard let star = starById[sys.starId] else { continue }
            let c = camera.worldToScreen(SIMD2<Float>(star.x, star.y))
            let rPx = CGFloat(max(sys.boundaryRadius, 0.85) * camera.zoom) + 120 * ui
            if c.x + rPx > 0, c.x - rPx < size.width, c.y + rPx > 0, c.y - rPx < size.height { order[sys.starId] = i }
        }
        let planets = map.planets.filter { order[$0.starId] != nil && $0.explored && !$0.isAsteroid && !$0.isAntaranRelic }
            .sorted { (order[$0.starId]!, $0.orbitDistance) < (order[$1.starId]!, $1.orbitDistance) }
        let phase = PlanetSpin.phase(since: PlanetSpin.appStart, at: now, degreesPerSecond: PlanetSpin.mapDegreesPerSecond)
        var out: [(tex: MTLTexture, inst: SpinInstance)] = []
        for planet in planets {
            guard let star = starById[planet.starId] else { continue }
            let sp = camera.worldToScreen(GalaxyLayout.planetPosition(planet, star: star))
            let r = GalaxyLayout.screenGlobeRadius(planet, zoom: camera.zoom, ui: ui)
            // El resplandor radiactivo llega proporcionalmente más lejos en los globos chicos, para verse en zoom medio
            let glow = PlanetSpin.glow(planet.biomeKey, at: now)
            let wide = r * 2.4 + 1   // lo más que llega un globo; la textura solo se carga si está a la vista
            guard sp.x + wide > 0, sp.x - wide < size.width, sp.y + wide > 0, sp.y - wide < size.height, let g = renderer.globe(planet) else { continue }
            let reach = glow > 0 ? 1.55 + 7 * ui / r : g.ring > 0 ? 2.32 : 1 / 0.9
            let edge = r * reach + 1
            guard sp.x + edge > 0, sp.x - edge < size.width, sp.y + edge > 0, sp.y - edge < size.height else { continue }
            out.append((g.tex, SpinInstance(center: SIMD2(Float(sp.x * scale), Float(sp.y * scale)), radius: Float(r * scale),
                                          phase: phase + g.face, atm: g.atm, alpha: pFade, flags: g.flags, reach: Float(reach), glow: glow,
                                          tilt: g.tilt, ring: g.ring)))
        }
        return out
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        last = nil
        MainActor.assumeIsolated { pause?.redraw() }   // en pausa y visible, el tamaño nuevo pide un cuadro
    }

    func draw(in view: MTKView) {
        MainActor.assumeIsolated {
            guard store?.mapaOculto != true, sync.shouldDraw(view, camera: camera) else { return }   // tapado por una batalla o un asalto
            let scale = view.bounds.width > 0 ? view.drawableSize.width / view.bounds.width : 1
            PlanetSpinRenderer.shared?.draw(in: view, items: items(size: view.bounds.size, scale: scale), last: &last)
        }
    }

    func renderOffscreen(_ view: MTKView, scale: CGFloat, colorSpace: CGColorSpace) -> CGImage? {
        MainActor.assumeIsolated {
            let w = Int((view.bounds.width * scale).rounded()), h = Int((view.bounds.height * scale).rounded())
            if PlanetSpin.bench {
                PlanetSpinRenderer.shared?.bench("vista de sistema", width: w, height: h) { items(size: view.bounds.size, scale: scale, at: $0) }
            }
            return PlanetSpinRenderer.shared?.renderImage(width: w, height: h, items: items(size: view.bounds.size, scale: scale))
        }
    }
}

/// MOO_GLOBES_SHEET=<salida.png>: dibuja todos los biomas a tamaño de mapa y de colonia, y sale sin abrir ventana.
enum PlanetSheet {
    @MainActor static func renderIfRequested() {
        guard let out = ProcessInfo.processInfo.environment["MOO_GLOBES_SHEET"], let r = PlanetSpinRenderer.shared else { return }
        let keys = "terran earth gaia tropical grassland ocean coral_world forest swamp dark_swamp mountainous cybernetic tundra desert arid barren cavernous toxic inferno volcanic radiated orion nazin gas_giant#1 gas_giant#2 gas_giant#3 gas_giant#4 gas_giant#5 gas_giant#6 gas_giant#7 gas_giant#8 gaia#4 gaia#5 gaia#6 gaia#7 terran#3 terran#4 terran#5 barren#3 barren#4 barren#5 dark_swamp#3 dark_swamp#4 dark_swamp#5 earth#3 tropical#3 grassland#3 ocean#3 coral_world#3 forest#3 swamp#3 mountainous#3 cybernetic#3 tundra#3 desert#3 arid#3 cavernous#3 toxic#3 inferno#3 volcanic#3 radiated#3 orion#3 nazin#3"
            .split(separator: " ").map { "biome_\($0)" }
        let cell = 300, cols = 7, rows = (keys.count + cols - 1) / cols
        guard let ctx = CGContext(data: nil, width: cell * cols, height: cell * rows, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
        ctx.setFillColor(CGColor(red: 0.03, green: 0.04, blue: 0.08, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: cell * cols, height: cell * rows))
        for (i, k) in keys.enumerated() {
            let x = i % cols * cell, y = (rows - 1 - i / cols) * cell
            if let g = r.stillGlobe(biomeKey: k, size: 230) { ctx.draw(g, in: CGRect(x: x + 4, y: y + 60, width: 230, height: 230)) }
            if let g = r.stillGlobe(biomeKey: k, size: 64) { ctx.draw(g, in: CGRect(x: x + 226, y: y + 20, width: 64, height: 64)) }
            if let g = r.stillGlobe(biomeKey: k, size: 30) { ctx.draw(g, in: CGRect(x: x + 180, y: y + 20, width: 30, height: 30)) }
        }
        guard let im = ctx.makeImage(), let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil) else { exit(1) }
        CGImageDestinationAddImage(d, im, nil)
        exit(CGImageDestinationFinalize(d) ? 0 : 1)
    }
}
