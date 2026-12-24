import SwiftUI

// MARK: - Tarjetas del mapa al pasar el mouse (SWFOverPlanetInfo) y ficha de una estructura espacial (SWFPlanetBuildingInfo)

/// Marco común: nombre con emblema, segunda línea, imagen y contenido.
struct MapCard<Content: View, Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var subtitleColor = Moo.textSoft
    var icon: String? = nil
    var banner: String? = nil
    /// Flota cuyo dueño lleva el emblema.
    var emblem: FleetSummary? = nil
    var width: CGFloat = 250
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if let icon, let img = AssetCatalog.shared.image(relativePath: icon) {
                    Image(nsImage: img).resizable().interpolation(.high).scaledToFit().frame(width: 26, height: 26)
                }
                if let f = emblem {
                    PostTurnRaceHexBadge(logoPath: "assets/races/\(f.ownerRaceAssetFolder)/logo_big.png", raceName: f.ownerName, color: Color(hex: f.ownerColorHex), size: 26)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title.uppercased()).font(Moo.title(16)).foregroundStyle(Moo.text)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(subtitleColor == EmpireInk.gildedText ? Moo.body(12, weight: .bold) : Moo.body(11)).raceText(subtitleColor).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                trailing()
            }
            .padding(.horizontal, MooStyle.inset)
            .frame(minHeight: 40)
            .padding(.vertical, 2)
            .mooHeaderBand()
            if let banner, let img = AssetCatalog.shared.image(relativePath: banner) {
                Image(nsImage: img).resizable().interpolation(.high).scaledToFill().frame(width: width + 2 * (MooStyle.inset - 12), height: 64).clipped()
            }
            VStack(alignment: .leading, spacing: 8) { content() }
                .font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                .padding(.horizontal, MooStyle.inset)
        }
        .frame(width: width + 2 * (MooStyle.inset - 12))
        .mooPanel(floating: true)
    }
}

extension MapCard where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, subtitleColor: Color = Moo.textSoft, icon: String? = nil, banner: String? = nil,
         emblem: FleetSummary? = nil, width: CGFloat = 250, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, subtitle: subtitle, subtitleColor: subtitleColor, icon: icon, banner: banner, emblem: emblem, width: width,
                  trailing: { EmptyView() }, content: content)
    }
}

/// Ataque y defensa de cada imperio en un planeta o en el sistema: defensas orbitales y naves a la vista.
struct StrengthRows: View {
    let title: String
    let rows: [MpStrengthDto]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(Moo.body(11)).foregroundStyle(Moo.textDim)
            ForEach(rows) { r in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 10) {
                        Text(r.mine ? "You" : r.name).fontWeight(.bold).raceText(Moo.race(r.colorHex)).lineLimit(1)
                        Spacer(minLength: 4)
                        if r.known {
                            stat("burst.fill", r.attack, "attack", Moo.danger)
                            stat("shield.fill", r.defense, "defense", Moo.accent)
                        } else {
                            Text("Strength unknown").foregroundStyle(Moo.textDim)
                        }
                    }
                    Text([r.bases > 0 ? Moo.plural(r.bases, "orbital defense") : nil, r.ships > 0 ? Moo.plural(r.ships, "ship") : nil].compactMap { $0 }.joined(separator: ", "))
                        .font(Moo.body(11)).foregroundStyle(Moo.textDim)
                }
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(Moo.lineRow).frame(height: 1) }
    }

    private func stat(_ symbol: String, _ n: Int, _ label: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(color)
            Text(Moo.num(n)).font(Moo.title(13)).foregroundStyle(Moo.text)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(n) \(label)")
    }
}

/// Planeta sin explorar, campo de asteroides, punto de salto o anomalía: el nombre y, si hace falta, una explicación.
struct CompactMapHoverCard: View {
    let title: String
    var note: String? = nil
    var strength: [MpStrengthDto] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(Moo.title(13)).foregroundStyle(Moo.text).lineLimit(1).fixedSize()
            if let note { Text(note).font(Moo.body(13)).foregroundStyle(Moo.textSoft).frame(width: 220, alignment: .leading).fixedSize(horizontal: false, vertical: true) }
            if !strength.isEmpty { StrengthRows(title: "Forces here", rows: strength).font(Moo.body(13)).frame(width: 220) }
        }
        .padding(.horizontal, MooStyle.inset).padding(.vertical, 9)
        .mooPanel(floating: true)
        .fixedSize()
    }
}

