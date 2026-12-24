import AppKit
import SwiftUI

// MARK: - Pantalla GNN (Galactic News Network): noticias entre turnos y rankings galácticos

private enum GnnTab: Equatable {
    case news
    case rankings
}

struct GnnScreenView: View {
    @ObservedObject var store: GameStore
    let broadcast: GnnBroadcastDto
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mooStageSize) private var stage

    @State private var activeTab: GnnTab
    @State private var newsIndex: Int = 0
    @State private var loadedRankings: GnnRankingsDto?
    @State private var selectedCategoryKey: String
    @State private var isLoadingRankings = false
    /// El estudio 3D falló al armarse: queda solo el fondo 2D.
    @State private var studioFailed = false
    /// Paso actual del director del estudio: robot activo (0 RobH, 1 RobM, −1 ninguno) y plano de cámara (−1 aún sin estudio).
    @State private var studioRobot = -1
    @State private var studioShot = -1

    /// Estudio 3D detrás de la interfaz (si está extraído y no falló); si no, el layout 2D de paneles.
    private var use3D: Bool { GnnStudio3D.available() && !studioFailed }

    /// Cualquier menú o carga por encima pausa tanto el estudio 3D como la marquesina del ticker.
    private var isPaused: Bool { store.menuRoute != nil || store.loadingOverlay != nil }

    init(store: GameStore, broadcast: GnnBroadcastDto) {
        self.store = store
        var broadcast = broadcast
        // Solo para pruebas: con MOO_GNN_3D_EVENT, los rankings abiertos a mano traen esa noticia de prueba
        if broadcast.news.isEmpty, let t = GnnStudio3D.testItem {
            broadcast = GnnBroadcastDto(turn: broadcast.turn, year: broadcast.year, news: [t], rankings: broadcast.rankings,
                                        tickerJokes: broadcast.tickerJokes)
        }
        self.broadcast = broadcast
        let startInNews = !broadcast.news.isEmpty
        _activeTab = State(initialValue: startInNews ? .news : .rankings)
        _loadedRankings = State(initialValue: broadcast.rankings)
        _selectedCategoryKey = State(initialValue:
            broadcast.rankings?.featuredCategoryKey
            ?? broadcast.news.first?.rankingCategoryKey
            ?? "SPACE_FLEET_STRENGHTS"
        )
    }

    private var currentNews: GnnNewsItemDto? {
        guard !broadcast.news.isEmpty else { return nil }
        return broadcast.news[min(max(0, newsIndex), broadcast.news.count - 1)]
    }

    private var currentRankings: GnnRankingsDto? {
        loadedRankings ?? broadcast.rankings
    }

    private var selectedCategory: GnnRankingCategoryDto? {
        guard let cats = currentRankings?.categories, !cats.isEmpty else { return nil }
        return cats.first(where: { $0.key.caseInsensitiveCompare(selectedCategoryKey) == .orderedSame }) ?? cats.first
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Fondo de estudio de transmisión GNN: el 2D de respaldo y, encima, el estudio 3D con los presentadores
            gnnStudioBackdrop
            if use3D {
                GnnStudio3D(item: activeTab == .news ? currentNews : nil,
                            key: activeTab == .news ? (currentNews?.id ?? "rankings") : "rankings",
                            onFailure: { studioFailed = true },
                            onStep: { robot, shot in
                                withAnimation(MooAnim.panel(reduceMotion)) {
                                    studioRobot = robot
                                    studioShot = shot
                                }
                            },
                            // Cualquier menú encima (Cargar con ⌘O, menú principal, y LEAVE GAME del menú de pausa) la pausa sin desmontarla
                            suspended: isPaused)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .mooStageFill()   // el estudio 3D cubre toda la ventana (la cámara abre el encuadre a los lados)
                    .allowsHitTesting(false)
            }
            // Solo para pruebas: MOO_GNN_3D_SOLO=1 muestra el estudio sin la interfaz encima
            if ProcessInfo.processInfo.environment["MOO_GNN_3D_SOLO"] != "1" {
                overlayContent
            }
        }
        .frame(width: Moo.design.width, height: Moo.design.height)
        .contentShape(Rectangle())
        .onAppear {
            AudioManager.shared.setMusicOverride("MUSIC_GNN")
        }
        .mooOnLeave {
            AudioManager.shared.endMusicOverride("MUSIC_GNN")
            // La voz la corta GnnStudio3D (dismantleNSView) con su token: un stopVoice() aquí cortaría la del asesor que ya entró
        }
    }

    /// La interfaz de la GNN (cabecera, noticia o rankings, cinta BREAKING NEWS y botones) sobre el estudio.
    @ViewBuilder
    private var overlayContent: some View {

            // Cabecera superior: logo GNN NEWS, insignia LIVE, pestañas y fecha estelar
            topHeaderBar
                .frame(width: 1440, height: 92)
                .position(x: 720, y: 46)

            // Escenario principal (Noticias o Rankings)
            Group {
                switch activeTab {
                case .news:
                    if let item = currentNews {
                        Group {
                            if use3D { newsOverlayStage(item) } else { newsBroadcastStage(item) }
                        }
                            .id("news_\(newsIndex)")
                            .transition(MooAnim.fadeTransition(reduceMotion: reduceMotion))
                    } else {
                        rankingsStage
                            .transition(MooAnim.fadeTransition(reduceMotion: reduceMotion))
                    }
                case .rankings:
                    rankingsStage
                        .transition(MooAnim.fadeTransition(reduceMotion: reduceMotion))
                }
            }
            .animation(MooAnim.tab(reduceMotion), value: activeTab)
            .animation(MooAnim.tab(reduceMotion), value: newsIndex)
            .frame(width: 1344, height: 616, alignment: .top)
            .position(x: 720, y: 416)

            // Barra inferior oficial BREAKING NEWS + logo GNN NEWS + ticker (GNN.swf 25.png)
            lowerThirdBar
                .frame(width: 1440, height: 150)
                .position(x: 720, y: 825)

            // Botones de navegación / cierre en esquina inferior derecha (sobre la cinta BREAKING NEWS, sin tapar el ticker)
            bottomActionControls
                .position(x: 1266, y: 839)
                .mooStageAnchor(.bottomTrailing)

    }

    // MARK: - Fondo del estudio GNN

    private var gnnStudioBackdrop: some View {
        ZStack {
            LinearGradient(
                colors: [Color(hex: "#060814"), Color(hex: "#120D28"), Color(hex: "#080B18")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .mooStageFill()

            // Resplandores de estudio (púrpura GNN a la izquierda y cyan holográfico a la derecha)
            RadialGradient(
                colors: [Color(hex: "#6B2FA0").opacity(0.24), .clear],
                center: UnitPoint(x: 0.22, y: 0.30),
                startRadius: 20,
                endRadius: 560
            )
            RadialGradient(
                colors: [Color(hex: "#1498A8").opacity(0.20), .clear],
                center: UnitPoint(x: 0.78, y: 0.36),
                startRadius: 20,
                endRadius: 540
            )

            // Líneas horizontales sutiles de transmisión + retícula de estudio
            Canvas { ctx, size in
                var y: CGFloat = 0
                while y < size.height {
                    let rect = CGRect(x: 0, y: y, width: size.width, height: 1)
                    ctx.fill(Path(rect), with: .color(Color.white.opacity(0.018)))
                    y += 4
                }
                // Líneas diagonales muy tenues detrás del monitor
                var path = Path()
                path.move(to: CGPoint(x: 0, y: 94))
                path.addLine(to: CGPoint(x: size.width, y: 94))
                ctx.stroke(path, with: .color(Color(hex: "#33BBD4").opacity(0.22)), lineWidth: 1)
            }
            .mooStageFill()
        }
        .allowsHitTesting(false)
    }

    // MARK: - Cabecera superior de emisión

    private var topHeaderBar: some View {
        HStack(spacing: 18) {
            // Logo oficial GNN NEWS (298.png recortado visualmente al centro del emblema) + insignia LIVE (29.png)
            HStack(spacing: 12) {
                if let logo = AssetCatalog.shared.swf("GNN", 298) {
                    Image(nsImage: logo)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: 148, height: 64)
                        .scaleEffect(1.55)
                        .clipped()
                } else {
                    Text("GNN NEWS")
                        .font(Moo.title(26))
                        .foregroundStyle(Moo.tealText)
                }

                if let live = AssetCatalog.shared.swf("GNN", 29) {
                    Image(nsImage: live)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(height: 28)
                } else {
                    Text("LIVE")
                        .font(Moo.title(13))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color(hex: "#2B9AB8"))
                }

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color(hex: "#E64652"))
                            .frame(width: 7, height: 7)
                            .mooSoftPulse(active: true, minOpacity: 0.35)
                        Text("GALACTIC NEWS NETWORK")
                            .font(Moo.title(13))
                            .foregroundStyle(.white.opacity(0.92))
                            .tracking(1.1)
                    }
                    Text("INTERSTELLAR BROADCAST SERVICE")
                        .font(Moo.body(11, weight: .medium))
                        .foregroundStyle(Moo.tealText.opacity(0.85))
                        .tracking(0.8)
                }
            }

            Spacer(minLength: 12)

            // Selector de pestañas: Noticias / Rankings Galácticos
            if broadcast.news.isEmpty {
                MooSegments(items: [.init(id: GnnTab.rankings, label: "Galactic rankings")], selection: .constant(.rankings))
            } else {
                MooSegments(items: [.init(id: GnnTab.news, label: broadcast.news.count > 1 ? "News report (\(newsIndex + 1)/\(broadcast.news.count))" : "News report"),
                                    .init(id: .rankings, label: "Galactic rankings")],
                            selection: Binding(get: { activeTab }, set: { tab in
                                if tab == .news { activeTab = .news } else { openRankingsTab(categoryKey: currentNews?.rankingCategoryKey) }
                            }))
            }

            Spacer(minLength: 12)

            // Fecha estelar y turno (sin separador de miles en el año)
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(String(broadcast.year)) U.C.P.")
                    .font(Moo.title(22))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .tracking(0.8)
                Text("TURN \(String(broadcast.turn))")
                    .font(Moo.body(11.5, weight: .semibold))
                    .foregroundStyle(Moo.tealText)
                    .monospacedDigit()
                    .tracking(0.9)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color(hex: "#0D172B").opacity(0.82))
            .mooClip(MooStyle.tile)
            .overlay(MooStyle.tile.stroke(Color(hex: "#278CA6").opacity(0.55), lineWidth: 1))
        }
        .padding(.horizontal, 44)
    }

    // MARK: - Escenario de noticias (ilustración SWF + boletín + podio si es ranking)

    private func newsBroadcastStage(_ item: GnnNewsItemDto) -> some View {
        let hasEmpires = item.primaryRaceName != nil || item.secondaryRaceName != nil
        let monitorHeight: CGFloat = hasEmpires ? 458 : 526
        return HStack(alignment: .top, spacing: 28) {
            // Monitor visual izquierdo (756 × 526 total)
            VStack(spacing: 14) {
                if let rkKey = item.rankingCategoryKey, let rk = currentRankings,
                   let cat = rk.categories.first(where: { $0.key.caseInsensitiveCompare(rkKey) == .orderedSame }) {
                    rankingHighlightMonitor(cat, height: monitorHeight)
                } else {
                    eventIllustrationMonitor(item, height: monitorHeight)
                }

                // Franja de civilizaciones involucradas (si existen)
                if hasEmpires {
                    involvedEmpiresStrip(item)
                }
            }
            .frame(width: 756)

            // Panel editorial derecho (560 × 526)
            VStack(alignment: .leading, spacing: 0) {
                // Paginador si llegaron varias noticias en el mismo turno
                if broadcast.news.count > 1 {
                    HStack(spacing: 8) {
                        Text("BULLETIN \(newsIndex + 1) OF \(broadcast.news.count)")
                            .font(Moo.title(12))
                            .foregroundStyle(Moo.tealText)
                            .tracking(0.8)
                        Spacer()
                        pager
                    }
                    .padding(.bottom, 12)
                }

                // Etiqueta de categoría
                HStack(spacing: 8) {
                    MooStyle.tile(99)
                        .fill(categoryAccent(item.category))
                        .frame(width: 6, height: 6)
                    Text(categoryDisplayName(item.category))
                        .font(Moo.title(12))
                        .foregroundStyle(categoryAccent(item.category))
                        .tracking(1.0)
                }
                .padding(.bottom, 8)

                // Titular principal
                HStack(alignment: .top, spacing: 10) {
                    PostTurnDoubleMarker(size: 20)
                        .padding(.top, 4)
                    Text(item.headline.uppercased())
                        .font(Moo.title(26))
                        .foregroundStyle(.white)
                        .tracking(0.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.bottom, 14)

                // Divisor holográfico
                LinearGradient(
                    colors: [Color(hex: "#9B4CE0").opacity(0.85), Color(hex: "#28C5D4").opacity(0.75), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(height: 2)
                .padding(.bottom, 16)

                // Cuerpo del reporte
                ScrollView(.vertical, showsIndicators: true) {
                    Text(item.body.isEmpty ? item.headline : item.body)
                        .font(Moo.body(16.5, weight: .regular))
                        .foregroundStyle(Color(hex: "#E4EDF7"))
                        .lineSpacing(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 290)

                Spacer(minLength: 14)

                // Acceso directo a todos los rankings (útil tanto en noticia de ranking como en cualquier boletín)
                HStack(spacing: 12) {
                    rankingsButton(item)
                    Spacer()
                }
            }
            .padding(24)
            .frame(width: 560, height: 526, alignment: .topLeading)
            .background(Color(hex: "#0B1022").opacity(0.84))
            .overlay(MooStyle.tile(MooStyle.panel).stroke(Color(hex: "#3E326C").opacity(0.85), lineWidth: 1))
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(LinearGradient(colors: [Color(hex: "#9B4CE0"), Color(hex: "#28C5D4")], startPoint: .leading, endPoint: .trailing))
                    .frame(height: 2)
            }
            .mooClip(MooStyle.tile(MooStyle.panel))
        }
        .padding(.top, 24)
    }

    // MARK: - Noticia sobre el estudio 3D (como SWFGNN: imagen al lado libre y el texto como subtítulo)

    /// Imagen del evento (o podio del ranking) al lado opuesto del robot que habla, solo en los planos de cuerpo entero
    /// (0 y 1), como UpdateCameraSide/UpdateEventType del SWF; el texto va en una franja translúcida sobre la cinta.
    private func newsOverlayStage(_ item: GnnNewsItemDto) -> some View {
        let showImage = studioShot < 0 || studioShot == 0 || studioShot == 1
        let onRight = studioRobot != 1   // RobH habla → imagen a la derecha; RobM → a la izquierda
        return ZStack(alignment: .topLeading) {
            Group {
                if let rkKey = item.rankingCategoryKey, let rk = currentRankings,
                   let cat = rk.categories.first(where: { $0.key.caseInsensitiveCompare(rkKey) == .orderedSame }) {
                    rankingHighlightMonitor(cat, height: 458)
                } else {
                    eventIllustrationMonitor(item, height: 458)
                }
            }
            .scaleEffect(0.8, anchor: .topLeading)
            .frame(width: 605, height: 366, alignment: .topLeading)
            .offset(x: onRight ? 1344 - 605 - 8 : 8, y: 34)
            .opacity(showImage ? 1 : 0)

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                newsSubtitlePanel(item)
            }
            .frame(width: 1344, height: 616)
        }
        .frame(width: 1344, height: 616, alignment: .topLeading)
    }

    /// Franja del boletín: categoría, paginador, cuerpo de la noticia, imperios involucrados y acceso a los rankings.
    private func newsSubtitlePanel(_ item: GnnNewsItemDto) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                MooStyle.tile(99)
                    .fill(categoryAccent(item.category))
                    .frame(width: 6, height: 6)
                Text(categoryDisplayName(item.category))
                    .font(Moo.title(12))
                    .foregroundStyle(categoryAccent(item.category))
                    .tracking(1.0)
                Spacer()
                if broadcast.news.count > 1 {
                    Text("BULLETIN \(newsIndex + 1) OF \(broadcast.news.count)")
                        .font(Moo.title(12))
                        .foregroundStyle(Moo.tealText)
                        .tracking(0.8)
                    pager
                }
            }
            Text(item.body.isEmpty ? item.headline : item.body)
                .font(Moo.body(17, weight: .medium))
                .foregroundStyle(Color(hex: "#F0F5FA"))
                .lineSpacing(4)
                .lineLimit(6)
                .shadow(color: .black.opacity(0.8), radius: 2, x: 0, y: 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                if let name = item.primaryRaceName {
                    empirePill(name: name, colorHex: item.primaryColorHex, logoPath: item.primaryLogoPath)
                }
                if item.primaryRaceName != nil && item.secondaryRaceName != nil {
                    Text(item.eventKey.contains("war") ? "VS" : "&")
                        .font(Moo.title(15))
                        .foregroundStyle(item.eventKey.contains("war") ? Color(hex: "#F05858") : Moo.tealText)
                }
                if let name2 = item.secondaryRaceName {
                    empirePill(name: name2, colorHex: item.secondaryColorHex, logoPath: item.secondaryLogoPath)
                }
                Spacer(minLength: 0)
                rankingsButton(item)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .frame(width: 1040, alignment: .leading)
        .background(
            LinearGradient(colors: [Color(hex: "#0B1022").opacity(0.80), Color(hex: "#140C2C").opacity(0.70)],
                           startPoint: .leading, endPoint: .trailing)
        )
        .overlay(MooStyle.tile(MooStyle.panel).stroke(Color(hex: "#3E326C").opacity(0.75), lineWidth: 1))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(LinearGradient(colors: [Color(hex: "#9B4CE0"), Color(hex: "#28C5D4"), .clear], startPoint: .leading, endPoint: .trailing))
                .frame(height: 2)
        }
        .mooClip(MooStyle.tile(MooStyle.panel))
        .padding(.bottom, 6)
    }

    private func rankingsButton(_ item: GnnNewsItemDto) -> some View {
        MooButton(item.rankingCategoryKey != nil ? "Full rankings" : "Galactic rankings") { openRankingsTab(categoryKey: item.rankingCategoryKey) }
    }

    private var pager: some View {
        HStack(spacing: 8) {
            Button { newsIndex = max(0, newsIndex - 1) } label: { Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold)) }
                .disabled(newsIndex == 0)
            Button { newsIndex = min(broadcast.news.count - 1, newsIndex + 1) } label: { Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)) }
                .disabled(newsIndex >= broadcast.news.count - 1)
        }
        .buttonStyle(.moo(.secondary, .small))
    }

    private func eventIllustrationMonitor(_ item: GnnNewsItemDto, height: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Color(hex: "#080C18")

            if let swfId = item.imageSwfId, let img = AssetCatalog.shared.swf("GNN", swfId) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: 756, height: height)
                    .clipped()
            } else if let fallbackBg = AssetCatalog.shared.swf("GNN", 33) {
                Image(nsImage: fallbackBg)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .scaleEffect(x: 1.20, y: 1.12, anchor: .leading)
                    .frame(width: 756, height: height)
                    .clipped()
                    .overlay {
                        if let logo = AssetCatalog.shared.swf("GNN", 298) {
                            Image(nsImage: logo)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                                .frame(width: 340)
                                .opacity(0.85)
                        }
                    }
            }

            // Viñeta inferior y superior de pantalla de transmisión
            LinearGradient(
                colors: [Color.black.opacity(0.45), .clear, .clear, Color.black.opacity(0.65)],
                startPoint: .top,
                endPoint: .bottom
            )

            // Pastilla de categoría en la esquina superior izquierda del monitor
            HStack(spacing: 6) {
                Circle()
                    .fill(categoryAccent(item.category))
                    .frame(width: 7, height: 7)
                Text(categoryDisplayName(item.category))
                    .font(Moo.title(11.5))
                    .foregroundStyle(.white)
                    .tracking(0.8)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(hex: "#090E1C").opacity(0.82))
            .mooClip(MooStyle.tile(99))
            .overlay(MooStyle.tile(99).stroke(categoryAccent(item.category).opacity(0.75), lineWidth: 1))
            .padding(14)
        }
        .frame(width: 756, height: height)
        .clipped()
        .mooClip(MooStyle.tile(MooStyle.panel))
        .overlay(MooStyle.tile(MooStyle.panel).stroke(Color(hex: "#3BC3D8").opacity(0.70), lineWidth: 1.5))
        .shadow(color: Color(hex: "#25A5BE").opacity(0.22), radius: 16)
    }

    /// Tarjeta de podio dentro del monitor cuando la noticia del turno es un ranking oficial de GNN.
    private func rankingHighlightMonitor(_ category: GnnRankingCategoryDto, height: CGFloat) -> some View {
        let topEntries = Array(category.entries.prefix(6))
        let maxScore = max(1, topEntries.map(\.score).max() ?? 1)

        return ZStack(alignment: .topLeading) {
            Color(hex: "#100822")
            if let bg = AssetCatalog.shared.swf("GNN", 33) {
                Image(nsImage: bg)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .scaleEffect(x: 1.20, y: 1.12, anchor: .leading)
                    .frame(width: 756, height: height)
                    .opacity(0.75)
                    .clipped()
            }

            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("OFFICIAL GALACTIC RANKING")
                            .font(Moo.title(12))
                            .foregroundStyle(Moo.tealText)
                            .tracking(1.1)
                        Text(category.title.uppercased())
                            .font(Moo.title(28))
                            .foregroundStyle(.white)
                            .tracking(0.6)
                    }
                    Spacer()
                    Text(category.subtitle.uppercased())
                        .font(Moo.body(12.5, weight: .semibold))
                        .foregroundStyle(Color(hex: "#C8B5E8"))
                }

                Rectangle()
                    .fill(LinearGradient(colors: [Color(hex: "#A258E8"), Color(hex: "#32C6D8")], startPoint: .leading, endPoint: .trailing))
                    .frame(height: 2)

                VStack(spacing: 10) {
                    ForEach(topEntries) { entry in
                        rankingBarRow(entry: entry, maxScore: maxScore, compact: true)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(24)
        }
        .frame(width: 756, height: height)
        .clipped()
        .mooClip(MooStyle.tile(MooStyle.panel))
        .overlay(MooStyle.tile(MooStyle.panel).stroke(Color(hex: "#8F4ED4").opacity(0.85), lineWidth: 1.5))
        .shadow(color: Color(hex: "#6B2FA0").opacity(0.32), radius: 16)
    }

    private func involvedEmpiresStrip(_ item: GnnNewsItemDto) -> some View {
        HStack(spacing: 14) {
            if let name = item.primaryRaceName {
                empirePill(name: name, colorHex: item.primaryColorHex, logoPath: item.primaryLogoPath)
            }
            if item.primaryRaceName != nil && item.secondaryRaceName != nil {
                Text(item.eventKey.contains("war") ? "VS" : "&")
                    .font(Moo.title(15))
                    .foregroundStyle(item.eventKey.contains("war") ? Color(hex: "#F05858") : Moo.tealText)
            }
            if let name2 = item.secondaryRaceName {
                empirePill(name: name2, colorHex: item.secondaryColorHex, logoPath: item.secondaryLogoPath)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(width: 756, height: 54)
        .background(Color(hex: "#0B1022").opacity(0.84))
        .mooClip(MooStyle.tile(MooStyle.panel))
        .overlay(MooStyle.tile(MooStyle.panel).stroke(Color(hex: "#2C3A5E"), lineWidth: 1))
    }

    private func empirePill(name: String, colorHex: String?, logoPath: String?) -> some View {
        let color = Color(hex: colorHex ?? "#58C8DC")
        return HStack(spacing: 8) {
            PostTurnRaceHexBadge(
                logoPath: logoPath ?? "",
                raceName: name,
                color: color,
                size: 32
            )
            Text(name.uppercased())
                .font(Moo.title(15))
                .foregroundStyle(color)
                .tracking(0.5)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(color.opacity(0.10))
        .mooClip(MooStyle.tile(99))
        .overlay(MooStyle.tile(99).stroke(color.opacity(0.45), lineWidth: 1))
    }

    // MARK: - Escenario completo de Rankings Galácticos

    private var rankingsStage: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let rk = currentRankings {
                // Barra de categorías (7 pestañas)
                MooSegments(items: rk.categories.map { cat in
                    // Punto amarillo: la categoría de la noticia de este turno
                    let featured = rk.featuredCategoryKey?.caseInsensitiveCompare(cat.key) == .orderedSame && !broadcast.news.isEmpty
                    return .init(id: cat.key, label: cat.label, dot: featured)
                }, selection: Binding(get: { selectedCategory?.key ?? "" }, set: {
                    selectedCategoryKey = $0
                    AudioManager.shared.play("BUTTON_SELECTION")
                }), expand: true)

                // Panel principal con barras por imperio y colores de raza
                if let cat = selectedCategory {
                    let maxScore = max(1, cat.entries.map(\.score).max() ?? 1)
                    ZStack(alignment: .topLeading) {
                        // Con el estudio 3D detrás el panel deja ver a los presentadores, como el SWF sobre la escena
                        Color(hex: "#0B0D20").opacity(use3D ? 0.62 : 0.92)
                        if let bg = AssetCatalog.shared.swf("GNN", 33) {
                            Image(nsImage: bg)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFill()
                                .scaleEffect(x: 1.22, y: 1.12, anchor: .leading)
                                .frame(width: 1344, height: 544)
                                .opacity(use3D ? 0.16 : 0.32)
                                .clipped()
                        }

                        VStack(alignment: .leading, spacing: 14) {
                            // Cabecera de la categoría
                            HStack(alignment: .bottom) {
                                HStack(spacing: 10) {
                                    PostTurnDoubleMarker(size: 18)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(cat.title.uppercased())
                                            .font(Moo.title(25))
                                            .foregroundStyle(.white)
                                            .tracking(0.6)
                                        Text("\(cat.subtitle)  \(cat.entries.count) Major Civilizations")
                                            .font(Moo.body(12.5, weight: .medium))
                                            .foregroundStyle(Moo.tealText)
                                    }
                                }
                                Spacer()
                                if let leader = cat.entries.first {
                                    HStack(spacing: 8) {
                                        Text("CURRENT LEADER:")
                                            .font(Moo.title(11.5))
                                            .foregroundStyle(Moo.textDim)
                                        Text(leader.name.uppercased())
                                            .font(Moo.title(15))
                                            .foregroundStyle(Color(hex: leader.colorHex))
                                        Text(formattedScore(leader.score))
                                            .font(Moo.title(15))
                                            .foregroundStyle(.white)
                                            .monospacedDigit()
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(Color(hex: "#151130").opacity(0.9))
                                    .mooClip(MooStyle.tile(99))
                                    .overlay(MooStyle.tile(99).stroke(Color(hex: leader.colorHex).opacity(0.65), lineWidth: 1))
                                }
                            }

                            LinearGradient(
                                colors: [Color(hex: "#9B4CE0"), Color(hex: "#28C5D4"), .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(height: 2)

                            // Lista completa de imperios con barras proporcionales
                            ScrollView(.vertical, showsIndicators: true) {
                                VStack(spacing: 8) {
                                    ForEach(cat.entries) { entry in
                                        rankingBarRow(entry: entry, maxScore: maxScore, compact: false)
                                    }
                                }
                                .padding(.trailing, 4)
                            }
                        }
                        .padding(24)
                    }
                    .frame(width: 1344, height: 544)
                    .clipped()
                    .mooClip(MooStyle.tile(MooStyle.panel))
                    .overlay(MooStyle.tile(MooStyle.panel).stroke(Color(hex: "#4A3A80").opacity(0.85), lineWidth: 1))
                    .id(cat.key)
                    .transition(MooAnim.fadeTransition(reduceMotion: reduceMotion))
                }
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(isLoadingRankings ? "Loading Galactic Rankings…" : "No ranking data available.")
                        .font(Moo.body(14))
                        .foregroundStyle(Moo.textDim)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task { await ensureRankingsLoaded() }
            }
        }
        .padding(.top, 18)
        .animation(MooAnim.tab(reduceMotion), value: selectedCategoryKey)
    }

    private func rankingBarRow(entry: GnnRankingEntryDto, maxScore: Int, compact: Bool) -> some View {
        let raceColor = Color(hex: entry.colorHex)
        let ratio = max(0.02, min(1.0, CGFloat(max(0, entry.score)) / CGFloat(max(1, maxScore))))
        let rowHeight: CGFloat = compact ? 52 : 46

        return HStack(spacing: 12) {
            // Posición (#1 oro, #2 plata, #3 bronce)
            Text("#\(entry.rank)")
                .font(Moo.title(compact ? 17 : 16))
                .foregroundStyle(rankColor(entry.rank))
                .monospacedDigit()
                .frame(width: 38, alignment: .trailing)

            // Emblema oficial de raza (GNN.swf 39..63 o respaldo hexagonal)
            gnnRaceEmblem(entry: entry, size: compact ? 34 : 32)

            // Nombre del imperio
            HStack(spacing: 6) {
                Text(entry.name.uppercased())
                    .font(Moo.title(compact ? 15.5 : 15))
                    .raceText(raceColor)
                    .lineLimit(1)
                if entry.isLocal {
                    Text("YOU")
                        .font(Moo.title(11))
                        .foregroundStyle(Color(hex: "#061116"))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Moo.tealText, in: MooStyle.tile(99))
                }
            }
            .frame(width: compact ? 154 : 210, alignment: .leading)

            // Barra proporcional en el color de la raza
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(Color(hex: "#0A0F1E").opacity(0.95))
                    Rectangle()
                        .fill(
                            LinearGradient(
                                colors: [raceColor.opacity(0.68), raceColor],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(8, geo.size.width * ratio))
                        .mooBarGrow()
                        .overlay(alignment: .top) {
                            Rectangle()
                                .fill(Color.white.opacity(0.28))
                                .frame(height: 1.5)
                        }
                        .overlay(alignment: .trailing) {
                            Rectangle()
                                .fill(Color.white.opacity(0.65))
                                .frame(width: 2)
                        }
                }
                .mooClip(MooStyle.tile(99))
                .overlay(MooStyle.tile(99).stroke(Color.white.opacity(0.10), lineWidth: 1))
            }
            .animation(MooAnim.bar(reduceMotion), value: ratio)
            .frame(height: compact ? 20 : 22)

            // Puntuación numérica
            MooGrowingNumber(entry.score, format: { formattedScore($0) })
                .font(Moo.title(compact ? 16 : 16))
                .foregroundStyle(.white)
                .monospacedDigit()
                .frame(width: compact ? 76 : 92, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(height: rowHeight)
        .background(
            entry.isLocal
                ? raceColor.opacity(0.14)
                : Color(hex: "#12152C").opacity(entry.rank <= 3 ? 0.85 : 0.62)
        )
        .mooClip()
        .overlay(
            MooStyle.tile.stroke(
                entry.isLocal ? Moo.tealText.opacity(0.75) : (entry.rank == 1 ? Color(hex: "#F4C84E").opacity(0.45) : Color(hex: "#283254").opacity(0.7)),
                lineWidth: entry.isLocal ? 1.5 : 1
            )
        )
    }

    @ViewBuilder
    private func gnnRaceEmblem(entry: GnnRankingEntryDto, size: CGFloat) -> some View {
        if let swfId = entry.swfEmblemId, let img = AssetCatalog.shared.swf("GNN", swfId) {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            PostTurnRaceHexBadge(
                logoPath: entry.logoPath,
                raceName: entry.name,
                color: Color(hex: entry.colorHex),
                size: size
            )
        }
    }

    // MARK: - Franja inferior oficial BREAKING NEWS + ticker (GNN.swf 25.png)

    private var lowerThirdHeadline: String {
        if activeTab == .news, let item = currentNews {
            return item.headline.uppercased()
        }
        if let cat = selectedCategory {
            return "STATE OF THE GALAXY: \(cat.title.uppercased())"
        }
        return "GALACTIC NEWS NETWORK"
    }

    private var tickerText: String {
        let jokes = currentRankings?.tickerJokes ?? broadcast.tickerJokes
        if jokes.isEmpty {
            return "GALACTIC NEWS NETWORK: LIVE COVERAGE ACROSS ALL KNOWN STAR SYSTEMS"
        }
        return jokes.joined(separator: "   ◆   ")
    }

    /// Logo oficial de la tarjeta inferior extraído del estudio GNN (con respaldo en GNN.swf 298).
    private static let lowerThirdLogoPath = MooPaths.extracted + "/gnn/tex/GNN LOGO.png"

    private var lowerThirdBar: some View {
        let barW = stage.width
        let barH: CGFloat = 134
        let controlsReserve: CGFloat = (activeTab == .news && newsIndex < broadcast.news.count - 1) ? 204 : 138
        let headlineX = barW * 0.214
        let headlineW = max(320, barW - headlineX - controlsReserve)
        let tickerX = barW * 0.205
        let tickerW = max(360, barW - tickerX - 28)
        let logoW = min(barW * 0.188, barH * 2.12)
        let logoH = logoW * 0.50

        return ZStack(alignment: .bottom) {
            ZStack(alignment: .topLeading) {
                // Respaldo magenta/púrpura opaco bajo los paralelogramos de 25.png (en el SWF es más sólido que el PNG suelto)
                Canvas { ctx, size in
                    let w = size.width
                    let h = size.height
                    let yTop = h * (43.0 / 178.0)
                    let yBot = h * (119.0 / 178.0)
                    let fillGrad = GraphicsContext.Shading.linearGradient(
                        Gradient(stops: [
                            .init(color: Color(hex: "#BE4AD8").opacity(0.92), location: 0.0),
                            .init(color: Color(hex: "#8A1D92").opacity(0.93), location: 0.48),
                            .init(color: Color(hex: "#4C0744").opacity(0.95), location: 1.0),
                        ]),
                        startPoint: CGPoint(x: 0, y: yTop),
                        endPoint: CGPoint(x: 0, y: yBot)
                    )

                    // Pilar izquierdo inclinado (25.png: x=42..85 arriba, 27..68 abajo en 1920px)
                    var pillar = Path()
                    pillar.move(to: CGPoint(x: w * 0.0219, y: yTop))
                    pillar.addLine(to: CGPoint(x: w * 0.0443, y: yTop))
                    pillar.addLine(to: CGPoint(x: w * 0.0354, y: yBot))
                    pillar.addLine(to: CGPoint(x: w * 0.0141, y: yBot))
                    pillar.closeSubpath()
                    ctx.fill(pillar, with: fillGrad)

                    // Barra principal BREAKING NEWS (25.png: x=389..1880 arriba, 371..1880 abajo en 1920px)
                    var mainBar = Path()
                    mainBar.move(to: CGPoint(x: w * 0.2026, y: yTop))
                    mainBar.addLine(to: CGPoint(x: w * 0.9802, y: yTop))
                    mainBar.addLine(to: CGPoint(x: w * 0.9802, y: yBot))
                    mainBar.addLine(to: CGPoint(x: w * 0.1932, y: yBot))
                    mainBar.closeSubpath()
                    ctx.fill(mainBar, with: fillGrad)
                }
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0.0),
                            .init(color: .white, location: 0.935),
                            .init(color: .clear, location: 0.982),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
                .frame(width: barW, height: barH)

                // Franja cyan luminosa entre la barra BREAKING NEWS y el ticker (como el original)
                LinearGradient(
                    colors: [Color(hex: "#28DFF2").opacity(0.88), Color(hex: "#45EBF8").opacity(0.92), Color(hex: "#19B6D6").opacity(0.85)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: barW, height: 5.5)
                .offset(y: barH * (121.0 / 178.0))

                // Arte oficial de la cinta (bisel, título BREAKING NEWS y banda oscura del ticker)
                if let bar = AssetCatalog.shared.swf("GNN", 25) {
                    Image(nsImage: bar)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: barW, height: barH)
                } else {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: barH * 0.24)
                        Rectangle().fill(Color(hex: "#6E3A9A")).frame(height: barH * 0.43)
                        Rectangle().fill(Color(hex: "#250838")).frame(height: barH * 0.33)
                    }
                    .frame(width: barW, height: barH)
                }

                // Logo oficial GNN NEWS encajado en el hueco izquierdo de la tarjeta inferior
                if let logo = AssetCatalog.shared.image(absolutePath: Self.lowerThirdLogoPath)
                    ?? AssetCatalog.shared.swf("GNN", 298) {
                    Image(nsImage: logo)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: logoW, height: logoH)
                        .shadow(color: .black.opacity(0.75), radius: 5, x: 0, y: 2)
                        .position(x: barW * 0.116, y: barH * 0.535)
                }

                // Titular dentro de la cinta principal
                Text(lowerThirdHeadline)
                    .font(Moo.title(21))
                    .foregroundStyle(.white)
                    .tracking(0.8)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .shadow(color: .black.opacity(0.85), radius: 3, x: 0, y: 1)
                    .frame(width: headlineW, height: barH * 0.42, alignment: .leading)
                    .offset(x: headlineX, y: barH * 0.25)

                // Ticker de noticias/chistes oficiales en la franja púrpura oscura inferior (a la derecha de NEWS)
                HStack(spacing: 10) {
                    Text("GNN WIRE")
                        .font(Moo.title(11))
                        .foregroundStyle(Moo.tealText)
                        .tracking(0.9)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color(hex: "#16354A").opacity(0.92), in: MooStyle.tile(99))
                    GnnTickerMarquee(text: tickerText, paused: isPaused)
                }
                .frame(width: tickerW, height: barH * 0.26, alignment: .leading)
                .offset(x: tickerX, y: barH * 0.73)
            }
            .frame(width: barW, height: barH)
        }
        .frame(width: barW, height: 150, alignment: .bottom)
        .frame(width: 1440, height: 150)
    }

    private var bottomActionControls: some View {
        HStack(spacing: 10) {
            if activeTab == .news && newsIndex < broadcast.news.count - 1 {
                MooButton("Skip", key: .escape, action: close)
                MooButton("Next", .primary, key: .return, action: advanceOrClose)
            } else {
                MooButton("Done", .primary, key: .return, action: close)
                    .background { Button("", action: close).keyboardShortcut(.escape, modifiers: []).opacity(0) }
            }
        }
        .fixedSize()
        .frame(width: 300, alignment: .trailing)
    }

    // MARK: - Acciones y formato

    private func advanceOrClose() {
        guard store.frontAcceptsInput else { return }
        newsIndex += 1
    }

    private func close() {
        if store.frontAcceptsInput { store.dismissGnn() }
    }

    private func openRankingsTab(categoryKey: String?) {
        if let categoryKey, !categoryKey.isEmpty {
            selectedCategoryKey = categoryKey
        }
        activeTab = .rankings
        if currentRankings == nil {
            Task { await ensureRankingsLoaded() }
        }
    }

    private func ensureRankingsLoaded() async {
        guard loadedRankings == nil, !isLoadingRankings else { return }
        isLoadingRankings = true
        if let rk = await store.fetchGnnRankings(category: selectedCategoryKey) {
            loadedRankings = rk
        }
        isLoadingRankings = false
    }

    private func categoryDisplayName(_ category: String) -> String {
        switch category {
        case "ranking": return "GALACTIC RANKINGS"
        case "diplomacy": return "DIPLOMACY & WAR"
        case "military": return "MILITARY ALERT"
        case "monster": return "DEEP SPACE THREAT"
        case "antaran": return "ANTARAN ALERT"
        case "empire": return "EMPIRE MILESTONE"
        default: return "GALACTIC EVENT"
        }
    }

    private func categoryAccent(_ category: String) -> Color {
        switch category {
        case "ranking": return Color(hex: "#B46EFF")
        case "diplomacy": return Color(hex: "#F2A93B")
        case "military": return Color(hex: "#EE5258")
        case "monster": return Color(hex: "#D65AF0")
        case "antaran": return Color(hex: "#FF4A78")
        case "empire": return Moo.tealText
        default: return Color(hex: "#42C8E8")
        }
    }

    private func rankColor(_ rank: Int) -> Color {
        switch rank {
        case 1: return Color(hex: "#F4C84E")
        case 2: return Color(hex: "#DCE4F0")
        case 3: return Color(hex: "#DF8F52")
        default: return Moo.textDim
        }
    }

    private func formattedScore(_ value: Int) -> String {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        nf.groupingSeparator = ","
        return nf.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}

