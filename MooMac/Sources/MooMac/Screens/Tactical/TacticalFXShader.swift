import Metal
import simd

// MARK: - Dibujo de los efectos
//
// Todas las mezclas del original caben en una sola: color + destino × (1 − tapa). Lo que se suma deja la tapa en 0. Por eso hay un solo
// fragmento y cuatro formas de poner vértices: cuadros de partícula, partículas con malla, mallas de nodo y cintas (rayos y estelas).
// La posición de cada partícula se calcula aquí a partir de su nacimiento.

struct FXView {
    var vp: simd_float4x4
    var eye: SIMD4<Float>          // w = tiempo
    var right, up, look: SIMD4<Float>
    var misc: SIMD4<Float>         // tangente del medio campo visual
}

/// Registro de nacimiento de una partícula; mismo layout que Particle en Metal (48 bytes).
struct FXParticle {
    var a: SIMD4<Float>            // posición y nacimiento
    var b: SIMD4<Float>            // velocidad y vida
    var color: SIMD4<UInt8>
    var size, rotation: Float
    var tag: UInt32                // nodo en los 12 bits bajos, ranura del emisor en el resto
}

struct FXSlot { var q: SIMD4<Float>, p: SIMD4<Float>, misc: SIMD4<Float> }
struct FXMeshInstance { var m: simd_float4x4, color: SIMD4<Float>, info: SIMD4<UInt32> }
/// Tramo de cinta: extremos con su media anchura, tangentes con su u, colores.
struct FXRibbon { var a, b, ta, tb, ca, cb: SIMD4<Float>, info: SIMD4<UInt32> }

