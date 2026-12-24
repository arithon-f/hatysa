import AppKit
import SwiftUI

// MARK: - Widget de colonia sobre el planeta (PlanetColonyInfo del juego original)
// Referencias: raw_31_meklon_widgets.png, raw_31_paradise_widgets.png, 31_galaxy_after_diplo.png, 38_fleet_needs_orders.png.

enum ColonyWidgetRingKind: Hashable {
    case population
    case production
}

struct ColonyWidgetHover: Hashable {
    let colonyId: Int
    let kind: ColonyWidgetRingKind
}

/// Dónde va el widget de cada colonia: sobre su planeta y, si ahí taparía otro nombre, en el lugar libre más cercano, unido por una línea.
/// Ninguno se esconde, sea cual sea el zoom.
@MainActor enum ColonyWidgetFit {
    struct Place {
        /// Desplazamiento de la muesca respecto a su lugar habitual sobre el planeta.
        var offset: CGSize
        /// Nombre, anillos e íconos en pantalla.
        var name: CGRect, icons: CGRect
        var slot: Int
    }
    private(set) static var places: [Int: Place] = [:]
    private static var lastUpdate: CFTimeInterval = 0
    private static var redrawPending = false
    private static let font = NSFont(name: FontBook.titleName, size: 13) ?? NSFont.boldSystemFont(ofSize: 13)
    private static var widths: [String: CGFloat] = [:]

    static func nameWidth(_ c: MpColonyWidgetDto) -> CGFloat {
        let key = c.name + c.ownerColorHex
        if let w = widths[key] { return w }
        let name = c.name.uppercased(), w = (name as NSString).size(withAttributes: [.font: font]).width + CGFloat(name.count) * tracking(c)
        widths[key] = w
        return w
    }

    static func tracking(_ c: MpColonyWidgetDto) -> CGFloat { Moo.race(c.ownerColorHex) == EmpireInk.gildedText ? 1.5 : 0.35 }