/// Estrella o ruina antarana: imagen y descripción.
struct BannerDescriptionHoverCard: View {
    let title: String
    var subtitle: String? = nil
    var subtitleColor = Moo.textSoft
    let banner: String
    let description: String
    var strength: [MpStrengthDto] = []

    var body: some View {
        MapCard(title: title, subtitle: subtitle, subtitleColor: subtitleColor, banner: banner) {
            VStack(alignment: .leading, spacing: 8) {
                if !description.isEmpty { Text(description).lineSpacing(1).fixedSize(horizontal: false, vertical: true) }
                if !strength.isEmpty { StrengthRows(title: "Forces in this system", rows: strength) }
            }
            .padding(.vertical, 10)
        }
    }
}

struct ExploredPlanetHoverCard: View {
    let hover: MpPlanetHoverDto
    var landmarks: [MpLandmarkDto] = []
    var strength: [MpStrengthDto] = []
    /// La del sistema entero, cuando agrega algo a la del planeta.
    var system: [MpStrengthDto] = []
    /// Quién la bloquea; nulo si nadie.
    var blockadedBy: String? = nil

    var body: some View {
        let owned = !hover.ownerRaceName.isEmpty
        MapCard(title: hover.name, subtitle: owned ? hover.ownerRaceName : nil, subtitleColor: Moo.race(hover.ownerColorHex),
                icon: owned ? hover.ownerLogo : nil, banner: hover.banner) {
            if !owned && hover.maxPopulation > 0 {
                HStack(spacing: 4) {
                    if let pop = AssetCatalog.shared.swf("OverPlanetInfo", 18) {
                        Image(nsImage: pop).resizable().interpolation(.high).scaledToFit().frame(width: 16, height: 16)
                    }
                    Text(verbatim: "\(hover.maxPopulation)").font(Moo.title(16)).foregroundStyle(Moo.food)
                }
            }
        } content: {
            if let by = blockadedBy {
                Label("Blockaded by \(by)", systemImage: "exclamationmark.triangle.fill")
                    .font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.danger).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            }
            VStack(spacing: 0) {
                row("Size", hover.sizeName, min(5, max(0, hover.sizeLevel)))
                row("Biome", hover.biomeName, biomeBlocks)
                row("Minerals", hover.mineralName, mineralBlocks)
            }
            .padding(.top, 4)
            if !hover.gravityText.isEmpty {
                line(hover.gravityIcon, hover.gravityText, hover.gravityBad ? Moo.danger : Moo.text)
            }
            ForEach(hover.resources) { res in
                VStack(alignment: .leading, spacing: 2) {
                    line(res.icon, res.label, Moo.text)
                    if !res.descriptionRuns.isEmpty {
                        ColonyRichRunsText(runs: res.descriptionRuns, fallback: "")
                            .fixedSize(horizontal: false, vertical: true).padding(.leading, 22)
                    }
                }
            }
            landmarkRows("Defenses", landmarks.filter(\.defense))
            landmarkRows("Special structures", landmarks.filter { !$0.defense })
            if !strength.isEmpty { StrengthRows(title: "Forces at this planet", rows: strength) }
            if !system.isEmpty, system != strength { StrengthRows(title: "Forces in the whole system", rows: system) }
            Color.clear.frame(height: 2)
        }
    }

    @ViewBuilder private func landmarkRows(_ title: String, _ items: [MpLandmarkDto]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Moo.body(11)).foregroundStyle(Moo.textDim)
                Text(items.map(\.name).joined(separator: ", ")).foregroundStyle(Moo.text).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(Moo.lineRow).frame(height: 1) }
        }
    }

    private func line(_ icon: String, _ text: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            if let img = AssetCatalog.shared.image(relativePath: icon) {
                Image(nsImage: img).resizable().interpolation(.high).scaledToFit().frame(width: 16, height: 16)
            }
            Text(text).foregroundStyle(color)
        }
    }

    private func row(_ label: String, _ value: String, _ filled: Int) -> some View {
        HStack(spacing: 6) {
            Text(label)
            Spacer(minLength: 4)
            Text(value).foregroundStyle(Moo.text).lineLimit(1)
            ColonySegmentBar(rating: filled)
        }
        .frame(height: 24)
        .overlay(alignment: .bottom) { Rectangle().fill(Moo.lineRow).frame(height: 1) }
    }

    private var biomeBlocks: Int {
        let c = hover.biomeClass.uppercased()
        return ["CLASS_E", "CLASS_D", "CLASS_C", "CLASS_B", "CLASS_A"].firstIndex { c.contains($0) }.map { $0 + 1 } ?? 0
    }

    private var mineralBlocks: Int {
        let k = hover.mineralKey.lowercased().replacingOccurrences(of: "planetmineralrichness_", with: "").replacingOccurrences(of: "_", with: "")
        return [("ultrarich", 5), ("ultrapoor", 1), ("abundant", 3), ("poor", 2), ("rich", 4)].first { k.contains($0.0) }?.1 ?? 0
    }
}

