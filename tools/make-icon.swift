// Genera Resources/AppIcon.icns. Uso:  swift tools/make-icon.swift
// Una repisa de cristal con tres baldas y pequeños iconos de colores ordenados en ellas.

import AppKit

typealias V = CGPoint

func continuousCorner(_ p: CGMutablePath, _ k: V, _ a: V, _ b: V, _ c: CGFloat, first: Bool) {
    func pt(_ u: CGFloat, _ v: CGFloat) -> V { V(x: k.x + (a.x * u + b.x * v) * c, y: k.y + (a.y * u + b.y * v) * c) }
    if first { p.move(to: pt(1.52866483, 0)) } else { p.addLine(to: pt(1.52866483, 0)) }
    p.addCurve(to: pt(0.63149399, 0.07491100), control1: pt(1.08849323, 0), control2: pt(0.86840689, 0))
    p.addCurve(to: pt(0.07491100, 0.63149399), control1: pt(0.37282392, 0.16905), control2: pt(0.16905, 0.37282392))
    p.addCurve(to: pt(0, 1.52866483), control1: pt(0, 0.86840689), control2: pt(0, 1.08849323))
}

func roundedContinuous(_ r: CGRect, radius c: CGFloat) -> CGPath {
    let p = CGMutablePath()
    continuousCorner(p, V(x: r.maxX, y: r.maxY), V(x: -1, y: 0), V(x: 0, y: -1), c, first: true)
    continuousCorner(p, V(x: r.maxX, y: r.minY), V(x: 0, y: 1), V(x: -1, y: 0), c, first: false)
    continuousCorner(p, V(x: r.minX, y: r.minY), V(x: 1, y: 0), V(x: 0, y: 1), c, first: false)
    continuousCorner(p, V(x: r.minX, y: r.maxY), V(x: 0, y: -1), V(x: 1, y: 0), c, first: false)
    p.closeSubpath()
    return p
}

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }

func gradient(_ ctx: CGContext, _ colors: [NSColor], from: V, to: V) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map(\.cgColor) as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func render(size px: Int) -> Data {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)

    // Fondo: degradado cálido (naranja → rosa → violeta).
    let body = roundedContinuous(CGRect(x: 100, y: 100, width: 824, height: 824), radius: 185.4)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(body); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(body); ctx.clip()
    gradient(ctx, [rgb(1.0, 0.62, 0.30), rgb(0.96, 0.32, 0.52), rgb(0.47, 0.30, 0.92)], from: V(x: 200, y: 924), to: V(x: 824, y: 100))
    // Brillo superior.
    gradient(ctx, [rgb(1, 1, 1, 0.22), rgb(1, 1, 1, 0)], from: V(x: 512, y: 924), to: V(x: 512, y: 560))

    // Tres baldas de cristal con iconos.
    let rows: [(y: CGFloat, tiles: [NSColor])] = [
        (640, [rgb(0.25, 0.80, 0.98), rgb(1.0, 0.85, 0.30), rgb(0.40, 0.90, 0.55)]),
        (440, [rgb(1.0, 1.0, 1.0), rgb(0.55, 0.45, 1.0)]),
        (240, [rgb(1.0, 0.55, 0.30), rgb(0.30, 0.60, 1.0), rgb(1.0, 0.40, 0.65), rgb(0.95, 0.95, 0.98)]),
    ]
    for row in rows {
        // Balda: lámina translúcida con canto claro.
        let shelf = roundedContinuous(CGRect(x: 196, y: row.y - 28, width: 632, height: 40), radius: 14)
        ctx.addPath(shelf); ctx.setFillColor(rgb(1, 1, 1, 0.30).cgColor); ctx.fillPath()
        ctx.addPath(roundedContinuous(CGRect(x: 196, y: row.y + 4, width: 632, height: 8), radius: 4))
        ctx.setFillColor(rgb(1, 1, 1, 0.55).cgColor); ctx.fillPath()
        // Iconos sobre la balda, centrados.
        let tile: CGFloat = 104, gap: CGFloat = 30
        let total = CGFloat(row.tiles.count) * tile + CGFloat(row.tiles.count - 1) * gap
        var x = 512 - total / 2
        for color in row.tiles {
            let r = CGRect(x: x, y: row.y + 12, width: tile, height: tile)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: NSColor.black.withAlphaComponent(0.25).cgColor)
            ctx.addPath(roundedContinuous(r, radius: 24)); ctx.setFillColor(color.cgColor); ctx.fillPath()
            ctx.restoreGState()
            ctx.saveGState()
            ctx.addPath(roundedContinuous(r, radius: 24)); ctx.clip()
            gradient(ctx, [rgb(1, 1, 1, 0.35), rgb(1, 1, 1, 0)], from: V(x: r.midX, y: r.maxY), to: V(x: r.midX, y: r.midY))
            ctx.restoreGState()
            x += tile + gap
        }
    }
    ctx.restoreGState()
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("RepisaIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! render(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let resources = root.appendingPathComponent("Resources")
try! FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
try! render(size: 1024).write(to: resources.appendingPathComponent("AppIcon-preview.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "✓ Resources/AppIcon.icns" : "✗ iconutil falló")
