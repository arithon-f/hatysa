import Foundation

/// Dónde está cada cosa en el disco (docs/installer.md). Nadie más escribe rutas fijas.
enum MooPaths {
    /// Raíz de datos: MOO_DATA_DIR, lo que diga el bundle (`MOODataDir`, tools/instalar.sh y construir.sh) o Application Support.
    static let data: String = {
        if let dir = ProcessInfo.processInfo.environment["MOO_DATA_DIR"], !dir.isEmpty { return (dir as NSString).expandingTildeInPath }
        if let dir = Bundle.main.object(forInfoDictionaryKey: "MOODataDir") as? String, !dir.isEmpty { return (dir as NSString).expandingTildeInPath }
        #if DEBUG
        return NSHomeDirectory() + "/Builds/MOO2016"
        #else
        return support + "/Data"
        #endif
    }()

    /// Preferencias y archivos propios del port.
    static let support = NSHomeDirectory() + "/Library/Application Support/Hatysa"

    static let extracted = data + "/extracted"

    /// Carpeta Data del juego: el espejo que arma el instalador o, sin él, la instalación de GOG en Aplicaciones.
    static let gameData: String = {
        let mirror = data + "/game/Data"
        return FileManager.default.fileExists(atPath: mirror) ? mirror
            : "/Applications/Master of Orion.app/Contents/Resources/game/MasterOfOrion.app/Contents/Resources/Data"
    }()

    static let streamingAssets = gameData + "/StreamingAssets"

    /// Imágenes libres (NASA, ESA, ESO): vienen en el bundle; en desarrollo, de la raíz de datos.
    static let free: String = {
        let bundled = (Bundle.main.resourcePath ?? "") + "/free"
        return FileManager.default.fileExists(atPath: bundled) ? bundled : data + "/libres/app"
    }()

    /// Motor incluido en el bundle (MooServer y UnityPatcher con su propio .NET); nil al correr desde swift build.
    static let bundledEngine: String? = {
        let dir = (Bundle.main.resourcePath ?? "") + "/engine"
        return FileManager.default.isExecutableFile(atPath: dir + "/MooServer") ? dir : nil
    }()
}
