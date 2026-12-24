import SwiftUI

// Piezas compartidas de la interfaz (rediseño de diciembre de 2026). Medidas y colores: Theme.swift.
// Antes de dibujar un botón, tabla, filtro, popup o tooltip propio, usar el de aquí.

enum MooKit {
    /// Espacio de coordenadas del escenario 1440×900 (lo pone `MooStage`): ancla de tooltips y listas desplegables.
    static let stage = "mooStage"

    /// Suelta el campo de texto que tenga el teclado.
    @MainActor static func endEditing() { (NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible })?.makeFirstResponder(nil) }
}

// MARK: - Superficies

extension View {
    /// Panel opaco. `floating`: sobre el mapa u otra pantalla (borde y sombra); dentro de una pantalla completa va sin borde.
    /// `overArt`: dentro de una pantalla, sobre un planeta o un dibujo (con «Glass» lo desenfoca).
    @ViewBuilder func mooPanel(floating: Bool = false, overArt: Bool = false) -> some View {
        if MooStyle.glass {
            clipShape(MooStyle.tile(MooStyle.panel)).background { GlassPane(shape: MooStyle.tile(MooStyle.panel), fill: floating || overArt ? Glass.floating : Glass.inner, blur: floating || overArt) }
        } else {
            mooClip(MooStyle.tile(MooStyle.panel)).background {
                RoundedRectangle(cornerRadius: MooStyle.panel).fill(Moo.panel)
                    .overlay(alignment: .top) { LinearGradient(colors: [Color.white.opacity(0.03), .clear], startPoint: .top, endPoint: .bottom).frame(height: 160).clipShape(RoundedRectangle(cornerRadius: MooStyle.panel)) }
                    .shadow(color: .black.opacity(floating ? 0.55 : 0), radius: floating ? 14 : 0, y: floating ? 8 : 0)
            }
            .overlay { if floating { RoundedRectangle(cornerRadius: MooStyle.panel).strokeBorder(Moo.line, lineWidth: 1).allowsHitTesting(false) } }
        }
    }

    /// Caja de lo que se opera: selector, campo de texto.
    func mooField(focused: Bool = false) -> some View {
        background(MooStyle.Box(radius: MooStyle.control).fill(Moo.well))
            .overlay(MooStyle.Box(radius: MooStyle.control).strokeBorder(focused ? Moo.accent : Moo.lineControl, lineWidth: 1).allowsHitTesting(false))
    }

    /// Fila de una lista: separador, realce bajo el mouse y marca de selección. El clic y el doble clic los pone quien la usa.
    func mooRow(selected: Bool = false, height: CGFloat? = 36, hoverable: Bool = true) -> some View {
        modifier(MooRowModifier(selected: selected, height: height, hoverable: hoverable))
    }
}

private struct MooRowModifier: ViewModifier {
    let selected: Bool
    let height: CGFloat?
    let hoverable: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height)
            .background {
                if MooStyle.glass { ZStack { if selected { Glass.row } else if hovered && hoverable { Moo.raised } }.animation(MooAnim.state(false), value: selected) }
                else { (selected ? Moo.selected : (hovered && hoverable ? Moo.raised : .clear)).animation(MooAnim.state(false), value: selected) }
            }
            .overlay(alignment: .leading) { MooRowMark(on: selected) }
            .overlay(alignment: .bottom) { Rectangle().fill(Moo.lineRow).frame(height: 1) }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

/// Marca de la fila elegida, a la izquierda.
struct MooRowMark: View {
    var color = Moo.accent
    var on = true
    var body: some View {
        MooStyle.bar.fill(color).frame(width: MooStyle.glass ? 4 : 3).padding(.vertical, MooStyle.on && !MooStyle.glass ? 5 : 0)
            .shadow(color: MooStyle.glass ? Glass.mint.opacity(0.6) : .clear, radius: 4)
            .scaleEffect(y: on ? 1 : 0).animation(MooAnim.tab(false), value: on)
    }
}

// MARK: - Textos cortos

/// Título de sección en mayúsculas ("QUEUE", "BEST FLEETS FOR HER"). Sin marcador: el ⁝ es solo de los títulos de pantalla y popup.
struct MooLabel: View {
    let text: String
    var color = Moo.text
    init(_ text: String, color: Color = Moo.text) { self.text = text; self.color = color }
    var body: some View {
        Text(text).font(Moo.title(13)).tracking(0.4).textCase(.uppercase).raceText(color).lineLimit(1)
    }
}

