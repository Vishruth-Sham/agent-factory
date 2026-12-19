// Draws the app icon (Resources/AppIcon.icns) with CoreGraphics: a lead node wired to three
// agent tiles on an indigo squircle. Run: swift scripts/make-icon.swift
import AppKit

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let u = s / 1024  // design on a 1024 grid

    // macOS icon grid: 824pt body centred, soft drop shadow
    let body = CGRect(x: 100 * u, y: 100 * u, width: 824 * u, height: 824 * u)
    let squircle = CGPath(roundedRect: body, cornerWidth: 185 * u, cornerHeight: 185 * u, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * u), blur: 28 * u, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(squircle); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(squircle); ctx.clip()
    let cs = CGColorSpaceCreateDeviceRGB()
    let bg = CGGradient(colorsSpace: cs, colors: [
        NSColor(srgbRed: 0x7B/255, green: 0x86/255, blue: 0xEC/255, alpha: 1).cgColor,
        NSColor(srgbRed: 0x5E/255, green: 0x6A/255, blue: 0xD2/255, alpha: 1).cgColor,
        NSColor(srgbRed: 0x33/255, green: 0x38/255, blue: 0x8F/255, alpha: 1).cgColor] as CFArray,
        locations: [0, 0.45, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
    // faint top sheen
    let sheen = CGGradient(colorsSpace: cs, colors: [NSColor.white.withAlphaComponent(0.18).cgColor,
                                                     NSColor.white.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(sheen, startCenter: CGPoint(x: 512 * u, y: 980 * u), startRadius: 0,
                           endCenter: CGPoint(x: 512 * u, y: 980 * u), endRadius: 560 * u, options: [])

    // the mark: y grows upward in CG
    let lead = CGPoint(x: 512 * u, y: 652 * u)
    let tiles = [CGPoint(x: 312 * u, y: 352 * u), CGPoint(x: 512 * u, y: 352 * u), CGPoint(x: 712 * u, y: 352 * u)]
    let bus = 500 * u
    // wires: lead → bus → each tile
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.6).cgColor)
    ctx.setLineWidth(20 * u); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.move(to: lead); ctx.addLine(to: CGPoint(x: lead.x, y: bus))
    ctx.move(to: CGPoint(x: tiles[0].x, y: bus)); ctx.addLine(to: CGPoint(x: tiles[2].x, y: bus))
    for t in tiles { ctx.move(to: CGPoint(x: t.x, y: bus)); ctx.addLine(to: CGPoint(x: t.x, y: t.y + 60 * u)) }
    ctx.strokePath()

    // agent tiles: little terminals, each with a "›_" prompt
    let ts = 140 * u
    let indigo = NSColor(srgbRed: 0x4A/255, green: 0x53/255, blue: 0xB8/255, alpha: 1).cgColor
    for t in tiles {
        let r = CGRect(x: t.x - ts / 2, y: t.y - ts / 2, width: ts, height: ts)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 34 * u, cornerHeight: 34 * u, transform: nil))
        ctx.setFillColor(NSColor.white.cgColor); ctx.fillPath()
        ctx.setStrokeColor(indigo); ctx.setLineWidth(15 * u); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.move(to: CGPoint(x: t.x - 36 * u, y: t.y + 24 * u))
        ctx.addLine(to: CGPoint(x: t.x - 10 * u, y: t.y))
        ctx.addLine(to: CGPoint(x: t.x - 36 * u, y: t.y - 24 * u))
        ctx.move(to: CGPoint(x: t.x + 6 * u, y: t.y - 26 * u)); ctx.addLine(to: CGPoint(x: t.x + 34 * u, y: t.y - 26 * u))
        ctx.strokePath()
    }
    // lead node: white disc with an indigo core
    let lr = 104 * u
    ctx.setShadow(offset: CGSize(width: 0, height: -6 * u), blur: 20 * u, color: NSColor.black.withAlphaComponent(0.25).cgColor)
    ctx.addEllipse(in: CGRect(x: lead.x - lr, y: lead.y - lr, width: 2 * lr, height: 2 * lr))
    ctx.setFillColor(NSColor.white.cgColor); ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    let cr = 42 * u
    ctx.addEllipse(in: CGRect(x: lead.x - cr, y: lead.y - cr, width: 2 * cr, height: 2 * cr))
    ctx.setFillColor(NSColor(srgbRed: 0x5E/255, green: 0x6A/255, blue: 0xD2/255, alpha: 1).cgColor); ctx.fillPath()
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources")
let set = root.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! draw(base).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
    try! draw(base * 2).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try! draw(1024).write(to: root.appendingPathComponent("AppIcon.png"))
print("wrote \(set.path)")
