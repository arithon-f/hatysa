import AppKit
import CoreGraphics
import Foundation
import SwiftUI

// MARK: - Colony View DTOs (Fase 2)

struct ColonyOptionDto: Codable, Identifiable, Hashable {
    let id: Int
    let label: String
}

struct ColonySpecialDto: Codable, Identifiable {
    var id: String { "\(name):\(icon)" }
    let name: String
    let icon: String
    /// Descripción del juego y lo que suma a la colonia.
    let tip: [BarraLineaDto]?
}

struct ColonyEventDto: Codable, Identifiable {
    var id: String { "\(label):\(icon)" }
    let icon: String
    let colorHex: String
    let label: String
    /// SWFPlanet.FillColonyEvents: progreso 0…1, valor ("" = sin número) y tooltip localizado (texto y tramos con íconos).
    let progress: Float?
    let value: String?
    let tooltip: String?
    let tooltipRuns: [MpRunDto]?
}

struct ColonyWorkerSlotDto: Codable, Identifiable {
    var id: String { "\(workType):\(tileIndex)" }
    let tileIndex: Int
    let workType: Int
    let available: Bool
    let hasWorker: Bool
    let isActive: Bool
    let output: Float
    let rawOutput: Int
    let hasBonus: Bool
    let degraded: Bool
    let workerRaceFolder: String
    let workerSpritePath: String
}

struct ColonyQueueItemDto: Codable, Identifiable {
    /// Sin la cantidad (`key` la lleva): al sumar o quitar naves la fila sigue siendo la misma.
    var id: String { "\(index):\(blueprintId.map(String.init) ?? key):\(race ?? "")" }
    let index: Int
    let itemType: String
    let key: String
    let blueprintId: Int?
    let name: String
    let icon: String
    let turnsLeft: Int
    let progress: Float
    let projectedProgress: Float
    let buyoutCost: Int
    let canBuy: Bool
    let isBought: Bool
    let isRepeating: Bool
    let isExtended: Bool?   // cola extendida del servidor (elementos 6 a 10), todavía fuera de la cola del juego
    let quantity: Int?
    let maxQuantity: Int?   // hasta cuántas naves se puede llevar; 1 si no se arma en grupo
    let race: String?       // raza de los colonos que lleva (Civil Transport)
    let raceName: String?

    /// Sin la raza, que en la cola va en la segunda línea.
    var shortName: String { raceName.map { name.replacingOccurrences(of: " (\($0))", with: "") } ?? name }

    /// «Titan II ×3»
    var title: String { name + ((quantity ?? 1) > 1 ? " ×\(quantity!)" : "") }
}

struct ColonyBuildableDto: Codable, Identifiable {
    var id: String { "\(itemType):\(key):\(blueprintId ?? 0)" }
    let itemType: String
    let key: String
    let blueprintId: Int?
    let name: String
    let description: String
    let cost: Float
    let upkeep: Float
    let turnsEstimate: Int
    let icon: String
    let alreadyQueued: Bool
    /// Colony.BuildingType del original (0 Production, 1 Food, 2 Research, 3 Credits, 4 Morale, 5 Military, 6 Pollution): filtros del popup de construcción.
    let categories: [Int]?
    /// Cantidad máxima en lote para naves (Colony.GetMaxBulkCount; 1 para estructuras/proyectos o naves únicas).
    let maxBulkCount: Int?
    /// Raza de los colonos que lleva la nave (Civil Transport).
    let race: String?
    /// Grupo cancelado que conserva lo ya producido: de cuántas naves (el costo es del grupo entero); 0 si no lo es.
    let group: Int?
    /// Lo ya producido, si se retoma.
    let progress: Float?

    var isGroup: Bool { (group ?? 0) > 0 }
    /// Un grupo cancelado se retoma entero: puede que ya no queden colonos o marines para todas sus naves.
    var fits: Bool { !isGroup || group! <= (maxBulkCount ?? 1) }
    var title: String { isGroup ? "\(name) ×\(group!)" : name }
    /// Cuántas naves lleva un encargo si el jugador pide `n`.
    func batch(_ n: Int) -> Int { isGroup ? group! : itemType == "ship" ? min(n, max(1, maxBulkCount ?? 1)) : 1 }
    func cost(_ n: Int) -> Float { isGroup ? cost : cost * Float(n) }

