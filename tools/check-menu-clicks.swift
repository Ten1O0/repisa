// Prueba interactiva en macOS. Deja el panel cerrado y Bisagra en una balda.
// Ejecutar con: swift tools/check-menu-clicks.swift
import AppKit
import ApplicationServices

struct CheckFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw CheckFailure(message: message) }
}

func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, name as CFString, &value)
    return value as? T
}

func frame(_ element: AXUIElement) -> CGRect {
    var point = CGPoint.zero, size = CGSize.zero
    if let value: AXValue = attribute(element, kAXPositionAttribute) { AXValueGetValue(value, .cgPoint, &point) }
    if let value: AXValue = attribute(element, kAXSizeAttribute) { AXValueGetValue(value, .cgSize, &size) }
    return CGRect(origin: point, size: size)
}

func find(_ root: AXUIElement, identifierMatches: (String) -> Bool) -> AXUIElement? {
    if let id: String = attribute(root, kAXIdentifierAttribute), identifierMatches(id) { return root }
    let children: [AXUIElement] = attribute(root, kAXChildrenAttribute) ?? []
    for child in children {
        if let match = find(child, identifierMatches: identifierMatches) { return match }
    }
    return nil
}

func click(_ point: CGPoint) {
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.035)
    }
}

func escape(_ pid: pid_t) {
    for down in [true, false] {
        CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.postToPid(pid)
    }
}

func bisagraMenuBounds(_ pid: pid_t) -> CGRect? {
    let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
    let window = windows.first {
        ($0[kCGWindowOwnerPID as String] as? pid_t) == pid &&
        ($0[kCGWindowLayer as String] as? Int) == NSWindow.Level.popUpMenu.rawValue
    }
    guard let bounds = window?[kCGWindowBounds as String] as? NSDictionary else { return nil }
    return CGRect(dictionaryRepresentation: bounds as CFDictionary)
}

func bisagraMenuIsVisible(_ pid: pid_t) -> Bool { bisagraMenuBounds(pid) != nil }

