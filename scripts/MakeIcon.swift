import AppKit

// App icon for «Сугроб»: a glass snowflake on a night-indigo squircle,
// with a snow cap lying on the top edge of the icon itself.

let output = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

let canvas = 1024.0
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)   // macOS icon grid: 824 body in 1024 canvas
let corner = 185.0

func srgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

func gradient(_ stops: [(CGColor, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.0) as CFArray,
               locations: stops.map(\.1))!
}

struct Rand {
    var s: UInt64 = 0x5375_6772_6F62
    mutating func next() -> Double { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Double(s >> 11) / Double(1 << 53) }
}

func snowflakePath(center c: CGPoint, radius r: Double) -> CGPath {
    let path = CGMutablePath()
    for i in 0..<6 {
        let a = Double(i) * .pi / 3 + .pi / 2
        let d = CGPoint(x: cos(a), y: sin(a))
        path.move(to: c)
        path.addLine(to: CGPoint(x: c.x + d.x * r, y: c.y + d.y * r))
        for (t, len) in [(0.42, 0.30), (0.70, 0.20)] {
            let base = CGPoint(x: c.x + d.x * r * t, y: c.y + d.y * r * t)
            for side in [-1.0, 1.0] {
                let b = a + side * .pi / 3
                path.move(to: base)
                path.addLine(to: CGPoint(x: base.x + cos(b) * r * len, y: base.y + sin(b) * r * len))
            }
        }
    }
    return path
}

