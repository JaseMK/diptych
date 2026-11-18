#!/usr/bin/env swift
// Draws the Diptych app icon (two hinged panels: Markdown source and rendered preview) with
// CoreGraphics/AppKit, writes an .iconset and runs `iconutil -c icns`.
//
//   swift scripts/make-icon.swift [output.icns]      (default: App/AppIcon.icns)
//   swift scripts/make-icon.swift --png out.png      (just the 1024 px master, for previewing)
import AppKit
import CoreGraphics

let S: CGFloat = 1024

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

/// Apple's icon "squircle": a superellipse, close to the continuous-corner rounded rect.
func squircle(in rect: CGRect, exponent n: CGFloat = 5) -> CGPath {
    let path = CGMutablePath()
    let a = rect.width / 2, b = rect.height / 2
    let steps = 360
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = rect.midX + a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n)
        let y = rect.midY + b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n)
        if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    path.closeSubpath()
    return path
}

func roundedRect(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func fill(_ ctx: CGContext, _ path: CGPath, _ color: CGColor) {
    ctx.addPath(path); ctx.setFillColor(color); ctx.fillPath()
}

func gradient(_ ctx: CGContext, in path: CGPath, colors: [CGColor], from: CGPoint, to: CGPoint) {
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [])
    ctx.restoreGState()
}

func drawText(_ ctx: CGContext, _ string: String, at point: CGPoint, font: NSFont, color: CGColor) {
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(cgColor: color)!]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attrs))
    ctx.saveGState()
    ctx.textPosition = point
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

/// Draws the whole icon in a 1024 x 1024 coordinate space (origin bottom-left).
func drawIcon(_ ctx: CGContext) {
    // Big Sur+ template: 824 pt squircle centred in 1024 (100 pt margin), soft drop shadow.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = squircle(in: body)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: rgb(0x000000, 0.35))
    fill(ctx, shape, rgb(0x3A3F8F))
    ctx.restoreGState()

    // Background: indigo to violet to a hint of teal, top-left to bottom-right.
    gradient(ctx, in: shape,
             colors: [rgb(0x7B8CFF), rgb(0x5B54E6), rgb(0x3B2FB0)],
             from: CGPoint(x: body.minX, y: body.maxY), to: CGPoint(x: body.maxX, y: body.minY))
    // Soft top highlight.
    gradient(ctx, in: shape,
             colors: [rgb(0xFFFFFF, 0.22), rgb(0xFFFFFF, 0)],
             from: CGPoint(x: body.midX, y: body.maxY), to: CGPoint(x: body.midX, y: body.midY))

    // Two panels with a hinge gap.
    let panelW: CGFloat = 288, panelH: CGFloat = 440, gap: CGFloat = 26
    let top = body.midY + panelH / 2 + 6
    let leftRect = CGRect(x: body.midX - gap / 2 - panelW, y: top - panelH, width: panelW, height: panelH)
    let rightRect = CGRect(x: body.midX + gap / 2, y: top - panelH, width: panelW, height: panelH)
    let radius: CGFloat = 40

    // Panel shadows.
    for r in [leftRect, rightRect] {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 24, color: rgb(0x0A0840, 0.45))
        fill(ctx, roundedRect(r, radius), rgb(0x000000))
        ctx.restoreGState()
    }

    // Left panel: dark editor.
    let leftPath = roundedRect(leftRect, radius)
    gradient(ctx, in: leftPath, colors: [rgb(0x2B2F4A), rgb(0x1A1D33)],
             from: CGPoint(x: leftRect.midX, y: leftRect.maxY), to: CGPoint(x: leftRect.midX, y: leftRect.minY))
    ctx.saveGState()
    ctx.addPath(leftPath); ctx.clip()
    let lx = leftRect.minX + 36
    // Title-bar dots.
    for (i, c) in [0xFF6B6B, 0xFFD166, 0x6BE39A].enumerated() {
        fill(ctx, CGPath(ellipseIn: CGRect(x: lx + CGFloat(i) * 26, y: leftRect.maxY - 46, width: 16, height: 16), transform: nil), rgb(UInt32(c), 0.9))
    }
    // "#" followed by a heading line.
    let mono = NSFont.monospacedSystemFont(ofSize: 92, weight: .heavy)
    drawText(ctx, "#", at: CGPoint(x: lx - 2, y: leftRect.maxY - 160), font: mono, color: rgb(0xFF8FB8))
    fill(ctx, roundedRect(CGRect(x: lx + 66, y: leftRect.maxY - 134, width: 118, height: 20), 10), rgb(0xE8EAFF, 0.95))
    // Monospaced code lines: (indent, length, colour).
    let lines: [(CGFloat, CGFloat, UInt32)] = [
        (0, 190, 0x7FA2FF), (0, 150, 0x8E94B8), (22, 130, 0x6BE39A), (22, 170, 0x8E94B8),
        (0, 100, 0xFFD166), (0, 180, 0x8E94B8), (0, 120, 0x7FA2FF),
    ]
    var y = leftRect.maxY - 196
    for (indent, len, color) in lines {
        fill(ctx, roundedRect(CGRect(x: lx + indent, y: y, width: len, height: 14), 7), rgb(color, 0.9))
        y -= 31
    }
    ctx.restoreGState()
    ctx.addPath(leftPath); ctx.setStrokeColor(rgb(0xFFFFFF, 0.14)); ctx.setLineWidth(2); ctx.strokePath()

    // Right panel: rendered preview.
    let rightPath = roundedRect(rightRect, radius)
    gradient(ctx, in: rightPath, colors: [rgb(0xFFFFFF), rgb(0xE9ECFB)],
             from: CGPoint(x: rightRect.midX, y: rightRect.maxY), to: CGPoint(x: rightRect.midX, y: rightRect.minY))
    ctx.saveGState()
    ctx.addPath(rightPath); ctx.clip()
    let rx = rightRect.minX + 36
    // Rendered heading.
    fill(ctx, roundedRect(CGRect(x: rx, y: rightRect.maxY - 112, width: 170, height: 40), 14), rgb(0x2C2A78))
    // Accent rule under it.
    fill(ctx, roundedRect(CGRect(x: rx, y: rightRect.maxY - 134, width: 216, height: 6), 3), rgb(0x7B8CFF, 0.6))
    // Paragraph bars.
    let bars: [CGFloat] = [216, 200, 216, 150]
    y = rightRect.maxY - 176
    for w in bars {
        fill(ctx, roundedRect(CGRect(x: rx, y: y, width: w, height: 16), 8), rgb(0xA9AEDB))
        y -= 32
    }
    // A quote / code block accent.
    fill(ctx, roundedRect(CGRect(x: rx, y: y - 38, width: 216, height: 62), 14), rgb(0xDCE0F7))
    fill(ctx, roundedRect(CGRect(x: rx, y: y - 38, width: 8, height: 62), 4), rgb(0x5B54E6))
    fill(ctx, roundedRect(CGRect(x: rx + 28, y: y - 6, width: 140, height: 13), 6.5), rgb(0x8F95CC))
    fill(ctx, roundedRect(CGRect(x: rx + 28, y: y - 28, width: 96, height: 13), 6.5), rgb(0x8F95CC))
    ctx.restoreGState()

    // Hinge: two little pins between the panels.
    for hy in [top - 70, top - panelH + 70] {
        let hinge = CGRect(x: body.midX - 9, y: hy - 22, width: 18, height: 44)
        fill(ctx, roundedRect(hinge, 9), rgb(0xD9DCFF, 0.95))
        ctx.addPath(roundedRect(hinge, 9)); ctx.setStrokeColor(rgb(0x3B2FB0, 0.35)); ctx.setLineWidth(2); ctx.strokePath()
    }
}

