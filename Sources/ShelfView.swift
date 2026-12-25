// Interfaz del panel (SwiftUI): grupos de iconos que se pueden reordenar arrastrando.
// Nota: sin @State (las macros de SwiftUI no vienen en las Command Line Tools); el estado vive en Store.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ShelfActions {
    var open: (BarItem) -> Void
    var openFromTile: (BarItem) -> Void
    var refresh: () -> Void
    var setHiding: (Bool) -> Void
    var setLiveHidden: (Bool) -> Void
    var requestAccess: () -> Void
    var requestScreenAccess: () -> Void
    var loginEnabled: () -> Bool
    var setLogin: (Bool) -> Void
    var quit: () -> Void
    var runningBundles: () -> Set<String>
    var setManaging: (Bool) -> Void
    var move: (BarItem, Bool) -> Void       // (icono, ¿a la repisa?)
    var cancelMove: () -> Void              // deja de esperar un ⌘-arrastre a mano
    var runningApps: () -> [AppRef]
    var addApp: (String, String, UUID) -> Void   // (bundle, nombre, grupo): app sin icono visible
    var quitApp: (BarItem) -> Void
    var reveal: (BarItem) -> Void           // mostrar la app en el Finder
    var recordShortcut: (Bool) -> Void      // empezar o cancelar la grabación del atajo
    var resetShortcut: () -> Void
}

// MARK: - Paleta

enum Palette {
    static let tints: [Color] = [
        Color(red: 1.00, green: 0.58, blue: 0.20), Color(red: 0.98, green: 0.33, blue: 0.47),
        Color(red: 0.62, green: 0.42, blue: 1.00), Color(red: 0.25, green: 0.60, blue: 1.00),
        Color(red: 0.20, green: 0.78, blue: 0.75), Color(red: 0.35, green: 0.80, blue: 0.40),
        Color(red: 1.00, green: 0.78, blue: 0.20), Color(red: 0.95, green: 0.30, blue: 0.30),
    ]
    static let names = ["Naranja", "Rosa", "Violeta", "Azul", "Turquesa", "Verde", "Amarillo", "Rojo"]
    static let fixed: [String: Int] = ["Mis apps": 5, "Productividad": 2, "Monitores": 0, "Comunicación": 3,
                                       "Nube": 4, "Seguridad": 7, "Música": 1, "Otras": 6]

    static func index(for name: String) -> Int {
        if let i = fixed[name] { return i }
        let h = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return h % tints.count
    }

    /// Muestras para el menú de color: los menús de macOS pintan los símbolos en monocromo, una imagen no.
    @MainActor static let swatches: [NSImage] = tints.map { tint in
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            NSColor(tint).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
    }
}

extension Shelf {
    var color: Color { Palette.tints[tintIndex] }
}

// MARK: - Medidas

enum Metrics {
    static let width: CGFloat = 424
    static let padding: CGFloat = 14
    static let icon: CGFloat = 36
    static let iconArea: CGFloat = 46       // deja aire para que el icono se levante al pasar el puntero
    static let ledge: CGFloat = 5
    static let rowSpacing: CGFloat = 10
    static func label(_ shown: Bool) -> CGFloat { shown ? 20 : 4 }
    static func tileWidth(_ columns: Int) -> CGFloat { (width - 2 * padding) / CGFloat(columns) }
}

// MARK: - Panel

struct ShelfView: View {
    @ObservedObject var store: Store
    let actions: ShelfActions

