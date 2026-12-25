// Pruebas del modelo (baldas, búsqueda, deshacer, selección, atajo). No tocan las preferencias de Repisa.
// Ejecutar con: ./build.sh check
import AppKit
import Carbon.HIToolbox
import os

let log = Logger(subsystem: "local.repisa.check", category: "core")

@main struct CheckStore {
    @MainActor static var failures = 0

    @MainActor static func expect(_ condition: Bool, _ what: String) {
        print("\(condition ? "✓" : "✗") \(what)")
        if !condition { failures += 1 }
    }

    static func item(_ bundle: String, _ name: String, label: String? = nil) -> BarItem {
        BarItem(key: "\(bundle)|\(label ?? "#0")", pid: 1, bundleID: bundle, appName: name, label: label ?? name,
                frame: CGRect(x: 0, y: 0, width: 24, height: 24), element: AXUIElementCreateSystemWide())
    }

    @MainActor static func main() {
        let suite = "local.repisa.check"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        defer { d.removePersistentDomain(forName: suite) }

        // Baldas guardadas por la versión 1.0: sin los campos nuevos.
        let id = UUID().uuidString
        d.set(Data(#"[{"id":"\#(id)","name":"Monitores","symbol":"bolt","keys":["a|1"]}]"#.utf8), forKey: "shelves")
        expect(Store(defaults: d).shelves.first?.keys == ["a|1"], "lee las baldas de la versión anterior")
        d.set(Data("roto".utf8), forKey: "shelves")
        expect(Store(defaults: d).shelves.isEmpty && d.data(forKey: "shelves.unreadable") != nil, "aparta las baldas ilegibles")
        d.removePersistentDomain(forName: suite)

        let store = Store(defaults: d)
        let items = [item("eu.exelban.Stats", "Stats", label: "Batería"), item("eu.exelban.Stats", "Stats", label: "CPU"),
                     item("com.flexibits.fantastical", "Fantastical"), item("com.crystalidea.macsfancontrol", "Macs Fan Control"),
                     item("com.hnc.Discord", "Discord"), item("org.ejemplo.raro", "Raro")]
        store.update(with: items, hidden: [])
        func shelf(_ name: String) -> Shelf? { store.shelves.first { $0.name == name } }
        func name(of key: String) -> String? { store.shelfName(containing: key) }
        expect(name(of: items[2].key) == "Productividad", "Fantastical no es un ventilador")
        expect(name(of: items[3].key) == "Monitores", "Macs Fan Control sí")
        expect(name(of: items[5].key) == "Otras", "lo desconocido va a Otras")

        let map = store.displayItems(runningBundles: Set(items.map(\.bundleID)))
        func found(_ q: String) -> [String] { store.search = q; defer { store.search = "" }; return store.sections(map).flatMap(\.items).map(\.label).sorted() }
        expect(found("bateria") == ["Batería"], "busca sin tildes")
        expect(found("stats cpu") == ["CPU"], "busca con varias palabras")
        expect(found("comunicacion") == ["Discord"], "busca por el nombre del grupo")
        expect(found("zzz").isEmpty, "sin resultados")

        // Cambiar el nombre conserva color y clasificación.
        let others = shelf("Otras")!
        let color = others.tintIndex
        store.rename(others.id, to: "Varios")
        store.update(with: items + [item("org.ejemplo.otro", "Otro")], hidden: [])
        expect(shelf("Otras") == nil && name(of: "org.ejemplo.otro|#0") == "Varios", "un icono nuevo va al grupo renombrado")
        expect(shelf("Varios")?.tintIndex == color, "el color no cambia con el nombre")
        store.rename(others.id, to: "   ")
        expect(shelf("Varios") != nil, "un nombre vacío deja el anterior")

        // Quitar y deshacer.
        let monitors = shelf("Monitores")!
        store.remove(monitors.keys[0])
        expect(name(of: monitors.keys[0]) == nil && store.excluded.contains(monitors.keys[0]), "quita un icono")
        store.performUndo()
        expect(shelf("Monitores")?.keys == monitors.keys && store.excluded.isEmpty, "deshacer lo devuelve a su sitio")

        let before = store.shelves
        store.deleteShelf(monitors.id)
        expect(shelf("Monitores") == nil && Set(monitors.keys).isSubset(of: shelf("Varios")!.keys), "al borrar un grupo no se pierden iconos")
        store.performUndo()
        expect(store.shelves == before, "deshacer recupera el grupo entero")
        store.deleteShelf(others.id)
        expect(store.shelves.count == before.count - 1 && store.shelves.flatMap(\.keys).count == before.flatMap(\.keys).count,
               "se puede borrar el grupo de los no clasificados")
        store.performUndo()
        expect(store.shelves == before, "y recuperarlo")
        let single = Store(defaults: UserDefaults(suiteName: suite + ".uno")!)
        single.update(with: [items[4]], hidden: [])
        single.deleteShelf(single.shelves[0].id)
        expect(single.shelves.count == 1, "la última balda con iconos no se borra")
        single.addShelf()
        single.deleteShelf(single.shelves[0].id)
        expect(single.shelves.last?.name == "Otras" && single.shelves.last?.keys.count == 1, "crea Otras si hace falta")
        single.performUndo()
        expect(single.shelves.map(\.name) == ["Comunicación", "Nuevo grupo"], "y la retira al deshacer")
        UserDefaults().removePersistentDomain(forName: suite + ".uno")

        // Grupo nuevo: nombre en edición; si se sigue con otra cosa, se guarda.
        store.addShelf()
        expect(store.editing == store.shelves.last?.id, "el grupo nuevo queda listo para nombrarlo")
        store.draft = "Trabajo"
        store.enter(addTo: store.shelves[0].id)
        expect(shelf("Trabajo") != nil && store.editing == nil, "el nombre se guarda al salir del campo")
        store.goBack()

        // Flechas: por filas y sin entrar en las plegadas.
        func row(_ n: Int, _ prefix: String) -> [BarItem] { (0..<n).map { item("\(prefix)\($0)", "\(prefix)\($0)") } }
        let rows = [row(4, "a"), row(2, "b"), row(3, "c")]
        func press(_ steps: Store.Step...) -> String? { steps.forEach { store.stepSelection($0, in: rows) }; return store.keyboardKey }
        store.keyboardKey = nil
        expect(press(.down) == "a0|#0", "↓ empieza por el primero")
        expect(press(.right, .right, .right, .down) == "b1|#0", "↓ baja una fila y se ajusta a su ancho")
        expect(press(.right) == "c0|#0", "→ pasa a la fila siguiente")
        expect(press(.up, .up, .up) == "a0|#0", "↑ se detiene en la primera fila")
        let folded = store.shelves[0]
        store.toggleFold(folded.id)
        let open = store.rows(map).flatMap { $0 }.map(\.key)
        expect(Set(open).isDisjoint(with: folded.keys) && !open.isEmpty, "las flechas saltan un grupo plegado")
        store.search = "cpu"
        expect(store.rows(map).flatMap { $0 }.map(\.label) == ["CPU"], "la búsqueda sí mira en los plegados")
        store.search = ""
        expect(Store(defaults: d).shelves == store.shelves, "todo se conserva al volver a abrir")

        // Atajo.
        expect(Shortcut.standard.display == "⌥⌘B", "atajo de fábrica")
        expect(Shortcut.from(keyCode: kVK_ANSI_C, flags: .command, characters: "c") == nil, "no acepta ⌘C")
        expect(Shortcut.from(keyCode: kVK_ANSI_R, flags: [.control, .option], characters: "r")?.display == "⌃⌥R", "acepta ⌃⌥R")
        expect(Shortcut.from(keyCode: kVK_F5, flags: .function, characters: nil)?.display == "F5", "acepta F5")
        expect(Shortcut.from(keyCode: kVK_ANSI_F, flags: [], characters: "f") == nil, "no acepta una letra sola")

        print(failures == 0 ? "Todo correcto" : "\(failures) fallos")
        if failures > 0 { exit(1) }
    }
}
