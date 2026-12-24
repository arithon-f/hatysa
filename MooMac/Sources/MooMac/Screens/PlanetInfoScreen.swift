import AppKit
import SceneKit
import SwiftUI
import simd

// Pantalla de planeta en modo información (UIStatePlanet con SWFUncolonizedPlanet / colonia ajena de SWFPlanet).
// Mismas medidas y piezas que ColonyScreen, sin cola ni trabajadores.
struct PlanetInfoScreen: View {
    @ObservedObject var store: GameStore
    let planetId: Int

    @State private var view: PlanetViewDto?
    @State private var loadError: String?
    /// FLAG o COLONIZE en curso: se toma antes de crear la Task para que un doble clic no envíe dos veces.
    @State private var sending = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Fondo espacial y planeta gigante: los mismos de la colonia propia
            if !MooStyle.glass { ColonyScreen(store: store, colonyId: 0).colonySpaceBackdrop }   // en «Glass» se ve el mapa desenfocado de ContentView

            if let v = view {
                giantPlanet(v)
                ZStack(alignment: .topLeading) {
                    MooHeader(text: v.name, size: MooStyle.glass ? 38 : 26).frame(height: MooStyle.glass ? 46 : 32).offset(x: left, y: MooStyle.glass ? 82 : 58)
                    metrics(v).offset(x: left, y: MooStyle.glass ? 152 : 104)
                    leftBlock(v).offset(x: left, y: top)
                    if let intel = v.intel { PlanetBuildingsPanel(structures: intel.structures).offset(x: left + 292, y: top) }
                    if let minor = v.minor { PlanetMinorPanel(minor: minor, sending: sending) { invest() }.offset(x: left + 292, y: top) }
                    if !isAsteroidField(v), !isAntaranRelic(v) {   // sin tamaño, gravedad ni bioma: no son planetas
                        ColonyPlanetPanel(size: (v.sizeName, v.sizeRating), biome: (v.biomeName, v.biomeRating), minerals: (v.mineralName, v.mineralRating),
                                      gravity: v.gravity, gravityBad: v.gravityBad, specials: v.specials, large: roomy(v))
                            .offset(x: roomy(v) ? 1105 : 1140, y: roomy(v) ? 86 : 104)
                    }
                    bottomButtons(v).frame(width: 1392, height: 40, alignment: .trailing).offset(x: 24, y: 826)
                }
                .frame(width: Moo.design.width, height: Moo.design.height, alignment: .topLeading)
            } else if let err = loadError {
                VStack(spacing: 12) {
                    Text(err).font(Moo.body(13)).foregroundStyle(Moo.danger)
                    MooDoneButton { store.closeScreen() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: "\(planetId)-\(store.snapshot?.turn ?? 0)") { await reload() }
    }

    private var left: CGFloat { MooStyle.glass ? 34 : 24 }
    private var top: CGFloat { MooStyle.glass ? 214 : 166 }

    // MARK: - Planeta grande (como giantPlanetLayer de ColonyScreen)

    private func isAntaranRelic(_ v: PlanetViewDto) -> Bool {
        v.biomeKey == "biome_relics" || v.biomeName.lowercased().contains("antaran")
    }

    private func isAsteroidField(_ v: PlanetViewDto) -> Bool {
        v.isAsteroid || v.biomeKey == "biome_asteroid_field" || v.biomeKey == "biome_asteroids"
    }

    @ViewBuilder private func giantPlanet(_ v: PlanetViewDto) -> some View {
        let relic = isAntaranRelic(v)
        if relic || isAsteroidField(v) {
            ZStack {
                // Resplandor ambiental sutil detrás de las ruinas antaranas o el campo de asteroides
                RadialGradient(
                    colors: relic
                        ? [Color(hex: "#48C8FF").opacity(0.22), Color(hex: "#234C8A").opacity(0.10), .clear]
                        : [Color(hex: "#8AA6C8").opacity(0.14), Color(hex: "#283952").opacity(0.06), .clear],
                    center: .center,
                    startRadius: 24,
                    endRadius: 340
                )
                .frame(width: 720, height: 720)

                PlanetRelic3DView(isAntaranRelic: relic, seed: v.planetId)
                    .frame(width: 760, height: 760)
            }
            .position(x: Moo.design.width - 380, y: Moo.design.height - 310)
            .mooStageAnchor(.bottomTrailing)
            .allowsHitTesting(false)
        } else {
            if roomy(v) {
                ColonyScreen(store: store, colonyId: 0).giantPlanet(PlanetSpin.skin(v.biomeKey, v.planetId), disc: 1130, center: CGPoint(x: 1152, y: 410))
            } else {
                ColonyScreen(store: store, colonyId: 0).giantPlanet(PlanetSpin.skin(v.biomeKey, v.planetId))
            }
        }
    }

    // MARK: - Título y métricas

    private func metrics(_ v: PlanetViewDto) -> some View {
        HStack(spacing: 26) {
            if v.kind == "alien", let o = v.owner {
                ColonyMetric(icon: AssetCatalog.shared.image(relativePath: o.logo), value: o.raceName.uppercased(), caption: "owner", color: Moo.race(o.colorHex), font: Moo.title(16))
                if let intel = v.intel {
                    PlanetIntelMetrics(intel: intel)
                } else {
                    ColonyMetric(icon: ColonyIcon.image(ColonyIcon.population), value: "\(v.population) / \(v.maxPopulation)", caption: "population")
                }
            } else if isAsteroidField(v) || isAntaranRelic(v) {
                Text(v.biomeName).font(Moo.title(16)).textCase(.uppercase).foregroundStyle(Moo.textSoft)
            } else if v.maxPopulation > 0 {
                ColonyMetric(icon: ColonyIcon.image(ColonyIcon.population), value: Moo.num(v.maxPopulation), caption: "maximum population")
            }
        }
        .frame(height: 38)
    }

    // MARK: - Bloque izquierdo: estado de la colonia o descripción y casillas de trabajo

    private func leftBlock(_ v: PlanetViewDto) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            if v.kind == "alien", v.owner.map({ $0.civName != $0.raceName }) == true || v.isCapital || v.inRevolt || v.blockaded {
                VStack(alignment: .leading, spacing: 8) {
                    MooLabel("Colony").padding(.bottom, 2)
                    if let o = v.owner, o.civName != o.raceName { infoRow("Empire", o.civName) }
                    if v.isCapital { infoRow("Status", "Capital") }
                    if v.inRevolt { infoRow("Status", "In revolt", color: Moo.danger) }
                    if v.blockaded { infoRow("Status", "Blockaded", color: Moo.danger) }
                }
                .padding(14)
                .frame(width: 276, alignment: .leading)
                .mooPanel(overArt: true)
            }
            if let intel = v.intel { PlanetOutputPanel(intel: intel) }
            VStack(alignment: .leading, spacing: roomy(v) ? 12 : 8) {
                if roomy(v) { rule.padding(.bottom, 6) }
                if !v.biomeDescription.isEmpty { Text(v.biomeDescription) }
                if isAsteroidField(v) {
                    Text("Asteroid fields can't be colonized. A space factory can build an asteroid laboratory here, or an asteroid mine if you own a colony in this system.")
                } else if !v.mineralDescription.isEmpty, !isAntaranRelic(v) { Text(v.mineralDescription) }
            }
            .font(Moo.body(roomy(v) ? 17 : 13))
            .foregroundStyle(roomy(v) ? Moo.text : Moo.textSoft)
            .lineSpacing(roomy(v) ? 5 : 2)
            .frame(width: v.intel != nil || v.minor != nil ? 276 : 420, alignment: .leading)
            if v.kind == "alien", v.intel == nil, v.owner?.logo.isEmpty == false {   // de un independiente no hay cifras
                note("Bring a fleet into its orbit or infiltrate it with a spy to see its output, marines and buildings.")
            }

            if v.kind == "free", !isAsteroidField(v), !isAntaranRelic(v) {
                if !v.foodTiles.isEmpty || !v.industryTiles.isEmpty {
                    ForEach(ColonyJob.all.filter { $0.id != 2 }) { job in posts(job, job.id == 1 ? v.foodTiles : v.industryTiles) }
                }
                colonizeHint(v)
            }
        }
    }

    /// Ficha corta de «Glass»: letra más grande, con una línea antes de la descripción y otra antes de la nota.
    private func roomy(_ v: PlanetViewDto) -> Bool { MooStyle.glass && v.intel == nil && v.minor == nil }

    private var rule: some View { Rectangle().fill(Moo.line).frame(height: 1) }

    @ViewBuilder private func note(_ text: String, color: Color = Moo.textSoft) -> some View {
        if MooStyle.glass {
            VStack(alignment: .leading, spacing: 18) {
                rule
                HStack(spacing: 14) {
                    Image(systemName: "info.circle").font(.system(size: 20, weight: .light))
                    Text(text).font(Moo.body(15)).lineSpacing(3)
                }
                .foregroundStyle(color)
            }
            .frame(width: 420, alignment: .leading)
        } else {
            Text(text).font(Moo.body(13)).foregroundStyle(color).lineSpacing(2).frame(width: 420, alignment: .leading)
        }
    }

    private func colonizeHint(_ v: PlanetViewDto) -> some View {
        let text: String
        if v.colonizable {
            text = v.colonyFleetId != nil ? "This planet can be colonized by the colony ship in orbit."
                                          : "This planet can be colonized. Bring a colony ship into its orbit."
        } else if v.foodTiles.isEmpty && v.industryTiles.isEmpty {
            text = "This planet cannot be colonized."
        } else {
            text = "This planet is not available for colonization."
        }
        return note(text, color: v.colonizable ? Moo.accent : Moo.textSoft)
    }

    /// Puestos de trabajo posibles (SWFUncolonizedPlanet.FillProductionGrid): rendimiento sobre cada plataforma.
    @ViewBuilder private func posts(_ job: ColonyJob, _ tiles: [PlanetViewTileDto]) -> some View {
        if MooStyle.glass {   // el nombre arriba y once por fila: no llegan al borde del planeta
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ColonyResourceIcon(job.icon, size: 24)
                    MooLabel(job.name)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(46), spacing: 0), count: 11), alignment: .leading, spacing: 8) {
                    ForEach(Array(tiles.enumerated()), id: \.offset) { _, t in post(job, t) }
                }
                .frame(width: 506, alignment: .leading)
            }
        } else { postsRow(job, tiles) }
    }

    private func post(_ job: ColonyJob, _ t: PlanetViewTileDto) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: "\(t.output)").font(Moo.body(11, weight: .bold)).foregroundStyle(t.available ? job.color : Moo.textOff)
            ColonyPost(color: job.color, available: t.available, filled: false)
        }
    }

    private func postsRow(_ job: ColonyJob, _ tiles: [PlanetViewTileDto]) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                ColonyResourceIcon(job.icon, size: 24)
                MooLabel(job.name)
            }
            .frame(width: 214, alignment: .leading)
            ForEach(Array(tiles.enumerated()), id: \.offset) { _, t in
                post(job, t)
                .frame(width: min(46, 890 / CGFloat(tiles.count)))
            }
        }
    }

    private func infoRow(_ label: String, _ value: String, color: Color = Moo.text) -> some View {
        HStack {
            Text(label).font(Moo.body(13)).foregroundStyle(Moo.textSoft)
            Spacer()
            Text(value).font(Moo.body(13)).foregroundStyle(color)
        }
    }

    // MARK: - Barra inferior (FLAG, COLONIZE y DONE como en ColonyScreen)

    private func bottomButtons(_ v: PlanetViewDto) -> some View {
        HStack(spacing: 10) {
            if v.kind == "free", !v.foodTiles.isEmpty {
                MooButton(v.flagged ? "REMOVE FLAG" : "FLAG PLANET", size: .large) {
                    send {
                        do {
                            let nv = try await store.togglePlanetFlag(planetId, flagged: !v.flagged)
                            guard isCurrent else { return }
                            view = nv
                            AudioManager.shared.play("BUTTON_SELECTION")
                        }
                        catch { store.errorMessage = error.localizedDescription }
                    }
                }
                .disabled(sending)
            }
            if v.colonizable, let fleet = v.colonyFleetId {
                MooButton("COLONIZE", .primary, size: .large, key: .return) {
                    send {
                        await store.colonizeFromPlanetInfo(fleetId: fleet, planetId: planetId)
                    }
                }
                .disabled(sending)
            }
            MooDoneButton { store.closeScreen() }
        }
    }

    private func invest() {
        send {
            do {
                let nv = try await store.investInMinor(planetId)
                guard isCurrent else { return }
                view = nv
                AudioManager.shared.play("BUTTON_SELECTION")
            }
            catch { store.errorMessage = error.localizedDescription }
        }
    }

    private func send(_ op: @escaping () async -> Void) {
        guard !sending else { return }
        sending = true
        Task {
            defer { sending = false }
            await op()
        }
    }

    /// La pantalla sigue mostrando este planeta (una respuesta tardía no navega desde otra pantalla).
    private var isCurrent: Bool { store.screen == .planet(planetId) }

    // MARK: - Carga

    private func reload() async {
        loadError = nil
        let session = store.sessionGeneration
        do {
            let v = try await store.planetView(planetId)
            // Respuesta tardía: se cerró la pantalla, se cargó otra partida o ya se muestra otro planeta
            guard !Task.isCancelled, session == store.sessionGeneration, isCurrent else { return }
            // Si la colonia pasó a ser mía (o ya no hay nada que ver) no hay información que mostrar
            if v.kind == "own", let id = v.colonyId { store.open(.colony(id)); return }
            if v.kind == "unexplored" { store.closeScreen(); return }
            view = v
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }
}