    /// `tips`: punta de la muesca de cada widget en pantalla y radio de su planeta.
    /// `reserved`: avisos de sistema, que se dibujan siempre. `soft`: planetas y puntos de salto, que conviene no tapar.
    static func update(_ tips: [(colony: MpColonyWidgetDto, tip: CGPoint, radius: CGFloat)], threats: MapThreats, reserved: [CGRect], soft: [CGRect], scale: CGFloat, ui: CGFloat) {
        func rank(_ c: MpColonyWidgetDto) -> (Int, Int, Int) {
            ((threats.colonies[c.colonyId] != nil ? 2 : 0) + (c.isCapital ? 1 : 0), c.population, -c.colonyId)
        }
        let now = CACurrentMediaTime(), ease = MooAnim.disabled() || now - lastUpdate > 0.2 ? 1 : 1 - pow(0.0005, now - lastUpdate)
        lastUpdate = now
        var taken = reserved, out: [Int: Place] = [:], moving = false
        for (c, tip, radius) in tips.sorted(by: { rank($0.colony) > rank($1.colony) }) {
            let plate = plates ? PlateLayout(c) : nil
            let half = nameWidth(c) / 2 + 14, left = plate?.left ?? half + (c.isOwn ? 36 : 0), right = plate?.right ?? half + (c.isOwn && c.isBuilding ? 36 : 0)
            let nameH = plates ? PlateLayout.top : 26, iconsH = plates ? PlateLayout.marksTop : 45, pitch = plates ? PlateLayout.markPitch : 21
            let box = CGRect(x: tip.x - left * scale, y: tip.y - nameH * scale, width: (left + right) * scale, height: nameH * scale)
            // Fila de íconos y aviso, encima del nombre
            let n = CGFloat(PlanetColonyWidget.icons(c).count), row = max(0, n * pitch - 4) + (threats.colonies[c.colonyId] == nil ? 0 : 92)
            let above = CGRect(x: tip.x - row / 2 * scale, y: tip.y - iconsH * scale, width: row * scale, height: 19 * scale)
            let high = (row > 0 ? iconsH : nameH) * scale
            // Lugares posibles: arriba, bajo el planeta y corridos hacia los lados
            let under = 2 * radius + 12 * ui + high + 2 * scale, step = 22 * scale, side = 44 * scale
            var slots: [CGSize] = [.zero]
            for k in 0..<4 {
                for dx in [0, -1, 1, -2, 2] as [CGFloat] {
                    if k > 0 || dx != 0 { slots.append(CGSize(width: dx * side, height: -CGFloat(k) * step)) }
                    slots.append(CGSize(width: dx * side, height: under + CGFloat(k) * step))
                }
            }
            let old = places[c.colonyId]
            var best = (slot: 0, cost: CGFloat.infinity)
            for (i, d) in slots.enumerated() {
                // El lugar de recién tiene ventaja, para que el nombre no salte mientras los planetas giran
                var cost = hypot(d.width, d.height > 0 ? d.height - under + step : d.height) / scale - (old?.slot == i ? 14 : 0)
                for r in row > 0 ? [box, above] : [box] {
                    guard cost < best.cost else { break }
                    let r = r.offsetBy(dx: d.width, dy: d.height)
                    for t in taken where t.intersects(r) { let x = t.intersection(r); cost += 150 + x.width * x.height / scale }
                    for t in soft where t.intersects(r) { let x = t.intersection(r); cost += 30 * x.width * x.height / (t.width * t.height) }
                }
                if cost < best.cost { best = (i, cost) }
            }
            let goal = slots[best.slot], from = old?.offset ?? goal
            var at = CGSize(width: from.width + (goal.width - from.width) * ease, height: from.height + (goal.height - from.height) * ease)
            if hypot(goal.width - at.width, goal.height - at.height) < 0.5 { at = goal } else { moving = true }
            taken.append(box.offsetBy(dx: goal.width, dy: goal.height))
            if row > 0 { taken.append(above.offsetBy(dx: goal.width, dy: goal.height)) }
            out[c.colonyId] = Place(offset: at, name: box.offsetBy(dx: at.width, dy: at.height),
                                    icons: row > 0 ? above.offsetBy(dx: at.width, dy: at.height) : .null, slot: best.slot)
        }
        places = out
        // Con la cámara y las órbitas quietas nadie más pide cuadros: los que falten para que cada nombre llegue a su lugar
        if moving, !redrawPending {
            redrawPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { redrawPending = false; OrbitClock.shared.frame &+= 1 }
        }
    }

    private static var plates: Bool { GamePrefs.shared.planetPlates }

    /// Dónde están, a cada lado de la muesca y sin escalar, la población y la producción.
    static func span(_ c: MpColonyWidgetDto, _ kind: ColonyWidgetRingKind) -> ClosedRange<CGFloat> {
        if plates {
            let m = PlateLayout(c)
            return kind == .population ? -m.left - 4 ... -m.name : m.name ... m.right + 4
        }
        let half = nameWidth(c) / 2 + 14
        return kind == .population ? -half - 44 ... -half + 4 : half - 4 ... half + 44
    }

    static func offset(_ colonyId: Int) -> CGSize { places[colonyId]?.offset ?? .zero }

    /// La flota orbita una colonia: su nombre va ahí.
    static func namesColony(at f: FleetSummary, snap: GalaxySnapshot) -> Bool {
        snap.map?.planets.first(where: { $0.id == f.orbitingNodeId })?.colony != nil
    }
}

/// Flotas enemigas a la vista (`news.threats`): las que orbitan una colonia propia o van a ella, en su planeta; el resto, una vez por sistema.
struct MapThreats {
    struct Threat { var fleets = 0, turns = Int.max }
    private(set) var colonies: [Int: Threat] = [:]
    private(set) var systems: [Int: String] = [:]

