import simd

// MARK: - Shaders del campo de batalla
//
// Todo mezcla con «uno, uno menos alfa»: lo aditivo sale con alfa 0. Los colores van en espacio gamma, como en el original.

/// Datos comunes del cuadro. Mismo orden que `Scene` en Metal.
struct TacticalSceneU {
    var vp = matrix_identity_float4x4
    /// Columnas: derecha, arriba y adelante de la cámara, con la apertura en w (tangentes horizontal y vertical).
    var right = SIMD4<Float>(), up = SIMD4<Float>(), ahead = SIMD4<Float>()
    var eye = SIMD4<Float>()
    var lightDir = (SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>())
    var lightColor = (SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>())
    var ambient = SIMD4<Float>()
    /// Hora de batalla, hora real, y píxeles del destino.
    var time = SIMD4<Float>()
}

/// Una nave en pantalla. Mismo orden que `Ship` en Metal.
struct TacticalShipU {
    var m = matrix_identity_float4x4
    var decal = SIMD4<Float>(1, 0, 0, 0)
    /// Daño 0…1, entereza al deshacerse 1…0, opacidad y un número propio.
    var state = SIMD4<Float>(0, 1, 1, 0)
    /// Borde de color (señalada, elegida, objetivo) y su fuerza.
    var rim = SIMD4<Float>()
    /// Destello del salto, motores 0…1, estelas 0…1 y fila de su historia.
    var extra = SIMD4<Float>()
}

enum TacticalShaders {
    static let common = """
    #include <metal_stdlib>
    using namespace metal;
    struct Scene { float4x4 vp; float4 right, up, ahead, eye; float4 lightDir[4], lightColor[4]; float4 ambient, time; };
    struct Ship { float4x4 m; float4 decal, state, rim, extra; };
    struct Vtx { packed_float3 p; uint n; packed_float2 uv, uv2; uchar4 c; };
    struct Node { float4x4 m; float4 n[3]; };
    static float3 normalOf(uint q) {
        float2 e = unpack_snorm2x16_to_float(q); float3 n = float3(e, 1 - abs(e.x) - abs(e.y));
        if (n.z < 0) { n.xy = (1 - abs(n.yx)) * select(float2(-1), float2(1), n.xy >= 0); }
        return normalize(n);
    }
    // Dobla los claros por encima de 0,5 para que ni un casco blanco ni un planeta a pleno sol se quemen
    static float3 shoulder(float3 c) { float3 x = max(c - 0.5, 0.0); return min(max(c, 0.0), 0.5 + x / (1 + 2 * x)); }
    static float hash1(float n) { return fract(sin(n * 12.9898) * 43758.5453); }
    """

    // MARK: Naves