/// Encabezado de columna o rótulo de un control (11 pt en mayúsculas).
struct MooCaps: View {
    let text: String
    var color = Moo.textSoft
    init(_ text: String, color: Color = Moo.textSoft) { self.text = text; self.color = color }
    var body: some View {
        Text(text).font(Moo.title(11)).tracking(0.4).textCase(.uppercase).raceText(color).lineLimit(1)
    }
}

/// Tecla dibujada dentro de un botón o al lado de una orden.
struct MooKeycap: View {
    let key: String
    init(_ key: String) { self.key = key }
    var body: some View {
        Text(key).fixedSize()
            .font(key == "⏎" ? .system(size: 11, weight: .medium) : Moo.body(11, weight: .medium)).tracking(0).textCase(nil)
            .foregroundStyle(Moo.textSoft)
            .padding(.horizontal, 4)
            .frame(minWidth: 16, minHeight: 16)
            .overlay(RoundedRectangle(cornerRadius: MooStyle.small).strokeBorder(Moo.lineControl, lineWidth: 1))
    }
}

struct MooChevron: View {
    var up = false
    var body: some View {
        Image(systemName: up ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Moo.accent)
    }
}

/// Insignia: `accent` = tú o recomendado; `control` = estado neutro; `dangerFill` = guerra; `warning` = vence o pide atención.
struct MooBadge: View {
    let text: String
    var fill = Moo.control
    var color = Moo.textSoft
    var body: some View {
        Text(text).font(Moo.title(11)).tracking(0.3).textCase(.uppercase).lineLimit(1).fixedSize()
            .foregroundStyle(color).padding(.horizontal, 6).frame(height: 16)
            .background(MooStyle.Box(radius: MooStyle.control).fill(fill))
    }
}

/// Lista vacía: qué falta, qué la llena y el botón que lo hace.
struct MooEmptyState: View {
    let title: String
    var text: String? = nil
    var button: String? = nil
    var action: () -> Void = {}
    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(Moo.title(16)).foregroundStyle(Moo.text)
            if let text { Text(text).font(Moo.body(13)).foregroundStyle(Moo.textSoft).multilineTextAlignment(.center) }
            if let button { Button(button, action: action).buttonStyle(.moo(.secondary)).padding(.top, 8) }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Botón con texto

/// Botón de texto. Con `key` muestra la tecla y responde a ella (Return, Esc o una letra).
/// Las teclas de letra solo en pantallas sin campo de texto.
struct MooButton: View {
    let title: String
    var kind: MooButtonStyle.Kind = .secondary
    var size: MooButtonStyle.Size = .medium
    var key: KeyEquivalent? = nil
    var icon: NSImage? = nil
    var expand = false
    let action: () -> Void

    init(_ title: String, _ kind: MooButtonStyle.Kind = .secondary, size: MooButtonStyle.Size = .medium, key: KeyEquivalent? = nil,
         icon: NSImage? = nil, expand: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.kind = kind; self.size = size; self.key = key; self.icon = icon; self.expand = expand; self.action = action
    }

    @Environment(\.mooKeysOff) private var keysOff

    private var cap: String? {
        guard let key else { return nil }
        switch key {
        case .return: return "⏎"
        case .escape: return "esc"
        case .space: return "space"
        default: return String(key.character).uppercased()
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: size == .large ? 10 : 7) {
                if let icon { Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().frame(width: 16, height: 16) }
                if !title.isEmpty { Text(title) }   // solo el ícono
                if let cap { MooKeycap(cap) }
            }
        }
        .buttonStyle(.moo(kind, size, expand: expand))
        .keyboardShortcut(keysOff ? nil : key.map { KeyboardShortcut($0, modifiers: []) })
    }
}

// MARK: - Elegir una de varias