    init(_ snap: GalaxySnapshot) {
        let own = Dictionary((snap.map?.planets ?? []).compactMap { p in p.colony.flatMap { $0.isOwn ? (p.id, $0.colonyId) : nil } }, uniquingKeysWith: { a, _ in a })
        let fleets = Dictionary(uniqueKeysWithValues: snap.fleets.map { ($0.id, $0) })
        var loose: [Int: [(civ: String, turns: Int, ships: Int)]] = [:]
        for t in snap.news?.threats ?? [] where t.level < 3 {
            for f in t.fleetIds.compactMap({ fleets[$0] }) {
                // El destino solo cuenta en el sistema de este aviso: una que sigue viaje a otro está aquí de paso
                if let c = own[(f.inTransit && f.destinationStarId == t.starId ? f.destinationNodeId : f.orbitingPlanetId) ?? -1] {
                    colonies[c, default: Threat()].fleets += 1
                    colonies[c]!.turns = min(colonies[c]!.turns, t.turns)
                } else { loose[t.starId, default: []].append((t.civName, t.turns, f.shipCount)) }
            }
        }
        for (star, list) in loose {
            let civs = Set(list.map(\.civ)), here = list.filter { $0.turns == 0 }.reduce(0) { $0 + $1.ships }, coming = list.filter { $0.turns > 0 }
            var parts: [String] = []
            if here > 0 { parts.append("\(Moo.plural(here, "ship")) here") }
            if let first = coming.map(\.turns).min() {
                let n = coming.reduce(0) { $0 + $1.ships }
                parts.append("\(here > 0 ? "\(Moo.num(n)) more" : Moo.plural(n, "ship")) in \(Moo.plural(first, "turn"))")
            }
            systems[star] = (civs.count == 1 ? civs.first! : "Enemies") + ": " + parts.joined(separator: ", ")
        }
    }
}

/// Íconos de estado sin su margen transparente: en los originales el dibujo ocupa la mitad del cuadro o menos.
@MainActor enum ColonyStatusIcons {
    private static var cache: [String: NSImage?] = [:]

    static func image(_ path: String) -> NSImage? {
        if let hit = cache[path] { return hit }
        let img = AssetCatalog.shared.image(relativePath: path, styled: false).map(trimmed)
        cache[path] = img
        return img
    }

    private static func trimmed(_ img: NSImage) -> NSImage {
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return img }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return img }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let on = px.indices.filter { px[$0] > 40 }
        guard let y0 = on.first.map({ $0 / w }), let y1 = on.last.map({ $0 / w }), let x0 = on.map({ $0 % w }).min(), let x1 = on.map({ $0 % w }).max(),
              let cut = cg.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)) else { return img }
        return NSImage(cgImage: cut, size: NSSize(width: cut.width, height: cut.height))
    }
}

struct PlanetColonyWidget: View {
    let colony: MpColonyWidgetDto
    var threat: MapThreats.Threat? = nil
    /// Con el nombre corrido de su lugar, la muesca no apunta a su planeta.
    var notch = true
    var interactive: Bool = false
    var onRingHover: ((ColonyWidgetRingKind, Bool) -> Void)? = nil
    var onRingTap: (() -> Void)? = nil

    private var raceColor: Color { Moo.race(colony.ownerColorHex) }
    private var ringSize: CGFloat { 24 }

    var body: some View {
        VStack(spacing: 1) {
            // Fila de íconos de estado centrada sobre el nombre (capitolio, base estelar, bloqueo, revuelta…)
            if !displayIcons.isEmpty || threat != nil {
                HStack(spacing: 4) {
                    ForEach(Array(displayIcons.enumerated()), id: \.offset) { _, path in
                        statusIcon(path)
                    }
                    if let t = threat { ThreatPill(text: Moo.plural(t.fleets, "fleet") + (t.turns <= 0 ? " here" : ", " + Moo.plural(t.turns, "turn")), here: t.turns <= 0) }
                }
                .frame(height: 19)
                .allowsHitTesting(false)
            }

            // Fila principal centrada en la muesca del nombre: [ETA + Pob] [Nombre] [Prod + ETA]
            HStack(spacing: 0) {
                leftSide
                    .frame(width: 40, alignment: .trailing)

                nameBand
                    .padding(.horizontal, 2)
                    .allowsHitTesting(false)

                rightSide
                    .frame(width: 40, alignment: .leading)
            }
        }
        .fixedSize()
    }

