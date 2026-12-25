// Lectura de los iconos de la barra de menús con la API de accesibilidad.
//
// En macOS 27 la barra es una sola ventana del sistema (MenuBarAgent): ya no hay una ventana por icono.
// Pero cada app sigue exponiendo sus iconos como «extras» de accesibilidad (AXMenuBarItem), con
// posición, una descripción (AXHelp/AXTitle) y la acción AXPress, que abre su menú real.

import AppKit
import ApplicationServices

/// Un icono de la barra de menús de otra app.
struct BarItem: Identifiable, @unchecked Sendable {
    let key: String          // identidad estable entre sesiones: bundle|etiqueta
    let pid: pid_t
    let bundleID: String
    let appName: String
    let label: String
    let frame: CGRect        // coordenadas globales con origen arriba-izquierda
    let element: AXUIElement?
    var singleMenuItem = false
    var id: String { key }
}

/// Datos de una app en ejecución que se pasan al escaneo en segundo plano.
struct AppRef: @unchecked Sendable {
    let pid: pid_t
    let bundleID: String
    let name: String
}

enum Scanner {
    /// Iconos del sistema: son contenedores sin acciones y siempre están visibles; no se gestionan.
    static let systemBundles: Set<String> = [
        "com.apple.MenuBarAgent", "com.apple.controlcenter", "com.apple.systemuiserver",
        "com.apple.Spotlight", "com.apple.TextInputMenuAgent", "com.apple.notificationcenterui",
    ]

    /// Escanea todas las apps en paralelo. Llamar fuera del hilo principal (AX bloquea).
    static func scan(_ apps: [AppRef]) -> [BarItem] {
        var results = [[BarItem]](repeating: [], count: apps.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: apps.count) { i in
            let found = items(of: apps[i])
            lock.lock(); results[i] = found; lock.unlock()
        }
        return results.flatMap { $0 }.sorted { $0.frame.minX < $1.frame.minX }
    }

    static func items(of app: AppRef) -> [BarItem] {
        let ax = AXUIElementCreateApplication(app.pid)
        AXUIElementSetMessagingTimeout(ax, 0.6)      // las apps Electron responden despacio
        guard let bar: AXUIElement = copy(ax, kAXExtrasMenuBarAttribute) else { return [] }
        let children: [AXUIElement] = copy(bar, kAXChildrenAttribute) ?? []
        var out: [BarItem] = []
        var seen: [String: Int] = [:]
        var identified: Set<String> = []
        for (index, el) in children.enumerated() {
            guard (copy(el, kAXRoleAttribute) as String?) == kAXMenuBarItemRole as String else { continue }
            var actions: CFArray?
            if AXUIElementCopyActionNames(el, &actions) == .success, let names = actions as? [String],
               !names.contains(kAXPressAction), !names.contains(kAXShowMenuAction) { continue }
            let help: String = copy(el, kAXHelpAttribute) ?? ""
            let title: String = copy(el, kAXTitleAttribute) ?? ""
            let desc: String = copy(el, kAXDescriptionAttribute) ?? ""
            let ident: String = copy(el, kAXIdentifierAttribute) ?? ""
            let raw = [ident, help, title, desc].first { !$0.isEmpty } ?? ""
            let label = cleanLabel([help, title, desc].first { !$0.isEmpty } ?? "", appName: app.name)
            var keyPart = raw.isEmpty ? "#\(index)" : raw
            if let n = seen[keyPart] { seen[keyPart] = n + 1; keyPart += "#\(n + 1)" } else { seen[keyPart] = 0 }
            let key = "\(app.bundleID)|\(keyPart)"
            if !ident.isEmpty { identified.insert(key) }
            out.append(BarItem(key: key, pid: app.pid, bundleID: app.bundleID,
                               appName: app.name, label: label, frame: frame(el), element: el))
        }
        // El estado del único icono puede cambiar sin que cambie el botón. Stats usa sus etiquetas
        // para identificar cada medidor aunque macOS solo deje visible uno.
        if out.count == 1, app.bundleID != StatsMetric.bundleID, let only = out.first {
            let key = identified.contains(only.key) ? only.key : "\(app.bundleID)|#0"
            out[0] = BarItem(key: key, pid: only.pid, bundleID: only.bundleID, appName: only.appName,
                             label: only.appName, frame: only.frame, element: only.element, singleMenuItem: true)
        }
        return out
    }

    /// «CPU: Mini» → «CPU». «Batería: Batería» → «Batería». Vacío → nombre de la app.
    static func cleanLabel(_ s: String, appName: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let colon = t.firstIndex(of: ":") { t = String(t[..<colon]) }
        return t.isEmpty ? appName : t
    }

    /// Abre el menú del icono. Si abre un menú, la app queda ocupada mostrándolo y AX responde «no se pudo
    /// completar»: eso también es éxito (simular además un clic lo volvería a cerrar).
    static func press(_ element: AXUIElement) -> Bool {
        let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        if result == .actionUnsupported {
            let menu = AXUIElementPerformAction(element, kAXShowMenuAction as CFString)
            return menu == .success || menu == .cannotComplete
        }
        return result == .success || result == .cannotComplete
    }