// MARK: - Vista 3D para Ruinas Antaranas y Campos de Asteroides en PlanetInfoScreen

private struct PlanetRelic3DView: NSViewRepresentable {
    let isAntaranRelic: Bool
    let seed: Int

    final class Coordinator {
        let scene = SCNScene()
        let cluster = SCNNode()
        let rimLight = SCNLight()
        var currentKey: String = ""

        func clearCluster() {
            cluster.enumerateHierarchy { node, _ in
                node.removeAllActions()
            }
            for child in cluster.childNodes {
                child.removeFromParentNode()
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PassThroughSCNView {
        let v = PassThroughSCNView(frame: .zero, options: [SCNView.Option.preferredRenderingAPI.rawValue: SCNRenderingAPI.metal.rawValue])
        v.backgroundColor = .clear
        v.wantsLayer = true
        v.layer?.isOpaque = false
        v.antialiasingMode = .multisampling4X
        v.preferredFramesPerSecond = 60

        let c = context.coordinator
        v.scene = c.scene
        c.scene.background.contents = NSColor.clear

        let camNode = SCNNode()
        let cam = SCNCamera()
        cam.fieldOfView = 34
        cam.zNear = 0.1
        cam.zFar = 100
        camNode.camera = cam
        camNode.simdPosition = SIMD3(0, 1.35, 4.45)
        camNode.simdLook(at: SIMD3(0, -0.05, 0))
        c.scene.rootNode.addChildNode(camNode)
        v.pointOfView = camNode

        // Luz principal desde arriba a la izquierda (coherente con el sombreado de los planetas)
        let keyLight = SCNNode()
        keyLight.light = SCNLight()
        keyLight.light?.type = .directional
        keyLight.light?.intensity = 1750
        keyLight.light?.color = NSColor(red: 0.91, green: 0.95, blue: 1.0, alpha: 1.0)
        keyLight.simdPosition = SIMD3(-2.0, 2.5, 2.2)
        keyLight.simdLook(at: .zero)
        c.scene.rootNode.addChildNode(keyLight)

        // Luz de contorno fría desde abajo a la derecha para resaltar relieves de reliquias y rocas
        let rimNode = SCNNode()
        c.rimLight.type = .directional
        c.rimLight.intensity = 850
        rimNode.light = c.rimLight
        rimNode.simdPosition = SIMD3(2.2, -0.8, -1.8)
        rimNode.simdLook(at: .zero)
        c.scene.rootNode.addChildNode(rimNode)

        let amb = SCNNode()
        amb.light = SCNLight()
        amb.light?.type = .ambient
        amb.light?.intensity = 280
        amb.light?.color = NSColor(red: 0.56, green: 0.68, blue: 0.88, alpha: 1.0)
        c.scene.rootNode.addChildNode(amb)

        c.scene.rootNode.addChildNode(c.cluster)
        populate(c)

        let frozen = MooAnim.disabled() && ProcessInfo.processInfo.environment["MOO_SPIN"] != "1"
        c.scene.isPaused = frozen
        v.isPlaying = true
        v.rendersContinuously = !frozen
        return v
    }

    func updateNSView(_ v: PassThroughSCNView, context: Context) {
        let c = context.coordinator
        let key = "\(isAntaranRelic)-\(seed)"
        if c.currentKey != key {
            populate(c)
        }
        let frozen = MooAnim.disabled() && ProcessInfo.processInfo.environment["MOO_SPIN"] != "1"
        if c.scene.isPaused != frozen { c.scene.isPaused = frozen }
        if v.rendersContinuously != !frozen { v.rendersContinuously = !frozen }
    }

    static func dismantleNSView(_ nsView: PassThroughSCNView, coordinator: Coordinator) {
        nsView.isPlaying = false
        nsView.rendersContinuously = false
        coordinator.clearCluster()
        nsView.scene = nil
    }

    private func populate(_ c: Coordinator) {
        c.clearCluster()
        c.currentKey = "\(isAntaranRelic)-\(seed)"
        c.rimLight.color = isAntaranRelic
            ? NSColor(red: 0.45, green: 0.78, blue: 1.0, alpha: 1.0)
            : NSColor(red: 0.68, green: 0.78, blue: 0.90, alpha: 1.0)
        let lib = SystemObjectsLibrary.shared
        guard lib.available else { return }

        let container = SCNNode()
        container.simdEulerAngles = SIMD3(0.18, 0.35, -0.06)

        if isAntaranRelic, let mainModel = lib.instance("AntaranRelic") {
            mainModel.simdPosition = SIMD3(0, 0.22, 0)
            container.addChildNode(mainModel)
        } else {
            // En vez de AsteroidRing_Header, un grupo de asteroides reales; cuáles son depende del campo
            let group: [(SIMD3<Float>, Float)] = [([0.10, -0.10, 0], 3.4), ([-0.84, 0.12, 0.24], 1.9), ([0.84, 0.30, -0.36], 2.0), ([-0.16, 0.74, -0.46], 1.5),
                                                  ([0.70, -0.56, 0.44], 1.3), ([-0.58, -0.66, -0.26], 1.4), ([0.34, 0.60, 0.66], 1.0)]
            for (i, (at, size)) in group.enumerated() {
                guard let rock = lib.rock(abs(seed) + i * 4) else { break }
                rock.simdPosition = at
                rock.simdScale = SIMD3(repeating: size)
                rock.runAction(.repeatForever(.rotate(by: .pi * 2, around: SCNVector3(0.3, 1, Float(i % 3) * 0.3), duration: 70 + TimeInterval(i) * 12)))
                container.addChildNode(rock)
            }
        }

        // Anillo suelto de rocas alrededor para dar profundidad y escala espacial
        var state = UInt64(truncatingIfNeeded: seed &* 2_654_435_761 &+ 31337)
        func nextFloat(_ a: Float, _ b: Float) -> Float {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            let r = Float((z ^ (z >> 31)) >> 40) / Float(1 << 24)
            return a + (b - a) * r
        }

        let rockCount = isAntaranRelic ? 14 : 20
        for i in 0..<rockCount {
            guard let rock = lib.rock(i) else { break }
            let angle = (Float(i) / Float(rockCount)) * 2 * .pi + nextFloat(-0.18, 0.18)
            let radius = nextFloat(1.18, 1.78)
            let yOff = nextFloat(-0.34, 0.34)
            rock.simdPosition = SIMD3(cos(angle) * radius, yOff, sin(angle) * radius)
            rock.simdScale = SIMD3(repeating: nextFloat(0.38, 0.92))
            let ax = simd_normalize(SIMD3(nextFloat(-1, 1), nextFloat(-1, 1), nextFloat(-1, 1)) + 0.001)
            rock.simdOrientation = simd_quatf(angle: nextFloat(0, 2 * .pi), axis: ax)
            rock.runAction(.repeatForever(.rotate(by: .pi * 2, around: SCNVector3(ax.x, ax.y, ax.z), duration: TimeInterval(nextFloat(28, 70)))))
            container.addChildNode(rock)
        }

        container.runAction(.repeatForever(.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 52)))
        c.cluster.addChildNode(container)
    }
}