    /// Turnos de un encargo de `n` naves, con la cuenta del motor (QueueItem.GetProductionETA); 0 si no aplica.
    func turns(_ n: Int, in colony: ColonyViewDto) -> Int {
        if cost <= 0 { return 0 }
        guard n > 1, !isGroup else { return turnsEstimate }
        let total = cost * Float(n), rate = colony.productionRate
        return rate > 0 ? max(1, Int(ceil((total - min(colony.productionCarry, total)) / rate))) : 0
    }
}

struct ColonyStructureDto: Codable, Identifiable {
    var id: String { key }
    let key: String
    let name: String
    let description: String
    let icon: String
    let upkeep: Float
    let scrapValue: Int
    let canScrap: Bool
    /// Como en ColonyBuildableDto.
    let categories: [Int]?
}

struct ColonyRenamePreviewDto: Codable {
    let previewName: String
    let nameExists: Bool
    let canConfirm: Bool
}

struct ColonyViewDto: Codable {
    let id: Int
    let planetId: Int
    let starId: Int
    let starName: String
    let name: String
    let biomeKey: String
    let ownerCivId: Int
    let ownerRaceAssetFolder: String
    let isPlayerOwned: Bool
    let canRenameSystem: Bool
    let prevColonyId: Int?
    let nextColonyId: Int?
    let colonyIndex: Int
    let totalPlayerColonies: Int

    let population: Int
    let maxPopulation: Int
    let strikers: Int
    let netCredits: Int
    let marinesCount: Int
    let marinesCapacity: Int
    let securityLevel: Int
    let moralePercent: Int
    let pollution: Int
    let pollutionCapacity: Int
    let pollutionNetPerTurn: Int
    /// Lo que se limpia este turno, sin contar la capacidad que sobra.
    let pollutionCleaned: Int?

    let autobuildTemplateIndex: Int
    let autobuildTemplates: [ColonyOptionDto]
    let autobuildReason: String?   // por qué Adaptive construye lo actual; nulo con las demás plantillas
    let focus: Int
    let focusOptions: [ColonyOptionDto]
    let showQueue: Bool
    let useAutobuild: Bool
    let autoCleanup: Bool
    let autoCleanupActive: Bool

    let researchPoints: Int
    let currentResearchName: String
    let currentResearchTurns: Int
    let currentResearchProgress: Float
    let currentResearchProjectedProgress: Float
    let researchSlots: [ColonyWorkerSlotDto]

    let foodNetDelta: Int
    let foodStatus: String
    let foodGrowthTurns: Int
    let foodGrowthProgress: Float
    let foodGrowthProjectedProgress: Float
    let foodSlots: [ColonyWorkerSlotDto]

    let productionPoints: Int
    /// Producción sin redondear y lo que sobró del elemento anterior.
    let productionRate: Float
    let productionCarry: Float
    let currentProductionName: String
    let currentProductionTurns: Int
    let currentProductionProgress: Float
    let currentProductionProjectedProgress: Float
    let productionSlots: [ColonyWorkerSlotDto]

    let playerCredits: Int
    let canBuyCurrent: Bool
    let queue: [ColonyQueueItemDto]
    let availableStructures: [ColonyBuildableDto]
    let availableShips: [ColonyBuildableDto]
    let availableProjects: [ColonyBuildableDto]

    let sizeName: String
    let sizeRating: Int
    let biomeName: String
    let biomeRating: Int
    let mineralName: String
    let mineralRating: Int
    let gravity: String
    let gravityBad: Bool
    let specials: [ColonySpecialDto]
    let structures: [ColonyStructureDto]
    let events: [ColonyEventDto]
}

// MARK: - GameStore RPC Helpers (Fase 2 Colony)

extension GameStore {
    func colonyGetView(_ colonyId: Int) async throws -> ColonyViewDto {
        try await client.call("colony_get_view", params: ["colonyId": colonyId])
    }

