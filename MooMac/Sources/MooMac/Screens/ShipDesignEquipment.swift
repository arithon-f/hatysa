import SwiftUI

/// Sistemas, especiales y armas de un diseño. Con `onPick` (al editar) cada espacio se abre, se vacía y las armas se cuentan aquí mismo.
struct ShipDesignEquipment: View {
    struct Editing {
        let pick: (ShipDesignSlotTarget) -> Void
        let clear: (ShipDesignSlotTarget) -> Void
        let setCount: (Int, Int) -> Void
    }

    let design: ShipDesignDto
    var editing: Editing? = nil

    private static let core: CGFloat = 42, special: CGFloat = 34, weapon: CGFloat = 44, title: CGFloat = 20, gap: CGFloat = 4, section: CGFloat = 10
    private static func rows(_ n: Int, _ h: CGFloat) -> CGFloat { n == 0 ? 0 : section + title + CGFloat(n) * (h + gap) }

    /// Alto de todo el equipo fuera de la edición (solo los espacios ocupados, en dos columnas).
    static func height(_ d: ShipDesignDto) -> CGFloat {
        title + 2 * (core + gap) + rows((d.specials.count + 1) / 2, special) + rows((d.weapons.count + 1) / 2, weapon)
    }

    private var upgrade: ShipDesignUpgradePreviewDto? { editing == nil ? design.suggestedUpgrade : nil }

    var body: some View {
        let d = design, up = upgrade, two = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
        VStack(alignment: .leading, spacing: 0) {
            header("Core systems")
            LazyVGrid(columns: two, spacing: Self.gap) {
                core(.drive, d.engine, up?.engine); core(.armor, d.armor, up?.armor)
                core(.computer, d.computer, up?.computer); core(.shield, d.shield, up?.shield)
            }
            .padding(.bottom, Self.gap)
            let specials = editing == nil ? d.specials.count : max(d.specialSlotsMax, d.specials.count)
            if specials > 0 {
                // La actualización puede traer los mismos en otro orden: se muestran solo los que salen y qué entra en su lugar
                let old = Set(d.specials.map(\.key)), out = d.specials.filter { s in up.map { !$0.specials.contains { $0.key == s.key } } ?? false }.map(\.key)
                let new = up?.specials.filter { !old.contains($0.key) } ?? []
                header("Special systems", used(d.specials.count, up?.specials.count, d.specialSlotsMax)).padding(.top, Self.section)
                LazyVGrid(columns: two, spacing: Self.gap) {
                    ForEach(0..<specials, id: \.self) { i in
                        let m = i < d.specials.count ? d.specials[i] : nil
                        special(i, m, out.firstIndex { $0 == m?.key }.flatMap { $0 < new.count ? new[$0] : nil })
                    }
                }
                .padding(.bottom, Self.gap)
            }
            let banks = editing == nil ? d.weapons.count : max(d.weaponSlotsMax, d.weapons.count)
            if banks > 0 {
                header("Weapon banks", used(d.weapons.count, up?.weapons.count, d.weaponSlotsMax)).padding(.top, Self.section)
                LazyVGrid(columns: editing == nil ? two : [GridItem(.flexible())], spacing: Self.gap) {
                    ForEach(0..<banks, id: \.self) { i in
                        weapon(i, i < d.weapons.count ? d.weapons[i] : nil, up.flatMap { i < $0.weapons.count ? $0.weapons[i] : nil })
                    }
                }
                .padding(.bottom, Self.gap)
            }
        }
    }

    private func used(_ n: Int, _ new: Int?, _ max: Int) -> String { (new.map { $0 == n ? "\(n)" : "\(n) → \($0)" } ?? "\(n)") + " of \(max)" }

    private func header(_ title: String, _ note: String? = nil) -> some View {
        HStack(alignment: .top) {
            MooLabel(title)
            Spacer()
            if let note { Text(note).font(Moo.body(11)).foregroundStyle(Moo.textDim) }
        }
        .frame(height: Self.title, alignment: .top)
    }

    // MARK: - Espacios

