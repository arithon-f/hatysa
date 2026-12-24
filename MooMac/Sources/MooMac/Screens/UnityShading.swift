import AppKit
import Metal
import MetalKit
import SceneKit
import simd

/// Emulación en SceneKit de los shaders de Unity 5.2 que usan la GNN (y los líderes de la audiencia), a partir del GLSL
/// compilado que trae la instalación (pase ForwardBase/ForwardAdd de cada shader):
/// - `Moo/Characters/ToonShader_Ramp_Rim_SS_Reflection[_AO…]`: half-lambert con escalón (_Shading/_ShadingSoftness) o
///   rampa (_ShadingRamp) según el alfa de _MainTex, especular escalonado, rim, cubemap de reflejo (_Cube), AO y emisión;
/// - `Moo/Character Shader Transparent`: vidrio premultiplicado con especular cerrado y reflejo por fresnel;
/// - `Standard`: aproximado (difuso + especular normalizado), sin sondas de reflejo.
///
/// El proyecto del juego usa espacio de color Gamma (PlayerSettings.m_ActiveColorSpace = 0): Unity hace la cuenta sobre
/// los valores sRGB tal cual. Aquí las texturas se suben crudas (MTLTexture no sRGB), la cuenta se hace igual que en el
/// juego y el resultado se pasa a lineal al final, para que la codificación sRGB del framebuffer de SceneKit lo devuelva
/// intacto. Las luces van como uniformes en el mundo (Unity: _LightColor0 = color · intensidad, sin pasar a lineal).
enum UnityShading {
    /// Luz del prefab en el mundo de SceneKit (Z ya invertida por los extractores).
    struct Light {
        enum Kind { case directional, point, spot }
        let kind: Kind
        let color: SIMD3<Float>          // color · intensidad, en gamma
        let position: SIMD3<Float>
        let forward: SIMD3<Float>        // hacia donde alumbra
        let range: Float
        let spotAngle: Float             // grados, el cono completo
        let cullingMask: UInt32

        init(type: String, color: [CGFloat], intensity: CGFloat, range: CGFloat, spotAngle: CGFloat, cullingMask: Int,
             t: [Float], r: [Float]) {
            kind = type == "directional" ? .directional : type == "spot" ? .spot : .point
            self.color = SIMD3(Float(color[0]), Float(color[1]), Float(color[2])) * Float(intensity)
            position = SIMD3(t[0], t[1], t[2])
            // Las luces de SceneKit (y las de Unity ya convertidas) alumbran hacia −Z del nodo
            forward = simd_normalize(simd_quatf(ix: r[0], iy: r[1], iz: r[2], r: r[3]).act(SIMD3(0, 0, -1)))
            self.range = Float(range)
            self.spotAngle = Float(spotAngle)
            self.cullingMask = UInt32(truncatingIfNeeded: cullingMask)
        }
    }

    /// Propiedades guardadas del material (gnn.json / personaje.json: shaderPath, floats, colors, tex).
    struct Props {
        let shaderPath: String
        let floats: [String: Double]
        let colors: [String: [Double]]
        let tex: [String: String]          // propiedad → ruta relativa a `root`
        let mainScale: SIMD2<Float>
        let mainOffset: SIMD2<Float>
        func f(_ k: String, _ d: Double) -> Float { Float(floats[k] ?? d) }
        func c(_ k: String, _ d: Double = 1) -> SCNVector4 {
            let v = colors[k] ?? [d, d, d, 1]
            return SCNVector4(v[0], v[1], v[2], v.count > 3 ? v[3] : 1)
        }
    }

    /// Familias del toon del juego, por el GLSL de cada una (lo demás es igual: half-lambert con escalón o rampa, rim,
    /// especular escalonado, SSS, cubemap y AO):
    /// - reflection: ToonShader_Ramp_Rim_SS_Reflection[_AO|_AO_RimMask|_Meklar*|_CutOut]: el alfa de _MainTex elige rampa
    ///   (canal R) o escalón; brillo = Gloss(_Glossiness) y especular × Gloss × 0.035. RimMask: el rim se enmascara con
    ///   _RimMask en vez del color especular. Meklar*: solo cambia el emisivo animado (aquí, fijo);
    /// - ramp: ToonShader_Ramp_Rim_SS: sin reflejo; especular × Gloss × 0.05 y el rim por _RimTexMask;
    /// - feather: como reflection, pero mezcla con _ShadingRampFactor (no con el alfa) y descarta por _Cutoff;
    /// - old: OLD/ToonShader_Ramp_Rim_SS_OLD: rampa a color cuando el alfa es 0 y escalón cuando es 1 (al revés), brillo
    ///   _Glossiness tal cual y especular sin el factor Gloss; rim por _RimTexMask;
    /// - hue: ToonShader_3_Rim_SS_Hue[_OLD]: solo escalón, AO = clamp(_AO, _AmbOccFactor, 1) también sobre el difuso, rim sin
    ///   _RimAdd ni máscara. Los 7 materiales que lo usan traen _HueFactor = _HueFactor2 = 0, así que el desplazamiento de
    ///   tono (HSV) no aporta y no se emula. El _OLD usa el brillo tal cual; el nuevo, Gloss × 0.035.
    /// - cutout: Transparent/…_AO_CutOut (armadura Sakkra): solo escalón, con difuso, especular y rim al doble.
    enum ToonVariant { case reflection, ramp, feather, cutout, old, hue }