    func colonySetFocus(colonyId: Int, focus: Int) async throws -> ColonyViewDto {
        try await client.call("colony_set_focus", params: ["colonyId": colonyId, "focus": focus])
    }

    func colonySetBuildTemplate(colonyId: Int, buildKey: Int) async throws -> ColonyViewDto {
        try await client.call("colony_set_build_template", params: ["colonyId": colonyId, "buildKey": buildKey])
    }

    func colonySetAutobuild(colonyId: Int, enabled: Bool) async throws -> ColonyViewDto {
        try await client.call("colony_set_autobuild", params: ["colonyId": colonyId, "enabled": enabled])
    }

    func colonySetAutoCleanup(colonyId: Int, enabled: Bool) async throws -> ColonyViewDto {
        try await client.call("colony_set_auto_cleanup", params: ["colonyId": colonyId, "enabled": enabled])
    }

    func colonySetVisibleQueue(colonyId: Int, enabled: Bool) async throws -> ColonyViewDto {
        try await client.call("colony_set_visible_queue", params: ["colonyId": colonyId, "enabled": enabled])
    }

    func colonyMoveWorker(colonyId: Int, fromWorkType: Int, tileIndex: Int, toWorkType: Int, moveInBulk: Bool = false) async throws -> ColonyViewDto {
        try await client.call("colony_move_worker", params: [
            "colonyId": colonyId,
            "fromWorkType": fromWorkType,
            "tileIndex": tileIndex,
            "toWorkType": toWorkType,
            "moveInBulk": moveInBulk
        ])
    }

    func colonyScrapStructure(colonyId: Int, structureKey: String) async throws -> ColonyViewDto {
        try await client.call("colony_scrap_structure", params: [
            "colonyId": colonyId,
            "structureKey": structureKey
        ])
    }

    func colonyPreviewRenameSystem(colonyId: Int, newName: String) async throws -> ColonyRenamePreviewDto {
        try await client.call("colony_preview_rename_system", params: [
            "colonyId": colonyId,
            "newName": newName
        ])
    }

    func colonyRenameSystem(colonyId: Int, newName: String) async throws -> ColonyViewDto {
        let updated: ColonyViewDto = try await client.call("colony_rename_system", params: [
            "colonyId": colonyId,
            "newName": newName
        ])
        await refreshGalaxy()   // recarga también el detalle de la estrella seleccionada
        return updated
    }

    func colonyBuyCurrent(colonyId: Int) async throws -> ColonyViewDto {
        let _: ColonyDetail = try await client.call("buy_production", params: ["colonyId": colonyId])
        return try await colonyGetView(colonyId)
    }
}

// MARK: - Cached SWF & Extracted Asset Loader (Fase 2)

final class ColonySwfAssets: @unchecked Sendable {
    static let shared = ColonySwfAssets()

    private let swfRoot = MooPaths.extracted + "/swf"
    private let extractedRoot = MooPaths.extracted + "/assets"
    private let cache = NSCache<NSString, NSImage>()
    private let texturesLock = NSLock()

    struct TextureBytes {
        let data: [UInt8]
        let width: Int
        let height: Int
    }

    private init() {
        cache.countLimit = 400
    }