    static let ships = common + """
    constant int kind [[function_constant(0)]];
    constant bool fades [[function_constant(1)]];
    constant bool skinned [[function_constant(2)]];
    constant bool hullLike = kind == 0 || kind == 1 || kind == 2 || kind == 5;
    struct F { float4 pos [[position]]; float3 w, n; float2 uv, uv2; float4 c; uint ship [[flat]]; };
    struct Bone { uchar4 i, w; };

    vertex F shipV(uint vid [[vertex_id]], uint iid [[instance_id]], const device Vtx* v [[buffer(0)]], constant Scene& s [[buffer(1)]],
                   const device Ship* ships [[buffer(2)]], constant Node& node [[buffer(3)]],
                   const device Bone* bones [[buffer(4), function_constant(skinned)]], const device float4x4* pal [[buffer(5), function_constant(skinned)]]) {
        Vtx a = v[vid]; const device Ship& q = ships[iid];
        float3 n = normalOf(a.n); float4 p;
        if (skinned) {
            Bone b = bones[vid]; float4 w = float4(b.w) / 255.0; w /= max(w.x + w.y + w.z + w.w, 1e-4);
            float4x4 k = pal[b.i.x] * w.x + pal[b.i.y] * w.y + pal[b.i.z] * w.z + pal[b.i.w] * w.w;
            p = k * float4(float3(a.p), 1); n = (k * float4(n, 0)).xyz;
        } else { p = node.m * float4(float3(a.p), 1); n = node.n[0].xyz * n.x + node.n[1].xyz * n.y + node.n[2].xyz * n.z; }
        F o; float4 w = q.m * float4(p.xyz, 1);
        o.w = w.xyz; o.pos = s.vp * w; o.n = (q.m * float4(n, 0)).xyz;
        o.uv = float2(a.uv.x, 1 - a.uv.y); o.uv2 = float2(a.uv2.x, 1 - a.uv2.y); o.c = float4(a.c) / 255.0; o.ship = iid;
        return o;
    }

    fragment float4 shipF(F i [[stage_in]], constant Scene& sc [[buffer(1)]], const device Ship* ships [[buffer(2)]], constant float4* M [[buffer(3)]],
                          array<texture2d<float>, 8> t [[texture(0)]], texturecube<float> env [[texture(8)]], array<texture2d<float>, 4> x [[texture(9)]]) {
        constexpr sampler s(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
        const device Ship& q = ships[i.ship];
        float now = sc.time.x, seed = q.state.w;
        float2 st = float2(i.uv.x * M[17].x + M[17].z, 1 - ((1 - i.uv.y) * M[17].y + M[17].w));
        if (kind == 3) { float4 d = t[0].sample(s, i.uv) * M[0]; return float4(d.rgb * M[14].rgb * 2 * M[14].a * 2 * i.c.rgb * i.c.a * q.state.y * q.state.z, 0); }
        if (kind == 4) {   // balizas: un pulso corto sobre un fondo tenue
            float k = 0.35 + 1.6 * x[2].sample(s, float2(i.uv2.x + now * M[12].z * 0.12 + seed, 0.5)).r;
            return float4(2 * x[0].sample(s, i.uv2).rgb * M[14].rgb * t[0].sample(s, i.uv).rgb * k * M[12].w * q.state.y * q.state.z, 0);
        }
        if (kind == 8) {   // rayos antaranos: dos capas que corren a distinto ritmo
            float3 a = t[0].sample(s, float2(i.uv.x * M[17].x + now * M[17].z * 0.05 + seed, i.uv.y)).rgb, b = t[0].sample(s, float2(i.uv.x * M[17].y + now * M[17].w * 0.05, i.uv.y)).rgb;
            return float4((a + b) * M[14].rgb * i.c.rgb * i.c.a * q.state.y * q.state.z, 0);
        }
        if (kind == 9) {
            float2 u = float2(i.uv.x * M[1].x + M[1].z + now * M[17].z * 0.05, 1 - ((1 - i.uv.y) * M[1].y + M[1].w));
            float3 a = t[0].sample(s, u).rgb, b = t[0].sample(s, float2(u.x + now * M[17].z * M[17].w * 0.05, u.y)).rgb;
            return float4((i.c.rgb * M[14].rgb * a * M[17].x + 2 * M[14].rgb * b + a) * M[14].a * q.state.y * q.state.z, 0);
        }
        float4 dif = t[0].sample(s, st) * M[0];
        float3 N = normalize(i.n), V = normalize(sc.eye.xyz - i.w);
        // Base tangente por derivadas; v de Unity va hacia arriba
        float3 dx = dfdx(i.w), dy = dfdy(i.w); float2 ux = dfdx(i.uv), uy = dfdy(i.uv); ux.y = -ux.y; uy.y = -uy.y;
        float3 a = cross(dy, N), b = cross(N, dx); float3 T = a * ux.x + b * uy.x, B = a * ux.y + b * uy.y;
        float im = rsqrt(max(max(dot(T, T), dot(B, B)), 1e-20)); if (dot(cross(dx, dy), N) < 0) { im = -im; }
        float3 m = t[2].sample(s, i.uv).rgb * 2 - 1;
        float3 ill = t[1].sample(s, i.uv).rgb;
        float fade = 1;
        if (kind == 6 || kind == 7) {   // monstruos blandos
            float3 n = normalize(T * im * m.x + B * im * m.y + N * m.z); float nv = saturate(dot(n, V)), fr = 1 - nv;
            float3 L = -sc.lightDir[0].xyz, o; float al = 1;
            if (kind == 6) { o = dif.rgb * (0.35 + 0.8 * smoothstep(0.1, 0.7, dot(n, L) * 0.5 + 0.5)) + ill * M[12].x * (0.8 + 0.2 * sin(now * 1.5)) + M[14].rgb * pow(fr, 3.0) * 0.8; }
            else { al = saturate(M[0].a + pow(fr, 1.7)); o = dif.rgb * (0.4 + saturate(dot(n, L))); }
            o = shoulder(o); al *= q.state.z * smoothstep(0.0, 1.0, q.state.y);
            return float4(o * al, al);
        }
        float3 g = t[4].sample(s, i.uv).rgb;
        float4 det = t[6].sample(s, i.uv2 * M[8].x); float3 dn = t[7].sample(s, i.uv2 * M[8].x).rgb * 2 - 1;
        float3 dmg = x[3].sample(s, i.uv2 * M[18].w * 0.5).rgb;
        float edge = 0;
        if (fades && q.state.y < 1) {   // se deshace por la textura de detalle, con el borde encendido
            float k = 0.65 * det.g + 0.35 * dmg.b + 0.02, cut = q.state.y * 1.05;
            if (k > cut) { discard_fragment(); }
            edge = smoothstep(0.10, 0.0, cut - k) * smoothstep(1.0, 0.92, q.state.y); fade = smoothstep(0.0, 0.2, q.state.y);
        }
        m = normalize(mix(m, float3(m.xy * M[8].z + dn.xy, m.z * dn.z * max(M[8].z, 0.01)), kind == 0 ? g.b : 0.0));
        float3 n = normalize(T * im * m.x * M[8].w + B * im * m.y * M[8].w + N * m.z);
        float w = dot(t[5].sample(s, i.uv), q.decal) * M[5].x, cut = (1 - det.r) * M[8].y;
        float3 col = max(dif.rgb - cut * g.b, 0);
        col = mix(col, max((M[1] * q.decal.x + M[2] * q.decal.y + M[3] * q.decal.z + M[4] * q.decal.w).rgb - cut, 0), w);
        float3 sp = max(t[3].sample(s, i.uv).rgb - cut * g.b, 0) * (1 - ill.g); float gls = max(g.r - cut * g.b, 0.0) * (1 - ill.g);
        // Averías: la marca quemada oscurece y las grietas quedan al rojo
        float hurt = q.state.x, burnt = saturate(hurt * 1.6) * (1 - dmg.b);
        col *= 1 - 0.85 * burnt; sp *= 1 - burnt;
        float nv = saturate(dot(n, V)), fr = 1 - nv, F0 = 0.05 + 0.95 * mix(mix(1.0, fr, M[7].z), mix(fr, fr * fr * fr, M[7].z), M[7].z);
        sp = mix(sp, sp * M[5].y, w) * M[6].rgb * sqrt(F0 * M[7].x);
        float gm = 1 - (1 - gls) * (1 - gls), lod = mix(7 + gm - M[7].y * gm, (7 + gm - M[7].y * gm) * M[5].z, w), pw = exp2(clamp(8 - lod, 0.0, 11.0));
        float3 r = reflect(-V, n) * float3(1, 1, -1); float ex = clamp(M[7].w * g.g, 1.0, max(M[7].w, 1.0));
        float3 amb = env.sample(s, n * float3(1, 1, -1), level(5)).rgb * 0.75 + sc.ambient.rgb;
        float3 o = col * amb + env.sample(s, r, level(clamp(lod, 0.0, 5.0))).rgb * sp, lit = 0;
        for (int k = 0; k < 3; k++) {
            float3 L = -sc.lightDir[k].xyz, C = sc.lightColor[k].rgb; float nl = saturate(dot(n, L));
            lit += nl * C;
            o += pow(nl * col, ex) * C;
            o += 0.35 * pow(saturate(dot(n, normalize(V + L))), pw * ex) * ex * saturate(10 * nl) * sp * (pw * 0.159 + 0.318) * C;
        }
        float slow = 0.85 + 0.25 * sin(now * (2 + M[9].w * 5) + seed * 40), quick = 0.8 + 0.3 * sin(now * M[11].w * 2 + seed * 17);
        float3 glow = ill.r * M[9].rgb * 1.4 * slow * mix(0.75, 1.25, q.extra.y) + ill.g * M[10].rgb * t[6].sample(s, i.uv * M[12].y).b * M[12].z + ill.b * M[11].rgb * 1.3 * quick;
        float al = 1;
        if (kind == 0 && M[15].x > 0) {   // luz de agua de los Trilarian
            float c1 = x[1].sample(s, i.uv2 * M[15].y + now * M[15].z * 0.05).r, c2 = x[1].sample(s, i.uv2 * M[15].y * 0.7 - now * M[15].z * 0.035 + 0.4).r;
            o += col * c1 * c2 * M[15].x * 1.5;
        }
        if (kind == 1) {
            al = M[15].w * 0.8 + 0.1; float3 f = x[2].sample(s, i.uv2).r * M[16].rgb * M[15].x;
            o += x[1].sample(s, i.uv2 * M[15].y + now * M[15].z * 0.05).r * M[16].rgb * M[15].x * (f + 0.5) + f;
        }
        if (kind == 5) {   // cristal: destellos por dentro
            float2 u = i.uv * M[15].y; float d1 = x[1].sample(s, u + now * 0.01).r, d2 = x[1].sample(s, u + 0.3 - now * 0.013).g;
            float3 d = (d1 * d2 * 2 * M[15].x * M[15].x) * M[16].rgb * x[2].sample(s, i.uv).r;
            float3 c = dif.rgb * M[15].z * (1 - 0.8 * burnt) + env.sample(s, r, level(0)).rgb * M[13].w * M[13].rgb * saturate(d * M[15].z);
            o = c * (amb + lit) + saturate(d * M[15].w) + pow(saturate(dot(n, normalize(V - sc.lightDir[0].xyz))), 64.0) * sp * 0.5;
        }
        if (kind == 2) { al = 0.35; o += env.sample(s, r, level(0)).rgb * 0.4; }
        o += glow * M[12].x * 0.66 * (1 - 0.7 * smoothstep(0.6, 1.0, hurt) * step(0.35, hash1(floor(now * 9) + seed * 91)));
        o += (dmg.r + dmg.g * (0.5 + 0.5 * hash1(floor(now * 14) + seed * 53))) * M[18].rgb * smoothstep(0.1, 0.7, hurt) * 2.2;
        o += edge * M[18].rgb * 6;
        o += pow(fr, 2.5) * q.rim.rgb * q.rim.a;
        // Salto: el casco se vuelve pura luz (suma, sin tapar) y se apaga al estirarse
        float jump = q.extra.x; o = mix(o, float3(0.35, 0.65, 1.0) * (0.35 + 1.4 * fr * fr + dot(o, float3(0.5))), jump);
        o = shoulder(o);
        al *= fade * q.state.z;
        return float4(o * al, al * (1 - jump));
    }

    // MARK: Motores

    struct P { float4 pos [[position]]; float2 uv; float4 c; };
    vertex P puffV(uint vid [[vertex_id]], uint iid [[instance_id]], constant Scene& s [[buffer(1)]], const device Ship* ships [[buffer(2)]],
                   const device float4* table [[buffer(3)]], const device float4* curves [[buffer(4)]], constant uint& count [[buffer(5)]]) {
        const device Ship& q = ships[iid / count]; const device float4* e = table + (iid % count) * 5;
        float life = e[1].w, x = fract(s.time.x / life + e[0].w + q.state.w), k = x * 7; uint c = uint(e[2].w) * 8 + min(uint(k), 6u);
        float4 tint = mix(curves[c], curves[c + 1], k - floor(k)) * e[3];
        float on = e[4].x > 0.5 ? q.extra.y : mix(0.75, 1.0, q.extra.y);
        float4 w = q.m * float4(e[0].xyz + e[1].xyz * (x * life) / max(length(q.m[1].xyz), 0.01), 1);
        float size = e[2].x * mix(e[2].y, e[2].z, x) * (e[4].x > 0.5 ? 0.4 + 0.6 * on : 1.0);
        float2 d = float2(vid & 1, vid >> 1) - 0.5;
        // Un poco hacia la cámara: la tobera no corta su propio brillo
        float3 at = w.xyz + normalize(s.eye.xyz - w.xyz) * size * 0.15 + (s.right.xyz * d.x + s.up.xyz * d.y) * size;
        P o; o.pos = s.vp * float4(at, 1); o.uv = float2(d.x + 0.5, 0.5 - d.y);
        if (e[4].z > 0.5) { o.uv = (o.uv + float2(floor(e[4].y * 4), floor(x * 2))) / float2(4, 2); }
        o.c = float4(tint.rgb, tint.a * on * q.state.z * step(0.999, q.state.y));
        if (on <= 0.01) { o.pos = float4(0, 0, -1, 1); }
        return o;
    }
    fragment float4 puffAdd(P i [[stage_in]], texture2d<float> t [[texture(0)]]) {
        constexpr sampler s(filter::linear, mip_filter::linear); return float4(saturate(t.sample(s, i.uv).rgb * i.c.rgb * i.c.a), 0); }
    fragment float4 puffAlpha(P i [[stage_in]], texture2d<float> t [[texture(0)]]) {
        constexpr sampler s(filter::linear, mip_filter::linear); float4 c = t.sample(s, i.uv) * i.c; c = saturate(c); return float4(c.rgb * c.a, c.a); }

    // Estela: cinta que une las posiciones anteriores de la nave, de cara a la cámara.
    vertex P trailV(uint vid [[vertex_id]], uint iid [[instance_id]], constant Scene& s [[buffer(1)]], const device Ship* ships [[buffer(2)]],
                    const device float4* table [[buffer(3)]], const device float4* past [[buffer(4)]], constant float4& info [[buffer(5)]]) {
        uint per = uint(info.x), rows = uint(info.y); const device Ship& q = ships[iid / per]; const device float4* e = table + (iid % per) * 7;
        uint base = uint(q.extra.w) * rows, j = vid / 2; float scale = length(q.m[1].xyz);
        float3 at[2];
        for (uint k = 0; k < 2; k++) {
            float4 h = past[base + min(j + k, rows - 1)]; float c = cos(h.w), n = sin(h.w); float3 l = e[0].xyz * scale;
            at[k] = h.xyz + float3(l.x * c + l.z * n, l.y, l.z * c - l.x * n);
        }
        if (j == 0) { at[0] = (q.m * float4(e[0].xyz, 1)).xyz; }
        if (j + 1 >= rows) { float4 h = past[base + rows - 2]; float c = cos(h.w), n = sin(h.w); float3 l = e[0].xyz * scale; float3 b = h.xyz + float3(l.x * c + l.z * n, l.y, l.z * c - l.x * n); at[1] = at[0] * 2 - b; }
        // La primera muestra es la actual; las demás envejecen `info.z` cada una, menos lo ya corrido `info.w`
        float age = saturate(j == 0 ? 0.0 : (float(j - 1) * info.z + info.w) / max(e[0].w, 0.01));
        float3 dir = at[0] - at[1], side = cross(dir, s.eye.xyz - at[0]); float len = length(side); side = len > 1e-5 ? side / len : float3(0);
        float size = mix(e[1].x, e[1].y, age) * 0.5;
        P o; o.pos = s.vp * float4(at[0] + side * size * ((vid & 1) ? 1.0 : -1.0), 1); o.uv = float2(age, float(vid & 1));
        float k = age * 3.999; uint c = uint(k); o.c = mix(e[2 + c], e[min(3 + c, 6u)], k - floor(k));
        o.c.a *= 0.7 * q.extra.z * q.state.z * step(0.999, q.state.y) * (age >= 1 ? 0.0 : 1.0);
        return o;
    }
    """