    static func toonVariant(_ shaderPath: String) -> ToonVariant {
        if shaderPath.contains("Hue") { return .hue }
        if shaderPath.contains("Feather") { return .feather }
        if shaderPath.contains("CutOut") { return .cutout }
        if shaderPath.contains("OLD") { return .old }
        if shaderPath.contains("Reflection") { return .reflection }
        return .ramp
    }

    /// Modulación del emisivo según el GLSL de cada variante (_Time.x = t/20, _Time.y = t, _Time.z = 2t):
    /// - noise: _EmissiveNoise(uv + (t/20·_Speed, 0)) × _EmissiveNoise(2·lo mismo) (base, ramp, feather, MeklarFace);
    /// - noiseAO: igual con uv × _EmissiveNoiseSize, más _EmissiveNoise(… + 0.5) × _EmissiveNoiseSecond (variantes _AO);
    /// - meklarBody: como noise sobre el segundo juego de UV × 5 (aquí, el primero: SceneKit no lo trae a este material);
    /// - meklarLights: parpadeo clamp(floor(sin(t + fase)·1.5), 0.5, 1) + (sin(4t) + 1)·0.1, sin textura de ruido.
    enum EmissiveKind { case noise, noiseAO, meklarBody, meklarLights }

    static func emissiveKind(_ shaderPath: String) -> EmissiveKind {
        if shaderPath.contains("MeklarLights") { return .meklarLights }
        if shaderPath.contains("MeklarBody") { return .meklarBody }
        if shaderPath.contains("_AO") && !shaderPath.contains("Meklar") { return .noiseAO }
        return .noise
    }

    /// Exponente de Unity para _Glossiness (Gloss_ del GLSL)
    static func unityGloss(_ g: Float) -> Float {
        let h = g * 0.5
        return (pow(h + 1, 27.1) / 145_000 + h * 11) * 4
    }

    /// true si el shader se emula aquí.
    static func handles(_ shaderPath: String?) -> Bool {
        guard let s = shaderPath else { return false }
        return s.contains("ToonShader") || s == "Moo/Character Shader Transparent" || s == "Standard"
    }

    // MARK: Texturas crudas (valores gamma tal cual)

    static let device = MTLCreateSystemDefaultDevice()
    private static let lock = NSLock()

    /// Caché de texturas con límite de costo en bytes (MTLTexture.allocatedSize), expulsando la menos reciente. La escena
    /// activa no depende de ella: cada material retiene sus texturas, así que expulsar una solo suelta lo que ya nadie usa.
    /// Antes retenía sin límite las de todas las razas visitadas (≈160 MiB entre las 15). MOO_TEXTURA_CACHE_MB cambia el tope.
    private static let cacheBudget: Int = {
        let mb = ProcessInfo.processInfo.environment["MOO_TEXTURA_CACHE_MB"].flatMap { Int($0) } ?? 48
        return max(1, mb) * 1_048_576
    }()
    private static var cache: [String: (tex: MTLTexture, cost: Int, tick: Int)] = [:]
    private static var cacheBytes = 0
    private static var cacheTick = 0