func run() throws {
    try check(AXIsProcessTrusted() && CGPreflightPostEventAccess(), "Se necesita Accesibilidad para probar clics físicos.")
    guard let repisa = NSRunningApplication.runningApplications(withBundleIdentifier: "local.repisa").first,
          let bisagra = NSRunningApplication.runningApplications(withBundleIdentifier: "local.bisagra").first,
          let cursor = CGEvent(source: nil)?.location else { throw CheckFailure(message: "Abre Repisa y Bisagra antes de la prueba.") }
    let ax = AXUIElementCreateApplication(repisa.processIdentifier)
    func panel() -> AXUIElement? {
        let windows: [AXUIElement] = attribute(ax, kAXWindowsAttribute) ?? []
        return windows.first { find($0) { $0 == "repisa.search" } != nil }
    }
    func statusButton() throws -> CGRect {
        guard let extras: AXUIElement = attribute(ax, kAXExtrasMenuBarAttribute),
              let icon = find(extras, identifierMatches: { $0 == "repisa.main" }) else {
            throw CheckFailure(message: "El icono de Repisa debe estar visible en la barra.")
        }
        return frame(icon)
    }
    func toggle() throws {
        let bounds = try statusButton()
        click(CGPoint(x: bounds.midX, y: bounds.midY))
    }
    try check(panel() == nil && !bisagraMenuIsVisible(bisagra.processIdentifier), "Cierra los dos menús antes de empezar.")
    defer {
        if bisagraMenuIsVisible(bisagra.processIdentifier) { escape(bisagra.processIdentifier) }
        if panel() != nil { escape(repisa.processIdentifier) }
        CGWarpMouseCursorPosition(cursor)
    }
    for expected in [true, false, true, false] {
        try toggle()
        Thread.sleep(forTimeInterval: 0.3)
        try check((panel() != nil) == expected, "El clic sobre el icono no alternó el panel.")
    }
    print("OK · cuatro clics físicos alternan el panel")
    if #available(macOS 27.0, *) {
        let screenIDs = NSScreen.screens.compactMap {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        }
        if screenIDs.contains(where: { CGDisplayIsBuiltin($0) == 0 }) {
            let screens = screenIDs.map { CGDisplayBounds($0) }
            let button = try statusButton()
            guard let home = screens.first(where: { $0.contains(CGPoint(x: button.midX, y: button.midY)) }),
                  let extras: AXUIElement = attribute(ax, kAXExtrasMenuBarAttribute) else {
                throw CheckFailure(message: "No se pudo localizar el botón en los monitores activos.")
            }
            try check(find(extras) { $0 == "repisa.separator" || $0.hasPrefix("repisa.pusher") } == nil,
                      "El modo compacto conserva un separador visible.")
            for screen in screens {
                let point = CGPoint(x: screen.maxX - (home.maxX - button.midX), y: screen.minY + 15)
                click(point)
                Thread.sleep(forTimeInterval: 0.4)
                guard let window = panel() else { throw CheckFailure(message: "El botón no abrió Repisa en \(screen).") }
                let rect = frame(window)
                try check(screen.contains(rect) && (rect.minX...rect.maxX).contains(point.x) &&
                          (screen.minY...screen.minY + 60).contains(rect.minY),
                          "El panel se abrió fuera del botón o de su pantalla.")
                click(point)
                Thread.sleep(forTimeInterval: 0.25)
                try check(panel() == nil, "El segundo clic no cerró el panel en \(screen).")
            }
            print("OK · modo compacto y panel bajo su botón en \(screens.count) pantallas")
        }
    }
    for count in [1, 2] {
        try toggle()
        Thread.sleep(forTimeInterval: 0.45)
        guard let window = panel(), let tile = find(window, identifierMatches: {
            $0.hasPrefix("repisa.item.") && $0.contains("local.bisagra")
        }) else { throw CheckFailure(message: "La ficha de Bisagra debe estar presente en una balda.") }
        let bounds = frame(tile), point = CGPoint(x: bounds.midX, y: bounds.midY)
        for _ in 0..<count { click(point); Thread.sleep(forTimeInterval: 0.045) }
        let until = ProcessInfo.processInfo.systemUptime + NSEvent.doubleClickInterval + 1.0
        while ProcessInfo.processInfo.systemUptime < until {
            if let pos = CGEvent(source: nil)?.location {
                try check(hypot(pos.x - point.x, pos.y - point.y) < 2, "El puntero se desplazó al abrir Bisagra.")
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        try check(bisagraMenuIsVisible(bisagra.processIdentifier), "Bisagra no presentó el menú con \(count) clic(s).")
        try check(panel() != nil, "Repisa se cerró al abrir el menú de Bisagra con \(count) clic(s).")
        if count == 1, let bounds = bisagraMenuBounds(bisagra.processIdentifier) {
            // La primera fila de Bisagra solo muestra el estado. Pulsarla no cambia ajustes.
            click(CGPoint(x: bounds.midX, y: bounds.minY + 15))
            Thread.sleep(forTimeInterval: 0.2)
            try check(panel() != nil, "Un clic dentro del menú de Bisagra cerró Repisa.")
        }
        if bisagraMenuIsVisible(bisagra.processIdentifier) { escape(bisagra.processIdentifier) }
        Thread.sleep(forTimeInterval: 0.4)
        try check(!bisagraMenuIsVisible(bisagra.processIdentifier), "Escape no cerró Bisagra.")
        try check(panel() != nil, "Cerrar el menú de Bisagra cerró también Repisa.")
        try toggle()
        Thread.sleep(forTimeInterval: 0.3)
        try check(panel() == nil, "El botón de Repisa dejó de cerrar el panel.")
        print("OK · Bisagra con \(count) clic(s), cursor estable y panel abierto hasta cerrarlo")
    }
}

do { try run() } catch { FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8)); exit(1) }

