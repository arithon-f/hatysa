import AppKit
import Foundation
import ImageIO

/// Catálogo único de fondos nebulares (copias en `~/Builds/MOO2016/libres/app/nebulas/`).
/// El orden de `nebulas` coincide con el hash FNV-1a original para no cambiar el fondo de partidas guardadas en Random.
enum GalaxyNebulaCatalog {
    static let randomKey = "random"
    static let directoryPath = MooPaths.free + "/nebulas"

    struct Option: Identifiable, Hashable {
        let id: String
        let name: String
    }

    static let nebulas: [Option] = [
        Option(id: "webb_carina_cosmic_cliffs", name: "Carina Cosmic Cliffs (Webb)"),
        Option(id: "webb_tarantula_nircam", name: "Tarantula Nebula (Webb)"),
        Option(id: "hubble_orion_nebula", name: "Orion Nebula (Hubble)"),
        Option(id: "hubble_tarantula", name: "Tarantula Close-Up (Hubble)"),
        Option(id: "hubble_westerlund2", name: "Westerlund 2 (Hubble)"),
        Option(id: "eso_milky_way_panorama", name: "Milky Way Panorama (ESO)"),
        Option(id: "eso_orion_nebula", name: "Orion Nebula Wide Field (ESO)"),
        Option(id: "eso_carina_nebula", name: "Carina Nebula (ESO)"),
        Option(id: "eso_lagoon_nebula", name: "Lagoon Nebula (ESO)"),
        Option(id: "aporte_orion_duo", name: "Orion Nebula (Roman)"),
        Option(id: "aporte_centro_galactico_duo", name: "Galactic Center (Roman)"),
        Option(id: "aporte_carina_duo", name: "Carina Nebula Complex (Roman)"),
    ]

    private static let validNebulaKeys: Set<String> = Set(nebulas.map(\.id))

    static var menuOptions: [(id: String, label: String)] {
        [(id: randomKey, label: "Random")] + nebulas.map { (id: $0.id, label: $0.name) }
    }

    static func isValidNebulaKey(_ key: String) -> Bool {
        validNebulaKeys.contains(key)
    }

    static func isValidSelection(_ key: String) -> Bool {
        key == randomKey || validNebulaKeys.contains(key)
    }

    static func imageURL(for key: String) -> URL {
        URL(fileURLWithPath: "\(directoryPath)/\(key).jpg")
    }

    /// Resuelve la nebulosa para una partida: primero una elección guardada por `gameId`; si no hay, hash FNV-1a estable.
    static func resolveNebula(forGameId gameId: String, fallbackKey: String) -> String {
        if !gameId.isEmpty, let chosen = GalaxyNebulaStore.shared.nebula(forGameId: gameId), isValidNebulaKey(chosen) {
            return chosen
        }
        let key = gameId.isEmpty ? fallbackKey : gameId
        var h: UInt64 = 0xcbf29ce484222325          // FNV-1a: estable entre ejecuciones (hashValue no lo es)
        for b in key.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return nebulas[Int(h % UInt64(nebulas.count))].id
    }

    private static let thumbLock = NSLock()
    private static var thumbCache: [String: NSImage] = [:]

    /// Miniatura liviana (~420 px) en caché para la vista previa de Match Setup.
    static func thumbnail(for key: String) -> NSImage? {
        guard isValidNebulaKey(key) else { return nil }
        thumbLock.lock()
        if let cached = thumbCache[key] {
            thumbLock.unlock()
            return cached
        }
        thumbLock.unlock()

        let url = imageURL(for: key)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 420,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))

        thumbLock.lock()
        thumbCache[key] = img
        thumbLock.unlock()
        return img
    }
}

/// Persiste la nebulosa elegida por `gameId` (fijo en todos los turnos y saves de esa partida) sin tocar el archivo `.save`.
final class GalaxyNebulaStore: @unchecked Sendable {
    static let shared = GalaxyNebulaStore()

    private let lock = NSLock()
    private var loaded = false
    private var map: [String: String] = [:]

    private init() {}

    static var fileURL: URL {
        if let raw = ProcessInfo.processInfo.environment["MOO_GAME_NEBULAS_FILE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Hatysa/game_nebulas.json")
    }

    func nebula(forGameId gameId: String) -> String? {
        guard !gameId.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked()
        return map[gameId]
    }

    func setNebula(_ nebulaKey: String?, forGameId gameId: String) {
        guard !gameId.isEmpty else { return }
        lock.lock()
        ensureLoadedLocked()
        if let key = nebulaKey, GalaxyNebulaCatalog.isValidNebulaKey(key) {
            map[gameId] = key
        } else {
            map.removeValue(forKey: gameId)
        }
        let snapshot = map
        lock.unlock()
        save(snapshot)
    }

    private func ensureLoadedLocked() {
        guard !loaded else { return }
        loaded = true
        let url = Self.fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode([String: String].self, from: data)
            map = decoded.filter { !$0.key.isEmpty && GalaxyNebulaCatalog.isValidNebulaKey($0.value) }
        } catch {
            fputs("[galaxia] No se pudo leer \(url.path): \(error.localizedDescription)\n", stderr)
        }
    }

    private func save(_ snapshot: [String: String]) {
        let url = Self.fileURL
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(snapshot)
            try data.write(to: url, options: .atomic)
        } catch {
            fputs("[galaxia] No se pudo guardar \(url.path): \(error.localizedDescription)\n", stderr)
        }
    }
}