    @FocusState private var searchFocused: Bool
    @FocusState private var renameFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let running = actions.runningBundles()
        let map = store.displayItems(runningBundles: running)
        let sections = store.sections(map)
        let results = sections.flatMap(\.items)
        let candidates = store.addingTo == nil ? nil : store.candidates(running: actions.runningApps(), map: map)
        let selected = store.selected(in: results)?.key
        let count: Int
        if let candidates {
            count = candidates.withIcon.reduce(candidates.withoutIcon.count) { $0 + $1.items.count }
        } else if store.managing {
            let list = store.manageList(map)
            count = list.bar.count + list.shelf.count
        } else {
            count = results.count
        }
        return VStack(alignment: .leading, spacing: 12) {
            header(count: count)
            if store.recordingShortcut {
                shortcutRecorder
            } else if !store.trusted {
                notice(icon: "hand.raised.fill", color: .orange, title: "Falta el permiso de Accesibilidad",
                       text: "Sirve para leer los iconos de la barra y abrir sus menús.", action: actions.requestAccess)
            } else if !store.screenAccess {
                notice(icon: "waveform.path.ecg", color: .blue, title: "Datos en vivo",
                       text: "Permite Grabación de pantalla para ver el dibujo original de los iconos de la barra.",
                       action: actions.requestScreenAccess)
            }
            if let message = store.message, !store.managing {
                HStack(spacing: 6) {
                    Label(message, systemImage: "exclamationmark.circle").fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button { store.message = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Cerrar aviso")
                }
                .font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
            if store.managing {
                ManageView(store: store, map: map, actions: actions)
            } else if let candidates, let target = store.addingTo, let shelf = store.shelves.first(where: { $0.id == target }) {
                AddView(store: store, shelf: shelf, list: candidates, actions: actions)
            } else {
                shelves(sections, running: running, selected: selected, isEmpty: results.isEmpty)
                footer
            }
        }
        .padding(Metrics.padding)
        .frame(width: Metrics.width)
        .overlay(alignment: .bottom) { undoToast }
        .background(PanelBackground())
        .onAppear { searchFocused = true }
        .onChange(of: store.focusRequest) { searchFocused = true }
        .transaction { if reduceMotion { $0.animation = nil; $0.disablesAnimations = true } }
    }

    static let cornerRadius: CGFloat = 26

    private func shelves(_ sections: [(shelf: Shelf, items: [BarItem])], running: Set<String>, selected: String?, isEmpty: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 14) {
                    ForEach(sections, id: \.shelf.id) { section in
                        if !section.items.isEmpty || store.search.isEmpty {
                            shelfSection(section.shelf, section.items, running: running, selected: selected).id(section.shelf.id)
                        }
                    }
                    if store.search.isEmpty { newShelfDrop }
                    else if isEmpty { SearchEmpty(store: store) }
                }
                .padding(.bottom, ResultsHeight.fade)
            }
            .modifier(ResultsHeight(store: store))
            .onChange(of: selected) { _, key in
                if let key { proxy.scrollTo(key) }
            }
            .onChange(of: store.editing) { _, id in
                // Un grupo nuevo se crea al final: hay que llevarlo a la vista para escribir su nombre.
                if let id { DispatchQueue.main.async { withAnimation(store.motion) { proxy.scrollTo(id) } } }
            }
            .onAppear {
                if let shelf = store.returnShelf { proxy.scrollTo(shelf); store.returnShelf = nil }
            }
        }
    }

    // MARK: Cabecera

    private func header(count: Int) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                TextField("Buscar en \(count) \(count == 1 ? "icono" : "iconos")", text: $store.search)
                    .focused($searchFocused)
                    .accessibilityIdentifier("repisa.search")
                    .accessibilityLabel("Buscar")
                    .textFieldStyle(.plain).font(.system(size: 14))
                if !store.search.isEmpty {
                    Text("\(count)").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityLabel("\(count) \(count == 1 ? "resultado" : "resultados")")
                    Button { store.search = ""; store.focusRequest += 1 } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Borrar búsqueda")
                }
            }
            .padding(.horizontal, 12).frame(height: 34)
            .background(Capsule().fill(.primary.opacity(0.07)))
            settingsMenu
        }
    }

    private var settingsMenu: some View {
        Menu {
            Toggle("Mostrar nombres", isOn: $store.showLabels)
            if store.compactBar {
                Button("Visibilidad de las apps en la barra…") { actions.setManaging(true) }
            } else {
                Toggle("Ocultar iconos a la izquierda de ┃", isOn: Binding(
                    get: { store.hiding }, set: { actions.setHiding($0) }))
                Toggle("Desplegar los ocultos para verlos en vivo", isOn: Binding(get: { store.liveHidden }, set: actions.setLiveHidden))
            }
            Toggle("Abrir al iniciar sesión", isOn: Binding(
                get: { actions.loginEnabled() }, set: { actions.setLogin($0) }))
            Divider()
            Button("Nuevo grupo") { store.addShelf() }
            if store.shelves.contains(where: { !$0.isFolded }) {
                Button("Plegar todos los grupos") { store.setAllFolded(true) }
            } else {
                Button("Desplegar todos los grupos") { store.setAllFolded(false) }
            }
            Button("Actualizar iconos") { actions.refresh() }
            Divider()
            Button("Cambiar atajo (\(store.shortcut.display))…") { actions.recordShortcut(true) }
            if store.shortcut != .standard {
                Button("Restablecer atajo (\(Shortcut.standard.display))") { actions.resetShortcut() }
            }
            Divider()
            Button("Salir de Repisa") { actions.quit() }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                .frame(width: 34, height: 34)
        }
        .menuStyle(.button).buttonStyle(.plain)
        .menuIndicator(.hidden)
        .background(Circle().fill(.primary.opacity(0.07)))
        .fixedSize()
        .help("Ajustes")
        .accessibilityLabel("Ajustes")
    }

    private var shortcutRecorder: some View {
        HStack(spacing: 10) {
            Image(systemName: "keyboard").font(.system(size: 15)).foregroundStyle(Color.accentColor).frame(width: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text("Pulsa el atajo nuevo").font(.system(size: 12, weight: .semibold))
                Text("Usa al menos dos teclas de ⌃ ⌥ ⇧ ⌘ con otra, o una tecla de función.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button("Cancelar") { actions.recordShortcut(false) }.controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.accentColor.opacity(0.12)))
    }

    private func notice(icon: String, color: Color, title: String, text: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 15)).foregroundStyle(color).frame(width: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button("Permitir", action: action).controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(color.opacity(0.12)))
    }

    // MARK: Grupos

    private func shelfSection(_ shelf: Shelf, _ items: [BarItem], running: Set<String>, selected: String?) -> some View {
        let open = store.isOpen(shelf)
        let columns = store.columns
        return VStack(alignment: .leading, spacing: 2) {
            shelfHeader(shelf, items, open: open)
            if open {
                if items.isEmpty {
                    VStack(spacing: 0) {
                        Text("Arrastra iconos aquí o pulsa ＋")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).frame(height: 34)
                        Ledge(tint: shelf.color)
                    }
                    .padding(.bottom, 6)
                } else {
                    let rows = (items.count + columns - 1) / columns
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: columns),
                              alignment: .leading, spacing: Metrics.rowSpacing) {
                        ForEach(items) { item in
                            tile(item, in: shelf, running: running.contains(item.bundleID), selected: selected == item.key).id(item.key)
                        }
                    }
                    .background(alignment: .top) {
                        // Una balda por fila, de lado a lado aunque la fila no esté completa.
                        VStack(spacing: Metrics.rowSpacing) {
                            ForEach(0..<rows, id: \.self) { _ in
                                Ledge(tint: shelf.color)
                                    .padding(.top, Metrics.iconArea)
                                    .padding(.bottom, Metrics.label(store.showLabels))
                            }
                        }
                    }
                }
            }
        }
        .background {
            if store.dropShelf == shelf.id {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(shelf.color.opacity(0.14))
                    .padding(.horizontal, -6).padding(.vertical, -4)
            }
        }
        .contentShape(Rectangle())
        .onDrop(of: [ShelfDrop.type], delegate: ShelfDrop(store: store, shelf: shelf.id))
    }

    private func shelfHeader(_ shelf: Shelf, _ items: [BarItem], open: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: shelf.symbol)
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(shelf.color)
                .frame(width: 18)
            if store.editing == shelf.id {
                TextField("Nombre del grupo", text: $store.draft)
                    .textFieldStyle(.plain).font(.system(size: 13, weight: .semibold))
                    .focused($renameFocused)
                    .onSubmit { store.commitEditing(); store.focusRequest += 1 }
                    .onAppear { DispatchQueue.main.async { renameFocused = true } }
                    .onChange(of: renameFocused) { _, focused in
                        if !focused, store.editing == shelf.id { store.commitEditing() }
                    }
            } else {
                Text(shelf.name)
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    .onTapGesture(count: 2) { store.beginEditing(shelf) }
                    .help("Doble clic para cambiar el nombre")
                Text("\(items.count)")
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityLabel("\(items.count) \(items.count == 1 ? "icono" : "iconos")")
            }
            Spacer(minLength: 4)
            if !open {
                // Plegada, la cabecera enseña qué hay dentro; una app con varios iconos sale una vez.
                let apps = items.reduce(into: [BarItem]()) { list, item in
                    if !list.contains(where: { $0.bundleID == item.bundleID }) { list.append(item) }
                }
                HStack(spacing: 4) {
                    ForEach(apps.prefix(6)) { item in
                        Image(nsImage: store.icon(for: item)).resizable().interpolation(.high).frame(width: 16, height: 16)
                    }
                }
                .accessibilityHidden(true)
            }
            Button { store.enter(addTo: shelf.id) } label: { headerGlyph("plus") }
                .buttonStyle(.plain)
                .help("Añadir iconos a «\(shelf.name)»").accessibilityLabel("Añadir iconos a «\(shelf.name)»")
            Menu { shelfMenu(shelf) } label: { headerGlyph("ellipsis") }
                .menuStyle(.button).buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Opciones de «\(shelf.name)»").accessibilityLabel("Opciones de «\(shelf.name)»")
            Button { store.toggleFold(shelf.id) } label: {
                headerGlyph("chevron.down").rotationEffect(.degrees(open ? 0 : -90))
            }
            .buttonStyle(.plain)
            .disabled(!store.search.isEmpty)
            .help(open ? "Plegar" : "Desplegar")
            .accessibilityLabel(open ? "Plegar «\(shelf.name)»" : "Desplegar «\(shelf.name)»")
        }
        .frame(height: 24)
        .contentShape(Rectangle())
        .contextMenu { shelfMenu(shelf) }
    }

    private func headerGlyph(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .frame(width: 22, height: 22).contentShape(Rectangle())
    }

    @ViewBuilder private func shelfMenu(_ shelf: Shelf) -> some View {
        Button("Cambiar nombre") { store.beginEditing(shelf) }
        Menu("Icono") {
            ForEach(Store.symbols, id: \.symbol) { entry in
                Button { store.setSymbol(shelf.id, entry.symbol) } label: { Label(entry.name, systemImage: entry.symbol) }
            }
        }
        Menu("Color") {
            ForEach(Palette.tints.indices, id: \.self) { i in
                Toggle(isOn: Binding(get: { shelf.tintIndex == i }, set: { _ in store.setTint(shelf.id, i) })) {
                    Label { Text(Palette.names[i]) } icon: { Image(nsImage: Palette.swatches[i]) }
                }
            }
        }
        Button("Ordenar por nombre") { store.sortShelf(shelf.id) }.disabled(shelf.keys.count < 2)
        Divider()
        Button("Subir") { store.moveShelf(shelf.id, by: -1) }.disabled(store.shelves.first?.id == shelf.id)
        Button("Bajar") { store.moveShelf(shelf.id, by: 1) }.disabled(store.shelves.last?.id == shelf.id)
        Divider()
        Button("Eliminar grupo", role: .destructive) { store.deleteShelf(shelf.id) }.disabled(!store.canDelete(shelf.id))
    }

    private func tile(_ item: BarItem, in shelf: Shelf, running: Bool, selected: Bool) -> some View {
        let insertion = store.insertion
        let tint = shelf.color
        let half = Metrics.tileWidth(store.columns) / 2
        return Tile(item: item, icon: store.icon(for: item), live: store.liveImages[item.key],
                    fresh: store.freshKeys.contains(item.key), showLabel: store.showLabels,
                    state: !running ? .closed : item.element == nil ? .noIcon
                        : store.hiddenKeys.contains(item.key) ? .hidden : .visible,
                    tint: tint, selected: selected || store.pendingMenuKey == item.key)
            .onTapGesture { store.commitEditing(); actions.openFromTile(item) }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { actions.open(item) }
            .onDrag {
                store.draggedKey = item.key
                let provider = NSItemProvider()
                provider.registerDataRepresentation(forTypeIdentifier: ShelfDrop.type.identifier, visibility: .all) { reply in
                    reply(Data(item.key.utf8), nil)
                    return nil
                }
                return provider
            }
            .overlay(alignment: insertion?.after == true ? .topTrailing : .topLeading) {
                if insertion?.key == item.key {
                    Capsule().fill(tint).frame(width: 3, height: Metrics.iconArea - 6).padding(.top, 4)
                        .offset(x: insertion?.after == true ? 1.5 : -1.5).allowsHitTesting(false)
                }
            }
            .onDrop(of: [ShelfDrop.type], delegate: ShelfDrop(store: store, shelf: shelf.id, item: item.key, half: half))
            .contextMenu {
                Button("Abrir") { actions.open(item) }
                if store.compactBar {
                    Button("Visibilidad de las apps en la barra…") { actions.setManaging(true) }
                } else if store.hiddenKeys.contains(item.key) || item.element == nil {
                    Button("Mostrar en la barra") { actions.move(item, false) }.disabled(!running)
                } else {
                    Button("Guardar en la repisa (quitar de la barra)") { actions.move(item, true) }
                }
                Divider()
                Menu("Mover a") {
                    ForEach(store.shelves) { s in
                        Button(s.name) { store.move(item.key, toShelf: s.id) }.disabled(s.id == shelf.id)
                    }
                    Divider()
                    Button("Nuevo grupo") { store.addShelf(with: item.key) }
                }
                Button("Quitar de «\(shelf.name)»") { store.remove(item.key) }
                Divider()
                Button("Mostrar en el Finder") { actions.reveal(item) }
                if running { Button("Salir de \(item.appName)") { actions.quitApp(item) } }
            }
            .accessibilityIdentifier("repisa.item.\(item.key)")
    }

    private var newShelfDrop: some View {
        let active = store.dropTargetNew
        return Button { store.addShelf() } label: {
            HStack(spacing: 7) {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 18)
                Text(active ? "Suelta para crear un grupo" : "Nuevo grupo").font(.system(size: 12, weight: .medium))
                Spacer()
            }
            .foregroundStyle(active ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(active ? Color.accentColor.opacity(0.14) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Pulsa para crear un grupo, o arrastra un icono hasta aquí")
        .onDrop(of: [ShelfDrop.type], delegate: ShelfDrop(store: store, shelf: nil))
    }

    // MARK: Pie

    private var footer: some View {
        HStack(spacing: 10) {
            if !store.compactBar {
                Toggle(isOn: Binding(get: { store.hiding }, set: { actions.setHiding($0) })) {
                    Text("Ocultar en la barra").font(.system(size: 12))
                }
                .toggleStyle(.switch).controlSize(.mini)
            }
            Button { actions.setManaging(true) } label: {
                Text(store.compactBar ? "Visibilidad en la barra…" : "Gestionar iconos…").font(.system(size: 12))
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(Capsule().fill(.primary.opacity(0.07)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(store.compactBar ? "Visibilidad de las apps en la barra" : "Gestionar iconos")
            .help(store.compactBar ? "Abre Barra de menús en Ajustes del Sistema. La selección se aplica a todas las pantallas." : "Elige qué iconos van a la repisa")
            Spacer(minLength: 0)
            if !store.freshKeys.isEmpty {
                HStack(spacing: 5) {
                    Circle().fill(.green).frame(width: 6, height: 6)
                    Text("En vivo").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .help("Los indicadores se actualizan cada segundo")
            }
            Button { actions.refresh() } label: {
                ZStack {
                    if store.scanning { ProgressView().controlSize(.mini) }
                    else { Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .medium)) }
                }
                .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .disabled(store.scanning)
            .help("Actualizar iconos").accessibilityLabel("Actualizar iconos")
        }
        .frame(height: 24)
    }

    @ViewBuilder private var undoToast: some View {
        if let undo = store.undo, store.addingTo == nil, !store.managing {
            HStack(spacing: 10) {
                Text(undo.text).font(.system(size: 12)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Button("Deshacer") { store.performUndo() }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accentColor)
                Button { store.dismissUndo() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Cerrar aviso")
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
            .padding(.horizontal, Metrics.padding).padding(.bottom, 46)
            .id(undo.id)
            .transition(.opacity)
        }
    }
}

/// La balda: una tabla fina del color del grupo, con luz arriba y sombra debajo.
struct Ledge: View {
    let tint: Color
    var body: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(LinearGradient(colors: [tint.opacity(0.95), tint.opacity(0.62)], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.4)).frame(height: 0.75).padding(.horizontal, 1.5) }
            .frame(height: Metrics.ledge)
            .shadow(color: .black.opacity(0.28), radius: 3, y: 3)
            .accessibilityHidden(true)
    }
}

/// Miniatura de un icono en las listas: su lectura en vivo si la hay; si no, el icono de la app.
struct IconPreview: View {
    @ObservedObject var store: Store
    let item: BarItem

    var body: some View {
        ZStack {
            if let live = store.liveImages[item.key] {
                let s = min(1, 34 / max(live.size.width, 1), 24 / max(live.size.height, 1))
                Image(nsImage: live).renderingMode(live.isTemplate ? .template : .original)
                    .resizable().interpolation(.high).foregroundStyle(.primary)
                    .frame(width: live.size.width * s, height: live.size.height * s)
                    .modifier(ReadingAge(fresh: store.freshKeys.contains(item.key)))
            } else {
                Image(nsImage: store.icon(for: item)).resizable().interpolation(.high).frame(width: 24, height: 24)
            }
        }
        .frame(width: 36, height: 30)
    }
}

/// Cabecera de las pantallas secundarias.
struct SubHeader: View {
    let title: String
    let text: String
    let back: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: back) {
                Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                    .frame(width: 26, height: 26).background(Circle().fill(.primary.opacity(0.07)))
            }
            .buttonStyle(.plain).help("Volver").accessibilityLabel("Volver")
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Añadir iconos a un grupo

struct AddView: View {
    @ObservedObject var store: Store
    let shelf: Shelf
    let list: (withIcon: [Store.Candidate], withoutIcon: [Store.Candidate])
    let actions: ShelfActions

    var body: some View {
        let tint = shelf.color
        VStack(alignment: .leading, spacing: 10) {
            SubHeader(title: "Añadir a «\(shelf.name)»", text: "Apps abiertas con icono en la barra, aunque ahora no se vea") { store.goBack() }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    if !list.withIcon.isEmpty {
                        section("Con icono", "menubar.rectangle") {
                            ForEach(list.withIcon) { app in
                                ForEach(app.items) { item in itemRow(item, app: app, tint: tint) }
                            }
                        }
                    }
                    if !list.withoutIcon.isEmpty {
                        section("Sin icono ahora", "eye.slash") {
                            ForEach(list.withoutIcon) { app in appRow(app, tint: tint) }
                        }
                    }
                    if list.withIcon.isEmpty && list.withoutIcon.isEmpty {
                        SearchEmpty(store: store)
                    }
                }
                .padding(.bottom, ResultsHeight.fade)
            }
            .modifier(ResultsHeight(store: store))
        }
    }

    private func section<Content: View>(_ title: String, _ symbol: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            VStack(spacing: 0) { content() }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(0.05)))
        }
    }

    private func itemRow(_ item: BarItem, app: Store.Candidate, tint: Color) -> some View {
        let current = store.shelfName(containing: item.key)
        let here = store.shelves.first { $0.id == shelf.id }?.keys.contains(item.key) ?? false
        let hidden = store.hiddenKeys.contains(item.key)
        let state = item.element == nil ? "sin icono ahora · se abrirá la app" : (hidden ? "en la repisa" : "en la barra")
        return HStack(spacing: 10) {
            IconPreview(store: store, item: item)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.label == app.name ? app.name : "\(item.label)").font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text(item.label == app.name ? state.prefix(1).uppercased() + state.dropFirst() : "\(app.name) · \(state)")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            addButton(here: here, current: current, tint: tint) { store.move(item.key, toShelf: shelf.id) }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
    }

    private func appRow(_ app: Store.Candidate, tint: Color) -> some View {
        let key = Store.appKey(app.bundleID)
        let current = store.shelfName(containing: key)
        let here = store.shelves.first { $0.id == shelf.id }?.keys.contains(key) ?? false
        return HStack(spacing: 10) {
            IconPreview(store: store, item: BarItem(key: key, pid: 0, bundleID: app.bundleID, appName: app.name, label: app.name,
                                                    frame: .zero, element: nil))
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text("Sin icono ahora · se abrirá la app para que lo muestre")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            addButton(here: here, current: current, tint: tint) { actions.addApp(app.bundleID, app.name, shelf.id) }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
    }

    @ViewBuilder
    private func addButton(here: Bool, current: String?, tint: Color, action: @escaping () -> Void) -> some View {
        if here {
            Label("Añadido", systemImage: "checkmark")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 100, height: 24)
        } else {
            Button(action: action) {
                HStack(spacing: 4) {
                    Image(systemName: current == nil ? "plus" : "arrow.right").font(.system(size: 9.5, weight: .bold))
                    Text(current == nil ? "Añadir" : "Mover aquí").font(.system(size: 11, weight: .semibold))
                }
                .frame(width: 100, height: 24)
                .background(Capsule().fill(tint.opacity(0.24)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(current.map { "Ahora está en «\($0)»" } ?? "Añadir a «\(shelf.name)»")
        }
    }
}

// MARK: - Gestionar iconos

struct ManageView: View {
    @Namespace private var positions
    @ObservedObject var store: Store
    let map: [String: BarItem]
    let actions: ShelfActions

    var body: some View {
        let list = store.manageList(map)
        VStack(alignment: .leading, spacing: 10) {
            SubHeader(title: "Gestionar iconos", text: "Elige cuáles se ven en la barra y cuáles se guardan en la repisa") {
                actions.setManaging(false)
            }
            if let guide = store.guidance {
                HStack(alignment: .top, spacing: 8) {
                    Label(guide, systemImage: "hand.point.up.left.fill")
                        .font(.system(size: 11)).foregroundStyle(Color.accentColor)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Cancelar") { actions.cancelMove() }
                        .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.1)))
            } else if let msg = store.message {
                Label(msg, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11)).foregroundStyle(.orange)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.orange.opacity(0.1)))
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    group("En la repisa", "Ocultos en la barra; siempre a mano aquí", "tray.full.fill", list.shelf)
                    group("En la barra", "Visibles en la barra de menús", "menubar.rectangle", list.bar)
                    if list.shelf.isEmpty && list.bar.isEmpty {
                        SearchEmpty(store: store)
                    }
                }
                .padding(.bottom, ResultsHeight.fade)
            }
            .modifier(ResultsHeight(store: store))
        }
    }

    @ViewBuilder
    private func group(_ title: String, _ subtitle: String, _ symbol: String, _ items: [BarItem]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                    Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                }
                .padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.key) { index, item in
                        row(item).matchedGeometryEffect(id: item.key, in: positions)
                        if index < items.count - 1 { Divider().opacity(0.4).padding(.leading, 52) }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(0.05)))
            }
        }
    }

    private func row(_ item: BarItem) -> some View {
        let inShelf = store.inShelf(item)
        let available = item.element != nil
        let moving = store.transfer?.key == item.key
        return HStack(spacing: 10) {
            IconPreview(store: store, item: item)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.label).font(.system(size: 12, weight: .medium)).lineLimit(1)
                // El nombre de la app solo si aporta algo a la etiqueta.
                let detail = [item.label == item.appName ? nil : item.appName, available ? nil : "Sin icono ahora"].compactMap { $0 }
                if !detail.isEmpty {
                    Text(detail.joined(separator: ", ")).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if moving { ProgressView().controlSize(.mini).accessibilityLabel("Moviendo") }
            PlaceToggle(inShelf: inShelf, enabled: store.transfer == nil && (available || inShelf)) { toShelf in
                actions.move(item, toShelf)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .opacity(available || inShelf ? 1 : 0.5)
    }
}

/// Selector de dos posiciones «Barra | Repisa» con indicador deslizante.
struct PlaceToggle: View {
    let inShelf: Bool
    let enabled: Bool
    let onChange: (Bool) -> Void

    var body: some View {
        HStack(spacing: 0) {
            segment("Barra", selected: !inShelf) { if inShelf { onChange(false) } }
            segment("Repisa", selected: inShelf) { if !inShelf { onChange(true) } }
        }
        .padding(2)
        .background(Capsule().fill(.primary.opacity(0.06)))
        .animation(.snappy(duration: 0.22), value: inShelf)
        .disabled(!enabled)
    }

    private func segment(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? .primary : .secondary)
            .frame(width: 54, height: 22)
            .background { if selected { Capsule().fill(.primary.opacity(0.16)) } }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Icono

/// Estado que solo interesa a una ficha: en Store obligaría a redibujar el panel entero al mover el puntero.
/// (`@StateObject` no es una macro, a diferencia de `@State`.)
private final class Hover: ObservableObject {
    @Published var inside = false
}

struct Tile: View {
    enum State { case visible, hidden, noIcon, closed }

    let item: BarItem
    let icon: NSImage
    let live: NSImage?
    let fresh: Bool
    let showLabel: Bool
    let state: State
    let tint: Color
    let selected: Bool

    @StateObject private var hover = Hover()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var title: String { item.appName == item.label ? item.label : "\(item.label) · \(item.appName)" }
    private var status: String {
        let location: String
        switch state {
        case .visible: location = "En la barra"
        case .hidden: location = "Guardado en la repisa"
        case .noIcon: location = "Sin icono en la barra ahora"
        case .closed: location = "App cerrada; se abre al pulsar"
        }
        guard let live else { return location }
        let reading = fresh ? "En vivo" : "Última lectura"
        return [location, reading, live.accessibilityDescription].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                Color.clear
                if let live {
                    let scale = min(1.5, (Metrics.tileWidth(showLabel ? 4 : 6) - 8) / max(1, live.size.width), 33 / max(1, live.size.height))
                    Image(nsImage: live).renderingMode(live.isTemplate ? .template : .original)
                        .resizable().interpolation(.high)
                        .frame(width: live.size.width * scale, height: live.size.height * scale)
                        .opacity(fresh ? 1 : 0.55)
                        .padding(.bottom, 5)
                } else {
                    Image(nsImage: icon).resizable().interpolation(.high)
                        .frame(width: Metrics.icon, height: Metrics.icon)
                        .saturation(state == .closed ? 0.2 : 1).opacity(state == .closed ? 0.5 : 1)
                        .shadow(color: .black.opacity(0.3), radius: hover.inside ? 4 : 1.5, y: hover.inside ? 4 : 1)
                }
            }
            .offset(y: hover.inside && !reduceMotion ? -4 : 0)
            .frame(maxWidth: .infinity).frame(height: Metrics.iconArea)
            .overlay(alignment: .topTrailing) {
                Group {
                    if live != nil && !fresh { Image(systemName: "clock") }
                    else if state == .hidden && (hover.inside || selected) { Image(systemName: "eye.slash") }
                }
                .font(.system(size: 9)).foregroundStyle(.secondary).padding(4).accessibilityHidden(true)
            }
            Color.clear.frame(height: Metrics.ledge)
            Text(showLabel ? item.label : "")
                .font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.85).truncationMode(.middle)
                .foregroundStyle(hover.inside || selected ? .primary : .secondary)
                .padding(.horizontal, 3)
                .frame(maxWidth: .infinity).frame(height: Metrics.label(showLabel), alignment: .bottom)
        }
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.opacity(0.22))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint, lineWidth: 1.5))
                    .padding(.horizontal, 2).padding(.bottom, -3)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover.inside = $0 }
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: hover.inside)
        .help("\(title)\n\(status)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(status)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ReadingAge: ViewModifier {
    let fresh: Bool
    func body(content: Content) -> some View {
        content.opacity(fresh ? 1 : 0.55)
            .overlay(alignment: .topTrailing) {
                if !fresh { Image(systemName: "clock").font(.system(size: 8)).offset(x: 4, y: -3) }
            }
            .help(fresh ? "En vivo" : "Última lectura")
    }
}

