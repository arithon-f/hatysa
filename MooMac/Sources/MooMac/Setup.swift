import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Configuración inicial: arma los datos del port con la copia del juego del jugador (docs/installer.md). El trabajo lo hace
/// tools/instalar/instalar.py con el Python del bundle; aquí solo se elige, se muestra el avance y se vuelve a abrir la app.
@MainActor
final class SetupModel: ObservableObject {
    enum Phase: Equatable { case choosing, working, finished }

    /// Respuesta de `instalar.py --check`.
    struct Check: Decodable {
        var ok = false
        var game: String?
        var gameVersion: String?
        var store: String?
        var ucp = "missing"
        var stale: [String] = []
    }

    private struct Line: Decodable {
        var step: String?
        var overall: Double?
        var error: String?
        var message: String?
        var finished: Bool?
    }

    @Published var needed: Bool
    @Published private(set) var phase = Phase.choosing
    @Published private(set) var check: Check?
    @Published private(set) var game: URL?
    @Published private(set) var ucp: URL?
    @Published private(set) var step = ""
    @Published private(set) var overall = 0.0
    @Published private(set) var error: String?
    private var process: Process?

    /// Ya hubo una instalación completa: solo hay que ponerla al día.
    let updating = FileManager.default.fileExists(atPath: MooPaths.data + "/install.json")

    private static let tools: String? = {
        let dir = (Bundle.main.resourcePath ?? "") + "/setup"
        return FileManager.default.fileExists(atPath: dir + "/instalar/instalar.py") ? dir : nil
    }()

    init() {
        // La raíz de desarrollo (MOODataDir en el bundle) se armó a mano: sin install.json pero con las DLL listas, se juega tal cual
        let ready = updating || (Bundle.main.object(forInfoDictionaryKey: "MOODataDir") != nil
            && FileManager.default.fileExists(atPath: MooPaths.data + "/patched/Assembly-CSharp.dll"))
        needed = Self.tools != nil && !ready
        // MOO_SETUP_GAME y MOO_SETUP_UCP solo para pruebas: el arnés no puede usar el panel de archivos
        let env = ProcessInfo.processInfo.environment
        game = env["MOO_SETUP_GAME"].map { URL(fileURLWithPath: $0) }
        ucp = env["MOO_SETUP_UCP"].map { URL(fileURLWithPath: $0) }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.process?.terminate() }
        }
    }

    /// El juego elegido es el instalador de GOG: se saca de ahí sin instalarlo.
    var fromPackage: Bool { game?.pathExtension.lowercased() == "pkg" || (game == nil && check?.game?.hasPrefix(MooPaths.data + "/source/") == true) }
    var gameFound: Bool { check?.game != nil }
    var ucpReady: Bool { ucp != nil || (check.map { $0.ucp != "missing" } ?? false) }
    var canStart: Bool { gameFound && ucpReady }

    /// Al abrir la app: true si falta el juego o cambiaron sus archivos y hay que pasar por esta ventana.
    func outdated() async -> Bool {
        guard updating, Self.tools != nil else { return false }
        await refresh()
        return check?.ok == false
    }

    func refresh() async {
        guard let proc = command(["--check"]) else { return }
        let out = Pipe()
        proc.standardOutput = out
        let data = await Task.detached { () -> Data in
            guard (try? proc.run()) != nil else { return Data() }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return data
        }.value
        check = try? JSONDecoder().decode(Check.self, from: data)
        if check == nil { error = "The setup tool could not start. Reinstall the app and try again." }
    }

    func choose(game url: URL) async {
        game = url
        error = nil
        await refresh()
        if !gameFound { error = "Master of Orion was not found in “\(url.lastPathComponent)”. Choose the app, the folder where it is installed or the GOG installer." }
    }

    func choose(ucp url: URL) {
        ucp = url
        error = nil
    }

    func start() {
        guard canStart, phase != .working, let proc = command([]) else { return }
        let out = Pipe()
        proc.standardOutput = out
        phase = .working
        error = nil
        step = ""
        overall = 0
        process = proc
        Task {
            var finished = false
            do {
                try proc.run()
                for try await text in out.fileHandleForReading.bytes.lines {
                    guard let line = try? JSONDecoder().decode(Line.self, from: Data(text.utf8)) else { continue }
                    if let s = line.step { step = s }
                    if let v = line.overall { overall = max(overall, v) }
                    if line.error != nil, process != nil { error = line.message ?? "The setup could not finish." }
                    if line.finished == true { finished = true }
                }
            } catch { self.error = error.localizedDescription }
            if finished { phase = .finished } else {
                if process != nil, error == nil { error = "The setup stopped before it finished. Try again." }
                phase = .choosing
                await refresh()
            }
            if process === proc { process = nil }   // «Set up» otra vez justo después de cancelar
        }
    }

    /// SIGTERM: el script borra lo que estaba a medias y lo anterior queda como estaba.
    func cancel() {
        let running = process
        process = nil
        running?.terminate()
    }

    /// Se abre de nuevo: fuentes, imágenes y rutas se cargan una sola vez al partir.
    func play() {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-n", Bundle.main.bundlePath]
        try? open.run()
        open.waitUntilExit()
        NSApp.terminate(nil)
    }

    /// instalar.py separa estos comandos como el shell.
    private func quoted(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private func command(_ extra: [String]) -> Process? {
        guard let tools = Self.tools, let engine = MooPaths.bundledEngine else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: tools + "/python/bin/python3")
        proc.arguments = ["-I", "-B", tools + "/instalar/instalar.py", "--data", MooPaths.data, "--patcher", quoted(engine + "/UnityPatcher"),
                          "--renderer", quoted(Bundle.main.executablePath ?? "")]
            + (game.map { ["--game", $0.path] } ?? []) + (ucp.map { ["--ucp", $0.path] } ?? []) + extra
        return proc
    }
}

