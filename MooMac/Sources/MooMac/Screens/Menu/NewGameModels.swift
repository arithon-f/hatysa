import Foundation
import SwiftUI

// MARK: - DTOs del contrato de «Partida nueva» (GameSession.Partida.cs)

struct SetupOptionsDto: Codable {
    let races: [SetupRaceDto]
    let stereotypes: [SetupStereotypeDto]
    let perkCatalog: PerkCatalogDto
    let galaxy: GalaxyOptionsDto
    let defaults: SetupDefaultsDto
    let customRaces: [CustomRaceDto]
    /// Aviso del servidor cuando `custom_races.json` está dañado (carga solo los registros válidos).
    let customRacesWarning: String?

    enum CodingKeys: String, CodingKey {
        case races, stereotypes, perkCatalog, galaxy, defaults, customRaces, customRacesWarning
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        races = (try? c.decode([SetupRaceDto].self, forKey: .races)) ?? []
        stereotypes = (try? c.decode([SetupStereotypeDto].self, forKey: .stereotypes)) ?? []
        perkCatalog = (try? c.decode(PerkCatalogDto.self, forKey: .perkCatalog)) ?? PerkCatalogDto(maxScore: 10, categories: [])
        galaxy = try c.decode(GalaxyOptionsDto.self, forKey: .galaxy)
        defaults = try c.decode(SetupDefaultsDto.self, forKey: .defaults)
        customRaces = (try? c.decode([CustomRaceDto].self, forKey: .customRaces)) ?? []
        customRacesWarning = (try? c.decodeIfPresent(String.self, forKey: .customRacesWarning)) ?? nil
    }
}

struct SetupRaceDto: Codable, Identifiable, Hashable {
    var id: String { key }
    let key: String
    let name: String
    let colorHex: String
    let thumbnail: String?
    let logo: String?
    let assetFolder: String
    let emperorName: String
    let shortDescription: String
    let description: String
    let available: Bool
    /// Raza de contenido adicional.
    let dlc: Bool
    let audio: String?
    let perks: [SetupRacePerkDto]

    enum CodingKeys: String, CodingKey {
        case key, name, colorHex, thumbnail, logo, assetFolder, emperorName, shortDescription, description, available, dlc, audio, perks
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        name = (try? c.decode(String.self, forKey: .name)) ?? key
        colorHex = (try? c.decode(String.self, forKey: .colorHex)) ?? "#00BCFF"
        thumbnail = try? c.decodeIfPresent(String.self, forKey: .thumbnail)
        logo = try? c.decodeIfPresent(String.self, forKey: .logo)
        assetFolder = (try? c.decode(String.self, forKey: .assetFolder)) ?? "UNKNOWN"
        emperorName = (try? c.decode(String.self, forKey: .emperorName)) ?? ""
        shortDescription = (try? c.decode(String.self, forKey: .shortDescription)) ?? ""
        description = (try? c.decode(String.self, forKey: .description)) ?? ""
        available = (try? c.decode(Bool.self, forKey: .available)) ?? true
        dlc = (try? c.decode(Bool.self, forKey: .dlc)) ?? false
        audio = try? c.decodeIfPresent(String.self, forKey: .audio)
        perks = (try? c.decode([SetupRacePerkDto].self, forKey: .perks)) ?? []
    }
}

struct SetupRacePerkDto: Codable, Identifiable, Hashable {
    var id: String { "\(icon ?? "")|\(text)" }
    let icon: String?
    let text: String
    let tooltip: String?

    enum CodingKeys: String, CodingKey { case icon, text, tooltip }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        icon = try? c.decodeIfPresent(String.self, forKey: .icon)
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        tooltip = try? c.decodeIfPresent(String.self, forKey: .tooltip)
    }
}

struct SetupStereotypeDto: Codable, Identifiable, Hashable {
    var id: String { key }
    let key: String
    let name: String
    let assetFolder: String
    let colorHex: String?
    let emperorName: String?

    enum CodingKeys: String, CodingKey { case key, name, assetFolder, colorHex, emperorName }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        name = (try? c.decode(String.self, forKey: .name)) ?? key
        assetFolder = (try? c.decode(String.self, forKey: .assetFolder)) ?? "HUMAN"
        colorHex = try? c.decodeIfPresent(String.self, forKey: .colorHex)
        emperorName = try? c.decodeIfPresent(String.self, forKey: .emperorName)
    }
}

struct PerkCatalogDto: Codable, Hashable {
    let maxScore: Int
    let categories: [PerkCategoryDto]

    init(maxScore: Int, categories: [PerkCategoryDto]) {
        self.maxScore = maxScore
        self.categories = categories
    }

    enum CodingKeys: String, CodingKey { case maxScore, categories }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        maxScore = (try? c.decode(Int.self, forKey: .maxScore)) ?? 10
        categories = (try? c.decode([PerkCategoryDto].self, forKey: .categories)) ?? []
    }
}

struct PerkCategoryDto: Codable, Identifiable, Hashable {
    var id: String { key }
    let key: String
    let name: String
    let perks: [PerkDefDto]

    enum CodingKeys: String, CodingKey { case key, name, perks }

    init(key: String, name: String, perks: [PerkDefDto]) { self.key = key; self.name = name; self.perks = perks }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        name = (try? c.decode(String.self, forKey: .name)) ?? key
        perks = (try? c.decode([PerkDefDto].self, forKey: .perks)) ?? []
    }
}

struct PerkDefDto: Codable, Identifiable, Hashable {
    var id: String { key }
    let key: String
    let name: String
    let icon: String?
    let defaultLevel: Int
    let exclusions: [String]
    let levels: [PerkLevelDto]

    enum CodingKeys: String, CodingKey { case key, name, icon, defaultLevel, exclusions, levels }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        name = (try? c.decode(String.self, forKey: .name)) ?? key
        icon = try? c.decodeIfPresent(String.self, forKey: .icon)
        defaultLevel = (try? c.decode(Int.self, forKey: .defaultLevel)) ?? 0
        exclusions = (try? c.decode([String].self, forKey: .exclusions)) ?? []
        levels = (try? c.decode([PerkLevelDto].self, forKey: .levels)) ?? []
    }
}

struct PerkLevelDto: Codable, Identifiable, Hashable {
    var id: Int { level }
    let level: Int
    let name: String
    let description: String?
    let icon: String?
    let score: Int