let tacticalFXSource = """
#include <metal_stdlib>
using namespace metal;
constant int kind [[function_constant(0)]];
struct View { float4x4 vp; float4 eye, right, up, look, misc; };
struct Particle { float4 a, b; uint color; float size, rot; uint tag; };   // a = posición y nacimiento, b = velocidad y vida
struct Slot { float4 q, p, misc; };                                         // giro, lugar y factor, opacidad
struct Node { float4 sheet, phys; uint4 head, cur1, cur2, velC, velD, forC, forD; };
struct Mat { float4 tint, second, st, speed, rim, misc, extra; };
struct MeshI { float4x4 m; float4 color; uint4 info; };
struct Ribbon { float4 a, b, ta, tb, ca, cb; uint4 info; };
struct MV { packed_float3 p, n; packed_float2 uv; packed_float4 c; };
struct Out { float4 pos [[position]]; float2 uv; float4 color; float3 n, v; uint mat [[flat]]; float fade [[flat]]; };

static float3 spin(float4 q, float3 v) { float3 t = 2 * cross(q.xyz, v); return v + q.w * t + cross(q.xyz, t); }
static float rnd(uint s, uint k) { s = s * 747796405u + k * 2891336453u + 1u; s = ((s >> ((s >> 28) + 4)) ^ s) * 277803737u; return float((s >> 22) ^ (s & 1023u)) / 1023.0; }
static float cur(const device float *c, uint o, float t) { float x = saturate(t) * 11; uint i = min(uint(x), 10u); return mix(c[o + i], c[o + i + 1], x - float(i)); }
static float val(const device float *c, uint a, uint b, float t, float r) { float x = cur(c, a, t); return a == b ? x : mix(x, cur(c, b, t), r); }
static float4 shade(const device uchar4 *g, uint a, uint b, float t, float r) {
    float x = saturate(t) * 63; uint i = min(uint(x), 62u); float f = x - float(i);
    float4 p = mix(float4(g[a + i]), float4(g[a + i + 1]), f);
    if (a != b) { p = mix(p, mix(float4(g[b + i]), float4(g[b + i + 1]), f), r); }
    return p / 255;
}

struct State { float4 color; packed_float3 p; float size; packed_float3 v; float rot, u, fade; uint node, slot; };   // size 0 = no se ve

static State live(Particle a, const device Slot *slots, const device Node *nodes, const device float *c, const device uchar4 *g, float now) {
    State o;
    o.node = a.tag & 4095u; o.slot = a.tag >> 12;
    Slot s = slots[a.tag >> 12];
    const device Node &n = nodes[o.node];
    float age = now - a.a.w; uint f = n.head.x;
    o.u = age / max(a.b.w, 1e-4); o.fade = s.misc.x;
    uint seed = as_type<uint>(a.a.w) ^ (as_type<uint>(a.b.x) * 31u) ^ (as_type<uint>(a.size) * 131u) ^ (as_type<uint>(a.a.x) * 7u);
    float k = s.p.w; bool world = f & 1u;
    float3 p = a.a.xyz, v = a.b.xyz, extra = 0;
    if (f & 14u) {
        const int steps = 4; float dt = age / steps;
        float3 rf = float3(rnd(seed, 1), rnd(seed, 2), rnd(seed, 3)), rv = float3(rnd(seed, 4), rnd(seed, 5), rnd(seed, 6)); float rl = rnd(seed, 7);
        float brake = n.phys.w >= 1 ? 1.0 : 1.0 - pow(1.0 - n.phys.w, dt * 30.0);
        for (int i = 0; i < steps; i++) {
            float t = (float(i) + 0.5) / steps * o.u; extra = 0;
            if (f & 4u) { float3 w = float3(val(c, n.forC.x, n.forD.x, t, rf.x), val(c, n.forC.y, n.forD.y, t, rf.y), val(c, n.forC.z, n.forD.z, t, rf.z)) * k; v += (world && !(f & 64u) ? spin(s.q, w) : w) * dt; }
            if (f & 8u) { float3 w = float3(val(c, n.velC.x, n.velD.x, t, rv.x), val(c, n.velC.y, n.velD.y, t, rv.y), val(c, n.velC.z, n.velD.z, t, rv.z)) * k; extra = world && !(f & 128u) ? spin(s.q, w) : w; }
            if (f & 2u) { float lim = val(c, n.cur2.y, n.cur2.z, t, rl) * k, m = length(v); if (m > lim) { v *= 1.0 - (1.0 - lim / max(m, 1e-6)) * brake; } }
            p += (v + extra) * dt;
        }
    } else { p += v * age; }
    v += extra;
    if (!world) { p = s.p.xyz + spin(s.q, p); v = spin(s.q, v); }
    p.y -= 4.905 * n.phys.z * age * age; v.y -= 9.81 * n.phys.z * age;
    o.p = p; o.v = v;
    float r = rnd(seed, 8);
    o.size = a.size * (f & 512u ? val(c, n.cur1.y, n.cur1.z, o.u, r) : 1.0);
    o.color = unpack_unorm4x8_to_float(a.color) * (f & 256u ? shade(g, n.head.w, n.cur1.x, o.u, rnd(seed, 9)) : 1.0);
    if (age < 0 || age >= a.b.w || o.color.a * o.fade < 0.004) { o.size = 0; }
    o.rot = a.rot + (f & 16u ? val(c, n.cur1.w, n.cur2.x, o.u * 0.5, rnd(seed, 10)) * age * 0.01745329 : 0.0);
    return o;
}
/// Primera pasada: cada partícula se calcula una vez, y los vértices ya solo la leen.
vertex void fx_live(uint vid [[vertex_id]], const device Particle *parts [[buffer(0)]], constant View &u [[buffer(1)]], const device Slot *slots [[buffer(2)]],
                    const device Node *nodes [[buffer(3)]], const device float *c [[buffer(4)]], const device uchar4 *g [[buffer(5)]], device State *out [[buffer(7)]]) {
    out[vid] = live(parts[vid], slots, nodes, c, g, u.eye.w);
}
constant float2 corners[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };

vertex Out fx_quad(uint index [[vertex_id]], const device State *parts [[buffer(0)]], constant View &u [[buffer(1)]], const device Node *nodes [[buffer(3)]]) {
    Out o; uint vid = index & 3u; State s = parts[index >> 2];
    if (s.size <= 0) { o.pos = float4(0, 0, -1, 0); return o; }
    const device Node &n = nodes[s.node];
    float2 q = corners[vid]; float depth = max(dot(float3(s.p) - u.eye.xyz, u.look.xyz), 0.01);
    float h = min(s.size, n.sheet.w * 2 * depth * u.misc.x) * 0.5;
    float ca = cos(s.rot), sa = sin(s.rot); float3 ax, ay, at = s.p, nor = -u.look.xyz;
    if (n.head.y == 1u) {
        float2 d = float2(dot(float3(s.v), u.right.xyz), dot(float3(s.v), u.up.xyz)); float m = length(d);
        d = m > 1e-5 ? d / m : float2(1, 0);
        float l = (2 * h * n.phys.x + m * n.phys.y) * 0.5;
        ax = (u.right.xyz * d.x + u.up.xyz * d.y) * l; ay = (u.up.xyz * d.x - u.right.xyz * d.y) * h; at -= ax;
    } else if (n.head.y == 2u) { ax = float3(ca, 0, sa) * h; ay = float3(sa, 0, -ca) * h; nor = float3(0, 1, 0); }
    else { ax = (u.right.xyz * ca - u.up.xyz * sa) * h; ay = (u.right.xyz * sa + u.up.xyz * ca) * h; }
    float3 w = at + ax * q.x + ay * q.y;
    o.pos = u.vp * float4(w, 1); o.uv = q * 0.5 + 0.5;
    if (n.head.x & 32u) {
        float total = n.sheet.x * n.sheet.y, i = fmod(min(floor(s.u * total * n.sheet.z), total * n.sheet.z - 1), total);
        o.uv = (o.uv + float2(fmod(i, n.sheet.x), n.sheet.y - 1 - floor(i / n.sheet.x))) / n.sheet.xy;
    }
    o.color = s.color; o.n = nor; o.v = u.eye.xyz - w; o.mat = n.head.z; o.fade = s.fade;
    return o;
}

vertex Out fx_shard(uint vid [[vertex_id]], uint iid [[instance_id]], const device State *parts [[buffer(0)]], constant View &u [[buffer(1)]], const device Slot *slots [[buffer(2)]],
                    const device Node *nodes [[buffer(3)]], const device MV *mesh [[buffer(6)]]) {
    Out o; State s = parts[iid];
    if (s.size <= 0) { o.pos = float4(0, 0, -1, 0); return o; }
    MV m = mesh[vid]; float4 q = slots[s.slot].q; float ca = cos(s.rot), sa = sin(s.rot);
    float3 p = float3(m.p) * s.size, k = float3(m.n);
    p = float3(p.x * ca + p.y * sa, p.y * ca - p.x * sa, p.z); k = float3(k.x * ca + k.y * sa, k.y * ca - k.x * sa, k.z);
    float3 w = float3(s.p) + spin(q, p);
    o.pos = u.vp * float4(w, 1); o.uv = float2(m.uv); o.color = s.color * float4(m.c); o.n = spin(q, k); o.v = u.eye.xyz - w; o.mat = nodes[s.node].head.z; o.fade = s.fade;
    return o;
}

vertex Out fx_mesh(uint vid [[vertex_id]], uint iid [[instance_id]], const device MeshI *inst [[buffer(0)]], constant View &u [[buffer(1)]], const device MV *mesh [[buffer(6)]]) {
    Out o; const device MeshI &i = inst[iid]; MV m = mesh[vid];
    float4 w = i.m * float4(float3(m.p), 1);
    // Normal bajo una escala que no es pareja: cofactores de la matriz
    float3 a = i.m[0].xyz, b = i.m[1].xyz, c = i.m[2].xyz;
    o.pos = u.vp * w; o.uv = float2(m.uv); o.color = float4(m.c) * i.color; o.v = u.eye.xyz - w.xyz;
    o.n = (cross(b, c) * m.n[0] + cross(c, a) * m.n[1] + cross(a, b) * m.n[2]) * (dot(a, cross(b, c)) < 0 ? -1.0 : 1.0);
    o.n = o.n / max(length(o.n), 1e-12); o.mat = i.info.x; o.fade = as_type<float>(i.info.y);
    return o;
}

vertex Out fx_ribbon(uint vid [[vertex_id]], uint iid [[instance_id]], const device Ribbon *parts [[buffer(0)]], constant View &u [[buffer(1)]]) {
    Out o; const device Ribbon &r = parts[iid]; bool end = vid & 1u; float side = vid & 2u ? 1.0 : -1.0;
    float4 at = end ? r.b : r.a, t = end ? r.tb : r.ta;
    float3 s = cross(t.xyz, at.xyz - u.eye.xyz); s = s / max(length(s), 1e-6);
    float3 w = at.xyz + s * side * at.w;
    o.pos = u.vp * float4(w, 1); o.uv = float2(t.w, side * 0.5 + 0.5); o.color = end ? r.cb : r.ca; o.n = -u.look.xyz; o.v = u.eye.xyz - w; o.mat = r.info.x; o.fade = as_type<float>(r.info.y);
    return o;
}

fragment float4 fx_fragment(Out in [[stage_in]], constant View &u [[buffer(1)]], const device Mat *mats [[buffer(3)]], texture2d<float> tex [[texture(0)]], texture2d<float> aux [[texture(1)]]) {
    constexpr sampler wrap(filter::linear, mip_filter::linear, address::repeat), edge(filter::linear, mip_filter::linear, address::clamp_to_edge);
    const device Mat &m = mats[in.mat]; float time = u.eye.w;
    float2 uv = in.uv * m.st.xy + m.st.zw; float4 v = in.color;
    #define SAMPLE(T, P) (m.misc.w > 0 ? T.sample(edge, float2((P).x, 1 - (P).y)) : T.sample(wrap, float2((P).x, 1 - (P).y)))
    float3 N = normalize(in.n), V = normalize(in.v);
    switch (kind) {
    case 0: { float4 t = SAMPLE(tex, uv); return float4(saturate(t.rgb * v.rgb * m.tint.rgb) * saturate(v.a * m.tint.a) * in.fade, 0); }
    case 1: {
        float4 t = SAMPLE(tex, uv); float a = saturate(t.a * v.a * m.tint.a) * in.fade;
        if (m.extra.y > 0) { a *= aux.sample(wrap, float2(in.uv.x, 1 - in.uv.y) + m.speed.xy * time).r; }
        if (m.misc.z > 0) { a *= pow(abs(dot(N, V)), m.misc.z); }
        return float4(saturate(t.rgb * v.rgb * m.tint.rgb) * a, a);
    }
    case 2: { float4 t = SAMPLE(tex, uv); return float4(t.rgb * v.rgb * v.a, t.a * v.a * v.a) * in.fade; }
    case 3: { float4 t = SAMPLE(tex, uv); return float4(saturate(t.rgb * v.rgb * m.tint.rgb), saturate((1 - t.a) * v.a * m.tint.a)) * in.fade; }
    case 4: {
        float4 t = SAMPLE(tex, uv + float2(time / 20 * m.speed.x, 0)), t2 = SAMPLE(tex, uv + float2(time * m.speed.x * m.speed.y, 0));
        float4 c = saturate(v * m.tint * t * m.misc.y + 2 * m.tint * t2 + t);
        return float4(c.rgb * c.a * in.fade, 0);
    }
    case 5: {
        float d1 = aux.sample(wrap, in.uv + float2(time * m.speed.z, 0)).r, d2 = aux.sample(wrap, in.uv - float2(time * m.speed.z, 0)).r;
        uv += (d1 * d2 * 0.2 - 0.1) * m.speed.w;
        float4 t = tex.sample(wrap, float2(uv.x + time / 20 * m.speed.x, 1 - uv.y)), t2 = tex.sample(wrap, float2(uv.x + time * m.speed.x * m.speed.y, uv.y));
        float4 c = saturate((v * m.tint * t + 2 * m.second * t2 + m.tint * t) * m.misc.y);
        return float4(c.rgb * c.a * in.fade, 0);
    }
    case 6: {
        if (m.extra.y > 0) { uv.y += (aux.sample(wrap, in.uv + float2(0, time * 0.15)).r - 0.5) * 0.3; }
        float3 t = SAMPLE(tex, uv).rgb; float rim = pow(1 - abs(dot(N, V)), m.misc.z);
        float3 c = saturate((t * m.tint.rgb + m.rim.rgb * m.rim.a * rim) * v.rgb * m.extra.x * v.a);
        return float4(c * saturate((c.r + c.g + c.b) * 0.33) * in.fade, 0);
    }
    case 7: {
        float3 t = SAMPLE(tex, uv).rgb, L = normalize(float3(0.35, 0.75, 0.55));
        float3 c = t * m.tint.rgb * (0.3 + 0.95 * saturate(dot(N, L))) * v.rgb;
        if (m.extra.y > 0) { c += aux.sample(wrap, float2(uv.x, 1 - uv.y)).rgb * m.second.rgb * 0.8; }
        if (m.rim.a > 0) { c += m.rim.rgb * pow(1 - saturate(dot(N, V)), max(m.misc.z, 1.0)); }
        return float4(saturate(c), 1) * in.fade;
    }
    default: return 0;
    }
}
"""
