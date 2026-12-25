// Iconos en vivo: mientras el panel está abierto, captura una vez por segundo la franja de la barra de
// menús y recorta cada icono. Así se ven sus datos reales (CPU, RAM, batería…), igual que en la barra.
//
// En macOS 27 la barra es una sola ventana del sistema y no se puede capturar cada icono por separado.
// Pero sí la franja de pantalla donde se dibuja. Los iconos se alinean desde el borde derecho igual en
// todas las pantallas, así que, si uno cae detrás del notch o no cabe en una pantalla, se recorta de la
// pantalla más ancha.

import AppKit
import ScreenCaptureKit

@MainActor final class LiveMirror {
    private var timer: Timer?
    private var captureGeneration = 0
    private var busy = false
    private var filters: [CGDirectDisplayID: SCContentFilter] = [:]
    private let onImages: ([String: NSImage], [StatsMetric: Int]) -> Void
    private let currentItems: () -> [BarItem]
    private let statsMetrics: () -> [StatsMetric]
    private var usage = StatsUsage()
    private var capturingBar = false

    init(items: @escaping () -> [BarItem], statsMetrics: @escaping () -> [StatsMetric],
         onImages: @escaping ([String: NSImage], [StatsMetric: Int]) -> Void) {
        currentItems = items
        self.statsMetrics = statsMetrics
        self.onImages = onImages
    }

    var isRunning: Bool { timer != nil }

    func start(capturingBar: Bool) {
        guard timer == nil, capturingBar || !statsMetrics().isEmpty else { return }
        self.capturingBar = capturingBar
        tick()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        captureGeneration += 1
        timer?.invalidate()
        timer = nil
        usage = StatsUsage()
    }

    func invalidate() { filters = [:] }

    private func tick() {
        guard !busy else { return }
        let items = capturingBar ? currentItems().filter { $0.element != nil } : []
        let metrics = statsMetrics()
        let generation = captureGeneration
        let sampler = usage
        busy = true
        Task { @MainActor in
            defer { busy = false }
            let images = items.isEmpty ? [:] : await capture(items)
            guard generation == captureGeneration else { return }
            let readings = await sampler.sample(metrics.filter { images[$0.itemKey] == nil })
            if generation == captureGeneration { onImages(images, readings) }
        }
    }

    // MARK: Captura

    private struct Display {
        let id: CGDirectDisplayID
        let bounds: CGRect          // coordenadas globales, origen arriba-izquierda (igual que AX)
        let scale: CGFloat
        let barHeight: CGFloat
        let notch: CGRect?          // zona del notch en coordenadas globales
    }

