import AppKit
import SwiftUI

// Piezas del flujo «Partida nueva» (RaceSelectionView, CustomRaceView, MatchSetupView) y la lista de MooDropdown.

// MARK: - Componentes compartidos de Partida Nueva

/// Envoltorio de `DiplomacyCharacter3D` para las pantallas de partida nueva (sin tocar `DiplomacyCharacter3D.swift`).
/// Si el 3D está apagado (`MOO_DIPLO_3D=0`), no existe o falla, cae al retrato 2D de alta resolución (`thumbnail_big.png`).
struct NewGameLeaderView: View {
    let assetFolder: String
    let fallbackThumbnailPath: String?
    let raceColor: Color
    var offsetY: CGFloat = 14
    var scale3D: CGFloat = 1.0

    @State private var failed3D: Set<String> = []

    private var normalizedFolder: String { assetFolder.lowercased() }

    private var canUse3D: Bool {
        DiplomacyCharacter3D.enabled
            && !failed3D.contains(normalizedFolder)
            && DiplomacyCharacter3D.available(normalizedFolder)
    }

    var body: some View {
        ZStack {
            if canUse3D {
                DiplomacyCharacter3D(
                    raceFolder: normalizedFolder,
                    tone: "friendly",
                    onFailure: { failed3D.insert(normalizedFolder) },
                    raceSelection: true,   // luces del prefab RaceSelection
                    centerX: Moo.design.width / 2
                )
                .frame(width: Moo.design.width, height: Moo.design.height)
                .scaleEffect(scale3D)
                .offset(y: offsetY)   // de lado, el cuello del líder cae siempre en el medio
                .allowsHitTesting(false)
            } else {
                portrait2DFallback
            }
        }
    }

    private var portrait2DFallback: some View {
        let img = AssetCatalog.shared.image(relativePath: "assets/races/\(assetFolder)/thumbnail_big.png")
            ?? AssetCatalog.shared.image(relativePath: fallbackThumbnailPath)
            ?? AssetCatalog.shared.racePortrait(folder: assetFolder)
        return GameAssetImage(img, fallback: "person.fill", color: raceColor)
            .frame(maxWidth: 480, maxHeight: 720)
            .shadow(color: .black.opacity(0.75), radius: 26, y: 12)
    }
}

/// Mientras llega `setup_options`, o si falla.
struct NewGameLoadingOverlay: View {
    let error: String?
    let onRetry: () -> Void