    enum CodingKeys: String, CodingKey { case level, name, description, icon, score }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        level = try c.decode(Int.self, forKey: .level)
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        description = try? c.decodeIfPresent(String.self, forKey: .description)
        icon = try? c.decodeIfPresent(String.self, forKey: .icon)
        score = (try? c.decode(Int.self, forKey: .score)) ?? 0
    }
}

struct SetupOptionDto: Codable, Identifiable, Hashable {
    var id: String { key }
    let key: String
    let name: String
    let description: String?

    enum CodingKeys: String, CodingKey { case key, name, description }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        name = (try? c.decode(String.self, forKey: .name)) ?? key
        description = try? c.decodeIfPresent(String.self, forKey: .description)
    }
}

struct GalaxySizeOptionDto: Codable, Identifiable, Hashable {
    var id: String { key }
    let key: String
    let name: String
    let maxPlayers: Int
    let recommendedPlayers: Int?

    enum CodingKeys: String, CodingKey { case key, name, maxPlayers, recommendedPlayers }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        name = (try? c.decode(String.self, forKey: .name)) ?? key
        maxPlayers = (try? c.decode(Int.self, forKey: .maxPlayers)) ?? 6
        recommendedPlayers = try? c.decodeIfPresent(Int.self, forKey: .recommendedPlayers)
    }
}

struct GalaxyModelOptionDto: Codable, Identifiable, Hashable {
    var id: String { key }
    let key: String
    let name: String
    let description: String?
    let sizes: [GalaxySizeOptionDto]

    enum CodingKeys: String, CodingKey { case key, name, description, sizes }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        name = (try? c.decode(String.self, forKey: .name)) ?? key
        description = try? c.decodeIfPresent(String.self, forKey: .description)
        sizes = (try? c.decode([GalaxySizeOptionDto].self, forKey: .sizes)) ?? []
    }
}

struct GalaxyOptionsDto: Codable, Hashable {
    let models: [GalaxyModelOptionDto]
    let startPoints: [SetupOptionDto]
    let planetaryDensities: [SetupOptionDto]
    let difficulties: [SetupOptionDto]
    let researchSpeeds: [SetupOptionDto]
    let productionSpeeds: [SetupOptionDto]
    let populationGrowthSpeeds: [SetupOptionDto]
    let tooltips: [String: String]

    enum CodingKeys: String, CodingKey {
        case models, startPoints, planetaryDensities, difficulties
        case researchSpeeds, productionSpeeds, populationGrowthSpeeds, tooltips
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        models = (try? c.decode([GalaxyModelOptionDto].self, forKey: .models)) ?? []
        startPoints = (try? c.decode([SetupOptionDto].self, forKey: .startPoints)) ?? []
        planetaryDensities = (try? c.decode([SetupOptionDto].self, forKey: .planetaryDensities)) ?? []
        difficulties = (try? c.decode([SetupOptionDto].self, forKey: .difficulties)) ?? []
        researchSpeeds = (try? c.decode([SetupOptionDto].self, forKey: .researchSpeeds)) ?? []
        productionSpeeds = (try? c.decode([SetupOptionDto].self, forKey: .productionSpeeds)) ?? []
        populationGrowthSpeeds = (try? c.decode([SetupOptionDto].self, forKey: .populationGrowthSpeeds)) ?? []
        tooltips = (try? c.decode([String: String].self, forKey: .tooltips)) ?? [:]
    }
}

struct VictoryDefaultsDto: Codable, Hashable {
    var economic: Bool
    var diplomatic: Bool
    var technological: Bool
    var excellence: Bool
    var maxTurns: Int

    init(economic: Bool = true, diplomatic: Bool = true, technological: Bool = true, excellence: Bool = true, maxTurns: Int = 500) {
        self.economic = economic
        self.diplomatic = diplomatic
        self.technological = technological
        self.excellence = excellence
        self.maxTurns = maxTurns
    }

    enum CodingKeys: String, CodingKey { case economic, diplomatic, technological, excellence, maxTurns }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        economic = (try? c.decode(Bool.self, forKey: .economic)) ?? true
        diplomatic = (try? c.decode(Bool.self, forKey: .diplomatic)) ?? true
        technological = (try? c.decode(Bool.self, forKey: .technological)) ?? true
        excellence = (try? c.decode(Bool.self, forKey: .excellence)) ?? true
        maxTurns = (try? c.decode(Int.self, forKey: .maxTurns)) ?? 500
    }
}

struct SetupDefaultsDto: Codable, Hashable {
    let raceKey: String
    let galaxyModel: String
    let galaxySize: String
    let startPoint: String
    let planetaryDensity: String
    let difficulty: String
    let researchSpeed: String
    let productionSpeed: String
    let populationGrowthSpeed: String
    let opponents: Int
    let allowPirates: Bool
    let allowMonsters: Bool
    let allowRandomEvents: Bool
    let allowIndependentPlanets: Bool
    let allowPerks: Bool
    let spawnEarlyGamePlanets: Bool
    let antarans: Bool
    let victory: VictoryDefaultsDto

    enum CodingKeys: String, CodingKey {
        case raceKey, galaxyModel, galaxySize, startPoint, planetaryDensity
        case difficulty, researchSpeed, productionSpeed, populationGrowthSpeed
        case opponents, allowPirates, allowMonsters, allowRandomEvents, allowIndependentPlanets, allowPerks, spawnEarlyGamePlanets, antarans, victory
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        raceKey = (try? c.decode(String.self, forKey: .raceKey)) ?? "race_humans"
        galaxyModel = (try? c.decode(String.self, forKey: .galaxyModel)) ?? ""
        galaxySize = (try? c.decode(String.self, forKey: .galaxySize)) ?? ""
        startPoint = (try? c.decode(String.self, forKey: .startPoint)) ?? ""
        planetaryDensity = (try? c.decode(String.self, forKey: .planetaryDensity)) ?? ""
        difficulty = (try? c.decode(String.self, forKey: .difficulty)) ?? ""
        researchSpeed = (try? c.decode(String.self, forKey: .researchSpeed)) ?? ""
        productionSpeed = (try? c.decode(String.self, forKey: .productionSpeed)) ?? ""
        populationGrowthSpeed = (try? c.decode(String.self, forKey: .populationGrowthSpeed)) ?? ""
        opponents = (try? c.decode(Int.self, forKey: .opponents)) ?? 5
        allowPirates = (try? c.decode(Bool.self, forKey: .allowPirates)) ?? true
        allowMonsters = (try? c.decode(Bool.self, forKey: .allowMonsters)) ?? true
        allowRandomEvents = (try? c.decode(Bool.self, forKey: .allowRandomEvents)) ?? true
        allowIndependentPlanets = (try? c.decode(Bool.self, forKey: .allowIndependentPlanets)) ?? true
        allowPerks = (try? c.decode(Bool.self, forKey: .allowPerks)) ?? true
        spawnEarlyGamePlanets = (try? c.decode(Bool.self, forKey: .spawnEarlyGamePlanets)) ?? true
        antarans = (try? c.decode(Bool.self, forKey: .antarans)) ?? true
        victory = (try? c.decode(VictoryDefaultsDto.self, forKey: .victory)) ?? VictoryDefaultsDto()
    }
}