    private var displayIcons: [String] { Self.icons(colony) }

    static func icons(_ colony: MpColonyWidgetDto) -> [String] {
        var list = colony.icons
        if colony.isOwn && colony.pollution > 0 && !list.contains(where: { $0.contains("pollution") }) {
            list.append("assets/icons/pollution.png")
        }
        return list
    }

    @ViewBuilder
    private func statusIcon(_ path: String) -> some View {
        if let img = ColonyStatusIcons.image(path) {
            // capitol.png es blanco en StreamingAssets: el juego lo tiñe con el color de la raza
            let tinted = path.lowercased().hasSuffix("capitol.png")
            Image(nsImage: img)
                .resizable()
                .renderingMode(tinted ? .template : .original)
                .interpolation(.high)
                .scaledToFit()
                .foregroundStyle(raceColor)
                .frame(width: 17, height: 17)
                .shadow(color: .black, radius: 1.5)
        }
    }

    // MARK: Izquierda (solo colonias propias): ETA de crecimiento + anillo de población

    @ViewBuilder
    private var leftSide: some View {
        if colony.isOwn {
            let starving = colony.popEta < 0
            let fg = starving ? Moo.danger : Moo.food
            let nextCol = starving ? Color(hex: "#7A1B1B") : Color(hex: "#166E1A")
            let trackCol = starving ? Color(hex: "#320B0B") : Color(hex: "#0A2B10")
            let etaText = "\(abs(colony.popEta))"

            HStack(alignment: .bottom, spacing: 2) {
                if colony.popEta != 0 {
                    Text(verbatim: etaText)
                        .font(Moo.title(11))
                        .foregroundStyle(fg)
                        .shadow(color: .black.opacity(0.85), radius: 1.5, x: 0, y: 1)
                        .padding(.bottom, 1)
                }
                ColonyProgressRing(
                    progress: CGFloat(colony.popProgress),
                    nextProgress: CGFloat(colony.popProgressNext),
                    color: fg,
                    nextColor: nextCol,
                    trackColor: trackCol,
                    size: ringSize
                ) {
                    Text(verbatim: "\(colony.population)")
                        .font(Moo.title(13))
                        .foregroundStyle(fg)
                }
            }
            .contentShape(Rectangle())
            .onHover { hovering in
                guard interactive else { return }
                onRingHover?(.population, hovering)
            }
            .onTapGesture {
                guard interactive else { return }
                onRingTap?()
            }
            .allowsHitTesting(interactive)
        } else {
            Color.clear
                .frame(width: 1, height: ringSize)
                .allowsHitTesting(false)
        }
    }

    // MARK: Centro: banda oscura con nombre en color de raza y línea inferior con muesca

    private var nameBand: some View {
        Text(colony.name.uppercased()).font(Moo.title(13)).tracking(ColonyWidgetFit.tracking(colony)).foregroundStyle(raceColor)
            .shadow(color: .black.opacity(0.85), radius: 2, x: 0, y: 1)
            .padding(.horizontal, 12)
            .padding(.top, 2)
            .padding(.bottom, 4)
            .background(ColonyNameBand(accent: raceColor, notch: notch))
    }

    // MARK: Derecha (solo colonias propias en construcción): anillo de producción + ETA