/// Celdas unidas para filtrar una lista o elegir una opción. `count` va tras el nombre; con cero la celda queda apagada en su lugar.
struct MooSegments<ID: Hashable>: View {
    struct Item: Identifiable {
        let id: ID
        let label: String
        var count: Int? = nil
        var enabled = true
        var dot = false
        var image: NSImage? = nil
        var tip: MooTipData? = nil
    }
    let items: [Item]
    @Binding var selection: ID
    var height: CGFloat = 26
    /// Todas las celdas del mismo ancho, repartiendo el espacio disponible.
    var expand = false
    /// Margen a cada lado del texto de una celda.
    var padding: CGFloat = 11
    @Namespace private var marks

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                let on = item.id == selection
                Button { selection = item.id } label: {
                    HStack(spacing: 5) {
                        if item.dot { Circle().fill(Moo.credits).frame(width: 6, height: 6) }
                        if let img = item.image { Image(nsImage: img).resizable().interpolation(.high).scaledToFill().frame(width: 26, height: 22).clipped() }
                        Text(item.label)
                        if let c = item.count { Text(Moo.num(c)).font(Moo.body(11, weight: .medium)).foregroundStyle(on ? .white : Moo.textDim) }
                    }
                    .font(Moo.title(11)).tracking(0.4).textCase(.uppercase).lineLimit(1)
                    .foregroundStyle(on ? .white : (!item.enabled || item.count == 0 ? Moo.textOff : Moo.textSoft))
                    .padding(.horizontal, padding)
                    .frame(maxWidth: expand ? .infinity : nil)
                    .frame(height: height)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!item.enabled)
                .modifier(OptionalTip(tip: item.tip))
                .matchedGeometryEffect(id: item.id, in: marks)
            }
        }
        // Un solo relleno que se desliza hasta la celda elegida
        .background { if items.contains(where: { $0.id == selection }) { Rectangle().fill(MooStyle.glass ? AnyShapeStyle(Glass.primary) : AnyShapeStyle(Moo.primary)).matchedGeometryEffect(id: selection, in: marks, isSource: false) } }
        .animation(MooAnim.tab(false), value: selection)
        .clipShape(MooStyle.Box(radius: MooStyle.control))
        .mooField()
    }
}

private struct OptionalTip: ViewModifier {
    let tip: MooTipData?
    func body(content: Content) -> some View {
        if let tip { content.mooTip { tip } } else { content }
    }
}

/// Pestañas que cambian el contenido del panel (subrayado en la activa).
struct MooTabs<ID: Hashable>: View {
    let items: [(id: ID, label: String)]
    @Binding var selection: ID
    @Namespace private var marks
    var body: some View {
        HStack(spacing: 24) {
            ForEach(items, id: \.id) { item in
                let on = item.id == selection
                Button { selection = item.id } label: {
                    MooLabel(item.label, color: on ? Moo.text : Moo.textSoft)
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .matchedGeometryEffect(id: item.id, in: marks)
            }
        }
        .overlay {
            if items.contains(where: { $0.id == selection }) {
                Color.clear.overlay(alignment: .bottom) { MooStyle.bar.fill(Moo.accent).frame(height: 2) }
                    .matchedGeometryEffect(id: selection, in: marks, isSource: false).allowsHitTesting(false)
            }
        }
        .animation(MooAnim.tab(false), value: selection)
    }
}

/// Casilla con texto (hueca = apagada, llena = encendida). `mixed`: solo parte de la selección la tiene.
struct MooCheckbox: View {
    let label: String
    let isOn: Bool
    var mixed = false
    var textColor = Moo.text
    let toggle: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    init(_ label: String = "", isOn: Bool, mixed: Bool = false, textColor: Color = Moo.text, toggle: @escaping () -> Void) {
        self.label = label; self.isOn = isOn; self.mixed = mixed; self.textColor = textColor; self.toggle = toggle
    }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: MooStyle.small).fill(isOn ? (isEnabled ? Moo.accent : Moo.textOff) : Moo.well)
                    .overlay(RoundedRectangle(cornerRadius: MooStyle.small).strokeBorder(isOn ? .clear : Moo.lineControl, lineWidth: 1))
                    .overlay {
                        if isOn || mixed {
                            Image(systemName: isOn ? "checkmark" : "minus").font(.system(size: 9, weight: .black))
                                .foregroundStyle(isOn ? Color(hex: "#04110F") : Moo.accent)
                                .mooTransition(MooAnim.popupTransition(reduceMotion: false))
                        }
                    }
                    .frame(width: 16, height: 16)
                    .animation(MooAnim.state(false), value: isOn)
                if !label.isEmpty { Text(label).font(Moo.body(13)).foregroundStyle(isEnabled ? textColor : Moo.textDim).lineLimit(1) }
            }
            .padding(6).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(-6)   // 28 de alto para el clic sin mover nada; dentro del botón no agranda la zona
    }
}