// MARK: - Marquesina continua del ticker GNN (como la TV del original)

private struct GnnTickerWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct GnnTickerMarquee: View {
    let text: String
    var paused: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var unitWidth: CGFloat = 0
    @State private var startDate = Date()
    @State private var pausedDuration: TimeInterval = 0
    @State private var pausedSince: Date?

    /// Velocidad de desplazamiento en puntos por segundo (legible, ritmo teletipo TV).
    private let speed: Double = 56

    private func effectiveElapsed(at now: Date) -> TimeInterval {
        let reference = pausedSince ?? now
        return max(0, reference.timeIntervalSince(startDate) - pausedDuration)
    }

    private func resetClock() {
        let now = Date()
        startDate = now
        pausedDuration = 0
        pausedSince = paused ? now : nil
    }

    var body: some View {
        if MooAnim.disabled(reduceMotion: reduceMotion) {
            Text(text)
                .font(Moo.body(12.5, weight: .medium))
                .foregroundStyle(Color(hex: "#E6DAF2"))
                .lineLimit(1)
                .truncationMode(.tail)
        } else {
            let unit = text + "   ◆   "
            ZStack(alignment: .leading) {
                // Medición invisible del ancho exacto de un ciclo completo para enlazar sin salto
                Text(unit)
                    .font(Moo.body(12.5, weight: .medium))
                    .fixedSize(horizontal: true, vertical: false)
                    .opacity(0)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: GnnTickerWidthKey.self, value: geo.size.width)
                        }
                    )
                    .allowsHitTesting(false)

                TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: paused)) { context in
                    let elapsed = effectiveElapsed(at: context.date)
                    let shift: CGFloat = unitWidth > 1
                        ? CGFloat((elapsed * speed).truncatingRemainder(dividingBy: Double(unitWidth)))
                        : 0

                    HStack(spacing: 0) {
                        Text(unit)
                            .font(Moo.body(12.5, weight: .medium))
                            .foregroundStyle(Color(hex: "#E6DAF2"))
                            .fixedSize(horizontal: true, vertical: false)
                        Text(unit)
                            .font(Moo.body(12.5, weight: .medium))
                            .foregroundStyle(Color(hex: "#E6DAF2"))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .offset(x: -shift)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .onPreferenceChange(GnnTickerWidthKey.self) { unitWidth = $0 }
            .onAppear { resetClock() }
            .onChange(of: text) { _, _ in resetClock() }
            .onChange(of: paused) { _, nowPaused in
                let now = Date()
                if nowPaused {
                    if pausedSince == nil { pausedSince = now }
                } else if let since = pausedSince {
                    pausedDuration += max(0, now.timeIntervalSince(since))
                    pausedSince = nil
                }
            }
        }
    }
}