    private static func cached(_ key: String, _ make: () -> MTLTexture?) -> MTLTexture? {
        lock.lock(); defer { lock.unlock() }
        cacheTick += 1
        if var e = cache[key] { e.tick = cacheTick; cache[key] = e; return e.tex }
        guard let t = make() else { return nil }
        let cost = t.allocatedSize
        cache[key] = (t, cost, cacheTick)
        cacheBytes += cost
        // Expulsa las menos recientes hasta caber (la recién creada se conserva aunque sola pase el tope)
        while cacheBytes > cacheBudget, cache.count > 1,
              let old = cache.min(by: { $0.value.tick < $1.value.tick }), old.key != key {
            cacheBytes -= old.value.cost
            cache[old.key] = nil
        }
        if verboseCache {
            fputs("[texturas] caché \(cache.count) texturas, \(String(format: "%.1f", Double(cacheBytes) / 1_048_576)) MiB (tope \(cacheBudget / 1_048_576) MiB)\n", stderr)
        }
        return t
    }
    /// Al cerrar una pantalla con varios personajes: suelta las texturas guardadas y devuelve a macOS la memoria ya liberada.
    static func release() {
        lock.withLock { cache = [:]; cacheBytes = 0 }
        malloc_zone_pressure_relief(nil, 0)
    }

    private static let verboseCache = ProcessInfo.processInfo.environment["MOO_TEXTURA_LOG"] == "1"

    /// Para pruebas: bytes y número de texturas que retiene la caché.
    static var cacheStats: (count: Int, bytes: Int) { lock.lock(); defer { lock.unlock() }; return (cache.count, cacheBytes) }

    static func texture(_ url: URL) -> MTLTexture? {
        cached(url.path) {
            guard let device else { return nil }
            return try? MTKTextureLoader(device: device).newTexture(URL: url, options: [
                .SRGB: false, .generateMipmaps: true, .textureStorageMode: MTLStorageMode.private.rawValue,
            ])
        }
    }

