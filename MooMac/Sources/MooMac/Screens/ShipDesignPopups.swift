import AppKit
import SwiftUI

// MARK: - Iconos SWF de ShipBlueprintManagement

enum ShipDesignAssets {
    static func swf(_ id: Int) -> NSImage? {
        AssetCatalog.shared.swf("ShipBlueprintManagement", id)
    }

    static var upgrade: NSImage? { swf(56) }

    static func modIcon(_ key: String) -> NSImage? {
        let id: Int
        switch key {
        case "modifier_point_defense": id = 197
        case "modifier_heavy_mount": id = 209
        case "modifier_continuous_fire": id = 201
        case "modifier_auto_fire": id = 199
        case "modifier_fast": id = 191
        case "modifier_heavy_armor": id = 211
        case "modifier_overloaded": id = 193
        case "modifier_eccm": id = 203
        case "modifier_enveloping": id = 205
        case "modifier_mirv": id = 207
        case "modifier_semi_guided": id = 189
        default: return nil
        }
        return swf(id)
    }
}

/// Arco de fuego (TacticalShip.Side).
enum ShipDesignArc: Int, CaseIterable {
    case front = 1, sides = 6, rear = 8, any = 15
    var label: String {
        switch self {
        case .front: return "Front"
        case .sides: return "Sides"
        case .rear: return "Rear"
        case .any: return "360°"
        }
    }
    static func label(_ raw: Int) -> String { (ShipDesignArc(rawValue: raw) ?? .any).label }
}

enum ShipDesignSlotTarget: Equatable {
    case drive, armor, computer, shield
    case special(Int)
    case weapon(Int)

    var name: String {
        switch self {
        case .drive: return "Drive"
        case .armor: return "Armor"
        case .computer: return "Computer"
        case .shield: return "Shield"
        case .special: return "Special system"
        case .weapon: return "Weapon bank"
        }
    }

    var isRequired: Bool { self == .drive || self == .armor }
}