private struct SearchEmpty: View {
    @ObservedObject var store: Store
    var body: some View {
        VStack(spacing: 8) {
            Text(store.search.isEmpty ? "No hay apps abiertas con icono en la barra" : "Ningún resultado para «\(store.search)»")
                .font(.callout).multilineTextAlignment(.center).lineLimit(2)
            if !store.search.isEmpty {
                Button("Borrar búsqueda") { store.search = ""; store.focusRequest += 1 }
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 72)
    }
}

/// Fija el espacio de resultados a la altura que tenía justo antes de escribir.
private struct ResultsHeight: ViewModifier {
    @ObservedObject var store: Store
    static let fade: CGFloat = 14
    func body(content: Content) -> some View {
        // Sin indicador: con ratón, la barra de desplazamiento clásica ocupa un carril y descuadra el panel.
        // El borde inferior difuminado avisa de que hay más; el contenido deja ese margen al final.
        content.scrollIndicators(.never)
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
                }
                .padding(.horizontal, -Metrics.padding)
            }
            .frame(maxHeight: store.heldHeight ?? store.resultsLimit)
            .fixedSize(horizontal: false, vertical: true)
            .frame(height: store.heldHeight, alignment: .top)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if store.search.isEmpty && height > 0 { store.measuredHeight = height }
            }
    }
}