    var body: some View {
        if let error {
            MooEmptyState(title: "The new game options could not be loaded", text: error, button: "Try again", action: onRetry)
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Limpia etiquetas HTML/Flash simples (`<b>`, `<img ...>`, `<br>`, `<font>`) que pueda traer un tooltip del servidor.
enum NewGameTooltipParser {
    static func parse(_ raw: String?) -> (title: String?, body: String) {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (nil, "")
        }
        var s = raw
            .replacingOccurrences(of: "<br/>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "\\n", with: "\n")
        // Extrae título en <b>...</b> si viene al comienzo
        var extractedTitle: String? = nil
        if let regex = try? NSRegularExpression(pattern: "<[^>]+>", options: []) {
            if let bMatch = try? NSRegularExpression(pattern: "<b>(.*?)</b>", options: [.caseInsensitive, .dotMatchesLineSeparators])
                .firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
               let r = Range(bMatch.range(at: 1), in: s) {
                extractedTitle = String(s[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            s = regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }
        let cleaned = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let title = extractedTitle, cleaned.hasPrefix(title) {
            let rest = String(cleaned.dropFirst(title.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return (title, rest)
        }
        let parts = cleaned.components(separatedBy: "\n\n")
        if parts.count >= 2 {
            return (parts[0].trimmingCharacters(in: .whitespacesAndNewlines),
                    parts.dropFirst().joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (nil, cleaned)
    }
}

/// Estado compartido del selector desplegable in-window (evita recortes en ScrollView y mantiene la estética MOO 2016).
@MainActor
final class NewGamePickerCoordinator: ObservableObject {
    struct Request: Identifiable {
        let id = UUID()
        let title: String
        let options: [(id: String, label: String)]
        let selectedId: String
        let sessionGeneration: Int?
        /// Marco del selector en el escenario (`MooKit.stage`): la lista se abre justo debajo.
        let anchor: CGRect
        let onSelect: (String) -> Void

        init(title: String,
             options: [(id: String, label: String)],
             selectedId: String,
             sessionGeneration: Int? = nil,
             anchor: CGRect = .zero,
             onSelect: @escaping (String) -> Void) {
            self.title = title
            self.options = options
            self.selectedId = selectedId
            self.sessionGeneration = sessionGeneration
            self.anchor = anchor
            self.onSelect = onSelect
        }
    }

    /// Al abrir una lista se suelta el campo de texto: si no, se quedaría con las flechas y Return.
    @Published var active: Request? { didSet { if active != nil { MooKit.endEditing() } } }
    /// Generación de sesión vigente para las peticiones del coordinador global (`shared`); nil en selectores locales de menús.
    var currentSessionGeneration: Int?

    /// Instancia de las pantallas del juego (MooDropdown); el menú de partida nueva usa la suya por entorno.
    static let shared: NewGamePickerCoordinator = {
        let coordinator = NewGamePickerCoordinator()
        coordinator.currentSessionGeneration = 0
        return coordinator
    }()

    func cancel() {
        active = nil
    }

    func cancel(id: UUID) {
        if active?.id == id {
            active = nil
        }
    }

    func select(_ req: Request, optionId: String) {
        guard active?.id == req.id else { return }
        active = nil
        if let reqGen = req.sessionGeneration, let curGen = currentSessionGeneration, reqGen != curGen {
            return
        }
        req.onSelect(optionId)
    }
}

/// Lista de `MooDropdown` (sin ventanas externas ni bucles modales de NSMenu).
/// Teclado: ↑/↓ mueven la fila marcada, Return elige y Esc cierra; un clic fuera (también en las franjas) cierra.
struct NewGameDropdownOverlay: View {
    @ObservedObject var picker: NewGamePickerCoordinator

    var body: some View {
        if let req = picker.active {
            NewGameDropdownList(picker: picker, req: req).id(req.id).mooTransition(MooAnim.listTransition(), z: 2)
        }
    }
}

private struct NewGameDropdownList: View {
    @ObservedObject var picker: NewGamePickerCoordinator
    let req: NewGamePickerCoordinator.Request
    @Environment(\.mooStageSize) private var stage
    @State private var cursor = 0
    private let rowHeight: CGFloat = 28

    private func choose(_ i: Int) {
        guard req.options.indices.contains(i) else { return }
        picker.select(req, optionId: req.options[i].id)
    }

    private func key(_ k: KeyEquivalent, _ action: @escaping () -> Void) -> some View {
        Button("", action: action).keyboardShortcut(k, modifiers: []).opacity(0).allowsHitTesting(false)
    }

    private var filas: some View {
        VStack(spacing: 0) {
            ForEach(Array(req.options.enumerated()), id: \.offset) { idx, opt in
                let isSelected = opt.id == req.selectedId
                Button { choose(idx) } label: {
                    HStack {
                        Text(opt.label).font(Moo.body(13, weight: isSelected ? .medium : .regular))
                            .foregroundStyle(isSelected ? Moo.accent : (idx == cursor ? .white : Moo.textSoft)).lineLimit(1)
                        Spacer(minLength: 8)
                        if isSelected { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Moo.accent) }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: rowHeight)
                    .background(idx == cursor ? Moo.selected : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { if $0 { cursor = idx } }
                .id(idx)
            }
        }
    }

    var body: some View {
        // Coordenadas del escenario, aunque la capa esté montada dentro de una pantalla centrada
        GeometryReader { geo in
            let origin = geo.frame(in: .named(MooKit.stage)).origin
            let height = min(CGFloat(req.options.count), 10.5) * rowHeight + 2
            let width = max(220, req.anchor.width)
            let below = req.anchor.maxY + 2
            let y = below + height > stage.height - 8 ? max(8, req.anchor.minY - 2 - height) : below
            let x = min(req.anchor.minX, stage.width - width - 8)
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.001).contentShape(Rectangle())
                    .frame(width: stage.width, height: stage.height)
                    .onTapGesture { picker.cancel(id: req.id) }
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: req.options.count > 10) { filas }
                        .onChange(of: cursor) { _, new in proxy.scrollTo(new) }
                        .onAppear {
                            cursor = req.options.firstIndex(where: { $0.id == req.selectedId }) ?? 0
                            proxy.scrollTo(cursor, anchor: .center)
                        }
                }
                .padding(1)
                .frame(width: width, height: height)
                .mooMenuList()
                .compositingGroup()   // sin esto cada fila proyecta su propia sombra
                .shadow(color: .black.opacity(0.55), radius: 14, y: 8)
                .offset(x: x, y: y)
                // Teclado con atajos ocultos (no con foco: un foco propio dejaba sin efecto el clic siguiente fuera de la lista)
                .background {
                    ZStack {
                        key(.upArrow) { cursor = max(0, cursor - 1) }
                        key(.downArrow) { cursor = min(req.options.count - 1, cursor + 1) }
                        key(.home) { cursor = 0 }
                        key(.end) { cursor = max(0, req.options.count - 1) }
                        key(.return) { choose(cursor) }
                        key(.escape) { picker.cancel(id: req.id) }
                    }
                }
            }
            .offset(x: -origin.x, y: -origin.y)
        }
    }
}

/// Aviso descartable arriba de la pantalla (`flow.setupNotice`): archivo de ajustes dañado, forma de galaxia sin tamaño apto…
struct NewGameNoticeBanner: View {
    @ObservedObject var flow: NewGameFlow
    /// Race Selection y Custom Race muestran también el aviso de `custom_races.json`.
    var includeRaces = false

    var body: some View {
        if let text = flow.setupNotice {
            banner(text) { flow.setupNotice = nil }
        } else if includeRaces, let text = flow.customRacesNotice {
            banner(text) { flow.customRacesNotice = nil }
        }
    }

    private func banner(_ text: String, dismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundStyle(Moo.warning)
            Text(text).font(Moo.body(13)).foregroundStyle(Moo.text).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            MooCloseButton(action: dismiss)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: 760)
        .mooPanel(floating: true)
        .padding(.top, 14)
        .frame(width: Moo.design.width, height: Moo.design.height, alignment: .top)
    }
}

/// Emblema de una raza; el dado para «Random».
struct RaceEmblemView: View {
    let folder: String
    var size: CGFloat = 40

    var body: some View {
        GameAssetImage(folder == "Random" ? AssetCatalog.shared.swf("MatchSetup", 104) : AssetCatalog.shared.raceLogo(folder: folder), fallback: "shield.fill")
            .padding(folder == "Random" ? size * 0.16 : 0)
            .frame(width: size, height: size)
    }
}