/// Campo de búsqueda de una lista. Esc lo vacía antes de cerrar la pantalla.
struct MooSearchField: View {
    var placeholder = "Search"
    @Binding var text: String
    var width: CGFloat? = nil
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Moo.textDim))
                .textFieldStyle(.plain).font(Moo.body(13)).foregroundStyle(Moo.text)
                .focused($focused)
                .onExitCommand { if text.isEmpty { focused = false } else { text = "" } }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Moo.textDim)
                        .padding(8).contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(-8)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: width, height: 28)
        .mooField(focused: focused)
    }
}

// MARK: - Tablas

/// Orden de una tabla: ▲ = ascendente en toda la interfaz. El primer clic en un número ordena de mayor a menor; en un nombre, de la A a la Z.
struct MooSort: Codable, Equatable {
    var key: String
    var ascending: Bool
    mutating func tap(_ k: String, numeric: Bool) {
        if key == k { ascending.toggle() } else { key = k; ascending = !numeric }
    }
}

/// Encabezado de una columna ordenable: texto o ícono. Va en una fila de 28 pt con fondo `raised`.
struct MooColumnHeader: View {
    let key: String
    var text: String? = nil
    var icon: NSImage? = nil
    var numeric = false
    var tip: String = ""
    @Binding var sort: MooSort

    var body: some View {
        Button { sort.tap(key, numeric: numeric) } label: {
            HStack(spacing: 4) {
                if numeric { Spacer(minLength: 0) }
                if let icon { Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().frame(width: 16, height: 16) }
                if let text { MooCaps(text, color: sort.key == key ? Moo.text : Moo.textSoft) }
                if sort.key == key {
                    Image(systemName: sort.ascending ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill").font(.system(size: 6)).foregroundStyle(Moo.accent)
                }
                if !numeric { Spacer(minLength: 0) }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tip)
    }
}

/// Lo que una lista recuerda. Orden, filtro y grupo quedan entre sesiones; búsqueda, elegido, selección y posición, mientras dure la partida cargada.
/// Uso: `store.list("empire", default: .init(sort: …))`.
struct MooListState: Equatable {
    var sort: MooSort
    var filter = "all"
    var group = ""
    var search = ""
    var current: Int?
    var selection: Set<Int> = []
    var collapsed: Set<String> = []
    /// Fila que estaba arriba (`scrollPosition(id:)`).
    var top: Int?

    init(sort: MooSort, filter: String = "all", group: String = "") { self.sort = sort; self.filter = filter; self.group = group }

    private struct Saved: Codable { let sort: MooSort, filter: String, group: String }
    static func restored(_ screen: String, default d: MooListState) -> MooListState {
        guard let data = UserDefaults.standard.data(forKey: "MooList." + screen), let s = try? JSONDecoder().decode(Saved.self, from: data) else { return d }
        var r = d; r.sort = s.sort; r.filter = s.filter; r.group = s.group; return r
    }
    func persist(_ screen: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(Saved(sort: sort, filter: filter, group: group)), forKey: "MooList." + screen)
    }
}

extension GameStore {
    /// Estado de una lista por pantalla ("empire", "fleets", "planets"…), con su valor inicial.
    func list(_ screen: String, default d: MooListState) -> Binding<MooListState> {
        Binding(
            get: { [unowned self] in lists[screen] ?? MooListState.restored(screen, default: d) },
            set: { [unowned self] new in
                let old = lists[screen]
                lists[screen] = new
                if old?.sort != new.sort || old?.filter != new.filter || old?.group != new.group { new.persist(screen) }
            }
        )
    }
}

// MARK: - Popup

/// Popup centrado sobre un velo: título (la pregunta), contenido con la consecuencia y botones abajo a la derecha, el que confirma al final.
/// Anchos: 420 pregunta, 640 lista, 960 selector. El alto sale del contenido. Un clic fuera cancela.
/// Con Esc responde el botón que lleve `key: .escape`. Quien lo muestra debe reflejarlo en `store.modalPopupOpen` (así la barra y NEXT TURN se bloquean).
struct MooPopup<Content: View, Buttons: View>: View {
    let title: String
    var width: CGFloat = 420
    /// Ícono opcional a la izquierda del título (emblema de una raza).
    var icon: NSImage? = nil
    var headerFill = Moo.raised
    /// Solo en «Glass»: palabra en letra fina después del título.
    var suffix: String? = nil
    let onCancel: () -> Void
    @ViewBuilder var content: () -> Content
    @ViewBuilder var buttons: () -> Buttons
    @State private var destroys = false
    @State private var height: CGFloat = 220
    @Environment(\.mooPopupTarget) private var target
    @Environment(\.mooStageSize) private var stage