    // MARK: Fondo

    static let backdrop = common + """
    struct Q { float4 pos [[position]]; float2 uv; };
    vertex Q fullV(uint vid [[vertex_id]]) { float2 p = float2((vid << 1) & 2, vid & 2); Q o; o.pos = float4(p * 2 - 1, 1, 1); o.uv = float2(p.x, 1 - p.y); return o; }
    static float3 rayOf(float2 uv, constant Scene& s) { return normalize(s.ahead.xyz + s.right.xyz * (uv.x * 2 - 1) * s.right.w + s.up.xyz * (1 - uv.y * 2) * s.up.w); }

    fragment float4 skyF(Q i [[stage_in]], constant Scene& s [[buffer(1)]], texture2d<float> t [[texture(0)]]) {
        constexpr sampler smp(filter::linear, address::clamp_to_edge);
        float3 d = rayOf(i.uv, s), a = abs(d); float2 q; float m;
        if (a.x >= a.y && a.x >= a.z) { m = a.x; q = float2(d.x > 0 ? d.z : -d.z, -d.y); }
        else if (a.y >= a.z) { m = a.y; q = float2(d.x, d.y > 0 ? -d.z : d.z); }
        else { m = a.z; q = float2(d.z > 0 ? -d.x : d.x, -d.y); }
        return float4(t.sample(smp, q / m * 0.5 + 0.5, level(0)).rgb, 1);
    }

    struct S { float4 pos [[position]]; float3 w, n; float2 uv; float4 c; };
    vertex S sceneryV(uint vid [[vertex_id]], const device Vtx* v [[buffer(0)]], constant Scene& s [[buffer(1)]], constant float4x4& m [[buffer(2)]]) {
        Vtx a = v[vid]; S o; o.w = (m * float4(float3(a.p), 1)).xyz; o.pos = s.vp * float4(o.w, 1); o.n = (m * float4(normalOf(a.n), 0)).xyz;
        o.uv = float2(a.uv.x, a.uv.y); o.c = float4(a.c) / 255.0; return o;
    }
    // m[0] tinte · m[1] escala y desfase de uv (con v hacia arriba) · m[2] tipo, factor, emisión, brillo · m[3] corrimiento de uv y tamaño del brillo
    fragment float4 sceneryF(S i [[stage_in]], constant Scene& s [[buffer(1)]], constant float4* m [[buffer(3)]], texture2d<float> t [[texture(0)]],
                             texture2d<float> bump [[texture(1)]], sampler smp [[sampler(0)]]) {
        float2 u = i.uv * m[1].xy + m[1].zw + m[3].xy * s.time.x; u.y = 1 - u.y;
        float4 c = t.sample(smp, u); int kind = int(m[2].x);
        if (kind == 0) { return float4(saturate(c.rgb * i.c.rgb * m[0].rgb) * saturate(i.c.a * m[0].a), 0); }
        if (kind == 1) { float a = saturate(c.a * i.c.a * m[0].a); return float4(saturate(c.rgb * i.c.rgb * m[0].rgb) * a, a); }
        if (kind == 2) {   // embudo del agujero negro
            float3 d = t.sample(smp, u * float2(1, 0.5) + 0.3).rgb;
            return float4(shoulder(1.4 * i.c.rgb * m[0].rgb * (c.rgb + d) * m[2].y) * saturate((i.c.r + i.c.g + i.c.b) * m[0].a), 0);
        }
        // Roca: luz de la escena y relieve
        float3 N = normalize(i.n), V = normalize(s.eye.xyz - i.w), col = c.rgb * m[0].rgb;
        float3 dx = dfdx(i.w), dy = dfdy(i.w); float2 ux = dfdx(i.uv), uy = dfdy(i.uv);
        float3 a = cross(dy, N), b = cross(N, dx), T = a * ux.x + b * uy.x, B = a * ux.y + b * uy.y; float im = rsqrt(max(max(dot(T, T), dot(B, B)), 1e-20));
        if (dot(cross(dx, dy), N) < 0) { im = -im; }
        float3 h = bump.sample(smp, u).rgb * 2 - 1, n = normalize((T * h.x + B * h.y) * im + N * h.z), o = col * (s.ambient.rgb + m[2].z);
        for (int k = 0; k < 3; k++) {
            float3 L = -s.lightDir[k].xyz; float nl = saturate(dot(n, L));
            o += (col * nl + m[4].rgb * pow(saturate(dot(n, normalize(L + V))), m[2].w) * c.g * nl) * s.lightColor[k].rgb;
        }
        return float4(shoulder(o), 1);
    }

    // Planeta: esfera exacta por píxel. g[0] centro y radio · g[1] aire · g[2] giro, inclinación, anillos
    vertex Q globeV(uint vid [[vertex_id]], constant Scene& s [[buffer(1)]], constant float4* g [[buffer(2)]]) {
        float3 z = normalize(g[0].xyz - s.eye.xyz), x = normalize(cross(z, float3(0, 1, 0.001))), y = cross(x, z);
        float dist = length(g[0].xyz - s.eye.xyz), r = g[0].w * (g[2].z > 0 ? 2.4 : 1.15), half_ = dist * tan(asin(min(r / dist, 0.98)));
        float2 d = float2(vid & 1, vid >> 1) * 2 - 1;
        Q o; o.pos = s.vp * float4(g[0].xyz + (x * d.x + y * d.y) * half_, 1); o.uv = o.pos.xy / o.pos.w * float2(0.5, -0.5) + 0.5; return o;
    }
    static float ringAt(float rho) {
        float a = smoothstep(1.24, 1.26, rho) * (1 - smoothstep(2.25, 2.27, rho)); if (a <= 0) { return 0; }
        float d = mix(0.16, 0.92, smoothstep(1.50, 1.56, rho)); d = mix(d, 0.10, smoothstep(1.94, 1.95, rho) * (1 - smoothstep(2.02, 2.03, rho)));
        return a * mix(d, 0.66, smoothstep(2.02, 2.03, rho)) * (0.8 + 0.25 * hash1(floor(rho * 90)));
    }
    struct G { float4 color [[color(0)]]; };
    fragment float4 globeF(Q i [[stage_in]], constant Scene& s [[buffer(1)]], constant float4* g [[buffer(2)]], texture2d<float> t [[texture(0)]]) {
        constexpr sampler smp(filter::linear, mip_filter::linear, s_address::repeat, t_address::clamp_to_edge, max_anisotropy(8));
        float2 uv = i.pos.xy / s.time.zw;
        float3 d = rayOf(uv, s), oc = s.eye.xyz - g[0].xyz; float R = g[0].w, b = dot(oc, d), c = dot(oc, oc) - R * R, h = b * b - c;
        float near = sqrt(max(dot(oc, oc) - b * b, 0.0)) / R;   // distancia del rayo al centro, en radios
        float ct = cos(g[2].y), sn = sin(g[2].y); float3x3 tilt = float3x3(float3(1, 0, 0), float3(0, ct, sn), float3(0, -sn, ct));
        float w = max(fwidth(near), 1e-5), cover = saturate((1 - near) / w + 0.5);
        float3 p = oc + d * (-b - sqrt(max(h, 0.0))), n = normalize(p), k = n * tilt;
        float lon = atan2(k.z, k.x) + g[2].x; float2 q = float2(lon / (2 * M_PI_F), 0.5 - asin(clamp(k.y, -1.0, 1.0)) / M_PI_F);
        float2 gx = dfdx(q), gy = dfdy(q); gx.x -= round(gx.x); gy.x -= round(gy.x);
        float3 col = t.sample(smp, q, gradient2d(gx, gy)).rgb, lit = s.ambient.rgb * 0.35; float side = 0;
        for (int j = 0; j < 4; j++) { float nl = dot(n, -s.lightDir[j].xyz); lit += pow(saturate(nl), 0.85) * s.lightColor[j].rgb * (j == 0 ? 0.7 : 0.35); if (j == 0) { side = nl; } }
        float rim = pow(1 - saturate(-dot(n, d)), 3.0);
        float3 body = shoulder(col * lit + g[1].rgb * rim * saturate(side * 1.3 + 0.3) * 0.7);
        float out = max(near - 1, 0.0); float halo = exp(-out * 34) * (1 - cover) * saturate(dot(normalize(oc - d * b), -s.lightDir[0].xyz) * 1.2 + 0.35) * 0.75 * smoothstep(0.14, 0.08, out);
        float4 o = float4(body * cover + g[1].rgb * halo, max(cover, halo * 0.6));
        if (g[2].z > 0) {
            float3 up = tilt * float3(0, 1, 0); float e = dot(d, up), l = -dot(oc, up) / (abs(e) < 1e-4 ? 1e-4 : e); float3 at = oc + d * l;
            float a = l > 0 ? ringAt(length(at) / R) : 0.0; if (g[2].z > 1.5) { a *= 0.25; }
            if (h > 0 && l > -b - sqrt(max(h, 0.0))) { a *= 1 - cover; }
            float along = dot(at, -s.lightDir[0].xyz); float shade = along < 0 ? smoothstep(0.96, 1.04, length(at + s.lightDir[0].xyz * along) / R) : 1.0;
            float3 tone = g[2].z > 1.5 ? float3(0.62, 0.72, 0.78) : float3(0.95, 0.86, 0.72);
            o = float4(tone * (0.06 + 0.9 * shade) * a, a) + o * (1 - a);
        }
        return o;
    }

    // Destello de la estrella: cuadros en pantalla. f[0] centro y medio tamaño · f[1] recuadro del atlas · f[2] color
    vertex S flareV(uint vid [[vertex_id]], uint iid [[instance_id]], constant float4* f [[buffer(0)]]) {
        constant float4* e = f + iid * 3; float2 d = float2(vid & 1, vid >> 1); S o; o.pos = float4(e[0].xy + (d * 2 - 1) * e[0].zw, 0, 1);
        o.uv = e[1].xy + float2(d.x, 1 - d.y) * e[1].zw; o.c = e[2]; o.w = 0; o.n = 0; return o;
    }
    fragment float4 flareF(S i [[stage_in]], texture2d<float> t [[texture(0)]]) { constexpr sampler s(filter::linear, mip_filter::linear); return float4(saturate(t.sample(s, i.uv).rgb * i.c.rgb) * i.c.a, 0); }

    // Polvo: motas fijas en el espacio que se repiten alrededor del centro de la vista.
    struct D { float4 pos [[position]]; float size [[point_size]]; float a; };
    vertex D dustV(uint vid [[vertex_id]], constant Scene& s [[buffer(1)]], constant float4& at [[buffer(2)]]) {
        float n = float(vid); float3 box = float3(at.w * 2, at.w * 0.7, at.w * 2), p = float3(hash1(n + 0.5), hash1(n + 71.3), hash1(n + 133.7)) * box;
        p.x += s.time.y * 0.12; p = fract((p - at.xyz) / box + 0.5) * box - box * 0.5 + at.xyz;
        float dist = distance(p, s.eye.xyz); D o; o.pos = s.vp * float4(p, 1);
        o.size = clamp(s.time.w * 0.045 / dist * (0.5 + hash1(n + 9.1)), 1.0, 6.0) ;
        o.a = (0.10 + 0.30 * hash1(n + 5.5)) * smoothstep(1.0, 5.0, dist) * smoothstep(1.0, 0.55, length((p - at.xyz) / box) * 2); return o;
    }
    fragment float4 dustF(D i [[stage_in]], float2 q [[point_coord]]) { return float4(float3(0.62, 0.74, 0.9) * i.a * smoothstep(0.5, 0.1, length(q - 0.5)), 0); }

    // MARK: Plano de batalla y marcas

    // Todo el plano en un solo cuadro. g[0] radio, paso, radios, puntos · g[1] color
    struct Gd { float4 pos [[position]]; float2 p; };
    vertex Gd gridV(uint vid [[vertex_id]], constant Scene& s [[buffer(1)]], constant float4* g [[buffer(2)]]) {
        float2 d = (float2(vid & 1, vid >> 1) * 2 - 1) * (g[0].x + 4); Gd o; o.p = d; o.pos = s.vp * float4(d.x, 0, d.y, 1); return o; }
    fragment float4 gridF(Gd i [[stage_in]], constant float4* g [[buffer(2)]]) {
        // Los anchos salen del gradiente en píxeles, así las rayas miden lo mismo de cerca y al fondo
        float r = max(length(i.p), 1e-3), R = g[0].x, a = 0; float2 px = dfdx(i.p), py = dfdy(i.p), nr = i.p / r, nt = float2(-nr.y, nr.x) / r;
        float w = max(length(float2(dot(nr, px), dot(nr, py))), 1e-5), wt = max(length(float2(dot(nt, px), dot(nt, py))), 1e-7);
        float q = abs(r - round(r / g[0].y) * g[0].y) / w;
        if (r < R - g[0].y * 0.3 && r > g[0].y * 0.5) { a = saturate(1.3 - q) * 0.11; }
        float th = atan2(i.p.y, i.p.x), n = g[0].z / (2 * M_PI_F), off = abs(th * n - round(th * n)) / n / wt;
        if (r < R && r > g[0].y) { a = max(a, saturate(1.3 - off) * 0.08); }
        // Borde punteado: si los puntos se juntan, quedan la mitad, la cuarta parte…
        float k = g[0].w / (2 * M_PI_F); k *= exp2(-ceil(max(log2(7 * k * wt), 0.0)));
        float along = abs(th * k - round(th * k)) / k; float2 e = float2(along / max(wt * 1.3, 0.16 / R), (r - R) / max(w * 1.3, 0.16));
        a = max(a, saturate(1.6 - length(e)) * 0.34);
        return float4(g[1].rgb * a, a);
    }

    struct Mk { packed_float3 p; float kind; packed_float2 q; packed_float2 dash; float4 c; };
    struct Ms { float4 pos [[position]]; float2 q; float2 dash; float4 c; float kind [[flat]]; };
    vertex Ms markV(uint vid [[vertex_id]], constant Mk* v [[buffer(0)]], constant Scene& s [[buffer(1)]]) {
        Mk a = v[vid]; Ms o; o.pos = s.vp * float4(float3(a.p), 1); o.q = a.q; o.dash = a.dash; o.c = a.c; o.kind = a.kind; return o; }
    fragment float4 markF(Ms i [[stage_in]]) {
        float a = i.c.a;
        if (i.kind > 1.5) { a *= smoothstep(1.0, 0.0, abs(i.q.y)) ; }                 // línea con borde suave
        else if (i.kind > 0.5) {                                                         // disco: q en radios, dash = grosor en radios y relleno
            float r = length(i.q), w = fwidth(r), line = saturate((i.dash.x * 0.5 - abs(r - 1 + i.dash.x * 0.5)) / w + 0.5);
            a *= max(line, r < 1 ? i.dash.y : 0.0); }
        if (i.kind > 2.5 && fract(i.q.x) > 0.54) { a = 0; }                             // trazos de 7 y huecos de 6
        return float4(i.c.rgb * a, a);
    }
    """