struct CustomRaceDto: Codable, Identifiable, Hashable {
    var id: String { key }
    let key: String
    let name: String
    let emperorName: String
    let stereotypeKey: String
    let colorHex: String?
    let perks: [String: Int]
    let score: Int
    let readOnly: Bool

    init(key: String, name: String, emperorName: String, stereotypeKey: String, colorHex: String? = nil, perks: [String: Int], score: Int, readOnly: Bool = false) {
        self.key = key
        self.name = name
        self.emperorName = emperorName
        self.stereotypeKey = stereotypeKey
        self.colorHex = colorHex
        self.perks = perks
        self.score = score
        self.readOnly = readOnly
    }

    enum CodingKeys: String, CodingKey {
        case key, name, emperorName, stereotypeKey, colorHex, perks, score, readOnly
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        name = (try? c.decode(String.self, forKey: .name)) ?? "Custom Race"
        emperorName = (try? c.decode(String.self, forKey: .emperorName)) ?? ""
        stereotypeKey = (try? c.decode(String.self, forKey: .stereotypeKey)) ?? "race_humans"
        colorHex = try? c.decodeIfPresent(String.self, forKey: .colorHex)
        perks = (try? c.decode([String: Int].self, forKey: .perks)) ?? [:]
        score = (try? c.decode(Int.self, forKey: .score)) ?? 0
        readOnly = (try? c.decode(Bool.self, forKey: .readOnly)) ?? false
    }
}

struct CustomRaceValidateDto: Codable, Hashable {
    let score: Int
    let maxScore: Int
    let valid: Bool
    let errors: [String]

    enum CodingKeys: String, CodingKey { case score, maxScore, valid, errors }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        score = (try? c.decode(Int.self, forKey: .score)) ?? 0
        maxScore = (try? c.decode(Int.self, forKey: .maxScore)) ?? 10
        valid = (try? c.decode(Bool.self, forKey: .valid)) ?? false
        errors = (try? c.decode([String].self, forKey: .errors)) ?? []
    }
}

struct CustomRaceDeleteDto: Codable {
    let ok: Bool
}

/// Borrador de raza personalizada usado por CustomRaceView y enviado a `new_game`.
struct CustomRaceDraft: Hashable {
    var savedKey: String? = nil
    var name: String = "Custom Empire"
    var emperorName: String = ""
    var stereotypeKey: String = "race_humans"
    var perks: [String: Int] = [:]
}

// MARK: - Persistencia de la configuración de partida nueva (`match_setup.json`)

enum MatchSetupRaceKind: String, Codable {
    case standard
    case random
    case custom
}

struct PersistedVictorySettings: Codable {
    var economic: Bool?
    var diplomatic: Bool?
    var technological: Bool?
    var excellence: Bool?
    var maxTurns: Int?
}

/// Estado persistido de `NewGameFlow`. Todos los campos son opcionales al decodificar
/// para que un archivo parcial caiga al valor por defecto del servidor solo en lo que falte.
/// Contenido de la raza personalizada elegida: un borrador aplicado con DONE sin SAVE no existe en `custom_races.json`,
/// así que se guarda aquí para poder recuperarlo al reiniciar. `presetKey` es el preset persistido en que se basa (si lo hay).
struct PersistedCustomRace: Codable {
    var presetKey: String?
    var name: String?
    var emperorName: String?
    var stereotypeKey: String?
    var perks: [String: Int]?
    var score: Int?
    var colorHex: String?
}

struct PersistedMatchSetup: Codable {
    var raceKind: MatchSetupRaceKind?
    var raceKey: String?
    var customRace: PersistedCustomRace?
    var playerName: String?

    var galaxyModel: String?
    var galaxySize: String?
    var galaxyNebula: String?
    var difficulty: String?

    var opponents: Int?
    var opponentRaces: [String]?

    var startPoint: String?
    var planetaryDensity: String?
    var researchSpeed: String?
    var productionSpeed: String?
    var populationGrowthSpeed: String?

    var allowPirates: Bool?
    var allowMonsters: Bool?
    var allowRandomEvents: Bool?
    var allowIndependentPlanets: Bool?
    var allowPerks: Bool?
    var spawnEarlyGamePlanets: Bool?
    var antarans: Bool?

    var victory: PersistedVictorySettings?

    var seedIsManual: Bool?
    var seed: Int?
}

enum MatchSetupPersistence {
    /// Ruta del JSON: `MOO_MATCH_SETUP_FILE` (solo para pruebas) o `~/Library/Application Support/Hatysa/match_setup.json`.
    static var fileURL: URL {
        if let raw = ProcessInfo.processInfo.environment["MOO_MATCH_SETUP_FILE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Hatysa/match_setup.json")
    }

    /// Resultado de leer el archivo: lo que se pudo recuperar y, si el archivo estaba dañado, el aviso para el jugador.
    struct LoadResult {
        var setup: PersistedMatchSetup?
        var warning: String?
    }

    /// Si el archivo ilegible no se pudo copiar, no se escribe encima (así no se pierde el original).
    private static var overwriteBlocked = false