    private var large: Bool { width >= 600 }

    var body: some View {
        // Ventana chica de «Glass» con su objeto a la vista en el mapa: va al lado, unida por una línea
        let side = MooStyle.glass && !large ? target.map { GlassTether(target: $0, size: CGSize(width: width, height: height), stage: stage) } : nil
        ZStack {
            Moo.scrim.mooStageScrim(onTap: onCancel)
            if let side { side.mark(danger: destroys || headerFill != Moo.raised) }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    if let icon { Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().frame(width: titleSize + 6, height: titleSize + 6) }
                    Text(title).font(Moo.title(titleSize)).foregroundStyle(Moo.text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if MooStyle.glass, let suffix { Text(suffix).font(Moo.title(titleSize * 0.8)).fontWeight(.regular).foregroundStyle(Moo.textSoft) }
                }
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, minHeight: titleSize * 2.8, alignment: .leading)
                .mooHeaderBand(MooStyle.glass ? Moo.raised : headerFill)
                content()
                    .font(Moo.body(13)).foregroundStyle(Moo.textSoft)
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    buttons()
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
            }
            .frame(width: width)
            .mooWindow(large ? Glass.window : Glass.popup, danger: destroys || headerFill != Moo.raised)
            .overlayPreferenceValue(MooSideCardKey.self) { card in
                if let card { GeometryReader { g in card.view.fixedSize(horizontal: false, vertical: true).frame(width: 280, height: 0).position(x: g.size.width + 154, y: g[card.row].midY) } }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .onPreferenceChange(MooDestroysKey.self) { destroys = $0 }
            .contentShape(Rectangle())
            .mooCard()
            .offset(side?.offset ?? .zero)
        }
        .mooTransition(MooAnim.popupTransition())   // entra y sale solo: quien lo muestra no tiene que animar nada
    }
}

extension MooPopup {
    private var titleSize: CGFloat { MooStyle.glass && large ? 26 : 20 }
}

/// Un botón `confirmDanger` avisa al popup que lo contiene: con el estilo «Glass» la ventana va en rojo.
struct MooDestroysKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

// MARK: - Tooltips

/// Contenido de un tooltip: título con su tecla, filas (con las cuentas del servidor), texto y una advertencia final.
struct MooTipData {
    var title: String? = nil
    var key: String? = nil
    var lines: [BarraLineaDto] = []
    var text: String? = nil
    var warning: String? = nil
    var width: CGFloat = 280
    /// Ancho que piden un título de una línea y su tecla, medidos con su letra.
    static func titleWidth(_ title: String, key: String?) -> CGFloat {
        func w(_ s: String, _ font: String, _ size: CGFloat) -> CGFloat { (s as NSString).size(withAttributes: [.font: NSFont(name: font, size: size) ?? .boldSystemFont(ofSize: size)]).width }
        return ceil(w(title, FontBook.titleName, 16) + (key.map { max(16, w($0, FontBook.bodyName(.medium), 11) + 8) + 18 } ?? 8)) + 2 * (MooStyle.inset - 2) + 4
    }
    var isEmpty: Bool { title == nil && lines.isEmpty && (text ?? "").isEmpty && warning == nil }
}

/// Definiciones de los términos subrayados de un tooltip. La fila cuyo texto de la izquierda empieza con la clave abre la segunda tarjeta.
enum MooGlossary {
    static func find(_ line: BarraLineaDto) -> (key: String, text: String)? {
        guard !line.right.isEmpty || !line.center.isEmpty else { return nil }   // un párrafo ya se explica solo
        let t = line.left.map(\.text).joined().trimmingCharacters(in: .whitespaces).lowercased()
        return terms.first { t.hasPrefix($0.key.lowercased()) }
    }
}

/// Un solo tooltip por escenario, dibujado encima de todo. Si tiene términos subrayados, a los 0,7 s queda fijo para poder entrar en él.
@MainActor final class MooTipCenter: ObservableObject {
    struct Tip { let owner: UUID; let anchor: CGRect; let data: MooTipData; let hasTerms: Bool }
    @Published var tip: Tip?
    @Published var locked = false
    @Published var nested: (key: String, text: String, y: CGFloat)?
    private var overCard = false
    private var lastClosed = Date.distantPast
    private var closing: Task<Void, Never>?
    private var locking: Task<Void, Never>?

