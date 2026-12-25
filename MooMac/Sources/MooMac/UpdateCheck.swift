import AppKit

/// Pregunta a GitHub cuál es la última versión publicada y manda a su página: la app no baja ni reemplaza nada.
/// MOO_UPDATE_URL la cambia por otra dirección o por un archivo (pruebas); los arneses sin ella no usan la red.
@MainActor
final class UpdateCheck: ObservableObject {
    static let shared = UpdateCheck()
    static let page = URL(string: "https://github.com/arithon-f/hatysa/releases/latest")!

    /// La versión publicada, si es más nueva que esta.
    @Published private(set) var newVersion: String?
    private var answered = false

    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0" }
    static func openPage() { NSWorkspace.shared.open(page) }

    /// En silencio, cada vez que se abre el menú principal hasta que GitHub conteste una vez.
    func checkOnLaunch() async {
        let test = ProcessInfo.processInfo.environment["MOO_UPDATE_URL"] != nil
        guard !answered, MooPrefs.checkUpdates, test || !DisplayManager.isHarnessSession else { return }
        try? await refresh()
    }

    /// Hatysa ▸ Check for Updates…: siempre contesta.
    func checkFromMenu() async {
        let alert = NSAlert()
        do {
            try await refresh()
            if let v = newVersion {
                alert.messageText = "Hatysa \(v) is available"
                alert.informativeText = "You have \(Self.current). You can download the new version from GitHub."
                alert.addButton(withTitle: "Open Download Page")
                alert.addButton(withTitle: "Later")
            } else {
                alert.messageText = "Hatysa is up to date"
                alert.informativeText = "You have \(Self.current), the latest version."
            }
        } catch {
            alert.messageText = "Hatysa could not check for updates"
            alert.informativeText = "GitHub did not answer. Check your internet connection and try again."
        }
        let answer = if let window = DisplayManager.shared.gameWindow { await alert.beginSheetModal(for: window) } else { alert.runModal() }
        if newVersion != nil, alert.buttons.count == 2, answer == .alertFirstButtonReturn { Self.openPage() }
    }

    private struct Release: Decodable { let tag_name: String }

    private func refresh() async throws {
        let url = ProcessInfo.processInfo.environment["MOO_UPDATE_URL"].flatMap(URL.init)
            ?? URL(string: "https://api.github.com/repos/arithon-f/hatysa/releases/latest")!
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        let (data, response) = try await URLSession(configuration: config).data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw URLError(.badServerResponse) }
        let tag = try JSONDecoder().decode(Release.self, from: data).tag_name
        guard let v = tag.wholeMatch(of: #/v?(\d+(?:\.\d+)*)/#)?.1 else { throw URLError(.cannotParseResponse) }
        answered = true
        newVersion = Self.current.compare(v, options: .numeric) == .orderedAscending ? String(v) : nil
    }
}
