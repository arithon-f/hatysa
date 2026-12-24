import AppKit
import SwiftUI

/// Fast cached loader for MOO2016 visual assets:
/// - Loose PNGs directly from the installed game's `StreamingAssets/` (2,491 icons/portraits/ships/structures/techs)
/// - Extracted Unity textures & pre-baked 3D planet globes from `~/Builds/MOO2016/extracted/assets/`
final class AssetCatalog: @unchecked Sendable {
    static let shared = AssetCatalog()

    private let streamingAssetsRoot = MooPaths.streamingAssets
    private let extractedAssetsRoot = MooPaths.extracted + "/assets"

    private let cache = NSCache<NSString, NSImage>()
    private var modAssetRoots: [String] = []
    private var lowerPathIndex: [String: String] = [:]
    private var indexed = false
    private let lock = NSLock()

    private init() {
        cache.countLimit = 800
    }

    /// Configures active mod folders (in load order; later entries override earlier ones and base StreamingAssets).
    func setModAssetRoots(_ folders: [String]) {
        let normalized = folders
            .map { folder -> String in
                var trimmed = folder.trimmingCharacters(in: .whitespacesAndNewlines)
                while trimmed.hasSuffix("/") && trimmed.count > 1 {
                    trimmed.removeLast()
                }
                return trimmed
            }
            .filter { !$0.isEmpty }

        lock.lock()
        defer { lock.unlock() }
        guard normalized != modAssetRoots else { return }
        modAssetRoots = normalized
        cache.removeAllObjects()
        indexed = false
        lowerPathIndex = [:]
    }

    /// Loads any relative asset path from active mod folders first, then StreamingAssets (e.g. "assets/structures/star_base.png").
    /// `styled: false`: siempre el ícono del juego, aunque la interfaz use el estilo «Plates» (etiquetas del mapa).
    func image(relativePath: String?, styled wanted: Bool = true) -> NSImage? {
        guard var rel = relativePath?.trimmingCharacters(in: .whitespacesAndNewlines), !rel.isEmpty else {
            return nil
        }
        if rel.hasPrefix("/") { rel.removeFirst() }
        if wanted, MooStyle.on, let img = styled(rel, { self.original(rel) }) { return img }
        return original(rel)
    }

    /// Versión del estilo «Plates» de un ícono (PlateStyle.swift); lo que no tiene versión se recuerda para no volver a mirarlo.
    func styled(_ name: String, _ original: () -> NSImage?) -> NSImage? {
        let key = "pl:\(name)" as NSString
        if let hit = cache.object(forKey: key) { return hit === Self.none ? nil : hit }
        let img = MooStyle.icon(name, original)
        cache.setObject(img ?? Self.none, forKey: key)
        return img
    }
    private static let none = NSImage()

    private func original(_ rel: String) -> NSImage? {
        let key = "sa:\(rel)" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        lock.lock()
        let roots = modAssetRoots
        lock.unlock()

        for modRoot in roots.reversed() {
            let modPath = modRoot + "/" + rel
            if let img = loadDiskImage(modPath) {
                cache.setObject(img, forKey: key)
                return img
            }
        }

        let direct = streamingAssetsRoot + "/" + rel
        if let img = loadDiskImage(direct) {
            cache.setObject(img, forKey: key)
            return img
        }

        // Fallback: try lowercase index (handles casing differences like AntiGravityHarness.png vs antigravityharness.png)
        ensureIndex()
        let lowerRel = rel.lowercased()
        let fileOnly = (rel as NSString).lastPathComponent.lowercased()
        lock.lock()
        let resolvedRel = lowerPathIndex[lowerRel]
        // Entre razas no: a la que le falta un logo le tocaba el de otra (razas de mods)
        let resolvedFile = resolvedRel == nil && !lowerRel.hasPrefix("assets/races/") ? lowerPathIndex["file:" + fileOnly] : nil
        lock.unlock()

        if let resolved = resolvedRel, let img = loadDiskImage(resolved) {
            cache.setObject(img, forKey: key)
            return img
        }
        // Carguero con colonos de una raza de un mod: no trae su variante (ship_freighter_<raza>.png), va el carguero solo
        if let r = rel.range(of: #"ship_freighter_\w+"#, options: .regularExpression) {
            return image(relativePath: rel.replacingCharacters(in: r, with: "ship_freighter"))
        }
        // Try filename-only fallback for modded paths
        if let resolved = resolvedFile, let img = loadDiskImage(resolved) {
            cache.setObject(img, forKey: key)
            return img
        }
        return nil
    }

    /// Imagen por ruta absoluta, con caché.
    func image(absolutePath path: String) -> NSImage? {
        let key = "abs:\(path)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let img = loadDiskImage(path) else { return nil }
        cache.setObject(img, forKey: key)
        return img
    }

    /// Bitmap embebido en un SWF de la interfaz, extraído a ~/Builds/MOO2016/extracted/swf/<swf>/<id>.png
    func swf(_ swf: String, _ id: Int) -> NSImage? {
        if MooStyle.on, let img = styled("\(swf):\(id)", { self.original(swf, id) }) { return img }
        return original(swf, id)
    }

    private func original(_ swf: String, _ id: Int) -> NSImage? {
        let key = "swf:\(swf):\(id)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let base = MooPaths.extracted + "/swf/\(swf)/\(id)"
        guard let img = loadDiskImage(base + ".png") ?? loadDiskImage(base + ".jpg") else { return nil }
        cache.setObject(img, forKey: key)
        return img
    }