    var delay: Duration { tip != nil || Date().timeIntervalSince(lastClosed) < 0.4 ? .zero : .milliseconds(250) }

    func show(_ owner: UUID, _ anchor: CGRect, _ data: MooTipData) {
        guard !data.isEmpty, !(locked && overCard) else { return }
        closing?.cancel(); locking?.cancel()
        let terms = data.lines.contains { MooGlossary.find($0) != nil }
        tip = Tip(owner: owner, anchor: anchor, data: data, hasTerms: terms)
        locked = false; nested = nil; overCard = false
        guard terms else { return }
        locking = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled, self?.tip?.owner == owner { self?.locked = true }
        }
    }

    func leave(_ owner: UUID) {
        guard tip?.owner == owner else { return }
        locking?.cancel()
        if locked { scheduleClose() } else { close() }
    }

    func card(_ inside: Bool) {
        overCard = inside
        if inside { closing?.cancel() } else if locked { scheduleClose() }
    }

    func close() {
        closing?.cancel(); locking?.cancel()
        if tip != nil { lastClosed = Date() }
        tip = nil; locked = false; nested = nil; overCard = false
    }

    private func scheduleClose() {
        closing?.cancel()
        closing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            if !Task.isCancelled, let self, !self.overCard { self.close() }
        }
    }
}

private struct MooTipCenterKey: EnvironmentKey { static let defaultValue: MooTipCenter? = nil }
extension EnvironmentValues {
    var mooTips: MooTipCenter? {
        get { self[MooTipCenterKey.self] }
        set { self[MooTipCenterKey.self] = newValue }
    }
}

/// Contenido del escenario más su capa de tooltips (la pone `MooStage`).
struct MooTipStage<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @State private var tips = MooTipCenter()   // sin observarlo aquí: solo se redibuja la capa
    var body: some View {
        content()
            .environment(\.mooTips, tips)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) { MooTipLayer(tips: tips) }
    }
}

private struct MooTipLayer: View {
    @ObservedObject var tips: MooTipCenter
    @Environment(\.mooStageSize) private var stage
    @State private var size = CGSize.zero

    var body: some View {
        if let tip = tips.tip {
            let below = tip.anchor.maxY + 6
            let flip = below + size.height > stage.height - 8 && tip.anchor.minY - 6 - size.height > 8
            let x = min(max(8, tip.anchor.minX), stage.width - tip.data.width - 8)
            let y = flip ? tip.anchor.minY - 6 - size.height : min(below, max(8, stage.height - 8 - size.height))
            card(tip)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                .onHover { tips.card($0) }
                .overlay(alignment: .topLeading) {
                    if let n = tips.nested {
                        let right = x + tip.data.width + 244 < stage.width
                        MooTipBox(width: 240) {
                            Text(n.key).font(Moo.title(16)).foregroundStyle(Moo.text)
                            Text(n.text).font(Moo.body(13)).foregroundStyle(Moo.textSoft).fixedSize(horizontal: false, vertical: true)
                        }
                        .onHover { tips.card($0) }
                        .offset(x: right ? tip.data.width - 2 : -238, y: n.y)
                    }
                }
                .offset(x: x, y: y)
                .opacity(size == .zero ? 0 : 1)
                .allowsHitTesting(tips.locked)
                .id(tip.owner)
                .mooTransition(MooAnim.tooltipTransition(anchor: .top))
        }
    }