    /// Textura libre (`libre`) o difusa extraída del bioma, decodificada. No se guarda (hasta 32 MB cada una): quedan la textura
    /// en la GPU (PlanetSpin.swift) y las imágenes terminadas.
    private func textureBytes(biomeKey norm: String, libre: Bool, small: Bool = false) -> TextureBytes? {
        guard let cg = small && libre ? Self.smallLibreMap(biomeKey: norm)
                : (libre ? Self.libreMap(biomeKey: norm) : loadDiffuseTexture(biomeKey: norm))?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let base = ctx.data else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        // Copia de la memoria del propio contexto, que es dueño de su búfer
        return TextureBytes(data: Array(UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self), count: cg.width * cg.height * 4)),
                            width: cg.width, height: cg.height)
    }

    func swf(_ movie: String, _ id: Int) -> NSImage? {
        if MooStyle.on { return AssetCatalog.shared.swf(movie, id) }
        let key = "swf:\(movie):\(id)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let path = "\(swfRoot)/\(movie)/\(id).png"
        guard let img = NSImage(contentsOfFile: path) else { return nil }
        cache.setObject(img, forKey: key)
        return img
    }

    func skyboxImage() -> NSImage? {
        let key = "skybox:blue_front5" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let path = "\(extractedRoot)/nebula/Skybox_Blue_front5.png"
        guard let img = NSImage(contentsOfFile: path) else { return nil }
        cache.setObject(img, forKey: key)
        return img
    }

    /// Textura de la esfera giratoria (PlanetSpin.swift): la libre si el bioma la tiene, si no la difusa extraída.
    func sphereTexture(biomeKey: String, small: Bool = false) -> TextureBytes? {
        let norm = biomeKey.lowercased()
        return textureBytes(biomeKey: norm, libre: true, small: small) ?? textureBytes(biomeKey: norm, libre: false)
    }

    private var libreExists: [String: Bool] = [:]
    /// Globos fijos, uno por planeta y tamaño: hasta 32 MB (a 256 px, unos 120); los que salen se vuelven a dibujar en ~1 ms.
    private let globes: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.totalCostLimit = 32 << 20; return c }()

    /// true si el bioma tiene mapa libre en disco (en caché: la vista de sistema lo pregunta en cada cuadro).
    func hasLibreMap(biomeKey: String) -> Bool {
        let norm = biomeKey.lowercased()
        texturesLock.lock()
        defer { texturesLock.unlock() }
        if let hit = libreExists[norm] { return hit }
        let ok = Self.libreMapPath(biomeKey: norm).map { FileManager.default.fileExists(atPath: $0) } ?? false
        libreExists[norm] = ok
        return ok
    }

    /// Biomas habitables: nubes procedurales y brillo de agua (solo nubes si la textura no es libre).
    static func hasClouds(_ biomeKey: String) -> Bool {
        biomeKey.contains("terran") || biomeKey.contains("gaia") || biomeKey.contains("earth")
            || biomeKey.contains("ocean") || biomeKey.contains("tropical") || biomeKey.contains("grass")
    }

    /// Genera una esfera 3D iluminada de alta resolución (840×840) desde la textura difusa del planeta,
    /// con luz solar desde arriba-izquierda y resplandor atmosférico fiel a 05_colony_view.png.
    func giantColonyPlanet(biomeKey: String) -> NSImage? {
        let norm = biomeKey.lowercased()
        let key = "giantPlanet:\(norm)" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let libre = textureBytes(biomeKey: norm, libre: true)
        guard let tex = libre ?? textureBytes(biomeKey: norm, libre: false),
              let rendered = Self.renderLitSphere(texture: tex, biomeKey: norm, size: 820, libre: libre != nil)
        else {
            return AssetCatalog.shared.planetGlobe(biomeKey: biomeKey)
        }
        cache.setObject(rendered, forKey: key)
        return rendered
    }

    /// Globo iluminado de `size`×`size` píxeles con la textura libre del bioma (el disco ocupa el 90 %, el resto es halo).
    /// nil si el bioma no tiene textura libre: el llamador usa el PNG extraído de planet_globes.
    func litGlobe(biomeKey: String, size: Int) -> NSImage? {
        let norm = biomeKey.lowercased()
        let key = "\(norm):\(size)" as NSString
        if let hit = globes.object(forKey: key) { return hit }
        guard hasLibreMap(biomeKey: norm) else { return nil }
        // El mismo dibujo del mapa (PlanetSpin.swift), con el aspecto propio de cada bioma; sin Metal, el cálculo en la CPU
        let gpu = Thread.isMainThread ? MainActor.assumeIsolated { PlanetSpinRenderer.shared?.stillGlobe(biomeKey: norm, size: size) } : nil
        guard let rendered = gpu.map({ NSImage(cgImage: $0, size: NSSize(width: size, height: size)) })
                ?? textureBytes(biomeKey: norm, libre: true).flatMap({ Self.renderLitSphere(texture: $0, biomeKey: norm, size: size, libre: true) }) else { return nil }
        globes.setObject(rendered, forKey: key, cost: size * size * 4)
        return rendered
    }

    /// Mapa equirectangular libre (NASA/ESA/ESO) del bioma, por palabra clave como AssetCatalog.planetGlobe
    /// (cubre los biomas propios de 5X). Copias de tools/copias_libres_app.py.
    private static func libreMap(biomeKey: String) -> NSImage? {
        libreMapPath(biomeKey: biomeKey).flatMap { NSImage(contentsOfFile: $0) }
    }

    /// El mismo mapa a 1024 px de ancho, para los globos de las listas: la copia que deja construir.sh o, sin ella, el mapa reducido al leerlo.
    private static func smallLibreMap(biomeKey: String) -> CGImage? {
        guard let path = libreMapPath(biomeKey: biomeKey) else { return nil }
        let copy = "\(mapsDir)/1024/\((path as NSString).lastPathComponent)"
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: copy) as CFURL, nil) ?? CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1024] as CFDictionary)
    }

    /// MOO_MAPAS_DIR: carpeta alternativa de mapas (comparar antes/después sin tocar la de todos)
    static let mapsDir = ProcessInfo.processInfo.environment["MOO_MAPAS_DIR"] ?? MooPaths.free + "/mapas"

    /// Identifica la textura de una clave: el archivo libre o, sin él, el propio bioma.
    static func mapFile(biomeKey: String) -> String { libreMapPath(biomeKey: biomeKey) ?? String(biomeKey.prefix { $0 != "#" }) }

    private static func libreMapPath(biomeKey: String) -> String? {
        let mappings: [(String, String)] = [
            ("dark_swamp", "dark_swamp"), ("coral", "coral_world"), ("forest", "forest"), ("mountain", "mountainous"), ("cyber", "cybernetic"),   // de 5X
            ("gaia", "gaia"), ("orion", "orion"), ("earth", "earth"), ("terran", "terran"), ("ocean", "ocean"),
            ("grass", "grassland"), ("tropic", "tropical"), ("swamp", "swamp"), ("cavern", "cavernous"),
            ("tundra", "tundra"), ("arid", "arid"), ("desert", "desert"), ("barren", "barren"), ("toxic", "toxic"),
            ("radiat", "radiated"), ("volcan", "volcanic"), ("inferno", "inferno"), ("gas", "gas_giant"),
            ("asteroid", "asteroid"), ("nazin", "nazin"),
        ]
        guard let name = mappings.first(where: { biomeKey.contains($0.0) })?.1 else { return nil }
        // Si falta el mapa de una versión, el primero de su tipo
        let own = "\(mapsDir)/\(PlanetSpin.mapName(biomeKey, name)).jpg"
        return FileManager.default.fileExists(atPath: own) ? own : "\(mapsDir)/\(name).jpg"
    }

    private func loadDiffuseTexture(biomeKey: String) -> NSImage? {
        let dir = "\(extractedRoot)/planets"
        let candidates: [(String, String)] = [
            ("terran", "Planet_Terran_1_D.png"),
            ("earth", "Galaxy_planet_Earth.png"),
            ("gaia", "Galaxy_planet_Gaia_A.png"),
            ("ocean", "Galaxy_planet_ocean_A.png"),
            ("tropical", "Galaxy_planet_tropical.png"),
            ("grass", "Planet_Grassland_D.png"),
            ("cavern", "Planet_Cavernous_D.png"),
            ("swamp", "Planet_Swamp_2_D.png"),
            ("arid", "Galaxy_planet_arid_B.png"),
            ("desert", "Planet_Desert_1_D.png"),
            ("tundra", "Planet_Tundra_1_D.png"),
            ("barren", "Planet_Barren_1_D.png"),
            ("radiated", "Planet_Radiated_1_D.png"),
            ("toxic", "Galaxy_planet_Toxic.png"),
            ("volcan", "Galaxy_planet_Volcanic.png"),
            ("inferno", "Planet_Inferno_A_D.png"),
            ("orion", "Planet_Orion_D.png"),
            ("gas", "Planet_GasGiant_2_D.png")
        ]
        for (kw, file) in candidates where biomeKey.contains(kw) {
            if let img = NSImage(contentsOfFile: "\(dir)/\(file)") {
                return img
            }
        }
        return NSImage(contentsOfFile: "\(dir)/Planet_Terran_1_D.png")
    }

    static func atmosphereRGB(for biomeKey: String) -> (Float, Float, Float) {
        // Halos por bioma, tomados del borde de sus globos originales (planet_globes): cada bioma se distingue también por el aro de
        // atmósfera. Los gigantes gaseosos, según el mundo que les tocó (PlanetSpin.giant).
        switch PlanetSpin.giant(biomeKey) {
        case 1: return (0.95, 0.78, 0.58)
        case 2: return (1.0, 0.86, 0.60)
        case 3: return (0.36, 0.58, 1.0)
        case 4: return (0.62, 0.95, 0.98)
        default: break
        }
        if biomeKey.contains("inferno") || biomeKey.contains("volcan") { return (1.0, 0.45, 0.18) }
        if biomeKey.contains("toxic") { return (0.78, 0.98, 0.30) }
        if biomeKey.contains("dark_swamp") { return (0.46, 0.52, 0.56) }
        if biomeKey.contains("coral") { return (0.50, 0.96, 0.90) }
        if biomeKey.contains("forest") { return (0.42, 0.84, 0.52) }
        if biomeKey.contains("mountain") { return (0.78, 0.86, 0.98) }
        if biomeKey.contains("cyber") { return (0.34, 0.82, 1.0) }
        if biomeKey.contains("swamp") { return (0.56, 0.72, 0.36) }
        if biomeKey.contains("desert") { return (1.0, 0.86, 0.54) }
        if biomeKey.contains("arid") { return (0.95, 0.62, 0.38) }
        if biomeKey.contains("radiated") { return (0.52, 0.05, 0.36) }
        if biomeKey.contains("cavern") { return (0.74, 0.52, 0.94) }
        if biomeKey.contains("barren") { return (0.58, 0.61, 0.68) }
        if biomeKey.contains("tundra") { return (0.60, 0.90, 1.0) }
        if biomeKey.contains("gaia") { return (0.36, 0.90, 0.80) }       // verde azulado, como el halo del globo original
        if biomeKey.contains("tropic") { return (0.34, 0.88, 0.86) }     // turquesa cálido
        if biomeKey.contains("grass") { return (0.56, 0.86, 0.44) }      // verde amarillento de pradera
        return (0.34, 0.76, 1.0)
    }

    private static func valueNoise(_ x: Float, _ y: Float) -> Float {
        let xi = Int(floorf(x))
        let yi = Int(floorf(y))
        let xf = x - Float(xi)
        let yf = y - Float(yi)
        let u = xf * xf * (3.0 - 2.0 * xf)
        let v = yf * yf * (3.0 - 2.0 * yf)
        func hash(_ ix: Int, _ iy: Int) -> Float {
            let ux = UInt32(truncatingIfNeeded: ix)
            let uy = UInt32(truncatingIfNeeded: iy)
            var n = ux &* 374761393 &+ uy &* 668265263
            n = (n ^ (n >> 13)) &* 1274126177
            n = n ^ (n >> 16)
            return Float(n & 0xFFFF) / 65535.0
        }
        let a = hash(xi, yi)
        let b = hash(xi + 1, yi)
        let c = hash(xi, yi + 1)
        let d = hash(xi + 1, yi + 1)
        return (a * (1 - u) + b * u) * (1 - v) + (c * (1 - u) + d * u) * v
    }

    private static func fbm(_ x: Float, _ y: Float) -> Float {
        var val: Float = 0
        var amp: Float = 0.52
        var fx = x
        var fy = y
        for _ in 0..<4 {
            val += amp * valueNoise(fx, fy)
            fx = fx * 2.07 + 13.7
            fy = fy * 2.03 + 7.1
            amp *= 0.5
        }
        return val
    }

    /// `libre`: la textura es una imagen libre ya terminada (con sus propias nubes y colores), así que no se le
    /// agregan relieve, contraste de agua ni nubes procedurales; solo luz, brillo especular y atmósfera.
    private static func renderLitSphere(texture: TextureBytes, biomeKey: String, size: Int, libre: Bool = false) -> NSImage? {
        let tw = texture.width
        let th = texture.height
        let texData = texture.data
        let cs = CGColorSpaceCreateDeviceRGB()
        // El contexto de salida es dueño de su memoria (data: nil): se escribe en ella y luego se copia con makeImage
        guard let outCtx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let outBase = outCtx.data else { return nil }
        outCtx.clear(CGRect(x: 0, y: 0, width: size, height: size))
        let outData = outBase.bindMemory(to: UInt8.self, capacity: size * size * 4)
        let half = Float(size) * 0.5
        let planetRadius = half * 0.90 // deja margen para el halo atmosférico exterior
        let (atmR, atmG, atmB) = atmosphereRGB(for: biomeKey)
        let hasClouds = Self.hasClouds(biomeKey)

        // Dirección de luz solar: arriba-izquierda y ligeramente al frente
        let lx: Float = -0.58
        let ly: Float = -0.58
        let lz: Float = 0.57

        for py in 0..<size {
            let dy = (Float(py) - half) / planetRadius
            let dy2 = dy * dy
            let rowOffset = py * size * 4

            for px in 0..<size {
                let dx = (Float(px) - half) / planetRadius
                let r2 = dx * dx + dy2

                if r2 >= 1.0 {
                    // Halo atmosférico suave fuera del limbo (más intenso del lado iluminado)
                    let r = sqrtf(r2)
                    let dist = r - 1.0
                    if dist < 0.11 {
                        let falloff = expf(-dist * 38.0)
                        let edgeDot = max(0.0, (dx * lx + dy * ly) / r)
                        let sideBoost = 0.22 + 1.25 * powf(edgeDot, 0.85)
                        let a = min(1.0, falloff * sideBoost * 0.90)
                        let idx = rowOffset + px * 4
                        outData[idx]     = UInt8(min(255, Int(atmR * 255 * a)))
                        outData[idx + 1] = UInt8(min(255, Int(atmG * 255 * a)))
                        outData[idx + 2] = UInt8(min(255, Int(atmB * 255 * a)))
                        outData[idx + 3] = UInt8(min(255, Int(255 * a)))
                    }
                    continue
                }

                let nz = sqrtf(max(0.0, 1.0 - r2))
                let nx = dx
                let ny = dy

                // Proyección esférica con rotación agradable para mostrar continentes y océanos
                let lon = atan2f(nx, nz) + 0.92
                let lat = asinf(max(-1.0, min(1.0, ny)))
                var u = (lon / (2.0 * .pi) + 0.5).truncatingRemainder(dividingBy: 1.0)
                if u < 0 { u += 1.0 }
                let v = max(0.0, min(0.999, lat / .pi + 0.5))

                // Muestreo bilineal de la textura
                let fx = u * Float(tw - 1)
                let fy = v * Float(th - 1)
                let x0 = Int(fx)
                let y0 = Int(fy)
                let x1 = (x0 + 1) % tw
                let y1 = min(th - 1, y0 + 1)
                let tx = fx - Float(x0)
                let ty = fy - Float(y0)

                let i00 = (y0 * tw + x0) * 4
                let i10 = (y0 * tw + x1) * 4
                let i01 = (y1 * tw + x0) * 4
                let i11 = (y1 * tw + x1) * 4

                func sample(_ ch: Int) -> Float {
                    let top = Float(texData[i00 + ch]) * (1 - tx) + Float(texData[i10 + ch]) * tx
                    let bot = Float(texData[i01 + ch]) * (1 - tx) + Float(texData[i11 + ch]) * tx
                    return (top * (1 - ty) + bot * ty) / 255.0
                }

                var cr = sample(0)
                var cg = sample(1)
                var cb = sample(2)

                // Microdetalle procedimental nítido de terreno para evitar suavidad al escalar a 930 pt
                let waterMask = (libre && !hasClouds) ? 0 : max(0.0, min(1.0, (cb - max(cr, cg) * 0.85) * 3.8))
                if !libre {
                    let detail = fbm(u * 38.0 + 1.3, v * 22.0 + 4.1)
                    let relief = 0.78 + detail * 0.48
                    let landMask = 1.0 - waterMask

                    // Contraste profundo: océanos azul marino oscuro, continentes verde/ocre detallados
                    cr = max(0, min(1, cr * (waterMask * 0.58 + landMask * relief * 0.92)))
                    cg = max(0, min(1, cg * (waterMask * 0.78 + landMask * relief * 0.98)))
                    cb = max(0, min(1, cb * (waterMask * 1.05 + landMask * relief * 0.82)))
                }

                // Capa sutil de nubes finas realistas sobre biomas habitables (como 05_colony_view.png)
                if hasClouds && !libre {
                    let c1 = fbm(u * 14.0 + v * 3.5, v * 11.0 - u * 2.2)
                    let c2 = fbm(u * 29.0 + 7.4, v * 21.0 + 2.8)
                    let rawCloud = c1 * 0.68 + c2 * 0.32
                    let cloud = max(0.0, min(1.0, (rawCloud - 0.56) * 3.4))
                    let polarBoost = max(0.0, (-ny - 0.30) * 1.1) * max(0.0, (rawCloud - 0.40) * 2.2)
                    let cloudAmt = min(0.92, cloud + polarBoost)
                    cr = cr * (1 - cloudAmt) + 0.96 * cloudAmt
                    cg = cg * (1 - cloudAmt) + 0.98 * cloudAmt
                    cb = cb * (1 - cloudAmt) + 1.00 * cloudAmt
                }

                // Iluminación difusa con terminador nítido
                let ndotl = nx * lx + ny * ly + nz * lz
                let lit = max(0.0, ndotl)
                let diffuse = 0.04 + 1.24 * powf(lit, 0.82)

                // Brillo especular sobre océanos
                let hx = lx; let hy = ly; let hz = lz + 1.0
                let hlen = sqrtf(hx * hx + hy * hy + hz * hz)
                let ndoth = max(0.0, (nx * hx + ny * hy + nz * hz) / hlen)
                let spec = waterMask * powf(ndoth, 22.0) * 0.38

                // Dispersión atmosférica Fresnel en el borde iluminado
                let fresnel = powf(1.0 - nz, 3.0)
                let rimLit = max(0.04, min(1.0, ndotl * 1.3 + 0.25))
                let rimStrength = fresnel * rimLit * 1.55

                cr = min(1.0, cr * diffuse + spec * 0.82 + atmR * rimStrength)
                cg = min(1.0, cg * diffuse + spec * 0.92 + atmG * rimStrength)
                cb = min(1.0, cb * diffuse + spec * 1.00 + atmB * rimStrength)

                // Suavizado anti-alias en el borde de la esfera
                let distToEdge = 1.0 - sqrtf(r2)
                let edgeAlpha = min(1.0, distToEdge * Float(size) * 0.45)

                let idx = rowOffset + px * 4
                outData[idx]     = UInt8(min(255, Int(cr * 255 * edgeAlpha)))
                outData[idx + 1] = UInt8(min(255, Int(cg * 255 * edgeAlpha)))
                outData[idx + 2] = UInt8(min(255, Int(cb * 255 * edgeAlpha)))
                outData[idx + 3] = UInt8(min(255, Int(255 * edgeAlpha)))
            }
        }

        guard let cgOut = outCtx.makeImage() else { return nil }
        return NSImage(cgImage: cgOut, size: NSSize(width: size, height: size))
    }
}

// MARK: - Nivel de 1 a 5 de un planeta

enum ColonyRatingStyle {
    /// Verde lo bueno, amarillo lo normal, naranja y rojo lo malo.
    static func color(for rating: Int) -> Color {
        rating >= 4 ? Moo.positive : rating == 3 ? Moo.credits : rating == 2 ? Moo.warning : Moo.danger
    }
}

struct ColonySegmentBar: View {
    let rating: Int

    var body: some View {
        let clamped = max(0, min(5, rating))
        let activeColor = ColonyRatingStyle.color(for: clamped)
        MooSegmentBar(filled: clamped, color: activeColor)
    }
}