/// Las flotas de una marca del mapa: dueño, lugar o destino, estado y naves por diseño.
struct FleetHoverCard: View {
    let fleets: [FleetSummary]
    let starName: (Int) -> String?

    var body: some View {
        let f = fleets[0], ships = fleets.flatMap(\.ships)
        let designs = Dictionary(grouping: ships, by: \.name).map { (name: $0.key, count: $0.value.count, power: $0.value.reduce(0) { $0 + $1.firepower }) }
            .sorted { ($0.power, $0.count, $1.name) > ($1.power, $1.count, $0.name) }
        MapCard(title: f.isPlayerOwned ? f.placeTitle(starName: starName) : "\(f.ownerName) fleet",
                subtitle: fleets.count == 1 ? state(f) : Moo.plural(fleets.count, "fleet"),
                subtitleColor: fleets.contains(where: \.isIdle) ? Moo.warning : Moo.textSoft, emblem: f, width: 230) {
            VStack(spacing: 0) {
                ForEach(designs.prefix(5), id: \.name) { d in
                    HStack {
                        Text(d.name).foregroundStyle(Moo.text).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(Moo.num(d.count))
                    }
                    .frame(height: 22)
                }
                if designs.count > 5 {
                    Text("and \(Moo.plural(designs.dropFirst(5).reduce(0) { $0 + $1.count }, "more ship"))").font(Moo.body(11)).foregroundStyle(Moo.textDim)
                        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 20)
                }
            }
            .padding(.vertical, 6)
        }
    }

    private func state(_ f: FleetSummary) -> String { fleetStateLine(f, starName: starName) }
}

/// «Traveling to Neptunus, 3 turns» o el estado de una flota propia; de una ajena solo se sabe si viaja o custodia.
func fleetStateLine(_ f: FleetSummary, starName: (Int) -> String?) -> String {
    if f.inTransit {
        guard let to = f.destinationStarId.flatMap(starName) else { return fleetStatusLabel("travelling") }
        return "Traveling to \(to)" + (f.turnsToArrive > 0 ? ", \(Moo.plural(f.turnsToArrive, "turn"))" : "")
    }
    return f.isPlayerOwned || f.statusKey == "guarding" ? fleetStatusLabel(f.statusKey) : "In orbit"
}