    private func card(_ tip: MooTipCenter.Tip) -> some View {
        MooTipBox(width: tip.data.width, locked: tips.locked) {
            if let t = tip.data.title {
                HStack {
                    Text(t).font(Moo.title(16)).foregroundStyle(Moo.text)
                    Spacer(minLength: 8)
                    if let k = tip.data.key { MooKeycap(k) }
                }
            }
            ForEach(Array(tip.data.lines.enumerated()), id: \.offset) { _, line in
                MooTipRow(line: line, tips: tips)
            }
            if let t = tip.data.text, !t.isEmpty {
                Text(t).font(Moo.body(13)).foregroundStyle(Moo.textSoft).fixedSize(horizontal: false, vertical: true)
            }
            if let w = tip.data.warning {
                Text(w).font(Moo.body(13)).foregroundStyle(Moo.warning).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct MooTipBox<Content: View>: View {
    var width: CGFloat = 280
    var locked = false
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 4) { content() }
            .padding(.horizontal, MooStyle.inset - 2).padding(.vertical, 10)
            .frame(width: width, alignment: .leading)
            .mooTipCard(locked: locked)
            .coordinateSpace(.named("mooTipBox"))
    }
}

/// Fila de un tooltip con el contenido del servidor: texto a la izquierda, centro y valor a la derecha, con sangría por nivel.
struct MooTipRow: View {
    let line: BarraLineaDto
    var tips: MooTipCenter? = nil
    @State private var y: CGFloat = 0
    @State private var frame = CGRect.zero   // hover del arnés

    var body: some View {
        let term = MooGlossary.find(line)
        Group {
            if line.separator {
                Rectangle().fill(Moo.line).frame(height: 1).padding(.vertical, 2)
            } else if line.left.isEmpty && line.center.isEmpty && line.right.isEmpty {
                Color.clear.frame(height: 5)
            } else if line.center.isEmpty && line.right.isEmpty {
                // Párrafo: ocupa todo el ancho y se parte en líneas
                left(term != nil).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    left(term != nil).frame(maxWidth: .infinity, alignment: .leading)
                    if !line.center.isEmpty { ColonyRichRunsText(runs: line.center, fallback: "").frame(width: 48, alignment: .trailing) }
                    ColonyRichRunsText(runs: line.right, fallback: "", weight: .medium).multilineTextAlignment(.trailing).fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(.leading, CGFloat(line.indent) * 12)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("mooTipBox")).minY } action: { y = $0 }
        .onHover { if $0 { openTerm(term) } }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MooKit.stage)) } action: { frame = $0 }
        .onReceive(ClickHarness.hoverPoint) { if frame.contains($0), tips?.locked == true { tips?.card(true); openTerm(term) } }
    }

    private func openTerm(_ term: (key: String, text: String)?) {
        guard let tips, tips.locked else { return }
        tips.nested = term.map { ($0.key, $0.text, y - 10) }
    }

    private func left(_ underlined: Bool) -> some View {
        ColonyRichRunsText(runs: line.left, fallback: "")
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .overlay(alignment: .bottomLeading) {
                if underlined {
                    Rectangle().stroke(Moo.accent, style: StrokeStyle(lineWidth: 1, dash: [2, 2])).frame(height: 0.5).offset(y: 1)
                }
            }
    }
}

private struct MooTipModifier: ViewModifier {
    let data: () -> MooTipData
    var load: (() async -> Void)?
    @Environment(\.mooTips) private var tips
    @State private var id = UUID()
    @State private var frame = CGRect.zero
    @State private var hovering = false
    @State private var simulated = false   // hover del arnés (ClickHarness.hoverPoint)

    func body(content: Content) -> some View {
        let inside = hovering || simulated
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MooKit.stage)) } action: { frame = $0 }
            .onHover { hovering = $0 }
            .onReceive(ClickHarness.hoverPoint) { simulated = frame.contains($0) }
            .task(id: inside) {
                guard inside, let tips else { tips?.leave(id); return }
                await load?()
                try? await Task.sleep(for: tips.delay)
                if !Task.isCancelled { tips.show(id, frame, data()) }
            }
            .simultaneousGesture(TapGesture().onEnded { tips?.leave(id) })
            .onDisappear { tips?.leave(id) }
    }
}

extension View {
    /// Tooltip del juego. `load` pide los datos justo antes de mostrarlo.
    func mooTip(load: (() async -> Void)? = nil, _ data: @escaping () -> MooTipData) -> some View {
        modifier(MooTipModifier(data: data, load: load))
    }
    func mooTip(_ title: String, key: String? = nil, _ text: String? = nil, warning: String? = nil) -> some View {
        mooTip { MooTipData(title: title, key: key, text: text, warning: warning, width: text == nil && warning == nil ? min(280, MooTipData.titleWidth(title, key: key)) : 280) }
    }
    /// Toda la app usa `.help("…")`: esta sobrecarga gana a las de SwiftUI y muestra el tooltip del juego en vez del de macOS.
    func help(_ text: String) -> some View {
        mooTip { MooTipData(text: text, width: min(280, CGFloat(text.count) * 7.5 + 4 + 2 * MooStyle.inset)) }
    }
}
