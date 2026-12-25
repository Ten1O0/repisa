// Modelo: iconos detectados, grupos del usuario y preferencias.

import AppKit
import SwiftUI

struct Shelf: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var symbol: String
    var keys: [String] = []
    // Opcionales: las baldas guardadas por versiones anteriores no traen estos campos.
    var tint: Int?             // color elegido (índice de Palette); sin él, se deduce del nombre
    var folded: Bool?          // plegada: solo se ve la cabecera
    var category: String?      // clasificación automática de la que viene, aunque se haya renombrado

    var isFolded: Bool { folded ?? false }
    var tintIndex: Int { tint.map { min(max(0, $0), Palette.tints.count - 1) } ?? Palette.index(for: name) }
}

/// Lo que se recuerda de un icono aunque ahora mismo no esté visible (p. ej. oculto en el «).
struct KnownItem: Codable {
    var bundleID: String
    var appName: String
    var label: String
}

@MainActor final class Store: ObservableObject {
    @Published var items: [BarItem] = []              // detectados en el último escaneo
    @Published var shelves: [Shelf] = [] { didSet { save() } }
    @Published var search = "" {
        didSet {
            if oldValue.isEmpty && !search.isEmpty { heldHeight = measuredHeight }
            if search.isEmpty { heldHeight = nil }
            keyboardKey = nil
        }
    }
    var measuredHeight: CGFloat?
    private(set) var heldHeight: CGFloat?
    @Published var keyboardKey: String?
    @Published var pendingMenuKey: String?
    @Published var focusRequest = 0
    private var parentQuery = ""
    private var parentHeight: CGFloat?
    var returnShelf: UUID?
    @Published var dropShelf: UUID?
    @Published var insertion: Insertion?
    struct Insertion: Equatable {
        let key: String
        let after: Bool
    }
    var draggedKey: String?
    @Published var freshKeys: Set<String> = []
    /// Lo último que se quitó, para poder devolverlo a su sitio.
    struct Undo {
        let id = UUID()
        let text: String
        var key: String?
        let restore: @MainActor (Store) -> Void
    }
    @Published private(set) var undo: Undo?
    private var undoExpiry: Task<Void, Never>?
    struct Transfer {
        let key: String
        let wasInShelf: Bool
    }
    @Published var transfer: Transfer?
    var motion: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeInOut(duration: 0.2)
    }
    @Published var scanning = false
    @Published var trusted = AXIsProcessTrusted()
    @Published var compactBar = false
    @Published var hiding: Bool { didSet { defaults.set(hiding, forKey: "hiding") } }
    @Published var showLabels: Bool { didSet { defaults.set(showLabels, forKey: "showLabels") } }
    @Published var shortcut: Shortcut {
        didSet { if let data = try? JSONEncoder().encode(shortcut) { defaults.set(data, forKey: "shortcut") } }
    }
    @Published var recordingShortcut = false
    /// Altura máxima de la zona de resultados en la pantalla donde se abre el panel.
    @Published var resultsLimit: CGFloat = 480
    /// Iconos por fila: sin nombres caben más.
    var columns: Int { showLabels ? 4 : 6 }
    @Published var hiddenKeys: Set<String> = []       // iconos a la izquierda del separador
    @Published var liveImages: [String: NSImage] = [:] // imagen en vivo de cada icono (franja de la barra)
    @Published var screenAccess = CGPreflightScreenCaptureAccess()
    /// Mientras el panel está abierto, despliega los iconos ocultos para poder verlos en vivo.
    @Published var liveHidden: Bool { didSet { defaults.set(liveHidden, forKey: "liveHidden") } }
    // Estado de la interfaz (aquí y no en @State: las macros de SwiftUI no están en las Command Line Tools).
    @Published var editing: UUID?
    @Published var draft = ""
    @Published var dropTargetNew = false
    @Published var managing = false                   // pantalla «Gestionar iconos»
    @Published var message: String?                   // aviso breve (p. ej. si un movimiento falla)
    @Published var guidance: String?                  // instrucción mientras se espera un ⌘-arrastre a mano
    @Published var addingTo: UUID?                    // pantalla «Añadir a un grupo»
    /// Iconos quitados de la repisa a propósito: no se vuelven a clasificar solos (se recuperan con ＋).
    @Published var excluded: Set<String> = [] { didSet { defaults.set(Array(excluded), forKey: "excluded") } }

    private(set) var known: [String: KnownItem] = [:]
    private var iconCache: [String: NSImage] = [:]
    private var installedArtwork: Set<String>?
    private let defaults: UserDefaults

    static let bundlesWithArtwork: Set<String> = [
        "local.bisagra", "local.esquinas", "local.snapanswer", "local.tacto.keyboard",
        "com.paul.bettermaxwidgets", "es.dannarita.silencioflow",
    ]

    static let symbols: [(symbol: String, name: String)] = [
        ("square.grid.2x2", "Cuadrícula"), ("gauge.with.dots.needle.67percent", "Medidor"),
        ("bubble.left.and.bubble.right", "Conversación"), ("bolt", "Rayo"), ("hammer", "Martillo"),
        ("music.note", "Música"), ("cloud", "Nube"), ("lock.shield", "Seguridad"), ("paintbrush", "Pincel"),
        ("star", "Estrella"), ("folder", "Carpeta"), ("network", "Red"), ("gamecontroller", "Juegos"),
        ("heart", "Corazón"), ("sparkles", "Destellos"), ("tray.full", "Bandeja"), ("calendar", "Calendario"),
        ("terminal", "Terminal"), ("camera", "Cámara"), ("house", "Casa"),
    ]

    init(defaults d: UserDefaults = .standard) {
        defaults = d
        hiding = d.bool(forKey: "hiding")
        showLabels = d.object(forKey: "showLabels") as? Bool ?? true
        liveHidden = d.bool(forKey: "liveHidden")
        shortcut = d.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? .standard
        if let data = d.data(forKey: "shelves") {
            if let s = try? JSONDecoder().decode([Shelf].self, from: data) { shelves = s }
            else { d.set(data, forKey: "shelves.unreadable") }   // no perder las baldas si no se pueden leer
        }
        if let data = d.data(forKey: "known"), let k = try? JSONDecoder().decode([String: KnownItem].self, from: data) { known = k }
        excluded = Set(d.stringArray(forKey: "excluded") ?? [])
    }

    private func save() {
        if let data = try? JSONEncoder().encode(shelves) { defaults.set(data, forKey: "shelves") }
    }

    private func saveKnown() {
        if let data = try? JSONEncoder().encode(known) { defaults.set(data, forKey: "known") }
    }

    // MARK: Búsqueda

    /// Sin distinguir mayúsculas ni tildes; con varias palabras, tienen que aparecer todas.
    nonisolated static func matches(_ query: String, _ fields: [String]) -> Bool {
        func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }
        let words = fold(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let text = fold(fields.joined(separator: "\n"))
        return words.allSatisfy { text.contains($0) }
    }

    private var isFiltering: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }

    // MARK: Datos para la vista

    /// Iconos que se muestran: los detectados y los que se recuerdan de apps abiertas (ocultos en el «).
    func displayItems(runningBundles: Set<String>) -> [String: BarItem] {
        var map: [String: BarItem] = [:]
        for item in items { map[item.key] = item }
        // La vista llama aquí en cada redibujado: la consulta a Launch Services se repite solo tras un escaneo.
        let installedWithArtwork = installedArtwork ?? Self.bundlesWithArtwork.filter {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        }
        installedArtwork = installedWithArtwork
        for (key, k) in known where map[key] == nil &&
            (runningBundles.contains(k.bundleID) || installedWithArtwork.contains(k.bundleID)) {
            map[key] = BarItem(key: key, pid: 0, bundleID: k.bundleID, appName: k.appName, label: k.label,
                               frame: .zero, element: nil)
        }
        return map
    }

    func sections(_ map: [String: BarItem]) -> [(shelf: Shelf, items: [BarItem])] {
        shelves.map { shelf in
            (shelf, shelf.keys.compactMap { map[$0] }.filter { Self.matches(search, [$0.label, $0.appName, shelf.name]) })
        }
    }

    /// Una balda plegada se abre mientras se busca.
    func isOpen(_ shelf: Shelf) -> Bool { !shelf.isFolded || isFiltering }

    /// Las filas tal como se ven en el panel, para moverse con las flechas.
    func rows(_ map: [String: BarItem]) -> [[BarItem]] {
        sections(map).filter { isOpen($0.shelf) }.flatMap { section in
            stride(from: 0, to: section.items.count, by: columns).map {
                Array(section.items[$0..<min($0 + columns, section.items.count)])
            }
        }
    }

    func selected(in results: [BarItem]) -> BarItem? {
        if let key = keyboardKey, let item = results.first(where: { $0.key == key }) { return item }
        return search.isEmpty ? nil : results.first
    }

    enum Step { case up, down, left, right }

    func stepSelection(_ step: Step, in rows: [[BarItem]]) {
        let flat = rows.flatMap { $0 }
        guard let first = flat.first, let last = flat.last else { return }
        guard let current = selected(in: flat),
              let row = rows.firstIndex(where: { $0.contains { $0.key == current.key } }),
              let column = rows[row].firstIndex(where: { $0.key == current.key }),
              let index = flat.firstIndex(where: { $0.key == current.key }) else {
            keyboardKey = (step == .down || step == .right ? first : last).key
            return
        }
        switch step {
        case .left: keyboardKey = flat[max(0, index - 1)].key
        case .right: keyboardKey = flat[min(flat.count - 1, index + 1)].key
        case .up, .down:
            let next = row + (step == .down ? 1 : -1)
            guard rows.indices.contains(next) else { keyboardKey = current.key; return }
            keyboardKey = rows[next][min(column, rows[next].count - 1)].key
        }
    }

    func enter(addTo shelf: UUID? = nil) {
        commitEditing()
        parentHeight = heldHeight ?? measuredHeight
        parentQuery = search
        returnShelf = shelf
        search = ""
        measuredHeight = nil
        addingTo = shelf
        managing = shelf == nil
        focusRequest += 1
    }

    func goBack() {
        managing = false
        addingTo = nil
        message = nil
        measuredHeight = parentHeight
        search = parentQuery
        heldHeight = search.isEmpty ? nil : parentHeight
        focusRequest += 1
    }

    func inShelf(_ item: BarItem) -> Bool {
        if let transfer, transfer.key == item.key { return transfer.wasInShelf }
        return hiddenKeys.contains(item.key) || item.element == nil
    }

    func icon(for item: BarItem) -> NSImage {
        if let cached = iconCache[item.bundleID] { return cached }
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: item.bundleID).first
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundleID)
        // Launch Services puede conservar el icono anterior mientras su proceso sigue abierto.
        let artwork = Self.bundlesWithArtwork.contains(item.bundleID) ? url.flatMap(bundledIcon) : nil
        let full = artwork ?? app?.icon
            ?? url.map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)!
        let image = Self.fitted(full) ?? full
        iconCache[item.bundleID] = image
        return image
    }

    /// Copia reducida (80 px; el original trae hasta 1024 px) y sin el margen transparente, que varía de una app a
    /// otra: así todos los iconos miden lo mismo y se apoyan de verdad en la balda.
    private static func fitted(_ full: NSImage) -> NSImage? {
        func canvas(_ px: Int) -> NSBitmapImageRep? {
            NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                             bytesPerRow: 0, bitsPerPixel: 0)
        }
        func draw(into rep: NSBitmapImageRep, _ rect: NSRect) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSGraphicsContext.current?.imageInterpolation = .high
            full.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
        }
        let probePx = 128, px = 80
        guard let probe = canvas(probePx), let rep = canvas(px) else { return nil }
        draw(into: probe, NSRect(x: 0, y: 0, width: probePx, height: probePx))
        guard let data = probe.bitmapData else { return nil }
        // Límites del dibujo; el umbral deja fuera la sombra.
        var minX = probePx, maxX = -1, minY = probePx, maxY = -1
        for y in 0..<probePx {
            for x in 0..<probePx where data[y * probe.bytesPerRow + x * 4 + 3] > 128 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        var rect = NSRect(x: 0, y: 0, width: px, height: px)
        if maxX >= minX, maxY >= minY {
            let side = CGFloat(max(maxX - minX, maxY - minY) + 1)
            // Un dibujo muy pequeño no se amplía hasta emborronarlo.
            let zoom = min(1.6, CGFloat(probePx) / side)
            let unit = CGFloat(px) / CGFloat(probePx) * zoom
            let bottom = CGFloat(probePx - 1 - maxY)      // las filas del mapa de bits van de arriba abajo
            rect = NSRect(x: CGFloat(px) / 2 - CGFloat(minX + maxX + 1) / 2 * unit, y: -bottom * unit,
                          width: CGFloat(probePx) * unit, height: CGFloat(probePx) * unit)
        }
        draw(into: rep, rect)
        rep.size = NSSize(width: px / 2, height: px / 2)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    private func bundledIcon(_ url: URL) -> NSImage? {
        guard let bundle = Bundle(url: url),
              let filename = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String else { return nil }
        let name = filename as NSString
        let ext = name.pathExtension
        guard let resource = bundle.url(forResource: name.deletingPathExtension, withExtension: ext.isEmpty ? "icns" : ext),
              let image = NSImage(contentsOf: resource), image.isValid else { return nil }
        return image
    }

    /// Da acceso a las apps de esta colección aunque todavía no hayan aparecido en la barra.
    func addInstalledArtworkApps() {
        let key = "artworkAppsSeen"
        var seen = Set(defaults.stringArray(forKey: key) ?? [])
        let remembered = Set(known.values.map(\.bundleID))
        for id in Self.bundlesWithArtwork.sorted() where !seen.contains(id) {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
                  let bundle = Bundle(url: url) else { continue }
            seen.insert(id)
            // Una app ya conocida puede haberse quitado de su balda deliberadamente.
            guard !remembered.contains(id) else { continue }
            let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName")
                ?? bundle.object(forInfoDictionaryKey: "CFBundleName")) as? String
                ?? url.deletingPathExtension().lastPathComponent
            addApp(id, name: name, to: shelves[index(ofCategory: "Mis apps", symbol: "hammer")].id)
        }
        if seen != Set(defaults.stringArray(forKey: key) ?? []) {
            defaults.set(seen.sorted(), forKey: key)
        }
    }

    // MARK: Actualización tras un escaneo

    private func migrateSingleMenuItem(_ item: BarItem) -> Bool {
        let legacyKeys = Set(known.compactMap { key, old in
            key != item.key && !Self.isAppKey(key) && old.bundleID == item.bundleID && old.label == old.appName
                ? key : nil
        })
        guard !legacyKeys.isEmpty else { return false }

        var kept = false
        var updated = shelves
        for index in updated.indices {
            updated[index].keys = updated[index].keys.compactMap { key in
                guard key == item.key || legacyKeys.contains(key) else { return key }
                guard !kept else { return nil }
                kept = true
                return item.key
            }
        }
        if updated != shelves { shelves = updated }
        // Si se quitó el único icono, un cambio de texto no debe volver a añadirlo.
        if !legacyKeys.isDisjoint(with: excluded) {
            var updatedExclusions = excluded.subtracting(legacyKeys)
            if !kept { updatedExclusions.insert(item.key) }
            excluded = updatedExclusions
        }
        for key in legacyKeys { known[key] = nil }
        return true
    }

    func update(with scanned: [BarItem], hidden: Set<String>?) {
        items = scanned
        installedArtwork = nil
        var changedKnown = false
        for item in scanned where item.singleMenuItem {
            if migrateSingleMenuItem(item) { changedKnown = true }
        }
        // Una app añadida sin icono («app:bundle») se sustituye por sus iconos reales cuando aparecen.
        for bundle in Set(scanned.map(\.bundleID)) {
            let appKey = Self.appKey(bundle)
            guard let si = shelves.firstIndex(where: { $0.keys.contains(appKey) }) else { continue }
            let real = scanned.filter { $0.bundleID == bundle }.map(\.key)
            var s = shelves
            for i in s.indices { s[i].keys.removeAll { real.contains($0) } }
            if let pos = s[si].keys.firstIndex(of: appKey) {
                s[si].keys.replaceSubrange(pos...pos, with: real)
            }
            shelves = s
            known[appKey] = nil
            changedKnown = true
        }
        for item in scanned {
            if known[item.key]?.label != item.label || known[item.key]?.appName != item.appName { changedKnown = true }
            known[item.key] = KnownItem(bundleID: item.bundleID, appName: item.appName, label: item.label)
            if !excluded.contains(item.key), !shelves.contains(where: { $0.keys.contains(item.key) }) { classify(item) }
        }
        if changedKnown { saveKnown() }
        if let hidden { hiddenKeys = hidden }
    }

    /// Clasificación automática la primera vez que aparece un icono (luego manda el usuario).
    private func classify(_ item: BarItem) {
        let b = item.bundleID.lowercased(), n = item.appName.lowercased()
        func has(_ words: [String]) -> Bool { words.contains { b.contains($0) || n.contains($0) } }
        // Palabras cortas que también aparecen dentro de otras («fan» en Fantastical, «temp» en Template).
        let tokens = Set((b + " " + n).split { !$0.isLetter && !$0.isNumber }.map(String.init))
        func hasWord(_ words: [String]) -> Bool { !tokens.isDisjoint(with: words) }
        let (name, symbol): (String, String)
        if b.hasPrefix("local.") {
            (name, symbol) = ("Mis apps", "hammer")
        } else if has(["stats", "istat", "menumeters", "battery", "coconut", "monitor", "fancontrol", "exelban"])
                    || hasWord(["temp", "temps", "temperature", "fan", "fans", "eul"]) {
            (name, symbol) = ("Monitores", "gauge.with.dots.needle.67percent")
        } else if has(["discord", "slack", "telegram", "whatsapp", "zoom", "teams", "skype", "signal", "messenger", "mail"]) {
            (name, symbol) = ("Comunicación", "bubble.left.and.bubble.right")
        } else if has(["dropbox", "drive", "onedrive", "icloud", "sync", "backup"]) {
            (name, symbol) = ("Nube", "cloud")
        } else if has(["vpn", "1password", "bitwarden", "lulu", "little", "nord", "proton", "security"]) {
            (name, symbol) = ("Seguridad", "lock.shield")
        } else if has(["spotify", "music", "podcast", "sound", "audio"]) {
            (name, symbol) = ("Música", "music.note")
        } else if has(["raycast", "alfred", "flow", "whisper", "supercharge", "rectangle", "magnet", "clean", "salamander", "vorssaint", "amphetamine", "caffeine",
                        "calendar", "fantastical", "itsycal", "todoist", "notion", "reminder"]) {
            (name, symbol) = ("Productividad", "bolt")
        } else {
            (name, symbol) = ("Otras", "square.grid.2x2")
        }
        let i = index(ofCategory: name, symbol: symbol)
        shelves[i].keys.append(item.key)
    }

    /// La balda de una clasificación automática, también si se ha renombrado. La crea si no existe.
    private func index(ofCategory name: String, symbol: String) -> Int {
        if let i = shelves.firstIndex(where: { $0.category == name }) ?? shelves.firstIndex(where: { $0.name == name }) { return i }
        shelves.append(Shelf(name: name, symbol: symbol, category: name))
        return shelves.count - 1
    }

    // MARK: Añadir a un grupo

    nonisolated static func appKey(_ bundle: String) -> String { "app:\(bundle)" }
    nonisolated static func isAppKey(_ key: String) -> Bool { key.hasPrefix("app:") }

    struct Candidate: Identifiable {
        let bundleID: String
        let name: String
        let items: [BarItem]          // iconos conocidos (visibles, en la repisa o recordados)
        var id: String { bundleID }
    }

    /// Apps en marcha que tienen, o pueden tener, icono en la barra (aunque ahora no se vea).
    func candidates(running: [AppRef], map: [String: BarItem]) -> (withIcon: [Candidate], withoutIcon: [Candidate]) {
        var withIcon: [Candidate] = [], withoutIcon: [Candidate] = []
        for app in running {
            let items = map.values.filter { $0.bundleID == app.bundleID && !Self.isAppKey($0.key) }
                .sorted { $0.label < $1.label }
            let appMatches = Self.matches(search, [app.name])
            let matching = appMatches ? items : items.filter { Self.matches(search, [$0.label, app.name]) }
            guard appMatches || !matching.isEmpty else { continue }
            let c = Candidate(bundleID: app.bundleID, name: app.name, items: matching)
            if items.isEmpty { withoutIcon.append(c) } else { withIcon.append(c) }
        }
        let byName: (Candidate, Candidate) -> Bool = { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return (withIcon.sorted(by: byName), withoutIcon.sorted(by: byName))
    }

    /// Añade una app sin icono visible: queda como entrada «app:bundle» hasta que aparezca su icono real.
    func addApp(_ bundle: String, name: String, to id: UUID) {
        let key = Self.appKey(bundle)
        known[key] = KnownItem(bundleID: bundle, appName: name, label: name)
        saveKnown()
        move(key, toShelf: id)
    }

    func shelfName(containing key: String) -> String? { shelves.first { $0.keys.contains(key) }?.name }

    // MARK: Edición

    func move(_ key: String, toShelf id: UUID, before target: String? = nil) {
        guard key != target else { return }
        guard shelves.contains(where: { $0.id == id }) else { return }
        if undo?.key == key { dismissUndo() }
        excluded.remove(key)
        var s = shelves
        for i in s.indices { s[i].keys.removeAll { $0 == key } }
        guard let dest = s.firstIndex(where: { $0.id == id }) else { return }
        if let target, let pos = s[dest].keys.firstIndex(of: target) {
            s[dest].keys.insert(key, at: pos)
        } else {
            s[dest].keys.append(key)
        }
        withAnimation(motion) { shelves = s }
    }

    func shelfID(containing key: String) -> UUID? { shelves.first { $0.keys.contains(key) }?.id }

    /// Quita un icono de su grupo (y de la repisa). En la barra no cambia nada; se recupera con ＋.
    func remove(_ key: String) {
        guard let shelf = shelves.first(where: { $0.keys.contains(key) }),
              let index = shelf.keys.firstIndex(of: key) else { return }
        let item = known[key]
        var s = shelves
        for i in s.indices { s[i].keys.removeAll { $0 == key } }
        if Self.isAppKey(key) {
            known[key] = nil                                  // app añadida sin icono: se olvida
            saveKnown()
        } else {
            excluded.insert(key)
        }
        withAnimation(motion) { shelves = s }
        offerUndo(Undo(text: "«\(item?.label ?? "Icono")» quitado", key: key) { store in
            if !store.shelves.contains(where: { $0.id == shelf.id }) {
                var restored = shelf
                restored.keys = []
                store.shelves.append(restored)
            }
            if Self.isAppKey(key), let item {
                store.known[key] = item
                store.saveKnown()
            }
            let keys = store.shelves.first { $0.id == shelf.id }?.keys ?? []
            store.move(key, toShelf: shelf.id, before: index < keys.count ? keys[index] : nil)
        })
    }

    private func offerUndo(_ value: Undo) {
        undoExpiry?.cancel()
        withAnimation(motion) { undo = value }
        undoExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.dismissUndo()
        }
    }

    func dismissUndo() {
        undoExpiry?.cancel()
        undoExpiry = nil
        withAnimation(motion) { undo = nil }
    }

    func performUndo() {
        guard let last = undo else { return }
        dismissUndo()
        last.restore(self)
    }

    /// Lista para «Gestionar iconos»: todos los iconos conocidos de apps abiertas, filtrados por la búsqueda.
    func manageList(_ map: [String: BarItem]) -> (shelf: [BarItem], bar: [BarItem]) {
        let all = map.values.filter { Self.matches(search, [$0.label, $0.appName]) }.sorted { ($0.appName, $0.label) < ($1.appName, $1.label) }
        return (all.filter { inShelf($0) }, all.filter { !inShelf($0) })
    }

    /// Crea una balda y deja su nombre listo para escribirlo.
    func addShelf(with key: String? = nil) {
        commitEditing()
        search = ""
        var shelf = Shelf(name: "Nuevo grupo", symbol: "star")
        var s = shelves
        if let key {
            for i in s.indices { s[i].keys.removeAll { $0 == key } }
            excluded.remove(key)
            shelf.keys = [key]
        }
        // El color se fija ya: deducido del nombre, cambiaría al escribirlo. El primero que no esté en uso.
        let used = Set(s.map(\.tintIndex))
        shelf.tint = Palette.tints.indices.first { !used.contains($0) } ?? s.count % Palette.tints.count
        s.append(shelf)
        withAnimation(motion) { shelves = s }
        beginEditing(shelf)
    }

    func beginEditing(_ shelf: Shelf) {
        if editing != shelf.id { commitEditing() }
        draft = shelf.name
        editing = shelf.id
    }

    /// Guarda el nombre que se estaba escribiendo. Solo Escape lo descarta.
    func commitEditing() {
        guard let id = editing else { return }
        editing = nil
        rename(id, to: draft)
    }

    private func change(_ id: UUID, _ edit: (inout Shelf) -> Void) {
        guard let i = shelves.firstIndex(where: { $0.id == id }) else { return }
        var shelf = shelves[i]
        edit(&shelf)
        if shelf != shelves[i] { shelves[i] = shelf }
    }

    /// Un nombre vacío deja el que había. El color y la clasificación no dependen del nombre nuevo.
    func rename(_ id: UUID, to name: String) {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        change(id) { shelf in
            guard shelf.name != t else { return }
            shelf.tint = shelf.tintIndex
            if shelf.category == nil, Palette.fixed[shelf.name] != nil { shelf.category = shelf.name }
            shelf.name = t
        }
    }

    func setSymbol(_ id: UUID, _ symbol: String) { change(id) { $0.symbol = symbol } }
    func setTint(_ id: UUID, _ tint: Int) { change(id) { $0.tint = tint } }

    func toggleFold(_ id: UUID) {
        keyboardKey = nil
        withAnimation(motion) { change(id) { $0.folded = $0.isFolded ? nil : true } }
    }

    func setAllFolded(_ folded: Bool) {
        keyboardKey = nil
        var s = shelves
        for i in s.indices { s[i].folded = folded ? true : nil }
        withAnimation(motion) { shelves = s }
    }

    func moveShelf(_ id: UUID, by delta: Int) {
        guard let i = shelves.firstIndex(where: { $0.id == id }) else { return }
        let j = max(0, min(shelves.count - 1, i + delta))
        guard i != j else { return }
        withAnimation(motion) { shelves.swapAt(i, j) }
    }

    /// Ordena los iconos de una balda por su nombre.
    func sortShelf(_ id: UUID) {
        func label(_ key: String) -> String { known[key]?.label ?? key }
        withAnimation(motion) {
            change(id) { $0.keys.sort { label($0).localizedStandardCompare(label($1)) == .orderedAscending } }
        }
    }

    /// Adónde van los iconos de una balda al borrarla: a «Otras» o, si se borra esa, a la primera que quede.
    func heir(of id: UUID) -> Shelf? {
        let rest = shelves.filter { $0.id != id }
        return rest.first { $0.category == "Otras" } ?? rest.first { $0.name == "Otras" }
            ?? (shelves.first { $0.id == id }.map { $0.category == "Otras" || $0.name == "Otras" } == true ? rest.first : nil)
    }

    /// Borra la balda; sus iconos pasan a otra. La última que tenga iconos no se borra: no habría dónde dejarlos.
    func deleteShelf(_ id: UUID) {
        guard canDelete(id), let i = shelves.firstIndex(where: { $0.id == id }) else { return }
        if editing == id { editing = nil }
        let shelf = shelves[i]
        var target = heir(of: id)
        let created = target == nil && !shelf.keys.isEmpty
        var s = shelves
        s.remove(at: i)
        if !shelf.keys.isEmpty {
            if let o = s.firstIndex(where: { $0.id == target?.id }) { s[o].keys += shelf.keys }
            else {
                let others = Shelf(name: "Otras", symbol: "square.grid.2x2", keys: shelf.keys, category: "Otras")
                target = others
                s.append(others)
            }
        }
        withAnimation(motion) { shelves = s }
        let text = shelf.keys.isEmpty ? "«\(shelf.name)» eliminado" : "«\(shelf.name)» eliminado; sus iconos están en «\(target?.name ?? "Otras")»"
        offerUndo(Undo(text: text) { store in
            var s = store.shelves
            // Solo vuelven los que siguen donde los dejó el borrado.
            let back = shelf.keys.filter { key in s.first { $0.id == target?.id }?.keys.contains(key) ?? false }
            for j in s.indices { s[j].keys.removeAll { back.contains($0) } }
            if created { s.removeAll { $0.id == target?.id && $0.keys.isEmpty } }
            var restored = shelf
            restored.keys = back
            s.insert(restored, at: min(i, s.count))
            withAnimation(store.motion) { store.shelves = s }
        })
    }

    func canDelete(_ id: UUID) -> Bool {
        shelves.count > 1 || shelves.first { $0.id == id }?.keys.isEmpty == true
    }
}