    @ViewBuilder
    private var rightSide: some View {
        if colony.isOwn && colony.isBuilding {
            let fg = Moo.amber
            let nextCol = Color(hex: "#8A530D")
            let trackCol = Color(hex: "#382107")
            let etaText = (colony.prodEta > 0 && colony.prodEta < 999) ? "\(colony.prodEta)" : "–"

            HStack(alignment: .bottom, spacing: 2) {
                ColonyProgressRing(
                    progress: CGFloat(colony.prodProgress),
                    nextProgress: CGFloat(colony.prodProgressNext),
                    color: fg,
                    nextColor: nextCol,
                    trackColor: trackCol,
                    size: ringSize
                ) {
                    ProductionKindGlyph(kind: colony.prodKind, color: fg)
                }
                Text(verbatim: etaText)
                    .font(Moo.title(11))
                    .foregroundStyle(fg)
                    .shadow(color: .black.opacity(0.85), radius: 1.5, x: 0, y: 1)
                    .padding(.bottom, 1)
            }
            .contentShape(Rectangle())
            .onHover { hovering in
                guard interactive else { return }
                onRingHover?(.production, hovering)
            }
            .onTapGesture {
                guard interactive else { return }
                onRingTap?()
            }
            .allowsHitTesting(interactive)
        } else {
            Color.clear
                .frame(width: 1, height: ringSize)
                .allowsHitTesting(false)
        }
    }
}

/// Píldora carmesí: en una colonia «2 fleets, 1 turn» (la más cercana) o «1 fleet here»; bajo el nombre del sistema «Gnolam: 2 ships here».
struct ThreatPill: View {
    let text: String
    let here: Bool

    var body: some View {
        let crimson = Moo.danger
        HStack(spacing: 3) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 8, weight: .bold))
            Text(text)
                .font(Moo.title(11))
                .tracking(0.4)
                .monospacedDigit()
        }
        .foregroundStyle(Moo.text)
        .padding(.horizontal, 5)
        .frame(height: 16)
        .background(Capsule().fill(Moo.dangerWell))
        .overlay(Capsule().stroke(crimson.opacity(here ? 1 : 0.8), lineWidth: 1))
        .shadow(color: crimson.opacity(here ? 0.55 : 0.3), radius: 3)
        .fixedSize()
    }
}

/// Tarjeta oscura de tooltip al pasar el mouse sobre el anillo de población o producción de una colonia propia en el mapa.
struct ColonyRingTooltipCard: View {
    let colony: MpColonyWidgetDto
    let kind: ColonyWidgetRingKind

    private var accentColor: Color {
        switch kind {
        case .population:
            return colony.popEta < 0 ? Moo.danger : Moo.food
        case .production:
            return GamePrefs.shared.planetPlates ? PlateInk.production : Moo.amber
        }
    }

    private var titleText: String {
        switch kind {
        case .population:
            if let t = colony.popTooltipTitle, !t.isEmpty { return t }
            return "POPULATION (\(colony.population))"
        case .production:
            if let t = colony.prodTooltipTitle, !t.isEmpty { return t }
            return colony.prodName.isEmpty ? "PRODUCTION" : colony.prodName.uppercased()
        }
    }

    private var bodyLines: [String] {
        switch kind {
        case .population:
            if let lines = colony.popTooltipLines, !lines.isEmpty { return lines }
            if colony.popEta < 0 {
                let n = abs(colony.popEta)
                return ["Starvation in \(n) \(n == 1 ? "turn" : "turns")"]
            } else if colony.popEta > 0 {
                let n = colony.popEta
                return ["Next colonist in \(n) \(n == 1 ? "turn" : "turns")"]
            } else {
                return ["Stagnant"]
            }
        case .production:
            if let lines = colony.prodTooltipLines, !lines.isEmpty { return lines }
            var out: [String] = []
            if !colony.prodKind.isEmpty {
                out.append(colony.prodKind.capitalized)
            }
            if colony.prodEta > 0 && colony.prodEta < 999 {
                let n = colony.prodEta
                out.append("\(n) \(n == 1 ? "turn" : "turns") remaining")
            }
            return out
        }
    }