/// Selector − n +. Con `big` agrega −5 y +5.
struct ShipDesignStepper: View {
    let value: Int
    let range: ClosedRange<Int>
    var big = false
    let onChange: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            if big { step(-5, "−5") }
            step(-1, "−")
            Text(Moo.num(value)).font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text).frame(width: 44)
            step(1, "+")
            if big { step(5, "+5") }
        }
        .frame(height: 28)
        .mooField()
    }

    private func step(_ d: Int, _ label: String) -> some View {
        let next = min(range.upperBound, max(range.lowerBound, value + d))
        return Button { onChange(next) } label: {
            Text(label).font(Moo.title(13)).foregroundStyle(next == value ? Moo.textOff : Moo.accent).frame(width: 30, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(next == value)
    }
}

// MARK: - Selector de módulo y ajuste de un banco de armas

struct ShipDesignModulePickerPopup: View {
    let slot: ShipDesignSlotTarget
    let options: ShipDesignOptionsDto
    let draft: ShipDesignDraft
    let facingFactors: ShipDesignFacingFactorsDto
    /// Números del motor para el borrador con el módulo elegido puesto.
    let preview: (ShipDesignDraft) async -> ShipDesignPreviewDto?
    let onApply: (ShipDesignDraft) -> Void
    let onCancel: () -> Void

    private static let weaponTypes: [(id: String, label: String, match: String)] = [
        ("beam", "Beams", "_beam"), ("cannon", "Cannons", "_cannon"), ("missile", "Missiles", "_missile"), ("torpedo", "Torpedoes", "_torpedo"), ("bomb", "Bombs", "bomb"),
        ("fighter", "Fighters", "_fighter")
    ]

    @State private var type = "all"
    @State private var selectedKey = ""
    @State private var count = 1
    @State private var facing = ShipDesignArc.front.rawValue
    @State private var mods: [String] = []
    @State private var result: ShipDesignPreviewDto?

    private var weaponIndex: Int? { if case .weapon(let i) = slot { return i }; return nil }

    private var modules: [ShipDesignModuleOptionDto] {
        switch slot {
        case .drive: return options.drives
        case .armor: return options.armors
        case .computer: return options.computers
        case .shield: return options.shields
        case .weapon: return options.weapons
        case .special(let i):
            // Sin los que ya están en otro espacio ni los de su misma categoría
            let others = Set(draft.specialKeys.enumerated().filter { $0.offset != i }.map(\.element))
            let categories = Set(options.specials.filter { others.contains($0.key) && !$0.category.isEmpty }.map(\.category))
            return options.specials.filter { !others.contains($0.key) && !categories.contains($0.category) }
        }
    }

    private func modules(of type: String) -> [ShipDesignModuleOptionDto] {
        guard let t = Self.weaponTypes.first(where: { $0.id == type }) else { return modules }
        return modules.filter { $0.subType.contains(t.match) }
    }

    private var module: ShipDesignModuleOptionDto? { modules.first { $0.key == selectedKey } }
    private var pointDefense: Bool { module?.acceptedModifiers.contains { $0.isPointDefense && mods.contains($0.key) } == true }
    private var canAim: Bool { module?.hasFacing == true && !pointDefense }

    /// El borrador con lo elegido en este popup.
    private var candidate: ShipDesignDraft? {
        guard module != nil else { return nil }
        var d = draft
        if let weaponIndex {
            d.set(ShipDesignWeaponDraft(moduleKey: selectedKey, count: count, facing: canAim ? facing : ShipDesignArc.any.rawValue, enabledMods: mods), at: weaponIndex)
        } else {
            d.set(selectedKey, at: slot)
        }
        return d
    }

    private var occupied: Bool {
        switch slot {
        case .drive, .armor: return false
        case .computer: return draft.computerKey != nil
        case .shield: return draft.shieldKey != nil
        case .special(let i): return i < draft.specialKeys.count
        case .weapon(let i): return i < draft.weapons.count
        }
    }

    var body: some View {
        MooPopup(title: slot.name, width: 960, onCancel: onCancel) {
            VStack(alignment: .leading, spacing: 14) {
                if weaponIndex != nil {
                    MooSegments(items: [.init(id: "all", label: "All", count: modules.count)] + Self.weaponTypes.map { t in
                        .init(id: t.id, label: t.label, count: modules(of: t.id).count, enabled: !modules(of: t.id).isEmpty)
                    }, selection: $type)
                }
                HStack(alignment: .top, spacing: 24) {
                    list.frame(width: 380)
                    detail.frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .frame(height: 460)
            }
        } buttons: {
            if occupied {
                MooButton("Clear slot", .danger) { var d = draft; d.set(nil, at: slot); onApply(d) }
            }
            MooButton("Cancel", key: .escape, action: onCancel)
            MooButton(weaponIndex == nil ? "Equip" : "Apply", .primary, key: .return) { if let candidate { onApply(candidate) } }
                .disabled(module == nil)
        }
        .onAppear(perform: start)
        .task(id: candidate) {
            guard let candidate else { return }
            try? await Task.sleep(for: .milliseconds(80))   // varios clics seguidos: basta el último
            if !Task.isCancelled, let p = await preview(candidate), !Task.isCancelled { result = p }
        }
    }

    private func start() {
        let current: String?
        switch slot {
        case .drive: current = draft.engineKey
        case .armor: current = draft.armorKey
        case .computer: current = draft.computerKey
        case .shield: current = draft.shieldKey
        case .special(let i): current = i < draft.specialKeys.count ? draft.specialKeys[i] : nil
        case .weapon(let i):
            guard i < draft.weapons.count else { current = nil; break }
            let w = draft.weapons[i]
            (current, count, facing, mods) = (w.moduleKey, w.count, w.facing, w.enabledMods)
        }
        selectedKey = current ?? modules.first?.key ?? ""
    }

    private func select(_ m: ShipDesignModuleOptionDto) {
        guard selectedKey != m.key else { return }
        (selectedKey, count, facing, mods) = (m.key, 1, ShipDesignArc.front.rawValue, [])
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if modules.isEmpty {
                    Text("You haven't researched anything that fits here.").font(Moo.body(13)).foregroundStyle(Moo.textSoft).padding(16)
                }
                ForEach(modules(of: type)) { m in
                    Button { select(m) } label: {
                        HStack(spacing: 10) {
                            ShipDesignModuleIcon(path: m.icon, size: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.name).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(1)
                                Text("Space \(Moo.num(m.size, decimals: 1))  ·  Cost \(Moo.num(m.cost))" + (m.dps > 0 ? "  ·  DPS \(Moo.num(m.dps, decimals: 1))" : ""))
                                    .font(Moo.body(11)).foregroundStyle(Moo.textSoft)
                            }
                        }
                        .padding(.horizontal, 12)
                        .mooRow(selected: m.key == selectedKey, height: 48)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.never)
        .background(Moo.well)
        .mooClip()
    }

    @ViewBuilder private var detail: some View {
        if let m = module {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    ShipDesignModuleIcon(path: m.icon, size: 60)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(m.name).font(Moo.title(20)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(1)
                        numbers(m)
                    }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !m.description.isEmpty { Text(m.description).foregroundStyle(Moo.textSoft).fixedSize(horizontal: false, vertical: true) }
                        if weaponIndex != nil { weaponControls(m) }
                        if !m.tacticalStats.isEmpty {
                            VStack(alignment: .leading, spacing: 5) {
                                MooCaps("Specifications")
                                ForEach(Array((weapon?.tacticalStats ?? m.tacticalStats).enumerated()), id: \.offset) { _, runs in
                                    PostTurnRichText(runs: runs, fontSize: 13, defaultColor: Moo.textSoft, iconSize: 14)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let d = result?.design { ShipDesignSpaceBar(design: d) }
            }
        }
    }

    /// El banco tal como lo calcula el motor (solo si la respuesta es del arma elegida).
    private var weapon: ShipDesignEquippedWeaponDto? {
        guard let i = weaponIndex, let w = result?.design.weapons, i < w.count, w[i].moduleKey == selectedKey else { return nil }
        return w[i]
    }

    private func numbers(_ m: ShipDesignModuleOptionDto) -> some View {
        let size = weaponIndex == nil ? m.size : weapon?.size, cost = weaponIndex == nil ? m.cost : weapon?.cost
        return HStack(spacing: 16) {
            number("Space", size, 1)
            number("Cost", cost, 0)
            if weaponIndex != nil {
                number("DPS", weapon?.dps, 1)
                number("Range", weapon?.range, 0)
            }
        }
    }

    private func number(_ label: String, _ v: Double?, _ decimals: Int) -> some View {
        HStack(spacing: 5) {
            Text(label).font(Moo.body(13)).foregroundStyle(Moo.textDim)
            Text(v.map { Moo.num($0, decimals: decimals) } ?? "–").font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text)
        }
    }

    private func weaponControls(_ m: ShipDesignModuleOptionDto) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 0) {
                MooCaps("Weapons").frame(width: 100, alignment: .leading)
                ShipDesignStepper(value: count, range: 1...99, big: true) { count = $0 }
            }
            HStack(spacing: 0) {
                MooCaps("Firing arc").frame(width: 100, alignment: .leading)
                MooSegments(items: ShipDesignArc.allCases.map { .init(id: $0.rawValue, label: $0.label, enabled: canAim || $0 == .any) },
                            selection: Binding(get: { canAim ? facing : ShipDesignArc.any.rawValue }, set: { if canAim { facing = $0 } }))
                if canAim { Text(arcCost).font(Moo.body(11)).foregroundStyle(Moo.textDim).padding(.leading, 12) }
            }
            if !m.acceptedModifiers.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    MooCaps("Modifiers")
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                        ForEach(m.acceptedModifiers) { modifier($0, m) }
                    }
                }
            }
        }
    }

    private var arcCost: String {
        let f = facingFactors
        let (size, cost) = switch ShipDesignArc(rawValue: facing) ?? .any {
        case .front, .rear: (f.frontRearSizeMod, f.frontRearCostMod)
        case .sides: (f.sidesSizeMod, f.sidesCostMod)
        case .any: (f.anySizeMod, f.anyCostMod)
        }
        return "Space ×\(Moo.num(size, decimals: 2)), cost ×\(Moo.num(cost, decimals: 2))"
    }

    private func modifier(_ m: ShipDesignModOptionDto, _ weapon: ShipDesignModuleOptionDto) -> some View {
        let on = mods.contains(m.key)
        let excluded = !on && weapon.acceptedModifiers.contains { mods.contains($0.key) && ($0.excludedMods.contains(m.key) || m.excludedMods.contains($0.key)) }
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 8) {
                MooCheckbox(m.name, isOn: on) { if on { mods.removeAll { $0 == m.key } } else { mods.append(m.key) } }.disabled(excluded)
                if let img = ShipDesignAssets.modIcon(m.key) { Image(nsImage: img).resizable().interpolation(.high).scaledToFit().frame(width: 16, height: 16) }
            }
            Text("Space \(Moo.signed(m.sizeFactor * 100))%  ·  Cost \(Moo.signed(m.costFactor * 100))%")
                .font(Moo.body(11)).foregroundStyle(Moo.textDim).padding(.leading, 24)
        }
        .mooTip(m.name, m.description)
    }
}