    private func displays() -> [Display] {
        NSScreen.screens.map { s in
            let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            let b = CGDisplayBounds(id)
            var notch: CGRect?
            if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
                notch = CGRect(x: b.minX + l.maxX - s.frame.minX, y: b.minY,
                               width: r.minX - l.maxX, height: max(l.height, 1))
            }
            let bar = max(24, s.frame.maxY - s.visibleFrame.maxY)
            return Display(id: id, bounds: b, scale: s.backingScaleFactor, barHeight: min(bar, 44), notch: notch)
        }
    }

    private func capture(_ items: [BarItem]) async -> [String: NSImage] {
        // Posiciones actuales (pueden haber cambiado desde el escaneo); AX se lee fuera del hilo principal.
        let (fresh, menuExtent): ([(key: String, frame: CGRect)], CGFloat) = await Task.detached(priority: .userInitiated) {
            (items.compactMap { item in item.element.map { (item.key, Scanner.frame(of: $0)) } }, Scanner.appMenuExtent())
        }.value

        let screens = displays()

        // Para cada icono, la pantalla de donde recortarlo: preferentemente una Retina (más nítida) en la que
        // se vea entero; si no, la de su posición; si está tapado, la más ancha. Los iconos se alinean desde la
        // derecha igual en todas las pantallas, y se centran en vertical en su barra (las alturas varían).
        var plan: [CGDirectDisplayID: [(String, CGRect)]] = [:]
        for (key, frame) in fresh where frame.width > 2 && frame.height > 2 {
            let center = CGPoint(x: frame.midX, y: frame.midY)
            guard let home = screens.first(where: { $0.bounds.contains(center) }) else { continue }
            let fromRight = home.bounds.maxX - frame.minX
            let dy = frame.midY - (home.bounds.minY + home.barHeight / 2)
            func rect(on d: Display) -> CGRect {
                CGRect(x: d.bounds.maxX - fromRight, y: d.bounds.minY + d.barHeight / 2 + dy - frame.height / 2,
                       width: frame.width, height: frame.height)
            }
            func visible(_ r: CGRect, on d: Display) -> Bool {
                r.minX > d.bounds.minX + menuExtent + 8 && !(d.notch.map { $0.insetBy(dx: -2, dy: 0).intersects(r) } ?? false)
            }
            let candidates = screens.sorted { ($0.scale, $0.bounds.width) > ($1.scale, $1.bounds.width) }
            guard let d = candidates.first(where: { visible(rect(on: $0), on: $0) }) else { continue }
            plan[d.id, default: []].append((key, rect(on: d)))
        }

        var crops: [(key: String, image: CGImage, size: CGSize)] = []
        for (id, entries) in plan {
            guard let d = screens.first(where: { $0.id == id }), let strip = await captureStrip(d) else { continue }
            for (key, rect) in entries {
                let px = CGRect(x: (rect.minX - d.bounds.minX) * d.scale, y: (rect.minY - d.bounds.minY) * d.scale,
                                width: rect.width * d.scale, height: rect.height * d.scale).integral
                guard px.minX >= 0, px.maxX <= CGFloat(strip.width), px.maxY <= CGFloat(strip.height),
                      let crop = strip.cropping(to: px) else { continue }
                crops.append((key, crop, rect.size))
            }
        }
        // El análisis píxel a píxel, fuera del hilo principal: si no, el panel daría un tirón cada segundo.
        let pending = crops
        return await Task.detached(priority: .userInitiated) {
            Glyphs(images: pending.reduce(into: [:]) { $0[$1.key] = Self.extractGlyph($1.image, size: $1.size) })
        }.value.images
    }

    /// Las imágenes se crean en segundo plano y no se vuelven a tocar allí.
    private struct Glyphs: @unchecked Sendable { let images: [String: NSImage] }

    /// Separa el dibujo del icono del fondo de la barra: estima el color de fondo (mediana del borde),
    /// calcula la opacidad de cada píxel por su distancia a ese fondo y recupera su color original.
    /// Si el icono es monocromo se marca como plantilla, para dibujarlo con el color del tema (claro/oscuro);
    /// si es de color, conserva sus colores. Devuelve nil si está vacío (icono oculto o tapado).
    nonisolated static func extractGlyph(_ image: CGImage, size: CGSize) -> NSImage? {
        let w = image.width, h = image.height
        guard w > 2, h > 2, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var src = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &src, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Fondo: la barra es translúcida (deja ver el fondo de pantalla), así que no es de un solo color.
        // Se modela por píxel interpolando los bordes izquierdo/derecho de su fila y superior/inferior de su columna.
        func px(_ x: Int, _ y: Int, _ c: Int) -> Double { Double(src[(y * w + x) * 4 + c]) / 255 }
        func edge(_ a: (Int) -> (Int, Int), count: Int) -> [[Double]] {
            (0..<count).map { i in let (x, y) = a(i); return (0..<3).map { px(x, y, $0) } }
        }
        let top = edge({ ($0, 0) }, count: w), bottom = edge({ ($0, h - 1) }, count: w)
        let left = edge({ (0, $0) }, count: h), right = edge({ (w - 1, $0) }, count: h)
        var bgMap = [Double](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            let v = Double(y) / Double(h - 1)
            for x in 0..<w {
                let u = Double(x) / Double(w - 1)
                for c in 0..<3 {
                    let horiz = left[y][c] * (1 - u) + right[y][c] * u
                    let vert = top[x][c] * (1 - v) + bottom[x][c] * v
                    bgMap[(y * w + x) * 3 + c] = (horiz + vert) / 2
                }
            }
        }

        var diff = [Double](repeating: 0, count: w * h)
        var maxDiff = 0.0
        for i in 0..<(w * h) {
            let p = i * 4, b = i * 3
            let d = max(abs(Double(src[p]) / 255 - bgMap[b]), abs(Double(src[p + 1]) / 255 - bgMap[b + 1]),
                        abs(Double(src[p + 2]) / 255 - bgMap[b + 2]))
            diff[i] = d
            maxDiff = max(maxDiff, d)
        }
        guard maxDiff > 0.16 else { return nil }
        let floor = 0.07                               // por debajo: ruido del fondo
        let norm = max(0.3, maxDiff * 0.9)

        var out = [UInt8](repeating: 0, count: w * h * 4)
        var satSum = 0.0, alphaSum = 0.0
        for i in 0..<(w * h) {
            let a = min(1, max(0, (diff[i] - floor) / (norm - floor)))
            guard a > 0.02 else { continue }
            let p = i * 4, bi = i * 3
            var c = [0.0, 0.0, 0.0]
            for k in 0..<3 { c[k] = min(1, max(0, bgMap[bi + k] + (Double(src[p + k]) / 255 - bgMap[bi + k]) / a)) }
            satSum += (c.max()! - c.min()!) * a
            alphaSum += a
            for k in 0..<3 { out[p + k] = UInt8(c[k] * a * 255) }
            out[p + 3] = UInt8(a * 255)
        }
        let monochrome = alphaSum > 0 && satSum / alphaSum < 0.16
        guard let octx = CGContext(data: &out, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                   space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let cg = octx.makeImage() else { return nil }
        let img = NSImage(cgImage: cg, size: size)
        img.isTemplate = monochrome
        return img
    }

    /// Captura solo la franja de la barra de menús de una pantalla (excluyendo nuestras ventanas).
    private func captureStrip(_ d: Display) async -> CGImage? {
        if filters[d.id] == nil {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                  let display = content.displays.first(where: { $0.displayID == d.id }) else { return nil }
            let me = content.applications.filter { $0.processID == getpid() }
            filters[d.id] = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        }
        guard let filter = filters[d.id] else { return nil }
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: 0, y: 0, width: d.bounds.width, height: d.barHeight)
        config.width = Int(d.bounds.width * d.scale)
        config.height = Int(d.barHeight * d.scale)
        config.showsCursor = false
        config.captureResolution = .best
        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            log.error("captura de la barra fallida: \(error.localizedDescription, privacy: .public)")
            filters[d.id] = nil
            return nil
        }
    }
}
