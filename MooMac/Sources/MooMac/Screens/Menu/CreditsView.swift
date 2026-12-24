import AppKit
import SwiftUI

// MARK: - Créditos (SWFCredits.cs + Localization/credits.txt)

struct CreditsView: View {
    @ObservedObject var store: GameStore

    @State private var lines: [CreditsLineDto] = []
    @State private var isLoading = true
    @State private var loadError: String?

    @State private var scrollPosition = ScrollPosition(y: 0)
    @State private var currentOffsetY: CGFloat = 0
    @State private var maxOffsetY: CGFloat = 0
    @State private var rolling = !MooAnim.disabled()
    @State private var userInteracting = false

    var body: some View {
        MenuPage(title: "Credits") {
            Group {
                if let loadError, lines.isEmpty {
                    MooEmptyState(title: "The credits could not be loaded", text: loadError, button: "Try again") { Task { await fetchCredits() } }
                } else if isLoading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    credits
                }
            }
            .frame(width: 1384, height: 720)
            .offset(x: 28, y: 96)
        } leading: {
            MooButton("Back", size: .large, key: .escape) { store.menuRoute = .main }
        } trailing: {
            MooButton("Back to top", size: .large) { scroll(to: 0) }.disabled(currentOffsetY < 1)
            MooButton(rolling ? "Pause" : "Play", size: .large, key: .space) { rolling.toggle() }.disabled(lines.isEmpty)
        }
        .menuKey(.upArrow) { rolling = false; scroll(to: currentOffsetY - 120) }
        .menuKey(.downArrow) { rolling = false; scroll(to: currentOffsetY + 120) }
        .task { await fetchCredits() }
        .task(id: rolling && !isLoading) {
            guard rolling, !isLoading else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled, !userInteracting, maxOffsetY > 0 else { continue }
                scroll(to: currentOffsetY + 0.72)
                if currentOffsetY + 0.72 >= maxOffsetY { rolling = false; break }
            }
        }
    }

    private func scroll(to y: CGFloat) { scrollPosition.scrollTo(y: min(maxOffsetY, max(0, y))) }

    private var credits: some View {
        ScrollView {
            VStack(spacing: 0) {
                HatysaWordmark().padding(.bottom, 12)
                VStack(spacing: 10) {
                    Text("An unofficial, free and open-source Mac client for Master of Orion (2016). It needs your own copy of the game, whose rules, art, music and voices it uses.")
                    Text("This work includes trademarks and/or copyrighted works that are the exclusive property of Wargaming. All rights reserved by Wargaming. This work is unofficial and is not endorsed by Wargaming.")
                    Text("Planets, nebulas and asteroids use images from NASA, ESA/Hubble, ESA/Webb and ESO (CC BY 4.0 where it applies). The full list is in CREDITS.md. The rules include the Unofficial Code Patch.")
                }
                .font(Moo.body(13)).foregroundStyle(Moo.textSoft).multilineTextAlignment(.center).lineSpacing(3)
                .frame(width: 760)
                LazyVStack(spacing: 4) { ForEach(Array(lines.enumerated()), id: \.offset) { _, line in row(line) } }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 54)
        }
        .scrollPosition($scrollPosition)
        .onScrollGeometryChange(for: CGPoint.self, of: { CGPoint(x: $0.contentOffset.y, y: max(0, $0.contentSize.height - $0.containerSize.height)) }) { _, m in
            currentOffsetY = m.x
            maxOffsetY = m.y
        }
        .onScrollPhaseChange { _, phase in userInteracting = phase == .interacting || phase == .decelerating }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.06), .init(color: .black, location: 0.94), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
    }

    /// Tipos de SWFCredits: 0 título, 1 cargo, 2 persona, 3 estudio.
    @ViewBuilder private func row(_ line: CreditsLineDto) -> some View {
        switch line.type {
        case 0: heading(line.text).padding(.top, 36).padding(.bottom, 8)
        case 1: MooLabel(line.text, color: Moo.textSoft).padding(.top, 18).padding(.bottom, 3)
        case 3: Text(line.text).font(Moo.body(16, weight: .medium)).foregroundStyle(Moo.text).multilineTextAlignment(.center).padding(.vertical, 3)
        default:
            if line.text.trimmingCharacters(in: .whitespaces).isEmpty { Color.clear.frame(height: 10) }
            else { Text(line.text).font(Moo.body(16)).foregroundStyle(Moo.text).multilineTextAlignment(.center) }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text.uppercased()).font(Moo.title(20)).tracking(1).foregroundStyle(Moo.accent).multilineTextAlignment(.center)
    }

    // MARK: Lectura (servidor o, si falla, el archivo del juego)

    private func fetchCredits() async {
        isLoading = true
        loadError = nil
        do {
            let dto = try await store.loadCredits()
            lines = dto.lines
        } catch {
            let fallback = Self.readLocalCreditsFallback()
            if !fallback.isEmpty {
                lines = fallback
            } else {
                loadError = error.localizedDescription
            }
        }
        isLoading = false
    }

    private static func readLocalCreditsFallback() -> [CreditsLineDto] {
        let path = MooPaths.streamingAssets + "/Localization/credits.txt"
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        var result: [CreditsLineDto] = []
        for rawLine in raw.components(separatedBy: .newlines) {
            let clean = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}\r\n"))
            guard let pipe = clean.firstIndex(of: "|") else { continue }
            let typeStr = clean[..<pipe].trimmingCharacters(in: .whitespaces)
            guard let type = Int(typeStr) else { continue }
            let text = clean[clean.index(after: pipe)...].trimmingCharacters(in: .whitespaces)
            result.append(CreditsLineDto(type: type, text: text))
        }
        return result
    }
}