extension MpDevelopmentDto {
    /// Obra en curso, en palabras; nil si ya está terminada.
    var workStatus: String? {
        if completed { return nil }
        if isOwn && !(building && eta > 0) { return "Construction on hold" }
        return isOwn ? "Under construction, \(Moo.plural(eta, "turn")) left" : "Under construction"
    }
    /// Ataque, defensa y casco de una base militar (vacío fuera de cobertura) o lo que hace la estructura.
    var cardText: String {
        (hover.isAntaranRelic ? hover.description : structureDescription ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct UpkeepRow: View {
    let upkeep: Float
    var body: some View {
        HStack(spacing: 5) {
            Text("Upkeep")
            Spacer()
            if let bc = ColonySwfAssets.shared.swf("Planet", 154) {
                Image(nsImage: bc).resizable().interpolation(.high).scaledToFit().frame(width: 14, height: 14)
            }
            Text(Moo.num(Double(upkeep))).font(Moo.title(13)).foregroundStyle(Moo.credits)
        }
    }
}

/// Base militar o estructura de la Space Factory (mina, laboratorio, portal, puesto).
struct StructureHoverCard: View {
    let dev: MpDevelopmentDto

    var body: some View {
        let base = dev.hover.isAntaranRelic
        MapCard(title: dev.hover.name, subtitle: dev.workStatus ?? dev.hover.ownerRaceName,
                subtitleColor: dev.workStatus != nil ? Moo.accent : Moo.race(dev.hover.ownerColorHex ?? dev.ownerColorHex),
                icon: base ? dev.hover.ownerLogo : dev.icon, banner: base ? dev.hover.banner : nil) {
            VStack(alignment: .leading, spacing: 8) {
                if !dev.cardText.isEmpty { Text(dev.cardText).lineSpacing(1).fixedSize(horizontal: false, vertical: true) }
                if let upkeep = dev.upkeep, upkeep > 0 { UpkeepRow(upkeep: upkeep) }
                if dev.isOwn && dev.canScrap == true { Text("Click to inspect or scrap").font(Moo.body(11)).foregroundStyle(Moo.accent) }
            }
            .padding(.vertical, 10)
        }
    }
}

/// Clic en una estructura: detalle, ficha del planeta y desguace con confirmación.
struct DevelopmentInspectCard: View {
    let dev: MpDevelopmentDto
    @Binding var confirmingScrap: Bool
    @Binding var scrapping: Bool
    let onScrap: () -> Void
    let onOpenPlanetInfo: (() -> Void)?
    let onClose: () -> Void

    var body: some View {
        let canScrap = dev.isOwn && dev.canScrap == true
        MapCard(title: dev.name, subtitle: dev.workStatus ?? dev.hover.ownerRaceName,
                subtitleColor: dev.workStatus != nil ? Moo.accent : Moo.race(dev.ownerColorHex),
                icon: dev.icon, banner: dev.hover.isAntaranRelic ? dev.hover.banner : nil, width: 300) {
            MooCloseButton(action: onClose)
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                if dev.hover.name != dev.name, !dev.hover.name.isEmpty { Text(dev.hover.name).foregroundStyle(Moo.text) }
                if !dev.cardText.isEmpty { Text(dev.cardText).lineSpacing(1).fixedSize(horizontal: false, vertical: true) }
                if dev.hover.isAntaranRelic, let t = dev.structureDescription, !t.isEmpty { Text(t).fixedSize(horizontal: false, vertical: true) }
                if let upkeep = dev.upkeep, upkeep > 0 { UpkeepRow(upkeep: upkeep) }
                if confirmingScrap && canScrap {
                    Text(dev.completed ? "Scrap this structure?" : "Cancel construction and scrap it?")
                        .foregroundStyle(Moo.warning).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Spacer()
                        MooButton("CANCEL", size: .small) { confirmingScrap = false }
                        MooButton("SCRAP", .confirmDanger, size: .small, action: onScrap)
                    }
                    .disabled(scrapping)
                } else if canScrap || onOpenPlanetInfo != nil {
                    HStack(spacing: 8) {
                        if let onOpenPlanetInfo { MooButton("PLANET INFO", size: .small, action: onOpenPlanetInfo) }
                        Spacer()
                        if canScrap {
                            MooButton((dev.scrapValue ?? 0) > 0 ? "SCRAP FOR \(dev.scrapValue!) BC" : "SCRAP", .danger, size: .small,
                                      icon: ColonySwfAssets.shared.swf("Planet", 144)) { confirmingScrap = true }
                        }
                    }
                }
            }
            .padding(.vertical, 10)
        }
    }
}