    /// Tarjeta de un espacio: al editar es un botón que abre el selector; vacía muestra «+».
    private func card<C: View, T: View>(_ slot: ShipDesignSlotTarget, height: CGFloat, tip: MooTipData?, @ViewBuilder _ content: () -> C, @ViewBuilder trailing: () -> T) -> some View {
        let body = content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle())
        return HStack(spacing: 6) {
            Group { if let editing { Button { editing.pick(slot) } label: { body }.buttonStyle(.plain) } else { body } }
                .mooTip { tip ?? MooTipData() }
            trailing()
        }
        .padding(.horizontal, 8)
        .frame(height: height)
        .background(Moo.raised, in: MooStyle.tile)
    }

    @ViewBuilder private func clearButton(_ slot: ShipDesignSlotTarget, _ show: Bool) -> some View {
        if let editing, show {
            Button { editing.clear(slot) } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Moo.textSoft).frame(width: 24, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mooTip("Clear")
        }
    }

    private func empty(_ text: String, color: Color = Moo.textDim) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "plus").font(.system(size: 11, weight: .bold)).foregroundStyle(editing == nil ? .clear : Moo.accent).frame(width: 30)
            Text(text).font(Moo.body(13)).foregroundStyle(color)
        }
    }

    /// Qué lo reemplaza al actualizar el diseño.
    private func becomes(_ text: String) -> some View {
        Text("→ \(text)").font(Moo.body(11)).foregroundStyle(Moo.positive).lineLimit(1)
    }

    private func tip(_ name: String, _ note: String?, _ description: String, _ stats: [[MpRunDto]]) -> MooTipData {
        MooTipData(title: name, lines: stats.map { BarraLineaDto(indent: 0, left: $0, center: [], right: [], separator: false) },
                   text: [note, description].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n"))
    }

    private func core(_ slot: ShipDesignSlotTarget, _ m: ShipDesignEquippedModuleDto?, _ new: ShipDesignEquippedModuleDto?) -> some View {
        card(slot, height: Self.core, tip: m.map { tip($0.name, nil, $0.description, $0.tacticalStats) }) {
            if let m {
                HStack(spacing: 10) {
                    ShipDesignModuleIcon(path: m.icon, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        if let new, new.key != m.key { becomes(new.name) } else { caption(slot.name, m) }
                        Text(m.name).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(1)
                    }
                }
            } else {
                empty(slot.isRequired ? "\(slot.name) required" : "No \(slot.name.lowercased())", color: slot.isRequired ? Moo.danger : Moo.textDim)
            }
        } trailing: { clearButton(slot, m != nil && !slot.isRequired) }
    }

    private func caption(_ name: String, _ m: ShipDesignEquippedModuleDto) -> some View {
        Text(editing == nil ? name : "\(name)  ·  Space \(Moo.num(m.size, decimals: 1))  ·  Cost \(Moo.num(m.cost))").font(Moo.body(11)).foregroundStyle(Moo.textDim).lineLimit(1)
    }

    private func special(_ i: Int, _ m: ShipDesignEquippedModuleDto?, _ new: ShipDesignEquippedModuleDto?) -> some View {
        card(.special(i), height: editing == nil ? Self.special : Self.core,
             tip: m.map { tip($0.name, "Space \(Moo.num($0.size, decimals: 1)), cost \(Moo.num($0.cost)).", $0.description, $0.tacticalStats) }) {
            if let m {
                HStack(spacing: 10) {
                    ShipDesignModuleIcon(path: m.icon, size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        if let new, new.key != m.key { becomes(new.name) } else if editing != nil {
                            Text("Space \(Moo.num(m.size, decimals: 1))  ·  Cost \(Moo.num(m.cost))").font(Moo.body(11)).foregroundStyle(Moo.textDim)
                        }
                        Text(m.name).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(1)
                    }
                }
            } else { empty("Add a special system") }
        } trailing: { clearButton(.special(i), m != nil) }
    }

    private func weapon(_ i: Int, _ w: ShipDesignEquippedWeaponDto?, _ new: ShipDesignEquippedWeaponDto?) -> some View {
        card(.weapon(i), height: Self.weapon, tip: w.map { w in
            tip(w.name, (w.enabledModNames.isEmpty ? "" : w.enabledModNames.joined(separator: ", ") + ". ") + "Space \(Moo.num(w.size, decimals: 1)), cost \(Moo.num(w.cost)).", w.description, w.tacticalStats)
        }) {
            if let w {
                HStack(spacing: 10) {
                    ShipDesignModuleIcon(path: w.icon, size: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text("\(w.count)×").font(Moo.body(13, weight: .bold)).foregroundStyle(Moo.text)
                            Text(w.name).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(1)
                            ForEach(w.enabledMods, id: \.self) { k in
                                if let img = ShipDesignAssets.modIcon(k) { Image(nsImage: img).resizable().interpolation(.high).scaledToFit().frame(width: 15, height: 15) }
                            }
                        }
                        if let new, new.moduleKey != w.moduleKey || new.count != w.count || new.enabledMods != w.enabledMods {
                            becomes("\(new.count)× \(new.name), DPS \(Moo.num(new.dps, decimals: 1))")
                        } else {
                            Text("\(ShipDesignArc.label(w.facing))  ·  DPS \(Moo.num(w.dps, decimals: 1))  ·  Range \(Moo.num(w.range))"
                                 + (editing == nil ? "" : "  ·  Space \(Moo.num(w.size, decimals: 1))  ·  Cost \(Moo.num(w.cost))" + w.enabledModNames.map { "  ·  " + $0 }.joined()))
                                .font(Moo.body(11)).foregroundStyle(Moo.textSoft).lineLimit(1)
                        }
                    }
                }
            } else { empty("Add a weapon") }
        } trailing: {
            if let w, let editing { ShipDesignStepper(value: w.count, range: 1...99) { editing.setCount(i, $0) } }
            clearButton(.weapon(i), w != nil)
        }
    }
}