    var body: some View {
        MooTipBox(width: 256) {
            HStack(spacing: 6) {
                Rectangle()
                    .fill(accentColor)
                    .frame(width: 5, height: 5)
                Text(titleText)
                    .font(Moo.title(16))
                    .foregroundStyle(Moo.text)
                    .lineLimit(2)
            }
            ForEach(Array(bodyLines.enumerated()), id: \.offset) { _, line in
                Text(Moo.minus(line))
                    .font(Moo.body(13))
                    .foregroundStyle(lineColor(for: line))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .mooSelfEnter(scale: 0.96, anchor: .bottom, duration: MooAnim.tooltipDuration)
        .allowsHitTesting(false)
    }

    private func lineColor(for line: String) -> Color {
        if line.hasPrefix("Starvation") || line.hasPrefix("Plague") || line.hasPrefix("Stalled") {
            return Moo.danger
        }
        if line.hasPrefix("Next:") || line.hasPrefix("Queued:") {
            return Moo.textDim
        }
        return Moo.textSoft
    }
}

/// Anillo circular con relleno de progreso desde abajo hacia arriba (+ avance del próximo turno),
/// igual al medidor de PlanetColonyInfo en el juego original.
private struct ColonyProgressRing<Center: View>: View {
    let progress: CGFloat
    let nextProgress: CGFloat
    let color: Color
    let nextColor: Color
    let trackColor: Color
    let size: CGFloat
    @ViewBuilder var center: () -> Center

    private var pNow: CGFloat { min(1, max(0, progress)) }
    private var pNext: CGFloat { min(1, max(pNow, nextProgress)) }

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.black.opacity(0.78))
            // Pista base completa
            Circle()
                .stroke(trackColor, lineWidth: 2.8)
                .padding(1.4)
            // Progreso proyectado del turno siguiente (arco simétrico desde las 6 en punto)
            if pNext > 0.005 {
                bottomArc(pNext)
                    .stroke(nextColor, style: StrokeStyle(lineWidth: 2.8, lineCap: .butt))
                    .padding(1.4)
            }
            // Progreso actual
            if pNow > 0.005 {
                bottomArc(pNow)
                    .stroke(color, style: StrokeStyle(lineWidth: 2.8, lineCap: .butt))
                    .padding(1.4)
            }
            center()
        }
        .frame(width: size, height: size)
    }

    private func bottomArc(_ fraction: CGFloat) -> some Shape {
        BottomFillArc(fraction: fraction)
    }
}

private struct BottomFillArc: Shape {
    let fraction: CGFloat

    func path(in rect: CGRect) -> Path {
        let f = min(1, max(0, fraction))
        var p = Path()
        guard f > 0 else { return p }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) * 0.5
        let halfSpan = Double(f) * .pi
        let start = Angle.radians(.pi * 0.5 - halfSpan)
        let end = Angle.radians(.pi * 0.5 + halfSpan)
        p.addArc(center: center, radius: r, startAngle: start, endAngle: end, clockwise: false)
        return p
    }
}

/// Banda oscura con degradado lateral y línea inferior + muesca central en el color de la raza.
private struct ColonyNameBand: View {
    let accent: Color
    let notch: Bool

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack(alignment: .topLeading) {
                LinearGradient(stops: [
                    .init(color: .black.opacity(0), location: 0),
                    .init(color: .black.opacity(0.62), location: 0.22),
                    .init(color: .black.opacity(0.62), location: 0.78),
                    .init(color: .black.opacity(0), location: 1),
                ], startPoint: .leading, endPoint: .trailing)

                Path { p in
                    p.move(to: CGPoint(x: 0, y: h))
                    if notch {
                        p.addLine(to: CGPoint(x: w / 2 - 4.5, y: h))
                        p.addLine(to: CGPoint(x: w / 2, y: h + 4.5))
                        p.addLine(to: CGPoint(x: w / 2 + 4.5, y: h))
                    }
                    p.addLine(to: CGPoint(x: w, y: h))
                }
                .stroke(LinearGradient(stops: [
                    .init(color: accent.opacity(0), location: 0),
                    .init(color: accent.opacity(0.85), location: 0.35),
                    .init(color: accent.opacity(0.95), location: 0.5),
                    .init(color: accent.opacity(0.85), location: 0.65),
                    .init(color: accent.opacity(0), location: 1),
                ], startPoint: .leading, endPoint: .trailing), lineWidth: 1.2)
            }
        }
    }
}