struct SetupView: View {
    @ObservedObject var model: SetupModel

    private static let ucpPage = URL(string: "https://www.moddb.com/mods/ucp/downloads")!

    var body: some View {
        MooStage {
            ZStack {
                MenuSpaceBackdrop(camera: .main, dimmed: true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(Moo.title(20)).foregroundStyle(Moo.text)
                        .padding(.horizontal, 24)
                        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                        .mooHeaderBand()
                    VStack(alignment: .leading, spacing: 20) {
                        switch model.phase {
                        case .choosing: choosing
                        case .working: working
                        case .finished: paragraph(model.fromPackage ? "The game was unpacked for this app, so you can delete the installer." : "Keep Master of Orion installed; this app reads its files directly.")
                        }
                    }
                    .padding(24)
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        buttons
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 22)
                }
                .frame(width: 680)
                .mooPanel(floating: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .preferredColorScheme(.dark)
        .task { await ClickHarness.run(store: nil) }
        .task { if model.check == nil { await model.refresh() } }
    }

    private var title: String {
        switch model.phase {
        case .choosing: model.updating ? "Update the game data" : "Set up the game"
        case .working: model.updating ? "Updating the game data" : "Setting up the game"
        case .finished: "Ready to play"
        }
    }

    @ViewBuilder private var choosing: some View {
        paragraph(model.updating
            ? "Master of Orion or this app has changed. Part of the game data must be rebuilt. Saved games are not affected."
            : "You need your own copy of Master of Orion (2016), the GOG or Steam version for Mac: installed, or the GOG installer (.pkg). Its files are not changed.")
        VStack(spacing: 0) {
            row(name: "Master of Orion", done: model.gameFound, detail: gameDetail) {
                MooButton(model.gameFound ? "Change" : "Choose") { pick(.game) }
            }
            Rectangle().fill(Moo.lineRow).frame(height: 1)
            row(name: "Unofficial Code Patch 6.4b", done: model.ucpReady, detail: ucpDetail) {
                if !model.ucpReady { MooButton("Download page") { NSWorkspace.shared.open(Self.ucpPage) } }
                if model.check?.ucp != "game" { MooButton(model.ucpReady ? "Change" : "Choose") { pick(.ucp) } }
            }
        }
        .background(Moo.well, in: MooStyle.tile)
        .overlay(MooStyle.tile.strokeBorder(Moo.line, lineWidth: 1).allowsHitTesting(false))
        if let error = model.error {
            Text(error).font(Moo.body(13)).foregroundStyle(Moo.danger).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var gameDetail: String {
        guard let check = model.check else { return "Looking for the game…" }
        guard let path = check.game else { return "Not found. Choose the app, its folder or the GOG installer (.pkg)." }
        if model.fromPackage { return ["GOG installer", check.gameVersion.map { "version \($0)" } ?? "", model.game == nil ? "already unpacked" : "needs 10 GB free"].filter { !$0.isEmpty }.joined(separator: " · ") }
        let source = switch check.store { case "gog": "GOG"; case "steam": "Steam"; default: "" }
        return [source, check.gameVersion.map { "version \($0)" } ?? "", (path as NSString).abbreviatingWithTildeInPath]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var ucpDetail: String {
        if let url = model.ucp { return (url.path as NSString).abbreviatingWithTildeInPath }
        switch model.check?.ucp {
        case "game": return "Already installed in your copy of the game."
        case "saved": return "Already added."
        case nil: return " "
        default: return "This free mod is required. Download it and choose the zip file or its folder."
        }
    }

    @ViewBuilder private var working: some View {
        paragraph("This takes a few minutes and is only needed once.")
        VStack(alignment: .leading, spacing: 8) {
            MooProgressBar(value: model.overall, color: Moo.accent, height: 6)
            HStack {
                Text(SetupStep.text(model.step))
                Spacer()
                Text("\(Int(model.overall * 100))%").monospacedDigit()
            }
            .font(Moo.body(13)).foregroundStyle(Moo.textSoft)
        }
    }

    @ViewBuilder private var buttons: some View {
        switch model.phase {
        case .choosing:
            MooButton("Quit") { NSApp.terminate(nil) }
            MooButton(model.updating ? "Update" : "Set up", .primary, key: .return) { model.start() }.disabled(!model.canStart)
        case .working:
            MooButton("Cancel") { model.cancel() }
        case .finished:
            MooButton("Play", .primary, key: .return) { model.play() }
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(text).font(Moo.body(14)).foregroundStyle(Moo.textSoft).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }

    private func row<B: View>(name: String, done: Bool, detail: String, @ViewBuilder buttons: () -> B) -> some View {
        HStack(spacing: 14) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 20)).foregroundStyle(done ? Moo.positive : Moo.textDim)
            VStack(alignment: .leading, spacing: 4) {
                MooLabel(name)
                Text(detail).font(Moo.body(13)).foregroundStyle(Moo.textSoft).lineLimit(2).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            buttons()
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
    }

    private enum Pick { case game, ucp }
    private func pick(_ what: Pick) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = what == .game ? [.applicationBundle, .folder] + [UTType(filenameExtension: "pkg")].compactMap { $0 } : [.zip, .folder]
        panel.message = what == .game ? "Choose Master of Orion, the folder where it is installed or the GOG installer (.pkg)."
            : "Choose the Unofficial Code Patch zip file or its folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        switch what {
        case .game: Task { await model.choose(game: url) }
        case .ucp: model.choose(ucp: url)
        }
    }
}

/// Texto visible de los pasos de instalar.py. Las conversiones corren varias a la vez: comparten texto para que no parpadee.
enum SetupStep {
    static func text(_ key: String) -> String {
        switch key {
        case "": "Checking your copy of the game"
        case "unpack": "Unpacking the game"
        case "mirror", "patched": "Preparing the game’s rules"
        case "mods": "Finishing"
        default: "Converting images, models and sounds"
        }
    }
}
