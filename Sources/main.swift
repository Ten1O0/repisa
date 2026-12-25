// Repisa — organiza los iconos de la barra de menús en grupos dentro de un panel flotante.
//
// · Panel de cristal bajo su icono (o con ⌥⌘B): iconos agrupados, reordenables arrastrando, con buscador.
//   Al pulsar uno se abre su menú real (acción de accesibilidad AXPress).
// · Separador ┃ en la barra: los iconos que se arrastran (⌘ + arrastrar) a su izquierda se ocultan.
//   En macOS 27 van al menú de desbordamiento nativo («). El separador nunca llega a la mitad del ancho
//   de la pantalla (el sistema lo descartaría) y unos espaciadores invisibles cubren las pantallas anchas.
// · Consumo en reposo: nada. Sin temporizadores; solo se escanea al abrir el panel.
//
// Diagnóstico:  log stream --predicate 'subsystem == "local.repisa"'

import AppKit
import Carbon.HIToolbox
import os
import SwiftUI

let log = Logger(subsystem: "local.repisa", category: "core")

// MARK: - Panel

final class ShelfPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating  // Los menús abiertos desde Repisa tienen que quedar por encima.
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Inicio de sesión

enum LoginItem {
    static let label = "local.repisa.agent"
    static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }
    static var isEnabled: Bool { FileManager.default.fileExists(atPath: url.path) }

    @discardableResult static func set(_ enabled: Bool) -> Bool {
        if enabled, let exe = Bundle.main.executablePath {
            let plist: [String: Any] = [
                "Label": label, "ProgramArguments": [exe], "RunAtLoad": true,
                "KeepAlive": ["SuccessfulExit": false], "ProcessType": "Interactive",
                "LimitLoadToSessionType": "Aqua",
            ]
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? data.write(to: url)
            }
        } else {
            try? FileManager.default.removeItem(at: url)
        }
        return isEnabled == enabled
    }
}

// MARK: - Controlador

@MainActor final class AppController: NSObject, NSApplicationDelegate {
    private let store = Store()
    private var mainItem: NSStatusItem!
    private var separator: NSStatusItem!
    private var pushers: [NSStatusItem] = []     // empujadores en blanco, pegados a la izquierda de ┃
    private static let pusherIDs = ["repisa.pusher", "repisa.pusher.2"]
    private var panel: ShelfPanel?
    private var panelScreenID: CGDirectDisplayID?
    private var panelOpen = false
    private var fade: Timer?
    private var session = 0
    private var scanNumber = 0
    private var scanCompletions: [() -> Void] = []
    private var scannedSeparator: CGRect?
    private var hosting: NSHostingController<ShelfView>?
    private var monitors: [Any] = []
    private var hotKey: HotKey?
    private var collapsed = false
    private var pendingClick: Task<Void, Never>?
    private var pendingPoint: NSPoint?
    private var openingItem: Task<Void, Never>?
    private var openedAppPID: pid_t?
    private var revealingMenu = false
    private var rehideTimer: Timer?
    private var panelExpanded = false        // iconos ocultos desplegados mientras el panel está abierto
    private var movingIcon = false           // durante un ⌘-arrastre sintético: no cerrar el panel por clics fuera
    private lazy var mirror = LiveMirror(
        items: { [weak self] in
            guard let self else { return [] }
            return self.store.items.filter {
                !Store.bundlesWithArtwork.contains($0.bundleID) &&
                    (!self.collapsed || !self.store.hiddenKeys.contains($0.key))
            }
        },
        statsMetrics: { [weak self] in
            guard let self else { return [] }
            let metrics = StatsMetric.allCases.filter { metric in
                self.store.shelves.contains { $0.keys.contains(metric.itemKey) }
            }
            guard !metrics.isEmpty, !NSRunningApplication.runningApplications(withBundleIdentifier: StatsMetric.bundleID).isEmpty
            else { return [] }
            return metrics
        },
        onImages: { [weak self] images, readings in
            guard let self, self.panelOpen else { return }
            var current = self.collapsed ? images.filter { !self.store.hiddenKeys.contains($0.key) } : images
            for (metric, percent) in readings { current[metric.itemKey] = metric.image(percent: percent) }
            self.store.liveImages.merge(current) { $1 }
            self.store.freshKeys = Set(current.keys)
        })