func drawIcon(in ctx: CGContext) {
    let body = CGPath(roundedRect: tile, cornerWidth: corner, cornerHeight: corner, transform: nil)

    // Drop shadow under the tile.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: srgb(0.02, 0.03, 0.12, 0.55))
    ctx.addPath(body); ctx.setFillColor(srgb(0.08, 0.10, 0.30)); ctx.fillPath()
    ctx.restoreGState()

    // Night sky.
    ctx.saveGState()
    ctx.addPath(body); ctx.clip()
    ctx.drawLinearGradient(gradient([(srgb(0.106, 0.129, 0.376), 0), (srgb(0.055, 0.071, 0.220), 1)]),
                           start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])
    ctx.drawRadialGradient(gradient([(srgb(0.36, 0.42, 1.0, 0.55), 0), (srgb(0.36, 0.42, 1.0, 0), 1)]),
                           startCenter: CGPoint(x: 512, y: 470), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 470), endRadius: 430, options: [])
    // Stars and fine grain.
    var rng = Rand()
    for _ in 0..<60 {
        let p = CGPoint(x: tile.minX + rng.next() * tile.width, y: tile.minY + rng.next() * tile.height * 0.8)
        let r = 1.2 + rng.next() * 2.6
        ctx.setFillColor(srgb(0.85, 0.89, 1, 0.25 + rng.next() * 0.45))
        ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
    }
    for _ in 0..<9000 {
        let p = CGPoint(x: tile.minX + rng.next() * tile.width, y: tile.minY + rng.next() * tile.height)
        ctx.setFillColor(rng.next() > 0.5 ? srgb(1, 1, 1, 0.035) : srgb(0, 0, 0.05, 0.05))
        ctx.fill(CGRect(x: p.x, y: p.y, width: 1.6, height: 1.6))
    }

    // Glass snowflake: glow, frosted body, bright inner core.
    let center = CGPoint(x: 512, y: 470)
    let flake = snowflakePath(center: center, radius: 250)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 40, color: srgb(0.50, 0.58, 1, 0.75))
    ctx.addPath(flake); ctx.setLineWidth(40); ctx.setLineCap(.round); ctx.setStrokeColor(srgb(0.78, 0.83, 1, 0.55))
    ctx.strokePath()
    ctx.restoreGState()
    // Glass gradient body (stroke converted to a fillable outline, then gradient-filled).
    let outline = flake.copy(strokingWithWidth: 38, lineCap: .round, lineJoin: .round, miterLimit: 4)
    ctx.saveGState()
    ctx.addPath(outline); ctx.clip()
    ctx.drawLinearGradient(gradient([(srgb(1, 1, 1, 0.98), 0), (srgb(0.80, 0.86, 1, 0.92), 0.55),
                                     (srgb(0.62, 0.70, 0.98, 0.95), 1)]),
                           start: CGPoint(x: 330, y: 740), end: CGPoint(x: 690, y: 210), options: [])
    ctx.restoreGState()
    // Specular streak along the arms.
    ctx.saveGState()
    ctx.addPath(flake.copy(strokingWithWidth: 9, lineCap: .round, lineJoin: .round, miterLimit: 4))
    ctx.clip()
    ctx.setFillColor(srgb(1, 1, 1, 0.9)); ctx.fill(CGRect(x: 0, y: 0, width: canvas, height: canvas))
    ctx.restoreGState()
    // Core gem.
    ctx.drawRadialGradient(gradient([(srgb(1, 1, 1, 1), 0), (srgb(0.85, 0.9, 1, 0.0), 1)]),
                           startCenter: center, startRadius: 0, endCenter: center, endRadius: 46, options: [])

    ctx.restoreGState()   // end tile clip

    // Snow cap: sits ON the top edge of the tile, bulges above it and hangs over the corners.
    let top = tile.maxY
    let cap = CGMutablePath()
    // Lower boundary: follows the tile edge, drapes over the rounded corners, one drip.
    cap.move(to: CGPoint(x: tile.minX + 6, y: top - 150))
    cap.addCurve(to: CGPoint(x: tile.minX + 120, y: top - 22), control1: CGPoint(x: tile.minX + 4, y: top - 70), control2: CGPoint(x: tile.minX + 50, y: top - 26))
    cap.addLine(to: CGPoint(x: 690, y: top - 22))
    cap.addCurve(to: CGPoint(x: 728, y: top - 92), control1: CGPoint(x: 712, y: top - 24), control2: CGPoint(x: 712, y: top - 92))
    cap.addCurve(to: CGPoint(x: 762, y: top - 22), control1: CGPoint(x: 746, y: top - 92), control2: CGPoint(x: 744, y: top - 24))
    cap.addLine(to: CGPoint(x: tile.maxX - 120, y: top - 22))
    cap.addCurve(to: CGPoint(x: tile.maxX - 6, y: top - 132), control1: CGPoint(x: tile.maxX - 50, y: top - 26), control2: CGPoint(x: tile.maxX - 4, y: top - 64))
    // Upper boundary: soft lumps above the edge.
    cap.addCurve(to: CGPoint(x: tile.maxX - 150, y: top + 44), control1: CGPoint(x: tile.maxX + 18, y: top - 40), control2: CGPoint(x: tile.maxX - 60, y: top + 40))
    cap.addCurve(to: CGPoint(x: 560, y: top + 58), control1: CGPoint(x: 700, y: top + 50), control2: CGPoint(x: 640, y: top + 74))
    cap.addCurve(to: CGPoint(x: 330, y: top + 40), control1: CGPoint(x: 480, y: top + 44), control2: CGPoint(x: 400, y: top + 62))
    cap.addCurve(to: CGPoint(x: tile.minX + 6, y: top - 150), control1: CGPoint(x: 200, y: top + 30), control2: CGPoint(x: tile.minX - 20, y: top - 20))
    cap.closeSubpath()

    // Contact shadow on the tile under the cap.
    ctx.saveGState()
    ctx.addPath(body); ctx.clip()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: srgb(0.02, 0.03, 0.15, 0.75))
    ctx.addPath(cap); ctx.setFillColor(srgb(0.9, 0.93, 1)); ctx.fillPath()
    ctx.restoreGState()
    // Snow body: white crest, cool blue underside.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: srgb(0.02, 0.03, 0.12, 0.35))
    ctx.addPath(cap); ctx.setFillColor(srgb(0.92, 0.94, 1)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(cap); ctx.clip()
    ctx.drawLinearGradient(gradient([(srgb(1, 1, 1), 0), (srgb(0.95, 0.97, 1), 0.45), (srgb(0.70, 0.76, 0.95), 1)]),
                           start: CGPoint(x: 0, y: top + 60), end: CGPoint(x: 0, y: top - 90), options: [])
    // Sparkles on the crest.
    var glint = Rand(s: 0x47_4C_49_4E_54)
    for _ in 0..<26 {
        let p = CGPoint(x: tile.minX + 90 + glint.next() * (tile.width - 180), y: top + 10 + glint.next() * 34)
        let r = 1.5 + glint.next() * 2.5
        ctx.setFillColor(srgb(0.80, 0.86, 1, 0.9))
        ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
    }
    ctx.restoreGState()

    // Glass edge highlight around the tile.
    ctx.saveGState()
    ctx.addPath(body.copy(strokingWithWidth: 5, lineCap: .round, lineJoin: .round, miterLimit: 4)); ctx.clip()
    ctx.drawLinearGradient(gradient([(srgb(1, 1, 1, 0.55), 0), (srgb(1, 1, 1, 0.05), 0.5), (srgb(0.6, 0.66, 1, 0.35), 1)]),
                           start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])
    ctx.restoreGState()
}

let master = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8,
                              samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                              bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: master)
drawIcon(in: NSGraphicsContext.current!.cgContext)
NSGraphicsContext.restoreGraphicsState()
let image = NSImage(size: NSSize(width: 1024, height: 1024)); image.addRepresentation(master)

let sizes = [(16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"),
             (128, "128x128"), (256, "128x128@2x"), (256, "256x256"), (512, "256x256@2x"),
             (512, "512x512"), (1024, "512x512@2x")]
for (pixels, name) in sizes {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("icon_\(name).png"))
}