    /// Encuadre de un personaje de mod, si su carpeta lo trae: `encuadre.json` con [acercamiento, altura].
    static func modFraming(_ folder: String) -> (CGFloat, CGFloat)? {
        guard let d = FileManager.default.contents(atPath: MooPaths.extracted + "/\(folder)/encuadre.json"),
              let v = try? JSONDecoder().decode([CGFloat].self, from: d), v.count == 2 else { return nil }
        return (v[0], v[1])
    }

    func raceLogo(folder: String) -> NSImage? {
        image(relativePath: "assets/races/\(folder)/logo_big.png")
            ?? image(relativePath: "assets/races/\(folder)/logo.png")
            ?? image(relativePath: "assets/races/UNKNOWN/logo.png")
    }

    func racePortrait(folder: String) -> NSImage? {
        image(relativePath: "assets/races/\(folder)/thumbnail_big.png")
            ?? image(relativePath: "assets/races/\(folder)/thumbnail.png")
            ?? raceLogo(folder: folder)
    }

    func planetGlobe(biomeKey: String) -> NSImage? {
        // 0. Textura libre, la misma del mapa y de la colonia (litGlobe lleva su propia caché: hay un globo por planeta)
        if let img = ColonySwfAssets.shared.litGlobe(biomeKey: biomeKey, size: 256) { return img }

        let norm = biomeKey.lowercased().prefix { $0 != "#" }   // sin el id del planeta (PlanetSpin.skin)
        let key = "globe:\(norm)" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let globesDir = extractedAssetsRoot + "/planet_globes"
        // 1. Exact biome key match
        let direct = globesDir + "/\(norm).png"
        if let img = loadDiskImage(direct) {
            cache.setObject(img, forKey: key)
            return img
        }

        // 2. Keyword match (handles 5X custom biomes like biome_uber_inferno, biome_super_terran, etc.)
        let mappings: [(String, String)] = [
            ("gaia", "biome_gaia"),
            ("orion", "biome_orion"),
            ("earth", "biome_earth"),
            ("terran", "biome_terran"),
            ("ocean", "biome_ocean"),
            ("grass", "biome_grassland"),
            ("tropic", "biome_tropical"),
            ("swamp", "biome_swamp"),
            ("cavern", "biome_cavernous"),
            ("tundra", "biome_tundra"),
            ("arid", "biome_arid"),
            ("desert", "biome_desert"),
            ("barren", "biome_barren"),
            ("toxic", "biome_toxic"),
            ("radiat", "biome_radiated"),
            ("volcan", "biome_volcanic"),
            ("inferno", "biome_inferno"),
            ("gas", "biome_gas_giant"),
            ("asteroid", "biome_asteroid"),
        ]
        for (kw, target) in mappings {
            if norm.contains(kw), let img = loadDiskImage(globesDir + "/\(target).png") {
                cache.setObject(img, forKey: key)
                return img
            }
        }

        if let fallback = loadDiskImage(globesDir + "/default.png") {
            cache.setObject(fallback, forKey: key)
            return fallback
        }
        return nil
    }

    private func loadDiskImage(_ path: String) -> NSImage? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return NSImage(contentsOfFile: path)
    }

    private func ensureIndex() {
        lock.lock()
        defer { lock.unlock() }
        guard !indexed else { return }
        indexed = true

        let fm = FileManager.default
        let assetsDir = streamingAssetsRoot + "/assets"
        if let en = fm.enumerator(atPath: assetsDir) {
            while let rel = en.nextObject() as? String {
                guard rel.lowercased().hasSuffix(".png") else { continue }
                let full = assetsDir + "/" + rel
                let relFromSA = "assets/" + rel
                lowerPathIndex[relFromSA.lowercased()] = full
                let fname = (rel as NSString).lastPathComponent.lowercased()
                if lowerPathIndex["file:" + fname] == nil {
                    lowerPathIndex["file:" + fname] = full
                }
            }
        }

        // Index active mod folders in load order so later mods override earlier mods and base StreamingAssets.
        for modRoot in modAssetRoots {
            guard let en = fm.enumerator(atPath: modRoot) else { continue }
            while let rel = en.nextObject() as? String {
                guard rel.lowercased().hasSuffix(".png") else { continue }
                let full = modRoot + "/" + rel
                lowerPathIndex[rel.lowercased()] = full
                let fname = (rel as NSString).lastPathComponent.lowercased()
                lowerPathIndex["file:" + fname] = full
            }
        }
    }
}

/// Reusable SwiftUI view for displaying an NSImage from AssetCatalog with optional fallback SF Symbol.
struct GameAssetImage: View {
    let nsImage: NSImage?
    let fallbackSystemName: String
    let fallbackColor: Color

    init(_ nsImage: NSImage?, fallback: String = "questionmark.square.dashed", color: Color = .secondary) {
        self.nsImage = nsImage
        self.fallbackSystemName = fallback
        self.fallbackColor = color
    }

    var body: some View {
        if let img = nsImage {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
        } else {
            Image(systemName: fallbackSystemName)
                .resizable()
                .scaledToFit()
                .foregroundStyle(fallbackColor.opacity(0.65))
                .padding(4)
        }
    }
}