struct ShipDesignModuleIcon: View {
    let path: String
    let size: CGFloat
    var body: some View {
        GameAssetImage(AssetCatalog.shared.image(relativePath: path), fallback: "cube.fill", color: Moo.textDim)
            .frame(width: size, height: size).background(Moo.space).mooClip(MooStyle.tile(6))
    }
}

/// Espacio del casco: usado, total y lo que queda o sobra.
struct ShipDesignSpaceBar: View {
    let design: ShipDesignDto
    var body: some View {
        let over = design.availableSpace < -0.001
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Text("Hull space").font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                Text("\(Moo.num(design.usedSpace, decimals: 1)) of \(Moo.num(design.totalSpace, decimals: 1))").font(Moo.body(13, weight: .bold)).foregroundStyle(over ? Moo.danger : Moo.text)
                Spacer(minLength: 8)
                Text(over ? "\(Moo.num(-design.availableSpace, decimals: 1)) over limit" : "\(Moo.num(design.availableSpace, decimals: 1)) free")
                    .font(Moo.body(13)).foregroundStyle(over ? Moo.danger : Moo.textSoft)
            }
            MooProgressBar(value: design.totalSpace > 0 ? design.usedSpace / design.totalSpace : 0, color: over ? Moo.danger : Moo.accent, height: 6)
        }
    }
}