    static func load() -> LoadResult {
        let url = fileURL
        overwriteBlocked = false
        guard FileManager.default.fileExists(atPath: url.path) else { return LoadResult() }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            fputs("[NewGameFlow] No se pudo leer \(url.path): \(error.localizedDescription)\n", stderr)
            overwriteBlocked = true
            return LoadResult(setup: nil, warning: "Could not read the saved match settings. Using defaults.")
        }
        do {
            return LoadResult(setup: try JSONDecoder().decode(PersistedMatchSetup.self, from: data), warning: nil)
        } catch {
            fputs("[NewGameFlow] Archivo ilegible \(url.path): \(error.localizedDescription)\n", stderr)
        }
        // Dañado: copia antes de que el primer guardado lo reemplace y recupera los campos que sí se puedan leer.
        let backup = backupUnreadable(url: url, data: data)
        if backup == nil { overwriteBlocked = true }
        let recovered = recover(data)
        let copyNote = backup.map { " A copy was kept as \($0.lastPathComponent)." } ?? " Backup failed. The original file was not changed."
        let head = recovered == nil
            ? "Saved match settings are corrupted; using defaults."
            : "The saved match settings were damaged. Unreadable fields use defaults."
        return LoadResult(setup: recovered, warning: head + copyNote)
    }

    /// Copia `match_setup.json.ilegible-<fecha>` junto al original (sin duplicar si ya hay una copia idéntica).
    private static func backupUnreadable(url: URL, data: Data) -> URL? {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent + ".ilegible-"
        if let names = try? fm.contentsOfDirectory(atPath: dir.path) {
            for n in names where n.hasPrefix(prefix) {
                let u = dir.appendingPathComponent(n)
                if let d = try? Data(contentsOf: u), d == data { return u }
            }
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        var dest = dir.appendingPathComponent(prefix + f.string(from: Date()))
        var n = 1
        while fm.fileExists(atPath: dest.path) {
            n += 1
            dest = dir.appendingPathComponent(prefix + f.string(from: Date()) + "-\(n)")
        }
        do {
            try data.write(to: dest, options: .atomic)
            return dest
        } catch {
            fputs("[NewGameFlow] No se pudo copiar \(url.path): \(error.localizedDescription)\n", stderr)
            return nil
        }
    }

    /// Conserva solo las claves que decodifican por separado (y, en `victory`, solo sus subclaves legibles).
    private static func recover(_ data: Data) -> PersistedMatchSetup? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        func decodes(_ dict: [String: Any]) -> Bool {
            guard JSONSerialization.isValidJSONObject(dict), let d = try? JSONSerialization.data(withJSONObject: dict) else { return false }
            return (try? JSONDecoder().decode(PersistedMatchSetup.self, from: d)) != nil
        }
        var good: [String: Any] = [:]
        for (k, v) in obj {
            if k == "victory", let sub = v as? [String: Any] {
                var okSub: [String: Any] = [:]
                for (sk, sv) in sub where decodes(["victory": [sk: sv]]) { okSub[sk] = sv }
                if !okSub.isEmpty { good[k] = okSub }
            } else if decodes([k: v]) {
                good[k] = v
            }
        }
        guard !good.isEmpty, JSONSerialization.isValidJSONObject(good),
              let d = try? JSONSerialization.data(withJSONObject: good) else { return nil }
        return try? JSONDecoder().decode(PersistedMatchSetup.self, from: d)
    }

    static func save(_ setup: PersistedMatchSetup) {
        let url = fileURL
        if overwriteBlocked { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(setup)
            try data.write(to: url, options: .atomic)
        } catch {
            fputs("[NewGameFlow] No se pudo guardar \(url.path): \(error.localizedDescription)\n", stderr)
        }
    }
}

// MARK: - Borrador de la partida nueva compartido entre las pantallas de menú

/// Borrador de la partida nueva que comparten `RaceSelectionView`, `CustomRaceView` y `MatchSetupView`.
/// Vive en `GameStore.newGameFlow`.
@MainActor
final class NewGameFlow: ObservableObject {
    // Catálogo cargado desde `setup_options`
    @Published var options: SetupOptionsDto?
    @Published var customRaces: [CustomRaceDto] = []
    @Published var isLoadingOptions = false
    @Published var loadError: String?
    @Published var startError: String?
    /// Aviso informativo (archivo de ajustes dañado, forma de galaxia sin tamaño apto…); se descarta con la ×.
    @Published var setupNotice: String?
    /// Aviso del servidor sobre `custom_races.json` dañado (Race Selection y Custom Race).
    @Published var customRacesNotice: String?
    @Published var isStartingGame = false

    // Raza elegida por el jugador
    @Published var raceKey: String = "race_humans" { didSet { scheduleSave() } }
    @Published var selectedCustomRace: CustomRaceDto? = nil { didSet { scheduleSave() } }
    /// Preset persistido (`custom_races.json`) en que se basa `selectedCustomRace`, o nil si es un borrador aplicado con DONE
    /// que nunca se guardó. Es distinto de `selectedCustomRace.key`, que para un borrador es la clave de juego (`race_xxx_custom`).
    @Published var selectedCustomPresetKey: String? = nil { didSet { scheduleSave() } }
    @Published var playerName: String = "" { didSet { scheduleSave() } }

    // Borrador del editor de raza personalizada (CustomRaceView)
    @Published var customDraft = CustomRaceDraft()
    /// Cambia cada vez que el editor pasa a otro borrador (abrir, «+ NEW», cargar un preset). Las respuestas tardías de
    /// SAVE/DELETE solo tocan el editor si siguen siendo del mismo borrador.
    private(set) var customDraftGeneration = 0

    // Configuración básica de la galaxia
    @Published var galaxyModel: String = "" { didSet { scheduleSave() } }
    @Published var galaxySize: String = "" { didSet { scheduleSave() } }
    @Published var galaxyNebula: String = GalaxyNebulaCatalog.randomKey { didSet { scheduleSave() } }
    @Published var difficulty: String = "" { didSet { scheduleSave() } }
    @Published var opponents: Int = 5 { didSet { scheduleSave() } }
    @Published var opponentRaces: [String] = Array(repeating: "race_random", count: 5) { didSet { scheduleSave() } }