    /// Cubemap desde la tira vertical de 6 caras de extraer_personajes.export_cubemap.
    static func cube(_ url: URL) -> MTLTexture? {
        cached(url.path) {
            guard let device, let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil), img.height == img.width * 6 else { return nil }
            let w = img.width
            var px = [UInt8](repeating: 0, count: w * w * 6 * 4)
            guard let ctx = CGContext(data: &px, width: w, height: w * 6, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: w * 6))
            let d = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: .rgba8Unorm, size: w, mipmapped: true)
            guard let tex = device.makeTexture(descriptor: d) else { return nil }
            for face in 0..<6 {
                px.withUnsafeBytes { b in
                    tex.replace(region: MTLRegionMake2D(0, 0, w, w), mipmapLevel: 0, slice: face,
                                withBytes: b.baseAddress! + face * w * w * 4, bytesPerRow: w * 4, bytesPerImage: w * w * 4)
                }
            }
            if let q = device.makeCommandQueue(), let cb = q.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
                blit.generateMipmaps(for: tex)
                blit.endEncoding()
                cb.commit()
                cb.waitUntilCompleted()
            }
            return tex
        }
    }

    private static func solid(_ v: UInt8, cube: Bool = false) -> MTLTexture? {
        cached("solid\(v)\(cube)") {
            guard let device else { return nil }
            let d = cube ? MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: .rgba8Unorm, size: 1, mipmapped: false)
                         : MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
            guard let t = device.makeTexture(descriptor: d) else { return nil }
            let px: [UInt8] = [v, v, v, 255]
            for s in 0..<(cube ? 6 : 1) {
                t.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, slice: s, withBytes: px, bytesPerRow: 4, bytesPerImage: 4)
            }
            return t
        }
    }

    // MARK: Luces como uniformes

    /// Hasta 4 luces por píxel (calidad Ultra del juego: pixelLightCount 4), filtradas por la capa.
    /// Columna 0: la direccional más brillante (pase ForwardBase); si no hay, queda vacía. Las demás, pases ForwardAdd.
    /// usL<i>P = (posición o dirección hacia la luz, tipo: 0 nada, 1 direccional, 2 puntual, 3 foco)
    /// usL<i>C = (color · intensidad, alcance); usL<i>S = (eje del foco, tan(ángulo / 2)). Van como float4 sueltos.
    static func lightUniforms(_ lights: [Light], layer: Int) -> [(String, SIMD4<Float>)] {
        let mine = lights.filter { layer < 32 && $0.cullingMask & (1 << UInt32(layer)) != 0 }
        func brillo(_ l: Light) -> Float { simd_dot(l.color, SIMD3(0.3, 0.59, 0.11)) }
        let main = mine.indices.filter { mine[$0].kind == .directional }.max { brillo(mine[$0]) < brillo(mine[$1]) }
        var slots: [Light?] = [main.map { mine[$0] }]
        slots += mine.indices.filter { $0 != main }.map { mine[$0] }.sorted { brillo($0) > brillo($1) }.prefix(3).map { $0 }
        var out: [(String, SIMD4<Float>)] = []
        for i in 0..<4 {
            let l = i < slots.count ? slots[i] : nil
            var p = SIMD4<Float>(0, 0, 0, 0), c = p, s = p
            if let l {
                switch l.kind {
                case .directional: p = SIMD4(-l.forward, 1)
                case .point: p = SIMD4(l.position, 2)
                case .spot: p = SIMD4(l.position, 3)
                }
                c = SIMD4(l.color, l.range)
                s = SIMD4(l.forward, tan(l.spotAngle * .pi / 360))
            }
            out += [("usL\(i)P", p), ("usL\(i)C", c), ("usL\(i)S", s)]
        }
        return out
    }

    // MARK: Materiales

    /// Material emulado, o nil si el shader no se emula (el llamador sigue con su camino de siempre).
    /// `normal` es la imagen o la textura del normal map ya reconstruida (SceneKit la aplica a _surface.normal).
    static func material(name: String, props p: Props, root: URL, normal: Any?, lights: [Light], layer: Int,
                         ambient: SIMD3<Float>) -> SCNMaterial? {
        guard handles(p.shaderPath) else { return nil }
        func t(_ k: String) -> MTLTexture? { p.tex[k].flatMap { texture(root.appendingPathComponent($0)) } }
        func cubeTex() -> MTLTexture? { p.tex["_Cube"].flatMap { cube(root.appendingPathComponent($0)) } ?? solid(0, cube: true) }

        let mat = SCNMaterial()
        mat.name = name
        mat.lightingModel = .lambert   // solo para que SceneKit aplique el normal map a _surface.normal
        if let normal { mat.normal.contents = normal }
        mat.diffuse.contents = t("_MainTex") ?? solid(255)
        var st = SCNMatrix4Identity
        st.m11 = CGFloat(p.mainScale.x); st.m22 = CGFloat(p.mainScale.y)
        st.m41 = CGFloat(p.mainOffset.x); st.m42 = CGFloat(1 - p.mainScale.y - p.mainOffset.y)
        for prop in [mat.diffuse, mat.normal] {
            prop.wrapS = .repeat
            prop.wrapT = .repeat
            prop.mipFilter = .linear
            prop.contentsTransform = st
        }
        for (k, v) in lightUniforms(lights, layer: layer) {
            mat.setValue(NSValue(scnVector4: SCNVector4(CGFloat(v.x), CGFloat(v.y), CGFloat(v.z), CGFloat(v.w))), forKey: k)
        }
        mat.setValue(NSValue(scnVector4: SCNVector4(CGFloat(ambient.x), CGFloat(ambient.y), CGFloat(ambient.z), 0)), forKey: "usAmbient")
        func tex(_ key: String, _ m: MTLTexture?) { mat.setValue(SCNMaterialProperty(contents: m as Any), forKey: key) }
        func v4(_ key: String, _ a: Float, _ b: Float, _ c: Float, _ d: Float) {
            mat.setValue(NSValue(scnVector4: SCNVector4(CGFloat(a), CGFloat(b), CGFloat(c), CGFloat(d))), forKey: key)
        }
        func col(_ key: String, _ prop: String) { mat.setValue(NSValue(scnVector4: p.c(prop)), forKey: key) }

        if p.shaderPath.contains("ToonShader") {
            let v = toonVariant(p.shaderPath)
            let ao = p.shaderPath.contains("_AO") || v == .hue
            let refl = v == .reflection || v == .feather || v == .cutout   // las demás no tienen cubemap: sus _Reflection* quedan de otro shader
            tex("usRamp", t("_ShadingRamp") ?? solid(255))
            tex("usSpec", t("_SpecMap") ?? solid(255))
            tex("usAO", ao ? (t(v == .hue ? "_AO" : "_AmbientOcclusion") ?? solid(255)) : solid(255))
            tex("usReflMask", t("_ReflectionMask") ?? solid(255))
            tex("usEmis", v == .hue ? solid(0) : (t("_EmissiveMap") ?? solid(0)))
            tex("usSSS", t("_SubSurfaceMask") ?? solid(0))
            tex("usCube", refl ? cubeTex() : solid(0, cube: true))
            // Máscara del rim: _RimMask (variante RimMask) o _RimTexMask (ramp, old); blanca si no la hay
            tex("usRimMask", t(p.shaderPath.contains("RimMask") ? "_RimMask" : "_RimTexMask") ?? solid(255))
            col("usColor", "_Color"); col("usReflColor", "_ReflectionColor")
            // Ruido del emisivo (_EmissiveNoise): sus parámetros van en los alfas libres de los colores
            // (usEmisColor.a = _Speed, usRimColor.a = _EmissiveNoiseSize, usSSSColor.a = _EmissiveNoiseSecond)
            tex("usNoise", t("_EmissiveNoise") ?? solid(255))
            let ec = p.c("_EmissiveColor"), rc = p.c("_RimColor"), ssc = p.c("_SubSurfaceColor")
            v4("usEmisColor", Float(ec.x), Float(ec.y), Float(ec.z), p.f("_Speed", 1))
            v4("usRimColor", Float(rc.x), Float(rc.y), Float(rc.z), p.f("_EmissiveNoiseSize", 1))
            v4("usSSSColor", Float(ssc.x), Float(ssc.y), Float(ssc.z), p.f("_EmissiveNoiseSecond", 0))
            // Brillo y factor del especular ya resueltos por variante: usF1.z = exponente, usSpecColor.a = multiplicador
            let g = p.f("_Glossiness", 1)
            let gloss = v == .old || (v == .hue && p.shaderPath.contains("OLD")) ? g : unityGloss(g)
            let specMul: Float = v == .old || (v == .hue && p.shaderPath.contains("OLD")) ? 1 : gloss * (v == .ramp ? 0.05 : v == .cutout ? 0.07 : 0.035)
            let sc = p.c("_SpecularColor")
            v4("usSpecColor", Float(sc.x), Float(sc.y), Float(sc.z), specMul)
            let df2: Float = v == .old || v == .hue ? 1 : p.f("_DiffuseFactor2", 1)
            v4("usF0", p.f("_Shading", 0.5), p.f("_ShadingSoftness", 0), p.f("_DiffuseFactor", 1), df2)
            v4("usF1", p.f("_Lighting", 0.5), p.f("_ShadingSpecularSoftness", 0), gloss, p.f("_SpecularFactor", 1))
            let rimAdd: Float = v == .hue ? 0 : p.f("_RimAdd", 0)
            v4("usF2", p.f("_RimShade", 0.5), p.f("_RimSoftness", 0.5), p.f("_RimPower", 5),
               p.f("_RimFactor", 0.25) * (v == .cutout ? 2 : 1))
            v4("usF3", rimAdd, v == .hue ? 0 : p.f("_RimSpecularMask", 0),
               refl ? p.f("_ReflectionFactor", 0) : 0, refl ? p.f("_DarknessReflection", 0) : 0)
            v4("usF4", refl ? p.f("_ReflectionBlur", 0) : 0, refl ? p.f("_ReflectionGlossMask", 0) : 0,
               v == .hue ? 1 : ao ? p.f("_AOIntensity", 1) : 1, v == .hue ? p.f("_AmbOccFactor", 0) : ao ? p.f("_AOFactor", 0) : 0)
            v4("usF5", v == .hue ? 0 : p.f("_EmissiveFactor", 1), p.f("_SubSurfaceFactor", 1), 0, 0)
            mat.blendMode = .replace   // opaco: el alfa de _MainTex elige escalón o rampa, no es transparencia
            var frag = toonFragment(v, rimMask: p.shaderPath.contains("RimMask"),
                                    rampFactor: v == .feather ? p.f("_ShadingRampFactor", 0) : 0,
                                    emissive: emissiveKind(p.shaderPath))
            if v == .cutout || v == .feather {
                frag = frag.replacingOccurrences(of: "float4 mainC = _surface.diffuse;",
                                                 with: "float4 mainC = _surface.diffuse;\nif (mainC.a < 0.5) discard_fragment();")
            }
            mat.shaderModifiers = [.fragment: frag]
        } else if p.shaderPath == "Moo/Character Shader Transparent" {
            tex("usCube", cubeTex())
            col("usColor", "_Color"); col("usSpecColor", "_SpecColor"); col("usReflColor", "_ReflectivityColor")
            v4("usF0", p.f("_DiffusePower", 32), p.f("_SpecularIntensity", 1), p.f("_Glossiness", 32), p.f("_Reflectivity", 1))
            v4("usF1", p.f("_RimPower", 3), p.f("_Roughness", 0.5), p.f("_RoughnessIntensity", 1), p.f("_BumpDepth", 1))
            // Blend One OneMinusSrcAlpha en gamma: el fondo se multiplica por (1 − a) en gamma, o sea por (1 − a)^2.2 en lineal
            mat.blendMode = .alpha
            mat.writesToDepthBuffer = false
            mat.isDoubleSided = false
            mat.shaderModifiers = [.fragment: glassFragment]
        } else {
            col("usColor", "_Color")
            v4("usF0", p.f("_Metallic", 0), p.f("_Glossiness", 0.5), 0, 0)
            mat.blendMode = .replace
            mat.shaderModifiers = [.fragment: standardFragment]
        }
        return mat
    }

    // MARK: Shaders (Metal)

    /// Bucle de luces común: deja en L la dirección hacia la luz (vista) y en att la atenuación de Unity
    /// (_LightTextureB0 ≈ 1 / (1 + 25·(d/r)²), que cae a 0 en el alcance; cookie de foco por defecto, suave en el borde).
    private static let lightLoopHead = """
        float4 lp = i == 0 ? usL0P : i == 1 ? usL1P : i == 2 ? usL2P : usL3P;
        if (lp.w < 0.5) continue;
        float4 lc = i == 0 ? usL0C : i == 1 ? usL1C : i == 2 ? usL2C : usL3C;
        float3 L; float att = 1.0;
        if (lp.w < 1.5) {
            L = normalize((scn_frame.viewTransform * float4(lp.xyz, 0.0)).xyz);
        } else {
            float3 lv = (scn_frame.viewTransform * float4(lp.xyz, 1.0)).xyz;
            float3 dl = lv - P;
            L = normalize(dl);
            float vs = length(scn_frame.viewTransform[0].xyz);   // la cámara de varios líderes viene escalada (×11.56)
            float s = dot(dl, dl) / max(lc.w * lc.w * vs * vs, 1e-8);
            att = saturate((1.0 - s) * 5.0) / (1.0 + 25.0 * s);
            if (lp.w > 2.5) {
                float4 spt = i == 0 ? usL0S : i == 1 ? usL1S : i == 2 ? usL2S : usL3S;
                float3 fw = normalize((scn_frame.viewTransform * float4(spt.xyz, 0.0)).xyz);
                float3 q = P - lv;
                float z = dot(q, fw);
                float rr = length(q - z * fw) / max(z * spt.w, 1e-4);
                att *= (z > 0.0) ? (1.0 - smoothstep(0.5, 1.0, rr)) : 0.0;
            }
        }
        """

    /// Gamma (resultado de Unity, recortado a [0, 1] como en el framebuffer LDR) → lineal para SceneKit.
    private static let toLinear = """
        col = saturate(col);
        col = select(pow((col + 0.055) / 1.055, 2.4), col / 12.92, col <= 0.04045);
        """

    /// Fragment del toon por variante (ver ToonVariant). Las diferencias van como texto fijo, no como uniformes: un float4
    /// más deja el material magenta (límite de búferes de Metal), y así cada variante compila una sola vez.
    private static func toonFragment(_ v: ToonVariant, rimMask: Bool, rampFactor: Float, emissive: EmissiveKind) -> String {
        // Peso de la rampa frente al escalón y luz difusa (sh3, a color solo en old)
        let shade: String
        switch v {
        case .reflection, .ramp:
            shade = "float sh = mix(stepS * usF0.w, usRamp.sample(usS, float2(hl, hl)).r * usF0.z, mainC.a); float3 sh3 = float3(sh);"
        case .feather:
            shade = "float sh = mix(stepS * usF0.w, usRamp.sample(usS, float2(hl, hl)).r * usF0.z, \(String(format: "%.4f", rampFactor))); float3 sh3 = float3(sh);"
        case .cutout:
            shade = "float sh = stepS; float3 sh3 = float3(sh * 2.0);"
        case .old:
            shade = "float3 sh3 = mix(usRamp.sample(usS, float2(hl, hl)).rgb * usF0.z, float3(stepS), mainC.a); float sh = sh3.x;"
        case .hue:
            shade = "float sh = stepS; float3 sh3 = float3(sh);"
        }
        // Rim: máscara especular (RimMask: _RimMask.r) y, en ramp/old, _RimTexMask después
        let rimSpec = rimMask ? "rimC = mix(rimC, rimC * usRimMask.sample(usS, uv).r, usF3.y);"
                              : "rimC = mix(rimC, rimC * specS.rgb, usF3.y);"
        let rimTex = v == .ramp || v == .old ? "rimC *= usRimMask.sample(usS, uv).rgb;" : ""
        // AO: saturate((AO + factor) · intensidad) en las _AO; clamp(AO, _AmbOccFactor, 1) en hue, que además lo aplica
        // dos veces al difuso
        let aoExpr = v == .hue ? "clamp(usAO.sample(usS, uv).r, usF4.w, 1.0)" : "saturate((usAO.sample(usS, uv).r + usF4.w) * usF4.z)"
        let difAO = v == .hue ? " * ao" : ""
        let emis: String
        switch emissive {
        case .noise, .meklarBody:
            let k = emissive == .meklarBody ? " * 5.0" : ""
            emis = "float2 au = uv\(k) + float2(scn_frame.time * 0.05 * usEmisColor.a, 0.0); "
                + "float3 nz = usNoise.sample(usS, au).rgb * usNoise.sample(usS, au * 2.0).rgb;"
        case .noiseAO:
            emis = "float2 au = uv * usRimColor.a + float2(scn_frame.time * 0.05 * usEmisColor.a, 0.0); "
                + "float3 nz = usNoise.sample(usS, au).rgb * usNoise.sample(usS, au * 2.0).rgb "
                + "+ usNoise.sample(usS, au + 0.5).rgb * usSSSColor.a;"
        case .meklarLights:
            emis = "float3 nz = float3(clamp(floor(sin(scn_frame.time + P.z * 5.0) * 1.5), 0.5, 1.0) + (sin(scn_frame.time * 4.0) + 1.0) * 0.1);"
        }
        return toonTemplate
            .replacingOccurrences(of: "EMIS_NOISE", with: emis)
            .replacingOccurrences(of: "SHADE_EXPR", with: shade)
            .replacingOccurrences(of: "RIM_SPEC", with: rimSpec)
            .replacingOccurrences(of: "RIM_TEX", with: rimTex)
            .replacingOccurrences(of: "AO_EXPR", with: aoExpr)
            .replacingOccurrences(of: "DIF_AO", with: difAO)
    }

    private static let toonTemplate = """
        #pragma arguments
        texture2d<float> usRamp;
        texture2d<float> usSpec;
        texture2d<float> usAO;
        texture2d<float> usReflMask;
        texture2d<float> usEmis;
        texture2d<float> usSSS;
        texturecube<float> usCube;
        texture2d<float> usRimMask;
        texture2d<float> usNoise;
        float4 usL0P;
        float4 usL0C;
        float4 usL0S;
        float4 usL1P;
        float4 usL1C;
        float4 usL1S;
        float4 usL2P;
        float4 usL2C;
        float4 usL2S;
        float4 usL3P;
        float4 usL3C;
        float4 usL3S;
        float4 usAmbient;
        float4 usColor;
        float4 usSpecColor;
        float4 usRimColor;
        float4 usReflColor;
        float4 usEmisColor;
        float4 usSSSColor;
        float4 usF0;
        float4 usF1;
        float4 usF2;
        float4 usF3;
        float4 usF4;
        float4 usF5;
        #pragma body
        constexpr sampler usS(filter::linear, mip_filter::linear, address::repeat);
        float2 uv = _surface.diffuseTexcoord;
        float4 mainC = _surface.diffuse;
        float3 N = normalize(_surface.normal);
        float3 V = normalize(_surface.view);
        float3 P = _surface.position;
        float4 specS = usSpec.sample(usS, uv) * float4(usSpecColor.rgb, 1.0);   // .a lleva el multiplicador del especular
        float3 alb = mainC.rgb * usColor.rgb;
        float3 Rw = (scn_frame.inverseViewTransform * float4(reflect(-V, N), 0.0)).xyz;
        float lod = mix(usF4.x, usF4.x * specS.a, usF4.y);
        float3 cube = usCube.sample(usS, float3(Rw.x, Rw.y, -Rw.z), level(lod)).rgb * usReflColor.rgb * usReflMask.sample(usS, uv).rgb;
        float3 bAlb = alb + cube * usF3.z;
        float rimT = 1.0 - saturate(dot(V, N));
        float3 rimC = mix(alb, usColor.rgb, usF3.x) * pow(step(usF2.x, rimT) * saturate((rimT - usF2.x) / max(usF2.y, 1e-4)), usF2.z)
            * usRimColor.rgb * usF2.w;
        RIM_SPEC
        RIM_TEX
        float gloss = usF1.z;
        float ao = AO_EXPR;
        float sssM = usSSS.sample(usS, uv).r;
        float3 col = bAlb * usAmbient.rgb;
        for (int i = 0; i < 4; i++) {
        \(lightLoopHead)
            float hl = dot(N, L) * 0.5 + 0.5;
            float stepS = step(usF0.x, hl) * saturate((hl - usF0.x) / max(usF0.y, 1e-4));
            SHADE_EXPR
            float spw = pow(max(dot(N, normalize(L + V)), 1e-5), max(gloss * specS.a, 1e-4));
            float spS = step(usF1.x, spw) * saturate((spw - usF1.x) / max(usF1.y, 1e-4));
            float3 rimL = rimC * (sh + usF3.x * 0.25) * lc.rgb * 0.5;
            float ssT = saturate(dot(V, -L)) * (1.0 - sh);
            float3 sss = clamp(sssM * usSSSColor.rgb * saturate(ssT * (ssT - 0.5) * 2.0), 0.0, 10.0) * usF5.y;
            col += (lc.rgb * bAlb * sh3 * att DIF_AO + lc.rgb * specS.rgb * (spS * usF1.w * att * usSpecColor.a) + rimL + sss) * ao;
        }
        EMIS_NOISE
        col += usEmis.sample(usS, uv).rgb * nz * usF5.x * usEmisColor.rgb + cube * usF3.w;
        // Niebla lineal de Unity (unity_FogParams) si la sala la fija: usF5.zw = (inicio, fin), usAmbient.w = color 0xRRGGBB.
        // Va en componentes libres porque un float4 más pasa el límite de 31 búferes de Metal y SceneKit no dibuja el material.
        if (usF5.w > 0.0) {
            uint fc = uint(usAmbient.w);
            float3 fogC = float3((fc >> 16) & 255u, (fc >> 8) & 255u, fc & 255u) / 255.0;
            col = mix(fogC, col, saturate((usF5.w + _surface.position.z) / max(usF5.w - usF5.z, 1e-4)));
        }
        \(toLinear)
        _output.color = float4(col, 1.0);
        """

    private static let glassFragment = """
        #pragma arguments
        texturecube<float> usCube;
        float4 usL0P;
        float4 usL0C;
        float4 usL0S;
        float4 usL1P;
        float4 usL1C;
        float4 usL1S;
        float4 usL2P;
        float4 usL2C;
        float4 usL2S;
        float4 usL3P;
        float4 usL3C;
        float4 usL3S;
        float4 usAmbient;
        float4 usColor;
        float4 usSpecColor;
        float4 usReflColor;
        float4 usF0;
        float4 usF1;
        #pragma body
        constexpr sampler usS(filter::linear, mip_filter::linear, address::repeat);
        float3 N = normalize(_surface.normal);
        float3 V = normalize(_surface.view);
        float3 P = _surface.position;
        float3 alb = 0.5 * usColor.rgb * usF0.x;
        float rimT = 1.0 - saturate(dot(V, N));
        float3 col = alb * usAmbient.rgb;
        for (int i = 0; i < 4; i++) {
        \(lightLoopHead)
            float spw = pow(max(dot(N, normalize(L + V)), 1e-5), usF0.z * 128.0) * usF0.y;
            col += (alb * lc.rgb * max(0.0, dot(N, L)) + lc.rgb * usSpecColor.rgb * spw) * att;
        }
        float3 Rw = (scn_frame.inverseViewTransform * float4(reflect(-V, N), 0.0)).xyz;
        float3 cube = usCube.sample(usS, float3(Rw.x, Rw.y, -Rw.z)).rgb;
        col += pow(rimT, usF1.y * 4.0) * usF1.y * usF1.z * usReflColor.rgb
             + cube * usF0.w * usReflColor.rgb * pow(rimT * usF0.w, usF1.x) * max(1.0, usF1.x);
        \(toLinear)
        float a = 1.0 - pow(1.0 - saturate(usColor.a), 2.2);
        _output.color = float4(col, a);
        """

    private static let standardFragment = """
        #pragma arguments
        float4 usL0P;
        float4 usL0C;
        float4 usL0S;
        float4 usL1P;
        float4 usL1C;
        float4 usL1S;
        float4 usL2P;
        float4 usL2C;
        float4 usL2S;
        float4 usL3P;
        float4 usL3C;
        float4 usL3S;
        float4 usAmbient;
        float4 usColor;
        float4 usF0;
        #pragma body
        float3 N = normalize(_surface.normal);
        float3 V = normalize(_surface.view);
        float3 P = _surface.position;
        float3 alb = _surface.diffuse.rgb * usColor.rgb;
        float metal = usF0.x;
        float3 specC = mix(float3(0.2209), alb, metal);
        float3 difC = alb * (1.0 - 0.7791 * metal - 0.2209);
        float n = exp2(10.0 * usF0.y + 1.0);
        float3 col = difC * usAmbient.rgb;
        for (int i = 0; i < 4; i++) {
        \(lightLoopHead)
            float ndl = max(0.0, dot(N, L));
            float spw = (n + 2.0) / 8.0 * pow(max(dot(N, normalize(L + V)), 1e-5), n);
            col += (difC + specC * spw) * lc.rgb * (ndl * att);
        }
        \(toLinear)
        _output.color = float4(col, 1.0);
        """
}