// MARK: - Preguntas

struct ShipDesignRenamePopup: View {
    let design: ShipDesignDto
    let onConfirm: (String) -> Void
    let onCancel: () -> Void

    @State private var text = ""
    @FocusState private var focused: Bool
    private var name: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        MooPopup(title: "Rename \(design.name.uppercased())", onCancel: onCancel) {
            VStack(alignment: .leading, spacing: 12) {
                TextField("", text: $text)
                    .textFieldStyle(.plain).font(Moo.body(13)).foregroundStyle(Moo.text)
                    .focused($focused)
                    .onChange(of: text) { _, t in if t.count > ShipDesignDraft.nameLimit { text = String(t.prefix(ShipDesignDraft.nameLimit)) } }
                    .onSubmit { if !name.isEmpty { onConfirm(name) } }
                    .padding(.horizontal, 10).frame(height: 28).mooField(focused: focused)
                if design.fleetCount > 0 {
                    Text(design.fleetCount == 1 ? "Its ship keeps the old name until you refit it (1 BC)."
                         : "Its \(Moo.num(design.fleetCount)) ships keep the old name until you refit them (1 BC each).")
                }
            }
        } buttons: {
            MooButton("Cancel", key: .escape, action: onCancel)
            MooButton("Rename", .primary, key: .return) { onConfirm(name) }.disabled(name.isEmpty)
        }
        .onAppear { text = design.baseName; focused = true }
    }
}