    // MARK: Ciclo de vida

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id)
               .contains(where: { $0 != NSRunningApplication.current }) {
            NSApp.terminate(nil); return
        }
        let d = UserDefaults.standard
        if !d.bool(forKey: "configured") {
            d.set(true, forKey: "configured")
            LoginItem.set(true)
            AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        } else if LoginItem.isEnabled {
            LoginItem.set(true)
        }

        store.compactBar = Self.usesCompactBar
        setupStatusItems()
        // Depuración: fijar el ancho del separador y del icono (pruebas de los límites de macOS).
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("local.repisa.debug"), object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                guard let self, let spec = n.object as? String else { return }
                if spec == "recreate" { self.recreateStatusItems(); return }
                guard !self.store.compactBar else { return }
                if spec == "expand" { self.setCollapsed(false); return }
                if spec == "arrange" {
                    self.setCollapsed(false, animated: false)
                    self.arrangePusher { self.syncBar() }
                    return
                }
                if spec == "collapse" { self.setCollapsed(true); return }
                let parts = spec.split(separator: ",").compactMap { Double($0) }
                guard parts.count == 2 else { return }
                self.separator.length = parts[0]
                self.mainItem.length = parts[1] < 0 ? NSStatusItem.squareLength : parts[1]
                log.notice("debug: separador \(parts[0]) · icono \(parts[1])")
            }
        }

        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(appActivated),
                                                          name: NSWorkspace.didActivateApplicationNotification, object: nil)
        mic = MicMonitor { [weak self] _ in self?.micChanged() }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(appsChanged), name: name, object: nil)
        }
        NSApp.mainMenu = Self.editMenu
        if !registerShortcut(store.shortcut) {
            log.error("atajo \(self.store.shortcut.display, privacy: .public) no disponible")
        }

        // Leer las posiciones antes de aplicar la ocultación guardada.
        scan { [weak self] in
            guard let self else { return }
            self.store.addInstalledArtworkApps()
            if self.store.hiding { self.syncBar() }
        }
        log.notice("iniciada · accesibilidad: \(AXIsProcessTrusted() ? "sí" : "no", privacy: .public)")
    }

    /// Sin menú Edición, ⌘C, ⌘V, ⌘X, ⌘A y ⌘Z no hacen nada en los campos de texto (la app no muestra su barra).
    private static var editMenu: NSMenu {
        let edit = NSMenu(title: "Edición")
        edit.addItem(withTitle: "Deshacer", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Rehacer", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cortar", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copiar", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Pegar", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Seleccionar todo", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let holder = NSMenuItem()
        holder.submenu = edit
        let main = NSMenu()
        main.addItem(holder)
        return main
    }

    // MARK: Atajo global

    @discardableResult private func registerShortcut(_ shortcut: Shortcut) -> Bool {
        hotKey = nil                      // primero se libera el anterior
        hotKey = HotKey(shortcut) { [weak self] in
            MainActor.assumeIsolated { self?.togglePanel() }
        }
        mainItem.button?.toolTip = hotKey == nil ? "Repisa" : "Repisa (\(shortcut.display))"
        return hotKey != nil
    }

    /// Mientras se graba, el atajo actual se suelta: si no, pulsarlo cerraría el panel.
    private func recordShortcut(_ on: Bool) {
        guard on != store.recordingShortcut else { return }
        store.recordingShortcut = on
        store.message = nil
        if on { hotKey = nil } else { registerShortcut(store.shortcut) }
    }

    private func useShortcut(_ shortcut: Shortcut) {
        store.recordingShortcut = false
        if registerShortcut(shortcut) {
            store.shortcut = shortcut
        } else {
            registerShortcut(store.shortcut)
            store.message = "\(shortcut.display) ya lo usa otra app. El atajo sigue siendo \(store.shortcut.display)."
        }
    }

    // MARK: Iconos propios en la barra

    private func setupStatusItems() {
        mainItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        mainItem.autosaveName = "repisa.main"
        if let b = mainItem.button {
            b.image = Self.mainIcon
            b.target = self
            b.action = #selector(mainClicked(_:))
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
            b.setAccessibilityIdentifier("repisa.main")
        }

        separator = NSStatusBar.system.statusItem(withLength: 14)
        separator.autosaveName = "repisa.separator"
        if let b = separator.button {
            b.image = Self.separatorImage
            b.target = self
            b.action = #selector(separatorClicked)
            b.toolTip = "Repisa: los iconos a la izquierda de esta línea se ocultan"
            b.setAccessibilityIdentifier("repisa.separator")
        }

        // Segundo empujador (justo a la izquierda de ┃): cada pantalla reparte su barra por separado y en una de 2560 px hacen falta
        // ~1.600 pt de empuje, pero macOS descarta un elemento que pase de la mitad de la pantalla más estrecha
        // (~790 pt en el portátil). Se ensancha junto al separador; el icono de Repisa nunca cambia de tamaño.
        pushers = Self.pusherIDs.map { id in
            let p = NSStatusBar.system.statusItem(withLength: 1)
            p.autosaveName = id
            p.button?.setAccessibilityIdentifier(id)
            return p
        }
        separator.isVisible = !store.compactBar
        for p in pushers { p.isVisible = false }
    }

    /// Comprueba que el empujador está justo a la izquierda de ┃ ([ocultos][empujador]┃[visibles]) y, si no
    /// (al crearse, macOS lo pone en el extremo izquierdo; o se ha arrastrado un icono entre ambos), lo coloca
    /// ahí con un ⌘ + arrastrar sintético. macOS recuerda la posición.
    private func arrangePusher(_ done: @escaping () -> Void) {
        guard AXIsProcessTrusted(), !collapsed else { done(); return }
        // Ponerlos y ensancharlos un momento para que se puedan agarrar con el arrastre.
        for p in pushers { p.isVisible = true; p.length = 8 }
        let finish = done
        let done: () -> Void = { [weak self] in
            if let self, !self.collapsed { for p in self.pushers { p.length = 1; p.isVisible = false } }
            finish()
        }
        let me = AppRef(pid: getpid(), bundleID: Bundle.main.bundleIdentifier ?? "local.repisa", name: "Repisa")
        let ids = Self.pusherIDs
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.25) {
            func frames() -> (sep: CGRect?, pushers: [CGRect?]) {
                let own = Scanner.items(of: me)
                return (own.first { $0.key.hasSuffix("|repisa.separator") }?.frame,
                        ids.map { id in own.first { $0.key.hasSuffix("|\(id)") }?.frame })
            }
            // Contiguos y pegados a la izquierda de ┃: entre cada par solo cabe el margen entre iconos.
            func gapOK(_ right: CGRect, _ left: CGRect) -> Bool { (-3...20).contains(right.minX - left.maxX) }
            func arranged(_ sep: CGRect?, _ ps: [CGRect?]) -> Bool {
                guard let sep else { return false }
                let found = ps.compactMap { $0 }
                guard found.count == ps.count else { return false }
                var right = sep
                for p in found.sorted(by: { $0.minX > $1.minX }) {
                    guard gapOK(right, p) else { return false }
                    right = p
                }
                return true
            }
            var (sep, ps) = frames()
            if !arranged(sep, ps), let s0 = sep {
                // Cada uno se suelta sobre la mitad izquierda de ┃: queda justo delante; los anteriores, a su izquierda.
                for p in ps.compactMap({ $0 }) {
                    let (pW, sW, _) = AppController.onWidestDisplay(p, s0)
                    Scanner.commandDrag(from: CGPoint(x: pW.midX, y: pW.midY), to: CGPoint(x: sW.minX + 2, y: sW.midY))
                    usleep(450_000)
                }
                (sep, ps) = frames()
            }
            let ok = arranged(sep, ps)
            DispatchQueue.main.async {
                if ok { log.debug("empujadores en su sitio") }
                else { log.error("empujadores sin colocar (macOS aún no los muestra)") }
                done()
            }
        }
    }

    private static let mainIcon: NSImage? = {
        let img = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: "Repisa")
        img?.isTemplate = true
        return img
    }()

    /// Vuelve a crear los iconos propios (mismos nombres: macOS recuerda su posición). Sirve para sacarlos del
    /// menú « de una pantalla donde quedaron aparcados por crearse con la barra llena.
    private func recreateStatusItems() {
        let wasCollapsed = collapsed
        NSStatusBar.system.removeStatusItem(mainItem)
        NSStatusBar.system.removeStatusItem(separator)
        pushers.forEach { NSStatusBar.system.removeStatusItem($0) }
        setupStatusItems()
        registerShortcut(store.shortcut)
        collapsed = false
        if wasCollapsed { setCollapsed(true) }
        log.notice("iconos propios recreados")
    }

    /// Línea vertical fina (plantilla, se adapta al modo claro/oscuro).
    private static let separatorImage: NSImage = {
        let img = NSImage(size: NSSize(width: 6, height: 16), flipped: false) { r in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: 2, y: 1.5, width: 2, height: 13), xRadius: 1, yRadius: 1).fill()
            return true
        }
        img.isTemplate = true
        return img
    }()

    /// Ancho seguro del separador: por debajo de la mitad de la pantalla más estrecha.
    private var safeLength: CGFloat {
        let narrowest = NSScreen.screens.map(\.frame.width).min() ?? 1440
        return max(200, floor(narrowest / 2 - 64))
    }

    /// Si ni siquiera cabe un espaciador a la derecha del notch, el sistema ya oculta la cadena entera.
    /// Acortarlo en ese caso acercaría la flecha y el micrófono al notch.
    private var needsMenuFit: Bool {
        let length = safeLength
        return NSScreen.screens.contains { screen in
            (screen.auxiliaryTopRightArea?.width ?? screen.frame.width) > length
        }
    }

    private static var usesCompactBar: Bool {
        guard #available(macOS 27.0, *) else { return false }
        return NSScreen.screens.contains { screen in
            guard let id = screen.displayID else { return false }
            return CGDisplayIsBuiltin(id) == 0
        }
    }

    private var animationGeneration = 0

    /// Ocultar (huecos anchos) o desplegar. El cambio de ancho se hace poco a poco (~0,35 s, con suavizado):
    /// en los monitores, macOS desliza los iconos; en el portátil, que no tiene sitio para deslizarlos (salen del
    /// menú «), van apareciendo y desplazándose a medida que se libera espacio, en lugar de saltar de golpe.
    private func setCollapsed(_ value: Bool, animated: Bool = true) {
        guard !store.compactBar else { return }
        collapsed = value
        if value { store.freshKeys.subtract(store.hiddenKeys) }
        fitGeneration += 1
        animationGeneration += 1
        let generation = animationGeneration
        // Al ocultar, los anchos que llenaban el hueco la última vez (si no, el máximo): así no hace falta poder
        // medir para que quede bien.
        var targets = Array(repeating: safeLength, count: 1 + pushers.count)
        if value, needsMenuFit, let cache = validFitCache() {
            targets = estimate(from: cache, for: FitMeasure(menu: cache.menu, visible: cache.visible, gap: fitGap))
        }
        let start = separator.length
        let pusherStarts = pushers.map { $0.isVisible ? $0.length : 1 }
        let to: CGFloat = value ? targets[0] : 14
        separator.button?.image = value ? nil : Self.separatorImage
        // Mientras ocupan el hueco no responden: el espacio vacío de la barra no es un botón.
        separator.button?.isEnabled = !value
        for p in pushers { p.button?.isEnabled = !value }
        if value { for p in pushers { p.isVisible = true; if p.length < 2 { p.length = 1 } } }

        func apply(_ f: CGFloat) {
            separator.length = start + (to - start) * f
            for (i, (p, length)) in zip(pushers, pusherStarts).enumerated() where p.isVisible {
                p.length = length + ((value ? targets[i + 1] : 1) - length) * f
            }
        }
        func finish() {
            separator.length = to
            // Desplegada la barra, los empujadores se quitan (aunque midan 1 pt, macOS añade su margen: ~30 pt
            // de hueco). Al volver a ponerlos, macOS los recuerda en su sitio.
            for (i, p) in pushers.enumerated() {
                if value { p.length = targets[i + 1] } else { p.length = 1; p.isVisible = false }
            }
            if value { scheduleFit() }
        }
        let steps = 12, duration = 0.35
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, abs(to - start) > 40 else { finish(); log.debug("iconos ocultos: \(value ? "sí" : "no", privacy: .public)"); return }
        for i in 1...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + duration * Double(i) / Double(steps)) { [weak self] in
                guard let self, self.animationGeneration == generation else { return }
                let t = Double(i) / Double(steps)
                let eased = CGFloat(1 - pow(1 - t, 3))          // rápido al principio, suave al final
                if i == steps { finish() } else { apply(eased) }
            }
        }
        log.debug("iconos ocultos: \(value ? "sí" : "no", privacy: .public)")
    }

    // MARK: Ajuste del hueco en las pantallas anchas

    private var fitGeneration = 0

    /// Medida de la barra: hasta dónde llegan los menús (o el notch) y cuánto ocupan los iconos visibles, ambos en
    /// pt desde el borde izquierdo y el derecho de la pantalla. Es igual en todas las pantallas del mismo ancho.
    private struct FitMeasure { var menu: CGFloat; var visible: CGFloat?; var gap: CGFloat }
    private enum FitResult {
        case none                                  // no se puede medir
        case done(FitMeasure)                      // medido en una pantalla ancha: ya está bien
        case apply([CGFloat], FitMeasure)          // medido en una pantalla ancha: nuevos anchos
        case narrow(FitMeasure)                    // AX da la barra de una pantalla más estrecha
    }

    /// Anchos que llenaban el hueco, con la medida que había entonces. Se guarda entre sesiones.
    private struct FitCache: Codable {
        var lengths: [CGFloat]
        var menu: CGFloat
        var visible: CGFloat
        var gap: CGFloat
        var screens: String
        var maxLength: CGFloat
    }

    private var screensSignature: String {
        NSScreen.screens.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" }.sorted().joined(separator: ",")
    }

    private func validFitCache() -> FitCache? {
        let defaults = UserDefaults.standard
        let signature = screensSignature
        // La versión anterior guardaba únicamente la última configuración.
        guard let data = defaults.data(forKey: "fitCache." + signature) ?? defaults.data(forKey: "fitCache"),
              let cache = try? JSONDecoder().decode(FitCache.self, from: data),
              cache.screens == signature, cache.maxLength == safeLength,
              cache.lengths.count == 1 + pushers.count else { return nil }
        return cache
    }

    private func saveFitCache(_ lengths: [CGFloat], _ m: FitMeasure) {
        guard let visible = m.visible ?? validFitCache()?.visible else { return }
        let cache = FitCache(lengths: lengths, menu: m.menu, visible: visible, gap: m.gap,
                             screens: screensSignature, maxLength: safeLength)
        if let data = try? JSONEncoder().encode(cache) { UserDefaults.standard.set(data, forKey: "fitCache." + cache.screens) }
    }

    /// Con todo a ~790 pt, en un monitor de 2560 pt solo cabe uno de los elementos en blanco: el siguiente se va al
    /// menú « y macOS dibuja la flecha « (y el indicador del micrófono, si está en uso) justo donde acaba el último
    /// que cabe, en mitad de la barra. Aquí se ajusta su ancho para que lleguen justo hasta los menús más largos de
    /// las pantallas anchas (en macOS 27 cada pantalla muestra los menús de su propia app): así no queda sitio en
    /// medio ni para la flecha ni para un icono oculto. En las pantallas más estrechas la cadena es aún más larga que
    /// el hueco, así que todo sigue en el «.
    ///
    /// AX da las posiciones de la barra de la pantalla de la app activa. Si es una más estrecha (el portátil), no se
    /// ve qué cabe en las anchas: se corrigen por cálculo los anchos que funcionaron la última vez, según cuánto
    /// hayan cambiado los menús y los iconos visibles.
    private func scheduleFit(after delay: TimeInterval = 0.3) {
        fitGeneration += 1
        guard needsMenuFit else { return }
        let generation = fitGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.fitBlanks(pass: 0, generation: generation)
        }
    }

    private func fitBlanks(pass: Int, generation: Int) {
        guard collapsed, store.hiding, fitGeneration == generation, AXIsProcessTrusted() else { return }
        let owner = AppRef(pid: getpid(), bundleID: Bundle.main.bundleIdentifier ?? "local.repisa", name: "Repisa")
        let apps = runningApps()
        let ids = ["repisa.separator"] + Self.pusherIDs
        let lengths = [separator.length] + pushers.map(\.length)
        let maxLength = safeLength
        let gap = fitGap
        // En una pantalla con notch, el hueco útil empieza a su derecha.
        let notch = NSScreen.screens.max { $0.frame.width < $1.frame.width }.flatMap { screen in
            screen.auxiliaryTopRightArea.map { $0.minX - screen.frame.minX }
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Self.fitPlan(owner: owner, apps: apps, ids: ids, lengths: lengths,
                                      maxLength: maxLength, notchEnd: notch, gap: gap)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.collapsed, self.fitGeneration == generation else { return }
                switch result {
                case .none:
                    return
                case .done(let m):
                    self.saveFitCache(lengths, m)
                case .narrow(let m):
                    guard let cache = self.validFitCache() else { return }
                    let plan = self.estimate(from: cache, for: m)
                    guard plan != lengths else { return }
                    log.debug("ajuste del hueco (calculado): \(plan.map { Int($0) }, privacy: .public)")
                    self.setBlankLengths(plan)
                    self.saveFitCache(plan, m)
                case .apply(let plan, let m):
                    log.debug("ajuste del hueco \(pass): \(plan.map { Int($0) }, privacy: .public)")
                    self.setBlankLengths(plan)
                    self.saveFitCache(plan, m)
                    // Comprobar el resultado cuando macOS haya recolocado la barra.
                    guard pass < 4 else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                        self?.fitBlanks(pass: pass + 1, generation: generation)
                    }
                }
            }
        }
    }

    private func setBlankLengths(_ lengths: [CGFloat]) {
        separator.length = lengths[0]
        for (p, length) in zip(pushers, lengths.dropFirst()) { p.length = length }
    }

    /// Sin poder ver las pantallas anchas: el elemento que se ajustó (el que no está al máximo) cambia lo mismo
    /// que el hueco que tiene que llenar.
    private func estimate(from cache: FitCache, for m: FitMeasure) -> [CGFloat] {
        let change = (cache.menu - m.menu) + (cache.visible - (m.visible ?? cache.visible)) + (cache.gap - m.gap)
        let fillers = cache.lengths.indices.filter { cache.lengths[$0] < cache.maxLength - 0.5 }
        guard !fillers.isEmpty else { return cache.lengths }
        var out = cache.lengths
        for i in fillers { out[i] = min(cache.maxLength, max(24, floor(cache.lengths[i] + change))) }
        return out
    }

    nonisolated private static func fitPlan(owner: AppRef, apps: [AppRef], ids: [String], lengths: [CGFloat],
                                               maxLength: CGFloat, notchEnd: CGFloat?, gap: CGFloat) -> FitResult {
        let spacing: CGFloat = 14    // separación entre elementos de la barra
        let padding: CGFloat = 2     // macOS dibuja cada elemento 2 pt más ancho que su `length`
        guard let widest = widestDisplay(), let menuOffset = Scanner.menuEnd(minScreenWidth: widest.width - 1)
        else { return .none }
        let menu = max(menuOffset, notchEnd ?? 0)
        let own = Scanner.items(of: owner)
        // ¿De qué pantalla son estas posiciones? (La de la app activa.)
        guard let main = own.first(where: { $0.key.hasSuffix("|repisa.main") }), main.frame.width > 0,
              let reported = displays().first(where: { $0.contains(CGPoint(x: main.frame.midX, y: main.frame.midY)) })
        else { return .none }
        func on(_ r: CGRect) -> Bool { r.width > 0 && reported.contains(CGPoint(x: r.midX, y: r.midY)) }

        // Iconos visibles: los que quedan a la derecha de la flecha « y de los elementos en blanco que se dibujan.
        let rawBlanks = ids.map { id in own.first { $0.key.hasSuffix("|\(id)") }?.frame }
        let rawChevron = Scanner.overflowIndicator().flatMap { on($0) ? $0 : nil }
        let liveBlanks = rawBlanks.compactMap { $0 }.filter { on($0) && $0.minX >= (rawChevron?.maxX ?? reported.minX) }
        let boundary = max(rawChevron?.maxX ?? reported.minX, liveBlanks.map(\.maxX).max() ?? reported.minX)
        let lefts = (Scanner.scan(apps) + [main]).map(\.frame).filter { on($0) && $0.minX >= boundary }.map(\.minX)
        let measure = FitMeasure(menu: menu, visible: lefts.min().map { reported.maxX - $0 }, gap: gap)

        guard reported.width >= widest.width - 1 else { return .narrow(measure) }
        let menusEnd = widest.minX + menu
        let frames = rawBlanks.map { $0.map { onWidestDisplay($0, $0).0 } }
        let chevron = rawChevron.map { onWidestDisplay($0, $0).0 }
        // Cabe si se dibuja en la pantalla ancha, entre los menús y los iconos visibles. AX sigue dando
        // posiciones (a la izquierda de «) a los elementos que macOS ha mandado al menú.
        let fitted = frames.map { f -> Bool in
            guard let f, f.width > 0 else { return false }
            return f.minX >= menusEnd && f.maxX <= widest.maxX + 1 && (chevron.map { f.minX >= $0.maxX } ?? true)
        }
        var out = lengths
        if fitted[0], let sep = frames[0] {
            // El separador ya cabe: si sobra sitio tras los menús, crecer; si falta (más margen que antes), encoger.
            var extra = floor(sep.minX - menusEnd - gap)
            guard abs(extra) > 8 else { return .done(measure) }
            if extra < 0 {
                out[0] = max(24, out[0] + extra)
                return out == lengths ? .done(measure) : .apply(out, measure)
            }
            for i in out.indices where i == 0 || fitted[i] {
                let add = min(extra, maxLength - out[i])
                if add > 0 { out[i] += add; extra -= add }
                if extra <= 0 { break }
            }
        } else {
            // El primero que no cabe es el separador o un empujador entre él y los visibles: ajustar los que no
            // caben para que el siguiente llene el hueco. Los demás quedan igual de anchos, así que no caben.
            guard let anchor = zip(frames, fitted).compactMap({ $1 ? $0?.minX : nil }).min()
                    ?? lefts.min().map({ onWidestDisplay(CGRect(x: $0, y: reported.minY, width: 1, height: 1),
                                                         CGRect(x: $0, y: reported.minY, width: 1, height: 1)).0.minX })
            else { return .done(measure) }
            let length = min(maxLength, floor(anchor - spacing - padding - menusEnd - gap))
            guard length >= 24 else { return .done(measure) }
            for i in out.indices where !fitted[i] { out[i] = length }
        }
        return out == lengths ? .done(measure) : .apply(out, measure)
    }

    nonisolated private static func displays() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
    }

    nonisolated private static func widestDisplay() -> CGRect? {
        displays().max { $0.width < $1.width }
    }

    /// Hueco que se deja tras los menús más largos. El indicador del micrófono y la flecha « se dibujan pegados a la
    /// izquierda de lo último que cabe, si tienen sitio. Medido en macOS 27 (2 monitores de 2560 pt):
    /// · Sin micrófono: con 24 pt no cabe nada (macOS exige ≥ ~15 tras los menús; un icono, ≥ ~41).
    /// · Con micrófono: con ~105 pt su cápsula no cabe, empuja el separador al « y sale en medio con la flecha. Con
    ///   más sitio se coloca junto a los menús; en algunas pantallas macOS añade la flecha a su lado (en una la puso
    ///   con cualquier hueco en que cupiera la cápsula; en otra, solo con mucho sitio). Eso no se puede controlar.
    private var fitGap: CGFloat { mic?.active == true ? 130 : 24 }

    private var mic: MicMonitor?

    /// Al encenderse o apagarse el micrófono cambia el sitio necesario: se corrige al momento por cálculo (para que
    /// no salte al centro) y luego se comprueba midiendo, si se puede.
    private func micChanged() {
        guard collapsed, store.hiding, needsMenuFit else { return }
        if let cache = validFitCache() {
            let m = FitMeasure(menu: cache.menu, visible: cache.visible, gap: fitGap)
            let plan = estimate(from: cache, for: m)
            log.debug("micrófono \(self.mic?.active == true ? "en uso" : "libre", privacy: .public): \(plan.map { Int($0) }, privacy: .public)")
            setBlankLengths(plan)
            saveFitCache(plan, m)
        }
        scheduleFit(after: 0.4)
    }

    @objc private func appActivated() {
        // Cada app tiene menús de distinta longitud: el hueco cambia.
        if collapsed && store.hiding { scheduleFit(after: 0.15) }
    }

    private var pendingScan: Task<Void, Never>?

    /// Con el panel abierto, una app que se abre o se cierra cambia lo que hay en la barra. Se espera un momento a
    /// que ponga su icono, y no se interfiere con un movimiento o una apertura en curso.
    @objc private func appsChanged() {
        guard panelOpen else { return }
        pendingScan?.cancel()
        pendingScan = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, self.panelOpen, !self.movingIcon,
                  self.store.transfer == nil, self.openingItem == nil else { return }
            self.scan()
        }
    }

    private func quitApp(_ item: BarItem) {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: item.bundleID) where !app.terminate() {
            store.message = "\(item.appName) no se ha podido cerrar."
        }
    }

    private func reveal(_ item: BarItem) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundleID) else {
            store.message = "No se encuentra \(item.appName)."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        closePanel()
    }

    @objc private func mainClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        // El evento reenviado por la barra puede perder los modificadores físicos.
        let modifiers = (event?.modifierFlags ?? []).union(NSEvent.modifierFlags)
        if event?.type == .rightMouseUp || modifiers.contains(.control) {
            cancelOpening()
            closePanel()
            syncBar()
            showQuickMenu()
        } else if modifiers.contains(.option) {
            if store.compactBar {
                togglePanel()
            } else if store.hiding {
                cancelOpening()
                setCollapsed(!collapsed)
            } // ⌥-clic: mostrar u ocultar un momento
        } else {
            togglePanel()
        }
    }

    @objc private func separatorClicked() { setHiding(!store.hiding) }

    private func showQuickMenu() {
        let menu = NSMenu()
        func item(_ title: String, _ action: Selector, on: Bool = false) {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
            it.target = self
            it.state = on ? .on : .off
            menu.addItem(it)
        }
        item("Abrir Repisa", #selector(togglePanelAction))
        if store.compactBar {
            item("Visibilidad de las apps en la barra…", #selector(openMenuBarSettings))
        } else {
            item("Ocultar iconos a la izquierda de ┃", #selector(toggleHidingAction), on: store.hiding)
        }
        item("Abrir al iniciar sesión", #selector(toggleLoginAction), on: LoginItem.isEnabled)
        menu.addItem(.separator())
        item("Salir", #selector(quitAction))
        let point = NSEvent.mouseLocation
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate()
        DispatchQueue.main.async {
            // El agente de la barra puede conservar el foco de teclado al hacer clic derecho.
            // Durante ese menú también atendemos Escape si macOS lo entrega a otra aplicación.
            let escape = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
                if event.keyCode == UInt16(kVK_Escape) { menu.cancelTracking() }
            }
            defer { if let escape { NSEvent.removeMonitor(escape) } }
            menu.popUp(positioning: nil, at: NSPoint(x: point.x - 8, y: point.y - 14), in: nil)
            if !self.panelOpen, NSApp.isActive, previous?.processIdentifier != getpid() { previous?.activate() }
        }
    }

    @objc private func togglePanelAction() { togglePanel() }
    @objc private func openMenuBarSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension"),
              NSWorkspace.shared.open(url) else {
            showPanel()
            store.message = "Abre Ajustes del Sistema → Barra de menús para elegir las aplicaciones visibles."
            return
        }
        closePanel()
    }

    @objc private func toggleHidingAction() { setHiding(!store.hiding) }
    @objc private func toggleLoginAction() { LoginItem.set(!LoginItem.isEnabled) }
    @objc private func quitAction() { NSApp.terminate(nil) }

    private func setHiding(_ on: Bool) {
        store.hiding = on
        if on && !collapsed { scan { [weak self] in self?.syncBar() } }
        else if panelOpen { refreshPanelReadings() }
        else { syncBar() }
    }

    private var requiresExpandedBar: Bool {
        revealingMenu || movingIcon || (panelOpen && (store.managing || (store.screenAccess && store.liveHidden)))
    }

    private func syncBar() {
        guard !store.compactBar else { return }
        if !store.hiding || requiresExpandedBar {
            if collapsed { setCollapsed(false) }
            panelExpanded = store.hiding && requiresExpandedBar
        } else if !collapsed {
            panelExpanded = false
            setCollapsed(true)
        }
    }

    // MARK: Escaneo

    private func runningApps() -> [AppRef] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.processIdentifier != getpid(), app.activationPolicy != .prohibited,
                  app.bundleURL?.pathExtension.lowercased() == "app",
                  let bid = app.bundleIdentifier, !Scanner.systemBundles.contains(bid) else { return nil }
            let name = (app.localizedName ?? bid).trimmingCharacters(
                in: .controlCharacters.union(.init(charactersIn: "\u{200E}")))
            return AppRef(pid: app.processIdentifier, bundleID: bid, name: name)
        }
    }

    /// Los procesos auxiliares no se ofrecen para añadirlos sin un icono propio.
    private func candidateApps() -> [AppRef] {
        runningApps().filter { app in
            let lower = (app.bundleID + " " + app.name).lowercased()
            return !app.bundleID.hasPrefix("com.apple.") &&
                !["helper", "agent", "agente", "renderer", "crashpad"].contains(where: lower.contains)
        }
    }

    /// Añadir una app que ahora no muestra icono: se guarda en el grupo y se reabre la app para que lo muestre
    /// (muchas apps de barra, como Esquinas, vuelven a mostrar su icono al reabrirlas).
    private func addApp(_ bundle: String, name: String, to shelf: UUID) {
        store.addApp(bundle, name: name, to: shelf)
        reopen(bundle, activate: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in self?.scan() }
    }

    private func reopen(_ bundle: String, activate: Bool) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activate
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            if let error { log.error("no se pudo reabrir \(bundle, privacy: .public): \(error.localizedDescription, privacy: .public)") }
        }
        log.notice("reabrir \(bundle, privacy: .public) para que muestre su icono")
    }

    private var runningBundles: Set<String> {
        Set(runningApps().map(\.bundleID))
    }

    /// Consulta las posiciones disponibles sin desplegar la barra para un escaneo.
    private func scan(completion: (() -> Void)? = nil) {
        store.trusted = AXIsProcessTrusted()
        guard store.trusted else { scannedSeparator = nil; completion?(); return }
        if let completion { scanCompletions.append(completion) }
        scanNumber += 1
        let number = scanNumber
        let initiallyExpanded = !collapsed && !store.compactBar
        let owner = AppRef(pid: getpid(), bundleID: Bundle.main.bundleIdentifier ?? "local.repisa", name: "Repisa")
        store.scanning = true
        let apps = runningApps()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Scanner.scan(apps)
            let separator = initiallyExpanded ? Self.separatorBounds(owner) : nil
            DispatchQueue.main.async {
                guard self.scanNumber == number else { return }
                self.scannedSeparator = self.collapsed ? nil : separator
                let hidden = self.scannedSeparator.map { sep in
                    Set(result.compactMap { item -> String? in
                        let (frame, divider, _) = Self.onWidestDisplay(item.frame, sep)
                        return frame.width > 0 && frame.maxX <= divider.minX + 1 ? item.key : nil
                    })
                }
                if self.store.compactBar {
                    self.store.update(with: result.filter { $0.frame.width > 0 && $0.frame.height > 0 }, hidden: [])
                } else {
                    self.store.update(with: result, hidden: hidden)
                }
                self.store.scanning = false
                let completions = self.scanCompletions
                self.scanCompletions.removeAll()
                completions.forEach { $0() }
            }
        }
    }

    @objc private func screensChanged() {
        mirror.invalidate()
        let compact = Self.usesCompactBar
        if compact != store.compactBar {
            animationGeneration += 1
            fitGeneration += 1
            store.compactBar = compact
            cancelMove()
            movingIcon = false
            store.transfer = nil
            store.managing = false
            panelExpanded = false
            collapsed = false
            separator.isVisible = !compact
            separator.length = 14
            separator.button?.image = Self.separatorImage
            separator.button?.isEnabled = true
            for p in pushers { p.isVisible = false; p.length = 1 }
            store.hiddenKeys = []
            scannedSeparator = nil
            syncBar()
            if panelOpen { refreshPanelReadings() } else { scan() }
        } else if collapsed {
            setCollapsed(true, animated: false)
        }
        if panelOpen { updateResultsLimit(); anchorPanel() }
    }

    // MARK: Abrir un icono

    private func cancelPendingClick() {
        pendingClick?.cancel()
        pendingClick = nil
        pendingPoint = nil
        store.pendingMenuKey = nil
    }

    private func menuURL(for appURL: URL?) -> URL? {
        guard let appURL, let address = Bundle(url: appURL)?.object(forInfoDictionaryKey: "RepisaMenuURL") as? String else { return nil }
        return URL(string: address)
    }

    /// Un menú que aparece bajo el puntero recibiría la segunda pulsación del doble clic.
    /// Conserva la ficha como destino hasta soltar el segundo clic o vencer el intervalo del sistema.
    private func openFromTile(_ item: BarItem) {
        guard panelOpen, !movingIcon else { return }
        let secondClick = store.pendingMenuKey == item.key
        cancelPendingClick()
        guard !secondClick, menuURL(for: NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundleID)) != nil else {
            open(item)
            return
        }
        store.pendingMenuKey = item.key
        pendingPoint = NSEvent.mouseLocation
        pendingClick = Task {
            do {
                try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
                while NSEvent.pressedMouseButtons & 1 != 0 {
                    try await Task.sleep(for: .milliseconds(20))
                }
            } catch { return }
            guard panelOpen, store.pendingMenuKey == item.key else { return }
            open(item)
        }
    }

    private func cancelOpening() {
        cancelPendingClick()
        openingItem?.cancel()
        openingItem = nil
        openedAppPID = nil
        rehideTimer?.invalidate()
        rehideTimer = nil
        revealingMenu = false
    }

    private func open(_ item: BarItem) {
        guard panelOpen, !movingIcon else { return }
        cancelOpening()
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: item.bundleID).first
        guard let url = running?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundleID) else {
            store.message = "No se encuentra \(item.appName)."
            return
        }
        // Algunas apps de barra pueden presentar su menú incluso cuando macOS retira su icono de AX.
        let menuURL = menuURL(for: url)
        let placeholder = Store.isAppKey(item.key)
        revealingMenu = menuURL == nil && panelExpanded && store.hiding
        openedAppPID = running?.processIdentifier
        store.message = nil
        openingItem = Task {
            defer { if !Task.isCancelled { openingItem = nil } }
            do {
                try Task.checkCancellation()
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                if let menuURL {
                    let app = try await NSWorkspace.shared.open([menuURL], withApplicationAt: url, configuration: config)
                    try Task.checkCancellation()
                    openedAppPID = app.processIdentifier
                    syncBar()
                } else {
                    let app: NSRunningApplication
                    if let running, !placeholder && !running.isTerminated {
                        app = running
                    } else {
                        app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
                    }
                    try Task.checkCancellation()
                    openedAppPID = app.processIdentifier
                    let ref = AppRef(pid: app.processIdentifier, bundleID: item.bundleID, name: item.appName)
                    var opened = try await pressItem(item.key, of: ref, attempts: placeholder ? 5 : 1)
                    if !opened && !placeholder && collapsed && (store.hiddenKeys.contains(item.key) || item.element == nil) {
                        revealingMenu = true
                        setCollapsed(false, animated: false)
                        try await Task.sleep(for: .milliseconds(300))
                        opened = try await pressItem(item.key, of: ref, attempts: 4)
                    }
                    if !opened && !placeholder {
                        // La app puede haber desactivado su icono. Reabrirla una sola vez permite que lo reponga.
                        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
                        try Task.checkCancellation()
                        opened = try await pressItem(item.key, of: ref, attempts: 5)
                    }
                    if opened && revealingMenu {
                        hideAgainWhenClosed(pid: app.processIdentifier)
                    } else {
                        revealingMenu = false
                        syncBar()
                        if !opened && !placeholder && app.activationPolicy != .regular &&
                            !(store.compactBar && Scanner.hasVisibleWindow(pid: app.processIdentifier)) {
                            store.message = "\(item.appName) no ofrece su menú en este momento."
                        }
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                openedAppPID = nil
                revealingMenu = false
                syncBar()
                store.message = "No se ha podido abrir \(item.appName)."
                log.error("abrir aplicación: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Espera al elemento exacto. Una sola pulsación AX por intento de apertura, sin clics en coordenadas antiguas.
    private func pressItem(_ key: String, of app: AppRef, attempts: Int) async throws -> Bool {
        for attempt in 0..<attempts {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(200)) }
            try Task.checkCancellation()
            let items = await Task.detached(priority: .userInitiated) { Scanner.items(of: app) }.value
            try Task.checkCancellation()
            let item = Store.isAppKey(key) ? items.first : items.first { $0.key == key }
            if let item, let element = item.element, !store.compactBar || (item.frame.width > 0 && item.frame.height > 0) {
                let pressed = await Task.detached(priority: .userInitiated) { Scanner.press(element) }.value
                try Task.checkCancellation()
                return pressed
            }
        }
        return false
    }

    /// Tras abrir un icono oculto, volver a ocultarlo cuando se cierre su menú.
    private func hideAgainWhenClosed(pid: pid_t) {
        rehideTimer?.invalidate()
        let start = Date()
        var quiet = 0
        rehideTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                quiet = Scanner.hasOpenPopup(pid: pid) ? 0 : quiet + 1
                let elapsed = Date().timeIntervalSince(start)
                if (elapsed > 1.2 && quiet >= 2) || elapsed > 90 {
                    timer.invalidate()
                    self.revealingMenu = false
                    self.syncBar()
                }
            }
        }
    }

    // MARK: Gestionar iconos (mover entre la barra y la repisa)

    nonisolated private static func separatorBounds(_ owner: AppRef) -> CGRect? {
        Scanner.items(of: owner).first { $0.key.hasSuffix("|repisa.separator") }?.frame
    }

    private func setManaging(_ on: Bool) {
        if on && store.compactBar { openMenuBarSettings(); return }
        if on { store.enter() } else { cancelMove(); store.goBack(); syncBar(); return }
        // Con todo desplegado se ve qué iconos hay a cada lado del separador.
        if collapsed { setCollapsed(false, animated: false) }
        panelExpanded = store.hiding
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.scan() }
    }

    private func move(_ item: BarItem, toShelf: Bool) {
        guard !store.compactBar, store.transfer == nil else { return }
        store.transfer = Store.Transfer(key: item.key, wasInShelf: store.inShelf(item))
        movingIcon = true
        store.message = nil
        if collapsed { setCollapsed(false, animated: false); panelExpanded = true }
        let key = item.key
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: item.bundleID).first else {
            return moveFailed("La aplicación ya está cerrada")
        }
        let ref = AppRef(pid: app.processIdentifier, bundleID: item.bundleID, name: item.appName)
        let owner = AppRef(pid: getpid(), bundleID: Bundle.main.bundleIdentifier ?? "local.repisa", name: "Repisa")
        Task {
            let error = await Task.detached(priority: .userInitiated) {
                Self.transfer(key, of: ref, owner: owner, toShelf: toShelf)
            }.value
            guard !self.store.compactBar, self.store.transfer?.key == key else { return }
            self.scan {
                guard !self.store.compactBar, self.store.transfer?.key == key else { return }
                let confirmed = self.scannedSeparator != nil && self.store.items.contains {
                    $0.key == key && $0.frame.width > 0 && self.store.hiddenKeys.contains(key) == toShelf
                }
                guard confirmed else {
                    // En macOS 27 la barra ignora el ⌘-arrastre sintético, pero sigue aceptando el del usuario.
                    if error == nil || error == Self.notMoved {
                        return self.awaitManualMove(item, of: ref, owner: owner, toShelf: toShelf)
                    }
                    return self.moveFailed(error ?? Self.notMoved)
                }
                self.finishMove(toShelf: toShelf)
            }
        }
    }

    private func finishMove(toShelf: Bool) {
        withAnimation(store.motion) { store.transfer = nil }
        store.guidance = nil
        movingIcon = false
        if toShelf { store.hiding = true }
        syncBar()
    }

    nonisolated private static let notMoved = "macOS no ha movido el icono. Prueba con ⌘ y arrastrar."
    private var manualMove: Timer?
    private var manualChecking = false

    /// Guía un ⌘-arrastre a mano: la barra sigue desplegada y el panel abierto, y en cuanto el icono cruza ┃
    /// se da el movimiento por hecho.
    private func awaitManualMove(_ item: BarItem, of app: AppRef, owner: AppRef, toShelf: Bool) {
        let key = item.key
        store.guidance = "macOS no deja que Repisa mueva «\(item.label)». Mantén ⌘ y arrástralo en la barra "
            + "a la \(toShelf ? "izquierda" : "derecha") de la línea ┃."
        log.notice("mover \(key, privacy: .public): esperando ⌘-arrastre a mano")
        let start = Date()
        manualMove?.invalidate()
        manualChecking = false
        manualMove = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.manualMove === timer, !self.manualChecking else { return }
                guard Date().timeIntervalSince(start) < 120 else {
                    self.stopManualMove()
                    self.moveFailed("No se ha movido «\(item.label)». Vuelve a intentarlo cuando quieras.")
                    return
                }
                self.manualChecking = true
                Task { @MainActor in
                    let side = await Task.detached(priority: .utility) {
                        Self.side(of: key, app: app, owner: owner)
                    }.value
                    self.manualChecking = false
                    guard self.manualMove === timer, side == toShelf else { return }
                    self.stopManualMove()
                    self.scan { self.finishMove(toShelf: toShelf) }
                }
            }
        }
    }

    private func stopManualMove() {
        manualMove?.invalidate()
        manualMove = nil
        manualChecking = false
        store.guidance = nil
    }

    /// Cancelar la espera de un ⌘-arrastre a mano (botón, Escape o cerrar el panel).
    private func cancelMove() {
        guard manualMove != nil else { return }
        stopManualMove()
        movingIcon = false
        store.transfer = nil
        syncBar()
    }

    /// ¿Está el icono a la izquierda de ┃ (en la repisa)? `nil` si no se puede saber ahora.
    nonisolated private static func side(of key: String, app: AppRef, owner: AppRef) -> Bool? {
        guard let separator = separatorBounds(owner),
              let source = Scanner.items(of: app).first(where: { $0.key == key })?.frame,
              source.width > 0 else { return nil }
        let (frame, divider, _) = onWidestDisplay(source, separator)
        if frame.maxX <= divider.minX + 1 { return true }
        if frame.minX >= divider.maxX - 1 { return false }
        return nil
    }

    /// El divisor puede moverse durante el gesto. Relee ambas posiciones antes de confirmar o reintentar.
    nonisolated private static func transfer(_ key: String, of app: AppRef, owner: AppRef, toShelf: Bool) -> String? {
        let menuExtent = Scanner.appMenuExtent()
        for attempt in 0...2 {
            Thread.sleep(forTimeInterval: attempt == 0 ? 0.3 : 0.45)
            guard let separator = separatorBounds(owner),
                  let source = Scanner.items(of: app).first(where: { $0.key == key })?.frame,
                  source.width > 0 else { return "El icono no está disponible en la barra." }
            let (frame, divider, screen) = onWidestDisplay(source, separator)
            guard screen.contains(CGPoint(x: frame.midX, y: frame.midY)),
                  frame.minX > screen.minX + menuExtent + 8, divider.minX > screen.minX + menuExtent + 8 else {
                return "No hay espacio para mover ese icono en la barra."
            }
            if toShelf ? frame.maxX <= divider.minX + 1 : frame.minX >= divider.maxX - 1 { return nil }
            guard attempt < 2 else { break }
            let x: CGFloat
            if attempt == 0 {
                x = toShelf ? divider.minX + 2 : divider.maxX - 2
            } else {
                // Un icono ancho necesita cruzar el centro de la ranura vecina para cambiar de lado.
                let offset = max(6, frame.width / 2)
                x = toShelf ? divider.minX - offset : divider.maxX + offset
            }
            let target = CGPoint(x: min(screen.maxX - 2, max(screen.minX + menuExtent + 8, x)), y: divider.midY)
            log.debug("arrastre \(attempt): origen \(frame.midX),\(frame.midY) destino \(target.x),\(target.y)")
            Scanner.commandDrag(from: CGPoint(x: frame.midX, y: frame.midY), to: target)
        }
        return notMoved
    }

    /// Traslada el icono y el separador a la barra de la pantalla más ancha (conservando la distancia al
    /// borde derecho, que es igual en todas). Devuelve ambos rectángulos y los límites de esa pantalla.
    nonisolated static func onWidestDisplay(_ item: CGRect, _ sep: CGRect) -> (CGRect, CGRect, CGRect) {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        let all = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
        func display(of r: CGRect) -> CGRect? { all.first { $0.contains(CGPoint(x: r.midX, y: r.midY)) } }
        guard let widest = all.max(by: { $0.width < $1.width }) else { return (item, sep, .zero) }
        func map(_ r: CGRect) -> CGRect {
            guard let from = display(of: r) else { return r }
            return CGRect(x: widest.maxX - (from.maxX - r.minX), y: widest.minY + (r.minY - from.minY),
                          width: r.width, height: r.height)
        }
        return (map(item), map(sep), widest)
    }

    private func moveFailed(_ text: String) {
        movingIcon = false
        store.transfer = nil
        syncBar()
        store.message = text
        log.error("mover: \(text, privacy: .public)")
    }

    // MARK: Panel

    private func togglePanel() {
        if panelOpen { closePanel() } else { showPanel() }
    }

    private func showPanel() {
        panelScreenID = Self.screenAtPointer?.displayID
        panelOpen = true
        session += 1
        cancelOpening()
        if panel == nil {
            let actions = ShelfActions(
                open: { [weak self] in self?.open($0) },
                openFromTile: { [weak self] in self?.openFromTile($0) },
                refresh: { [weak self] in self?.scan() },
                setHiding: { [weak self] in self?.setHiding($0) },
                setLiveHidden: { [weak self] on in
                    self?.store.liveHidden = on
                    self?.refreshPanelReadings()
                },
                requestAccess: {
                    AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                },
                requestScreenAccess: {
                    CGRequestScreenCaptureAccess()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                },
                loginEnabled: { LoginItem.isEnabled },
                setLogin: { [weak self] on in
                    if !LoginItem.set(on) { self?.store.message = "No se ha podido cambiar el inicio automático." }
                    self?.store.objectWillChange.send()
                },
                quit: { NSApp.terminate(nil) },
                runningBundles: { [weak self] in self?.runningBundles ?? [] },
                setManaging: { [weak self] in self?.setManaging($0) },
                move: { [weak self] item, toShelf in self?.move(item, toShelf: toShelf) },
                cancelMove: { [weak self] in self?.cancelMove() },
                runningApps: { [weak self] in self?.candidateApps() ?? [] },
                addApp: { [weak self] bundle, name, shelf in self?.addApp(bundle, name: name, to: shelf) },
                quitApp: { [weak self] in self?.quitApp($0) },
                reveal: { [weak self] in self?.reveal($0) },
                recordShortcut: { [weak self] in self?.recordShortcut($0) },
                resetShortcut: { [weak self] in self?.useShortcut(.standard) })
            let hc = NSHostingController(rootView: ShelfView(store: store, actions: actions))
            hc.sizingOptions = [.preferredContentSize]
            hc.view.wantsLayer = true
            hc.view.layer?.cornerRadius = ShelfView.cornerRadius
            hc.view.layer?.cornerCurve = .continuous
            hc.view.layer?.masksToBounds = true
            let p = ShelfPanel()
            p.alphaValue = 0
            p.contentViewController = hc
            NotificationCenter.default.addObserver(self, selector: #selector(panelResized),
                                                   name: NSWindow.didResizeNotification, object: p)
            panel = p
            hosting = hc
        }
        guard let panel, let hosting else { return }
        store.search = ""
        store.focusRequest += 1
        updateResultsLimit()
        panel.setContentSize(hosting.view.fittingSize)
        anchorPanel()
        panel.ignoresMouseEvents = false
        panel.makeKeyAndOrderFront(nil)
        fadePanel(panel, to: 1)
        installMonitors()
        store.screenAccess = CGPreflightScreenCaptureAccess()
        if !store.screenAccess { store.liveImages = [:] }
        let running = runningBundles
        store.liveImages = store.liveImages.filter { key, _ in
            store.known[key].map { running.contains($0.bundleID) } ?? false
        }
        refreshPanelReadings()
    }

    /// Lo que cabe bajo la barra sin que el panel se salga, descontando buscador, avisos y pie.
    private func updateResultsLimit() {
        let screen = NSScreen.screens.first { $0.displayID == panelScreenID } ?? NSScreen.main
        store.resultsLimit = min(640, max(280, (screen?.visibleFrame.height ?? 800) - 210))
    }

    private func refreshPanelReadings() {
        let opening = session
        let liveHidden = store.liveHidden
        let wasCollapsed = collapsed
        mirror.stop()
        store.freshKeys = []
        syncBar()
        DispatchQueue.main.asyncAfter(deadline: .now() + (wasCollapsed == collapsed ? 0 : 0.4)) { [weak self] in
            guard let self, self.panelOpen, self.session == opening, self.store.liveHidden == liveHidden else { return }
            self.scan {
                guard self.panelOpen, self.session == opening, self.store.liveHidden == liveHidden else { return }
                self.mirror.start(capturingBar: self.store.screenAccess)
            }
        }
    }

    private func closePanel() {
        guard let panel, panelOpen else { return }
        let shouldRehide = panelExpanded || revealingMenu
        cancelOpening()
        panelOpen = false
        panel.ignoresMouseEvents = true
        session += 1
        let closing = session
        mirror.stop()
        store.freshKeys = []
        removeMonitors()
        cancelMove()
        if shouldRehide && store.hiding && !movingIcon { syncBar() }
        panelExpanded = false
        fadePanel(panel, to: 0) { [weak self] in
            guard let self, !self.panelOpen, self.session == closing else { return }
            panel.orderOut(nil)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: panel)
            panel.contentViewController = nil
            self.panel = nil
            self.hosting = nil
            self.mirror.invalidate()
        }
        pendingScan?.cancel()
        store.managing = false
        store.addingTo = nil
        store.commitEditing()
        recordShortcut(false)
        store.message = nil
        store.insertion = nil
        store.dropShelf = nil
        store.draggedKey = nil
        store.dropTargetNew = false
        store.returnShelf = nil
    }

    /// Partir de la opacidad visible permite invertir un gesto en pleno fundido.
    private func fadePanel(_ panel: NSPanel, to target: CGFloat, completion: (() -> Void)? = nil) {
        fade?.invalidate()
        fade = nil
        let from = panel.alphaValue
        let duration = Double(abs(target - from)) * (target == 1 ? 0.14 : 0.10)
        guard duration > 0.01, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            panel.alphaValue = target
            completion?()
            return
        }
        let start = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { timer in
            MainActor.assumeIsolated {
                let t = min(1, (ProcessInfo.processInfo.systemUptime - start) / duration)
                panel.alphaValue = from + (target - from) * (1 - pow(1 - t, 2))
                if t >= 1 { timer.invalidate(); completion?() }
            }
        }
        fade = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Bajo el icono de Repisa, sin salirse de la pantalla.
    private func anchorPanel() {
        guard let panel, let button = mainItem.button, let bw = button.window else { return }
        guard let home = bw.screen,
              let screen = NSScreen.screens.first(where: { $0.displayID == panelScreenID }) ?? Self.screenAtPointer ?? NSScreen.main else { return }
        panelScreenID = screen.displayID
        let bounds = bw.convertToScreen(button.convert(button.bounds, to: nil))
        let centerX = screen.frame.maxX - (home.frame.maxX - bounds.midX)
        let vf = screen.visibleFrame
        let x = min(max(centerX - panel.frame.width / 2, vf.minX + 8), vf.maxX - panel.frame.width - 8)
        let barBottom = vf.maxY < screen.frame.maxY ? vf.maxY : screen.frame.maxY - (home.frame.maxY - bounds.minY)
        panel.setFrameTopLeftPoint(NSPoint(x: x, y: barBottom - 6))
        panel.invalidateShadow()
    }

    private static var screenAtPointer: NSScreen? {
        NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
    }

    @objc private func panelResized() { anchorPanel() }

    /// En las barras que dibuja macOS, el monitor global también recibe la pulsación del botón
    /// propio. El botón ya procesa ese gesto al soltar: cerrarlo aquí lo volvería a abrir.
    private func hitsStatusButton(_ point: NSPoint) -> Bool {
        guard let button = mainItem.button, let window = button.window, let home = window.screen else { return false }
        let bounds = window.convertToScreen(button.convert(button.bounds, to: nil))
        return NSScreen.screens.contains { screen in
            let replica = bounds.offsetBy(dx: screen.frame.maxX - home.frame.maxX,
                                          dy: screen.frame.maxY - home.frame.maxY)
            return replica.contains(point)
        }
    }

    private func installMonitors() {
        removeMonitors()
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, !self.movingIcon else { return }
                let screenTop = NSScreen.screens.first?.frame.maxY ?? 0
                let mouse = NSEvent.mouseLocation
                let location = event.cgEvent?.location ?? CGPoint(x: mouse.x, y: screenTop - mouse.y)
                let point = NSPoint(x: location.x, y: screenTop - location.y)
                guard !self.hitsStatusButton(point), self.panel?.frame.contains(point) != true else { return }
                if let pid = self.openedAppPID, Scanner.hasOpenPopup(pid: pid, at: location) { return }
                self.closePanel()
            }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel, .keyDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                if let self, let origin = self.pendingPoint {
                    let p = NSEvent.mouseLocation
                    if event.type != .leftMouseDown || hypot(p.x - origin.x, p.y - origin.y) > 5 {
                        self.cancelPendingClick()
                    }
                }
            }
            guard event.type == .keyDown else { return event }
            if MainActor.assumeIsolated({ self?.store.recordingShortcut == true }) {
                MainActor.assumeIsolated { self?.captureShortcut(event) }
                return nil
            }
            if event.keyCode == UInt16(kVK_Escape) {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.store.editing != nil { self.store.editing = nil; self.store.focusRequest += 1 }
                    else if self.store.managing { self.setManaging(false) }
                    else if self.store.addingTo != nil { self.store.goBack() }
                    else { self.closePanel() }
                }
                return nil
            }
            let handled = MainActor.assumeIsolated { self?.handleResultKey(event) == true }
            return handled ? nil : event
        }) { monitors.append(m) }
    }

    private func captureShortcut(_ event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) { recordShortcut(false); return }
        let shortcut = Shortcut.from(keyCode: Int(event.keyCode), flags: event.modifierFlags,
                                     characters: event.characters(byApplyingModifiers: []))
        if let shortcut { useShortcut(shortcut) } else { NSSound.beep() }
    }

    private func handleResultKey(_ event: NSEvent) -> Bool {
        guard panelOpen, event.window === panel, store.editing == nil,
              store.addingTo == nil, !store.managing,
              let editor = panel?.firstResponder as? NSTextView, editor.isFieldEditor,
              !editor.hasMarkedText() else { return false }
        let code = Int(event.keyCode)
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // ⌘Z devuelve lo último que se quitó, salvo que se esté escribiendo una búsqueda.
        if modifiers == .command, event.charactersIgnoringModifiers == "z", store.search.isEmpty, store.undo != nil {
            store.performUndo()
            return true
        }
        guard modifiers.isEmpty else { return false }
        let rows = store.rows(store.displayItems(runningBundles: runningBundles))
        switch code {
        case kVK_UpArrow: store.stepSelection(.up, in: rows)
        case kVK_DownArrow: store.stepSelection(.down, in: rows)
        case kVK_LeftArrow, kVK_RightArrow:
            // Mientras se escribe mueven el cursor del texto; con un icono elegido, la selección.
            guard store.search.isEmpty || store.keyboardKey != nil else { return false }
            store.stepSelection(code == kVK_RightArrow ? .right : .left, in: rows)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard let selected = store.selected(in: rows.flatMap { $0 }) else { return false }
            open(selected)
        default: return false
        }
        return true
    }

    private func removeMonitors() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let controller = AppController()
    app.delegate = controller
    app.setActivationPolicy(.accessory)
    app.run()
}

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