    /// Algunas apps de barra abren su ventana de ajustes al reabrirlas con el icono oculto.
    static func hasVisibleWindow(pid: pid_t) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == pid &&
            ($0[kCGWindowLayer as String] as? Int) == NSWindow.Level.normal.rawValue
        }
    }

    /// Hasta dónde llegan los menús de la app activa, medido desde el borde izquierdo de su pantalla.
    /// Los menús se alinean a la izquierda en todas las pantallas; un icono que caería encima de ellos
    /// no se está dibujando en esa pantalla (macOS lo ha mandado al menú «).
    static func appMenuExtent() -> CGFloat {
        guard let app = NSWorkspace.shared.frontmostApplication else { return 0 }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.3)
        guard let bar: AXUIElement = copy(ax, kAXMenuBarAttribute),
              let items: [AXUIElement] = copy(bar, kAXChildrenAttribute), let last = items.last else { return 0 }
        let f = frame(last), first = frame(items[0])
        return max(0, f.maxX - first.minX)
    }

    /// Hasta dónde llegan los menús en las pantallas de al menos `minScreenWidth` pt, medido desde su borde izquierdo
    /// (el más largo de todas). En macOS 27 cada pantalla muestra los menús de su propia app: la de la ventana de
    /// delante en esa pantalla (o la app activa, si es la suya). AX da los menús de cada app en su pantalla.
    static func menuEnd(minScreenWidth: CGFloat) -> CGFloat? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        let screens = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
        let wide = screens.filter { $0.width >= minScreenWidth }
        var pids = Set<pid_t>()
        if let front = NSWorkspace.shared.frontmostApplication { pids.insert(front.processIdentifier) }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for screen in wide {
            let front = windows.first { w in
                guard (w[kCGWindowLayer as String] as? Int) == 0,
                      let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
                let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
                return r.width > 100 && r.height > 100 && screen.contains(CGPoint(x: r.midX, y: r.midY))
            }
            if let pid = front?[kCGWindowOwnerPID as String] as? pid_t { pids.insert(pid) }
        }
        var end: CGFloat?
        for pid in pids {
            let ax = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(ax, 0.3)
            guard let bar: AXUIElement = copy(ax, kAXMenuBarAttribute),
                  let items: [AXUIElement] = copy(bar, kAXChildrenAttribute), let last = items.last else { continue }
            let f = frame(last)
            guard f.width > 0, let screen = wide.first(where: { $0.contains(CGPoint(x: f.midX, y: f.midY)) }) else { continue }
            end = max(end ?? 0, f.maxX - screen.minX)
        }
        return end
    }

    /// La flecha « del menú de desbordamiento de macOS 27, si se está dibujando.
    static func overflowIndicator() -> CGRect? {
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first
        else { return nil }
        let ax = AXUIElementCreateApplication(agent.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.3)
        guard let bar: AXUIElement = copy(ax, kAXExtrasMenuBarAttribute) else { return nil }
        let children: [AXUIElement] = copy(bar, kAXChildrenAttribute) ?? []
        return children.first { (copy($0, kAXIdentifierAttribute) as String?) == "menu-bar-overflow-indicator" }
            .map { frame($0) }
    }

    /// ⌘ + arrastrar sintético: así se reordenan los iconos de la barra (igual que a mano).
    static func commandDrag(from: CGPoint, to: CGPoint) {
        let source = CGEventSource(stateID: .hidSystemState)
        let saved = CGEvent(source: nil)?.location
        func post(_ type: CGEventType, _ p: CGPoint) {
            guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left) else { return }
            e.flags = .maskCommand
            e.post(tap: .cghidEventTap)
        }
        post(.mouseMoved, from); usleep(50_000)
        post(.leftMouseDown, from); usleep(120_000)
        let steps = 14
        for i in 1...steps {
            let f = Double(i) / Double(steps)
            post(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * f, y: from.y + (to.y - from.y) * f))
            usleep(16_000)
        }
        usleep(120_000)
        post(.leftMouseUp, to)
        usleep(50_000)
        if let saved { CGWarpMouseCursorPosition(saved) }
    }

    /// ¿Tiene la app algún menú o panel emergente abierto? (Para volver a ocultar al cerrarse.)
    /// Cuenta como menú o panel emergente: una ventana de menú (nivel 101) o flotante, de tamaño razonable;
    /// o un panel normal pegado bajo la barra (p. ej. los de Stats). Se ignoran las ventanas de nivel muy alto
    /// o diminutas (como las esquinas de Esquinas), que siempre están ahí.
    static func hasOpenPopup(pid: pid_t, at point: CGPoint? = nil) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        let tops = NSScreen.screens.map { CGDisplayBounds(($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0).minY }
        return list.contains { w in
            let layer = (w[kCGWindowLayer as String] as? Int) ?? 0
            let isMenu = layer == NSWindow.Level.popUpMenu.rawValue
            // En macOS 27, MenuBarAgent puede alojar el menú de un icono de otra app.
            let hostedMenu = point != nil && isMenu && (w[kCGWindowOwnerName as String] as? String) == "MenuBarAgent"
            guard hostedMenu || (w[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            let rect = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            if let point, !rect.contains(point) { return false }
            if isMenu { return rect.width >= 28 && rect.height >= 18 }
            guard rect.width >= 60, rect.height >= 40 else { return false }
            if (3...1999).contains(layer) { return true }
            return layer == 0 && rect.height > 100 && tops.contains { abs(rect.minY - $0) < 60 }
        }
    }

    // MARK: Utilidades AX

    private static func copy<T>(_ el: AXUIElement, _ attr: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success else { return nil }
        return value as? T
    }

    static func frame(of el: AXUIElement) -> CGRect { frame(el) }

    private static func frame(_ el: AXUIElement) -> CGRect {
        var p = CGPoint.zero, s = CGSize.zero
        var v: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &v) == .success, let v {
            AXValueGetValue(v as! AXValue, .cgPoint, &p)
        }
        if AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &v) == .success, let v {
            AXValueGetValue(v as! AXValue, .cgSize, &s)
        }
        return CGRect(origin: p, size: s)
    }
}