    // Opciones avanzadas
    @Published var startPoint: String = "" { didSet { scheduleSave() } }
    @Published var planetaryDensity: String = "" { didSet { scheduleSave() } }
    @Published var researchSpeed: String = "" { didSet { scheduleSave() } }
    @Published var productionSpeed: String = "" { didSet { scheduleSave() } }
    @Published var populationGrowthSpeed: String = "" { didSet { scheduleSave() } }
    @Published var allowPirates: Bool = true { didSet { scheduleSave() } }
    @Published var allowMonsters: Bool = true { didSet { scheduleSave() } }
    @Published var allowRandomEvents: Bool = true { didSet { scheduleSave() } }
    @Published var allowIndependentPlanets: Bool = true { didSet { scheduleSave() } }
    @Published var allowPerks: Bool = true { didSet { scheduleSave() } }
    @Published var spawnEarlyGamePlanets: Bool = true { didSet { scheduleSave() } }
    @Published var antarans: Bool = true { didSet { scheduleSave() } }
    @Published var victory = VictoryDefaultsDto() { didSet { scheduleSave() } }
    @Published var seedText: String = "" { didSet { scheduleSave() } }
    @Published var seedIsManual: Bool = false { didSet { scheduleSave() } }

    /// Marca si ya aplicamos los valores por defecto del servidor al borrador.
    private(set) var defaultsApplied = false
    /// Evita guardar mientras se cargan los defaults o se restaura el JSON guardado.
    private var isApplyingState = false
    private var saveTask: Task<Void, Never>?

    /// Invalida el catálogo de `setup_options` tras recargar mods para que la próxima visita a Race Selection lo recargue del servidor.
    func invalidateCatalogForModChange() {
        saveTask?.cancel()
        saveTask = nil
        options = nil
        defaultsApplied = false
        loadError = nil
        startError = nil
        customRaces = []
    }

    /// Aplica los valores por defecto de `setup_options` al borrador la primera vez (o cuando se reinicia).
    /// Si `loadSaved` es true, superpone lo guardado en `match_setup.json` validando cada clave contra `opts`.
    func applyOptions(_ opts: SetupOptionsDto, resetDraft: Bool = false, loadSaved: Bool = true) {
        options = opts
        customRaces = opts.customRaces
        if let w = opts.customRacesWarning, !w.isEmpty { customRacesNotice = w }
        guard resetDraft || !defaultsApplied else {
            syncOpponentsArray()
            return
        }

        isApplyingState = true
        defer { isApplyingState = false }

        defaultsApplied = true
        let d = opts.defaults

        if let race = opts.races.first(where: { $0.key == d.raceKey && $0.available })
            ?? opts.races.first(where: { $0.available }) {
            raceKey = race.key
            playerName = race.emperorName
        } else {
            raceKey = d.raceKey
            playerName = ""
        }
        selectedCustomRace = nil
        selectedCustomPresetKey = nil

        galaxyModel = opts.galaxy.models.contains(where: { $0.key == d.galaxyModel })
            ? d.galaxyModel
            : (opts.galaxy.models.first?.key ?? "")
        let sizes = sizesForModel(galaxyModel, in: opts)
        if sizes.contains(where: { $0.key == d.galaxySize }) {
            galaxySize = d.galaxySize
        } else {
            galaxySize = sizes.first?.key ?? d.galaxySize
        }

        galaxyNebula = GalaxyNebulaCatalog.randomKey
        startPoint = opts.galaxy.startPoints.contains(where: { $0.key == d.startPoint })
            ? d.startPoint
            : (opts.galaxy.startPoints.first?.key ?? "")
        planetaryDensity = opts.galaxy.planetaryDensities.contains(where: { $0.key == d.planetaryDensity })
            ? d.planetaryDensity
            : (opts.galaxy.planetaryDensities.first?.key ?? "")
        difficulty = opts.galaxy.difficulties.contains(where: { $0.key == d.difficulty })
            ? d.difficulty
            : (opts.galaxy.difficulties.first?.key ?? "")
        researchSpeed = opts.galaxy.researchSpeeds.contains(where: { $0.key == d.researchSpeed })
            ? d.researchSpeed
            : (opts.galaxy.researchSpeeds.first?.key ?? "")
        productionSpeed = opts.galaxy.productionSpeeds.contains(where: { $0.key == d.productionSpeed })
            ? d.productionSpeed
            : (opts.galaxy.productionSpeeds.first?.key ?? "")
        populationGrowthSpeed = opts.galaxy.populationGrowthSpeeds.contains(where: { $0.key == d.populationGrowthSpeed })
            ? d.populationGrowthSpeed
            : (opts.galaxy.populationGrowthSpeeds.first?.key ?? "")

        allowPirates = d.allowPirates
        allowMonsters = d.allowMonsters
        allowRandomEvents = d.allowRandomEvents
        allowIndependentPlanets = d.allowIndependentPlanets
        allowPerks = d.allowPerks
        spawnEarlyGamePlanets = d.spawnEarlyGamePlanets
        antarans = d.antarans
        victory = d.victory

        let maxOpp = maxOpponentsForCurrentSize
        opponents = max(1, min(d.opponents, maxOpp))
        opponentRaces = Array(repeating: "race_random", count: opponents)

        if resetDraft || seedText.isEmpty {
            randomizeSeed()
        }

        if loadSaved {
            let result = MatchSetupPersistence.load()
            if let warning = result.warning { setupNotice = warning }
            if let saved = result.setup { applySaved(saved, over: opts) }
        }
    }

    /// Vuelve a los valores por defecto del servidor (conservando la raza/líder elegidos en RaceSelection),
    /// genera una semilla nueva no manual y sobrescribe `match_setup.json`.
    /// Solo restablece los ajustes de partida: la lista de razas personalizadas es la vigente, no la de la primera consulta.
    func resetToDefaults(_ opts: SetupOptionsDto) {
        let keepCustom = selectedCustomRace
        let keepPreset = selectedCustomPresetKey
        let keepRace = raceKey
        let keepName = playerName
        let keepList = customRaces
        applyOptions(opts, resetDraft: true, loadSaved: false)
        isApplyingState = true
        customRaces = keepList
        selectedCustomRace = keepCustom
        selectedCustomPresetKey = keepPreset
        raceKey = keepRace
        playerName = keepName
        isApplyingState = false
        startError = nil
        reconcileCustomSelection()
        saveNow()
    }

    /// Reconcilia la raza personalizada elegida con la lista vigente de presets, por clave:
    /// refresca el contenido si la selección es el propio preset y lo suelta si el preset ya no existe.
    func reconcileCustomSelection() {
        guard let sel = selectedCustomRace else { return }
        guard let pk = selectedCustomPresetKey else { return }
        if let preset = customRaces.first(where: { $0.key == pk }) {
            if sel.key == pk, sel != preset { selectedCustomRace = preset }
        } else {
            selectedCustomPresetKey = nil
            if sel.key == pk { fallbackToDefaultRace() }
        }
    }