/// Glifo vectorial nítido del tipo de producción dentro del anillo ámbar: estructura, nave o proyecto.
private struct ProductionKindGlyph: View {
    let kind: String
    let color: Color

    var body: some View {
        switch kind.lowercased() {
        case "ship":
            // Cohete/nave hacia arriba (raw_31_meklon_widgets.png)
            Canvas { ctx, sz in
                let w = sz.width, h = sz.height
                var ship = Path()
                ship.move(to: CGPoint(x: w * 0.5, y: h * 0.08))
                ship.addQuadCurve(to: CGPoint(x: w * 0.78, y: h * 0.66), control: CGPoint(x: w * 0.74, y: h * 0.36))
                ship.addLine(to: CGPoint(x: w * 0.86, y: h * 0.78))
                ship.addLine(to: CGPoint(x: w * 0.64, y: h * 0.75))
                ship.addLine(to: CGPoint(x: w * 0.5, y: h * 0.94))
                ship.addLine(to: CGPoint(x: w * 0.36, y: h * 0.75))
                ship.addLine(to: CGPoint(x: w * 0.14, y: h * 0.78))
                ship.addLine(to: CGPoint(x: w * 0.22, y: h * 0.66))
                ship.addQuadCurve(to: CGPoint(x: w * 0.5, y: h * 0.08), control: CGPoint(x: w * 0.26, y: h * 0.36))
                ship.closeSubpath()
                ctx.fill(ship, with: .color(color))
            }
            .frame(width: 11, height: 13)

        case "structure":
            // Edificio con ventanas oscuras (raw_31_paradise_widgets.png)
            Canvas { ctx, sz in
                let w = sz.width, h = sz.height
                let body = CGRect(x: w * 0.18, y: h * 0.14, width: w * 0.64, height: h * 0.78)
                let top = CGRect(x: w * 0.30, y: h * 0.06, width: w * 0.40, height: h * 0.12)
                ctx.fill(Path(roundedRect: body, cornerRadius: 0.8), with: .color(color))
                ctx.fill(Path(top), with: .color(color))
                // Ventanas interiores en negro
                let win = Color.black.opacity(0.85)
                for row in 0..<3 {
                    for col in 0..<2 {
                        let wx = w * (col == 0 ? 0.30 : 0.56)
                        let wy = h * (0.24 + CGFloat(row) * 0.20)
                        ctx.fill(Path(CGRect(x: wx, y: wy, width: w * 0.14, height: h * 0.12)), with: .color(win))
                    }
                }
            }
            .frame(width: 11, height: 12)

        default:
            // Proyecto (globo con paralelos/meridianos, 38_fleet_needs_orders.png)
            Canvas { ctx, sz in
                let rect = CGRect(origin: .zero, size: sz).insetBy(dx: 1, dy: 1)
                ctx.stroke(Path(ellipseIn: rect), with: .color(color), lineWidth: 1.1)
                ctx.stroke(Path(ellipseIn: rect.insetBy(dx: rect.width * 0.26, dy: 0)), with: .color(color), lineWidth: 0.9)
                var hlines = Path()
                hlines.move(to: CGPoint(x: rect.minX, y: rect.midY))
                hlines.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
                hlines.move(to: CGPoint(x: rect.minX + 1.5, y: rect.minY + rect.height * 0.27))
                hlines.addLine(to: CGPoint(x: rect.maxX - 1.5, y: rect.minY + rect.height * 0.27))
                hlines.move(to: CGPoint(x: rect.minX + 1.5, y: rect.minY + rect.height * 0.73))
                hlines.addLine(to: CGPoint(x: rect.maxX - 1.5, y: rect.minY + rect.height * 0.73))
                ctx.stroke(hlines, with: .color(color), lineWidth: 0.85)
            }
            .frame(width: 12, height: 12)
        }
    }
}