@MainActor private struct ShelfDrop: DropDelegate {
    static let type = UTType(exportedAs: "local.repisa.shelf-item", conformingTo: .data)
    let store: Store
    let shelf: UUID?
    var item: String? = nil
    var half: CGFloat = 0

    func dropEntered(info: DropInfo) { update(info) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        update(info)
        return DropProposal(operation: .move)
    }
    private func update(_ info: DropInfo) {
        if store.dropShelf != shelf { store.dropShelf = shelf }
        if store.dropTargetNew != (shelf == nil) { store.dropTargetNew = shelf == nil }
        let mark = item.map { Store.Insertion(key: $0, after: info.location.x > half) }
        if store.insertion != mark { store.insertion = mark }
    }
    func dropExited(info: DropInfo) {
        if store.insertion?.key == item { store.insertion = nil }
        if store.dropShelf == shelf { store.dropShelf = nil }
        if shelf == nil { store.dropTargetNew = false }
    }
    func performDrop(info: DropInfo) -> Bool {
        defer {
            store.insertion = nil
            store.dropShelf = nil
            store.dropTargetNew = false
            store.draggedKey = nil
        }
        guard let key = store.draggedKey, key != item, store.shelfID(containing: key) != nil else { return false }
        log.debug("soltar ficha en balda · destino individual: \(item != nil), x: \(info.location.x)")
        guard let shelf else {
            store.addShelf(with: key)
            return true
        }
        let keys = store.shelves.first { $0.id == shelf }?.keys ?? []
        var before = item
        if let item, info.location.x > half, let index = keys.firstIndex(of: item) {
            before = keys.dropFirst(index + 1).first
        }
        store.move(key, toShelf: shelf, before: before)
        return true
    }
}

/// Fondo del panel: Liquid Glass en macOS 26+, material translúcido en versiones anteriores.
struct PanelBackground: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ShelfView.cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            Color.clear.glassEffect(.regular, in: shape)
        } else {
            VisualEffect().clipShape(shape)
                .overlay(shape.strokeBorder(.white.opacity(0.12)))
        }
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