    /// Raza por defecto del servidor (o la primera disponible) cuando la elegida deja de existir.
    func fallbackToDefaultRace() {
        selectedCustomRace = nil
        selectedCustomPresetKey = nil
        if let opts = options,
           let race = opts.races.first(where: { $0.key == opts.defaults.raceKey && $0.available })
            ?? opts.races.first(where: { $0.available }) {
            selectStandardRace(race)
        } else {
            raceKey = "race_humans"
        }
        saveNow()
    }

    /// Aplica los campos guardados sobre los valores por defecto del servidor, validando cada clave.
    private func applySaved(_ saved: PersistedMatchSetup, over opts: SetupOptionsDto) {
        let availableRaces = opts.races.filter(\.available)
        let availableRaceKeys = Set(availableRaces.map(\.key))

        // Raza elegida y nombre del líder
        switch saved.raceKind {
        case .custom:
            let knownStereo: (String) -> Bool = { k in
                opts.stereotypes.contains(where: { $0.key == k }) || opts.races.contains(where: { $0.key == k })
            }
            if let pc = saved.customRace, let stereo = pc.stereotypeKey, knownStereo(stereo) {
                // Contenido guardado: sirve también para un borrador aplicado con DONE que nunca llegó a SAVE.
                let key = saved.raceKey ?? "\(stereo)_custom"
                let preset = pc.presetKey.flatMap { k in opts.customRaces.first(where: { $0.key == k }) }
                if let preset, preset.key == key {
                    selectedCustomRace = preset
                } else {
                    selectedCustomRace = CustomRaceDto(
                        key: key,
                        name: pc.name ?? "Custom Empire",
                        emperorName: pc.emperorName ?? "",
                        stereotypeKey: stereo,
                        colorHex: pc.colorHex,
                        perks: pc.perks ?? [:],
                        score: pc.score ?? 0
                    )
                }
                selectedCustomPresetKey = preset?.key
                raceKey = key
                playerName = saved.playerName ?? pc.emperorName ?? ""
            } else if let key = saved.raceKey, let custom = opts.customRaces.first(where: { $0.key == key }) {
                selectedCustomRace = custom
                selectedCustomPresetKey = custom.key
                raceKey = custom.key
                playerName = saved.playerName ?? custom.emperorName
            }
        case .random:
            selectedCustomRace = nil
            selectedCustomPresetKey = nil
            raceKey = "race_random"
            playerName = saved.playerName ?? ""
        case .standard:
            if let key = saved.raceKey, let race = availableRaces.first(where: { $0.key == key }) {
                selectedCustomRace = nil
                selectedCustomPresetKey = nil
                raceKey = race.key
                playerName = saved.playerName ?? race.emperorName
            }
        case nil:
            if saved.raceKey == "race_random" {
                selectedCustomRace = nil
                selectedCustomPresetKey = nil
                raceKey = "race_random"
                playerName = saved.playerName ?? ""
            } else if let key = saved.raceKey, let race = availableRaces.first(where: { $0.key == key }) {
                selectedCustomRace = nil
                selectedCustomPresetKey = nil
                raceKey = race.key
                playerName = saved.playerName ?? race.emperorName
            } else if saved.raceKey == nil, let name = saved.playerName {
                playerName = name
            }
        }

        // Galaxia y dificultad
        if let model = saved.galaxyModel, model == Self.random || opts.galaxy.models.contains(where: { $0.key == model }) {
            galaxyModel = model
        }
        let sizes = sizesForModel(galaxyModel, in: opts)
        if galaxyModel == Self.random || saved.galaxySize == Self.random {
            galaxySize = Self.random
        } else if let size = saved.galaxySize, sizes.contains(where: { $0.key == size }) {
            galaxySize = size
        } else if !sizes.contains(where: { $0.key == galaxySize }), let first = sizes.first {
            galaxySize = first.key
        }

        if let nebula = saved.galaxyNebula, GalaxyNebulaCatalog.isValidSelection(nebula) {
            galaxyNebula = nebula
        }
        if let start = saved.startPoint, opts.galaxy.startPoints.contains(where: { $0.key == start }) {
            startPoint = start
        }
        if let density = saved.planetaryDensity, opts.galaxy.planetaryDensities.contains(where: { $0.key == density }) {
            planetaryDensity = density
        }
        if let diff = saved.difficulty, opts.galaxy.difficulties.contains(where: { $0.key == diff }) {
            difficulty = diff
        }

        if let r = saved.researchSpeed, opts.galaxy.researchSpeeds.contains(where: { $0.key == r }) {
            researchSpeed = r
        }
        if let p = saved.productionSpeed, opts.galaxy.productionSpeeds.contains(where: { $0.key == p }) {
            productionSpeed = p
        }
        if let g = saved.populationGrowthSpeed, opts.galaxy.populationGrowthSpeeds.contains(where: { $0.key == g }) {
            populationGrowthSpeed = g
        }

        // Opciones booleanas de galaxia
        if let v = saved.allowPirates { allowPirates = v }
        if let v = saved.allowMonsters { allowMonsters = v }
        if let v = saved.allowRandomEvents { allowRandomEvents = v }
        if let v = saved.allowIndependentPlanets { allowIndependentPlanets = v }
        if let v = saved.allowPerks { allowPerks = v }
        if let v = saved.spawnEarlyGamePlanets { spawnEarlyGamePlanets = v }
        if let v = saved.antarans { antarans = v }

        // Condiciones de victoria y límite de turnos
        if let sv = saved.victory {
            var next = victory
            if let v = sv.economic { next.economic = v }
            if let v = sv.diplomatic { next.diplomatic = v }
            if let v = sv.technological { next.technological = v }
            if let v = sv.excellence { next.excellence = v }
            if let turns = sv.maxTurns { next.maxTurns = max(1, min(5000, turns)) }
            victory = next
        }

        // Rivales ajustados al máximo del tamaño actual
        let maxOpp = maxOpponentsForCurrentSize
        opponents = max(1, min(saved.opponents ?? opponents, maxOpp))
        if let savedRaces = saved.opponentRaces {
            let validated = savedRaces.map { key in
                (key == "race_random" || availableRaceKeys.contains(key)) ? key : "race_random"
            }
            opponentRaces = Array(validated.prefix(opponents))
        } else {
            opponentRaces = Array(opponentRaces.prefix(opponents))
        }
        syncOpponentsArray()

        // Semilla: solo se reusa si el jugador la escribió a mano
        if saved.seedIsManual == true, let manualSeed = saved.seed, manualSeed >= 0, manualSeed <= Int(Int32.max) {
            seedIsManual = true
            seedText = String(manualSeed)
        }
    }