func render(pixels: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)   // 1 pt == 1 px, so no implicit 2x
    let gctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = gctx
    let ctx = gctx.cgContext
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    ctx.scaleBy(x: CGFloat(pixels) / S, y: CGFloat(pixels) / S)
    drawIcon(ctx)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func writePNG(_ rep: NSBitmapImageRep, to url: URL) throws {
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "PNG encoding failed"])
    }
    try data.write(to: url)
}

// MARK: main
let args = CommandLine.arguments.dropFirst()
let fm = FileManager.default
let scriptDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()

do {
    if args.first == "--png" {
        let out = URL(fileURLWithPath: args.dropFirst().first ?? "icon.png")
        try writePNG(render(pixels: 1024), to: out)
        print("Wrote \(out.path)")
    } else {
        let outICNS = args.first.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("App/AppIcon.icns")
        let work = fm.temporaryDirectory.appendingPathComponent("diptych-icon-\(ProcessInfo.processInfo.processIdentifier)")
        let iconset = work.appendingPathComponent("AppIcon.iconset")
        try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let sizes: [(Int, Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]
        for (pt, scale) in sizes {
            let name = scale == 1 ? "icon_\(pt)x\(pt).png" : "icon_\(pt)x\(pt)@2x.png"
            try writePNG(render(pixels: pt * scale), to: iconset.appendingPathComponent(name))
        }
        try fm.createDirectory(at: outICNS.deletingLastPathComponent(), withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        p.arguments = ["-c", "icns", iconset.path, "-o", outICNS.path]
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw NSError(domain: "icon", code: 2, userInfo: [NSLocalizedDescriptionKey: "iconutil failed"]) }
        print("Wrote \(outICNS.path)")
    }
    _ = scriptDir
} catch {
    FileHandle.standardError.write(Data("make-icon: \(error.localizedDescription)\n".utf8))
    exit(1)
}
