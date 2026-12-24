import SwiftUI

/// Lista de Ship Design: antiguos en servicio, activos y antiguos sin uso, cada grupo por ataque.
struct ShipDesignList: View {
    struct Group: Identifiable {
        let id: String
        let title: String
        let note: String
        let designs: [ShipDesignDto]
    }

    static let unused = "unused"

    let groups: [Group]
    let selected: Int?
    @Binding var collapsed: Set<String>
    let onSelect: (Int) -> Void

    static func groups(_ ov: ShipDesignsOverviewDto, hull: String) -> [Group] {
        func pick(_ list: [ShipDesignDto], _ keep: (ShipDesignDto) -> Bool = { _ in true }) -> [ShipDesignDto] {
            list.filter { (hull == "all" || $0.hullKey == hull) && keep($0) }.sorted { ($0.attackRating, $0.id) > ($1.attackRating, $1.id) }
        }
        let serving = pick(ov.obsoleteBlueprints) { $0.fleetCount > 0 }, active = pick(ov.blueprints), old = pick(ov.obsoleteBlueprints) { $0.fleetCount == 0 }
        let hidden = ov.obsoleteTotal > ov.obsoleteBlueprints.count
        return [
            Group(id: "serving", title: "Obsolete, in service", note: Moo.num(serving.count), designs: serving),
            Group(id: "active", title: "Active", note: "\(Moo.num(ov.activeCount)) of \(Moo.num(ov.maxDesigns))", designs: active),
            Group(id: unused, title: "Retired", note: hidden ? "Newest \(Moo.num(old.count))" : Moo.num(old.count), designs: old),
        ].filter { !$0.designs.isEmpty }
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(groups) { g in
                        header(g)
                        if !collapsed.contains(g.id) { ForEach(g.designs) { row($0, g.id) } }
                    }
                }
            }
            .scrollIndicators(.never)
            .onChange(of: selected) { _, id in
                if let id, let g = groups.first(where: { $0.designs.contains { $0.id == id } }) { scroll.scrollTo("\(g.id)\(id)") }
            }
        }
        .mooPanel()
    }

    private func header(_ g: Group) -> some View {
        Button { if collapsed.remove(g.id) == nil { collapsed.insert(g.id) } } label: {
            HStack(spacing: 6) {
                if g.id == Self.unused {
                    Image(systemName: collapsed.contains(g.id) ? "arrowtriangle.right.fill" : "arrowtriangle.down.fill").font(.system(size: 6)).foregroundStyle(Moo.textSoft)
                }
                MooCaps(g.title, color: g.id == "serving" ? Moo.warning : Moo.textSoft)
                Spacer(minLength: 8)
                MooCaps(g.note, color: Moo.textDim)
            }
            .padding(.horizontal, 12).frame(height: 28).background(Moo.raised).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(g.id != Self.unused)
    }

    private func row(_ d: ShipDesignDto, _ group: String) -> some View {
        Button { onSelect(d.id) } label: {
            HStack(spacing: 10) {
                GameAssetImage(AssetCatalog.shared.image(relativePath: d.icon), fallback: "airplane", color: Moo.textDim).frame(width: 52, height: 34)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(d.name).font(Moo.title(13)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(1)
                        if d.hasUpgrade, let img = ShipDesignAssets.upgrade { Image(nsImage: img).resizable().interpolation(.high).scaledToFit().frame(width: 13, height: 13) }
                    }
                    Text(d.inService).font(Moo.body(11)).foregroundStyle(d.isObsolete && d.fleetCount > 0 ? Moo.warning : Moo.textDim)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(Moo.num(d.attackRating)).foregroundStyle(Moo.attack)
                    Text(Moo.num(d.defenseRating)).foregroundStyle(Moo.defense)
                }
                .font(Moo.body(13, weight: .medium))
            }
            .padding(.leading, 8).padding(.trailing, 10)
            .mooRow(selected: d.id == selected, height: 44)
        }
        .buttonStyle(.plain)
        .id("\(group)\(d.id)")   // con el grupo: al pasar de activo a antiguo la fila reciclada quedaba con el aspecto anterior
    }
}

extension ShipDesignDto {
    var inService: String { fleetCount > 0 ? "\(Moo.num(fleetCount)) in service" : "Not used" }
}