    private func scheduleSave() {
        guard defaultsApplied, !isApplyingState else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            self.saveNow()
        }
    }

    /// Escribe inmediatamente el borrador actual en `match_setup.json` (si ya se cargaron las opciones).
    func saveNow() {
        guard defaultsApplied, options != nil else { return }
        saveTask?.cancel()
        saveTask = nil
        MatchSetupPersistence.save(snapshotForPersistence())
    }

    private func snapshotForPersistence() -> PersistedMatchSetup {
        let kind: MatchSetupRaceKind
        let persistedRaceKey: String
        var persistedCustom: PersistedCustomRace?
        if let custom = selectedCustomRace {
            kind = .custom
            persistedRaceKey = custom.key
            persistedCustom = PersistedCustomRace(
                presetKey: selectedCustomPresetKey,
                name: custom.name,
                emperorName: custom.emperorName,
                stereotypeKey: custom.stereotypeKey,
                perks: custom.perks,
                score: custom.score,
                colorHex: custom.colorHex
            )
        } else if raceKey == "race_random" {
            kind = .random
            persistedRaceKey = "race_random"
        } else {
            kind = .standard
            persistedRaceKey = raceKey
        }

        var normalizedOpponents = Array(opponentRaces.prefix(opponents))
        if normalizedOpponents.count < opponents {
            normalizedOpponents.append(contentsOf: Array(repeating: "race_random", count: opponents - normalizedOpponents.count))
        }

        let persistedSeed: Int? = seedIsManual ? parsedSeed.flatMap { $0 >= 0 ? $0 : nil } : nil

        return PersistedMatchSetup(
            raceKind: kind,
            raceKey: persistedRaceKey,
            customRace: persistedCustom,
            playerName: playerName,
            galaxyModel: galaxyModel,
            galaxySize: galaxySize,
            galaxyNebula: galaxyNebula,
            difficulty: difficulty,
            opponents: opponents,
            opponentRaces: normalizedOpponents,
            startPoint: startPoint,
            planetaryDensity: planetaryDensity,
            researchSpeed: researchSpeed,
            productionSpeed: productionSpeed,
            populationGrowthSpeed: populationGrowthSpeed,
            allowPirates: allowPirates,
            allowMonsters: allowMonsters,
            allowRandomEvents: allowRandomEvents,
            allowIndependentPlanets: allowIndependentPlanets,
            allowPerks: allowPerks,
            spawnEarlyGamePlanets: spawnEarlyGamePlanets,
            antarans: antarans,
            victory: PersistedVictorySettings(
                economic: victory.economic,
                diplomatic: victory.diplomatic,
                technological: victory.technological,
                excellence: victory.excellence,
                maxTurns: max(1, min(5000, victory.maxTurns))
            ),
            seedIsManual: seedIsManual && persistedSeed != nil,
            seed: persistedSeed
        )
    }

    // MARK: - Helpers de galaxia y rivales

    func sizesForModel(_ modelKey: String, in opts: SetupOptionsDto? = nil) -> [GalaxySizeOptionDto] {
        let source = opts ?? options
        return source?.galaxy.models.first(where: { $0.key == modelKey })?.sizes ?? []
    }

    static let random = "random"

    /// Tamaños que calzan con lo elegido: uno, los de una forma o los de todas («Random»).
    private var candidateGalaxies: [(model: String, size: GalaxySizeOptionDto)] {
        (options?.galaxy.models ?? []).filter { galaxyModel == Self.random || $0.key == galaxyModel }
            .flatMap { m in m.sizes.filter { galaxySize == Self.random || $0.key == galaxySize }.map { (m.key, $0) } }
    }

    /// Imperios que caben como máximo en la galaxia elegida.
    var maxEmpires: Int { max(2, candidateGalaxies.map(\.size.maxPlayers).max() ?? 6) }

    /// Máximo de rivales IA permitidos por el tamaño de galaxia actual.
    var maxOpponentsForCurrentSize: Int { maxEmpires - 1 }

    /// Forma y tamaño que se envían al crear la partida: «Random» se sortea aquí, solo entre las que tienen lugar para todos.
    func resolvedGalaxy() -> (model: String, size: String)? {
        candidateGalaxies.filter { $0.size.maxPlayers > opponents }.randomElement().map { ($0.model, $0.size.key) }
    }

    /// Los rivales elegidos se conservan; solo se quitan los que no caben.
    func setGalaxy(model: String, size: String) {
        galaxyModel = model
        galaxySize = size
        setOpponentsCount(opponents)
    }

    /// Razas base ya ocupadas por el jugador o por otro rival: el juego no admite dos imperios de la misma.
    func takenRaces(except index: Int) -> Set<String> {
        var taken = Set(opponentRaces.enumerated().filter { $0.offset != index }.map(\.element))
        taken.insert(selectedCustomRace?.stereotypeKey ?? raceKey)
        taken.remove("race_random")
        return taken
    }

    /// Un rival con la raza que el jugador acaba de elegir (o repetido) vuelve a «Random».
    func freeTakenRaces() {
        syncOpponentsArray()
        for i in opponentRaces.indices where takenRaces(except: i).contains(opponentRaces[i]) { opponentRaces[i] = "race_random" }
    }

    func setOpponentsCount(_ count: Int) {
        let clamped = max(1, min(count, maxOpponentsForCurrentSize))
        opponents = clamped
        syncOpponentsArray()
    }

    func syncOpponentsArray() {
        if opponentRaces.count < opponents {
            opponentRaces.append(contentsOf: Array(repeating: "race_random", count: opponents - opponentRaces.count))
        } else if opponentRaces.count > opponents {
            opponentRaces = Array(opponentRaces.prefix(opponents))
        }
    }

    func randomizeSeed() {
        seedIsManual = false
        seedText = String(Int.random(in: 1...65535))
    }

    /// Fin del flujo de NEW GAME (se salió de las tres pantallas: partida creada o vuelta al menú):
    /// una semilla automática se renueva para la próxima partida; la escrita a mano se conserva.
    func endSession() {
        guard defaultsApplied else { return }
        if !seedIsManual { randomizeSeed() }
    }

    /// Actualiza la semilla escrita por el usuario (solo dígitos, 0…Int32.max) y marca `seedIsManual`.
    func setManualSeedText(_ raw: String) {
        // Un valor fuera de rango se acepta tal cual (el campo muestra lo escrito) pero `seedError` lo marca y bloquea START.
        let digits = raw.filter { $0.isASCII && $0.isNumber }
        if digits != seedText {
            seedIsManual = !digits.isEmpty
            seedText = digits
        } else if raw != digits {
            objectWillChange.send()
        }
    }

    /// Aviso si la semilla escrita no cabe en un Int32 (el servidor la leería como ausente y elegiría una al azar).
    var seedError: String? {
        guard !seedText.isEmpty, parsedSeed == nil else { return nil }
        return "The seed must be between 0 and \(Int32.max)."
    }

    var parsedSeed: Int? {
        let trimmed = seedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let v = Int(trimmed), v >= 0, v <= Int(Int32.max) else { return nil }
        return v
    }

    // MARK: - Helpers de raza elegida

    /// Raza estándar actualmente elegida (o nil si está en `race_random` o custom).
    var selectedStandardRace: SetupRaceDto? {
        guard selectedCustomRace == nil, raceKey != "race_random" else { return nil }
        return options?.races.first(where: { $0.key == raceKey })
    }

    /// Carpeta de assets del líder/emblema para la selección actual (estándar o aspecto de custom).
    var effectiveAssetFolder: String {
        if let custom = selectedCustomRace {
            return assetFolder(forStereotypeKey: custom.stereotypeKey)
        }
        if raceKey == "race_random" { return "Random" }
        return selectedStandardRace?.assetFolder ?? "HUMAN"
    }

    var effectiveColorHex: String {
        if let custom = selectedCustomRace {
            if let hex = custom.colorHex, !hex.isEmpty { return hex }
            return options?.races.first(where: { $0.key == custom.stereotypeKey })?.colorHex ?? "#00BCFF"
        }
        if raceKey == "race_random" { return "#16F8D8" }
        return selectedStandardRace?.colorHex ?? "#00BCFF"
    }

    var effectiveDisplayName: String {
        if let custom = selectedCustomRace { return custom.name }
        if raceKey == "race_random" { return "Random" }
        return selectedStandardRace?.name ?? raceKey
    }

    /// Nombre con que juega el imperio: el motor usa siempre el de la raza base, no el de la raza personalizada.
    var effectiveRaceName: String {
        guard let custom = selectedCustomRace else { return effectiveDisplayName }
        return options?.races.first { $0.key == custom.stereotypeKey }?.name ?? custom.name
    }

    var effectiveEmperorName: String {
        if !playerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return playerName
        }
        if let custom = selectedCustomRace, !custom.emperorName.isEmpty {
            return custom.emperorName
        }
        return selectedStandardRace?.emperorName ?? "Emperor"
    }

    func assetFolder(forStereotypeKey key: String) -> String {
        if let s = options?.stereotypes.first(where: { $0.key == key }) {
            return s.assetFolder
        }
        if let r = options?.races.first(where: { $0.key == key }) {
            return r.assetFolder
        }
        return "HUMAN"
    }

    func colorHex(forStereotypeKey key: String) -> String {
        if let s = options?.stereotypes.first(where: { $0.key == key }), let c = s.colorHex, !c.isEmpty {
            return c
        }
        if let r = options?.races.first(where: { $0.key == key }) {
            return r.colorHex
        }
        return "#00BCFF"
    }

    func selectStandardRace(_ race: SetupRaceDto) {
        guard race.available else { return }
        selectedCustomRace = nil
        selectedCustomPresetKey = nil
        raceKey = race.key
        playerName = race.emperorName
    }

    /// Elige un preset guardado de la lista: la selección es el propio preset.
    func selectCustomRace(_ custom: CustomRaceDto) {
        selectedCustomRace = custom
        selectedCustomPresetKey = custom.key
        raceKey = custom.key
        playerName = custom.emperorName
    }

    /// Aplica el borrador del editor (DONE). `custom.key` es la clave de juego (`race_xxx_custom`);
    /// `presetKey` es el preset editable al que sigue ligado el borrador, si lo hay.
    func applyCustomDraft(_ custom: CustomRaceDto, presetKey: String?) {
        selectedCustomRace = custom
        selectedCustomPresetKey = presetKey
        raceKey = custom.key
        playerName = custom.emperorName
    }

    func selectRandomRace() {
        selectedCustomRace = nil
        selectedCustomPresetKey = nil
        raceKey = "race_random"
        playerName = ""
    }

    /// Reemplaza el borrador del editor por otro y cambia la generación de edición.
    func replaceCustomDraft(_ draft: CustomRaceDraft) {
        customDraft = draft
        customDraftGeneration &+= 1
    }

    /// Clave del preset que SAVE puede actualizar: debe existir ahora en la lista y no ser de solo lectura.
    func editablePresetKey(_ key: String?) -> String? {
        guard let key, let preset = customRaces.first(where: { $0.key == key }), !preset.readOnly else { return nil }
        return key
    }

    /// Inicializa `customDraft` para abrir el editor de raza personalizada a partir de la raza elegida.
    /// Un borrador aplicado con DONE sin SAVE se reabre con su contenido, pero sin clave de actualización.
    func beginCustomizingCurrentRace() {
        if let custom = selectedCustomRace {
            replaceCustomDraft(CustomRaceDraft(
                savedKey: editablePresetKey(selectedCustomPresetKey),
                name: custom.name,
                emperorName: custom.emperorName,
                stereotypeKey: custom.stereotypeKey,
                perks: custom.perks
            ))
        } else {
            let baseKey: String
            if let r = selectedStandardRace,
               options?.stereotypes.contains(where: { $0.key == r.key }) == true {
                baseKey = r.key
            } else {
                baseKey = options?.stereotypes.first?.key ?? "race_humans"
            }
            let baseRace = options?.races.first(where: { $0.key == baseKey })
            let baseName = baseRace?.name ?? "Custom"
            replaceCustomDraft(CustomRaceDraft(
                savedKey: nil,
                name: "\(baseName) Custom",
                emperorName: baseRace?.emperorName ?? "Emperor",
                stereotypeKey: baseKey,
                perks: [:]
            ))
        }
    }
}