    // MARK: Brillo y salida

    static let post = common + """
    struct Q { float4 pos [[position]]; float2 uv; };
    vertex Q fullV(uint vid [[vertex_id]]) { float2 p = float2((vid << 1) & 2, vid & 2); Q o; o.pos = float4(p * 2 - 1, 0, 1); o.uv = float2(p.x, 1 - p.y); return o; }
    constexpr sampler smp(filter::linear, address::clamp_to_edge);
    fragment float4 brightF(Q i [[stage_in]], texture2d<float> t [[texture(0)]], constant float4& k [[buffer(0)]]) {
        float2 e = 1.0 / float2(t.get_width(), t.get_height()); float3 c = 0;
        for (int n = 0; n < 4; n++) { c += t.sample(smp, i.uv + (float2(n & 1, n >> 1) * 2 - 1) * e).rgb; }
        c *= 0.25; float m = max(c.r, max(c.g, c.b)); return float4(c * smoothstep(k.x, 1.0, m), 1);
    }
    fragment float4 downF(Q i [[stage_in]], texture2d<float> t [[texture(0)]]) {
        float2 e = 1.0 / float2(t.get_width(), t.get_height()); float3 c = t.sample(smp, i.uv).rgb * 4;
        for (int n = 0; n < 4; n++) { c += t.sample(smp, i.uv + (float2(n & 1, n >> 1) * 2 - 1) * e).rgb; } return float4(c / 8, 1);
    }
    fragment float4 upF(Q i [[stage_in]], texture2d<float> t [[texture(0)]]) {
        float2 e = 1.0 / float2(t.get_width(), t.get_height()); float3 c = 0;
        for (int n = 0; n < 4; n++) { c += t.sample(smp, i.uv + (float2(n & 1, n >> 1) * 2 - 1) * e * 0.5).rgb * 2; }
        for (int n = 0; n < 2; n++) { float s = n * 2 - 1; c += t.sample(smp, i.uv + float2(s, 0) * e).rgb + t.sample(smp, i.uv + float2(0, s) * e).rgb; }
        return float4(c / 12, 1);
    }
    fragment float4 finalF(Q i [[stage_in]], texture2d<float> t [[texture(0)]], texture2d<float> b [[texture(1)]], constant float4& k [[buffer(0)]]) {
        float3 c = t.sample(smp, i.uv).rgb, g = b.sample(smp, i.uv).rgb * k.y; c = c + g * (1 - c * 0.6);
        // Saturación y curvas de color del original (ajuste polinómico de sus 17 puntos)
        c = saturate(mix(float3(dot(c, float3(0.299, 0.587, 0.114))), c, 0.78));
        c = c * (float3(0.413, 0.594, 0.441) + c * (float3(4.161, 1.768, 1.841) + c * (float3(-6.432, -1.956, -1.542) + c * float3(2.861, 0.586, 0.263))));
        float2 d = i.uv - 0.5; c *= 1 - dot(d, d) * k.z;
        return float4(c + (hash1(dot(i.pos.xy, float2(0.7548, 0.5698))) - 0.5) / 255.0, 1);
    }
    """
}
