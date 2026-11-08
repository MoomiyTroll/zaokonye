import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let sizes = [(16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"),
             (128, "128x128"), (256, "128x128@2x"), (256, "256x256"), (512, "256x256@2x"),
             (512, "512x512"), (1024, "512x512@2x")]
for (pixels, name) in sizes {
    let image = NSImage(size: NSSize(width: 1024, height: 1024))
    image.lockFocus()
    let box = NSBezierPath(roundedRect: NSRect(x: 72, y: 72, width: 880, height: 880), xRadius: 200, yRadius: 200)
    NSGradient(starting: NSColor(srgbRed: 0.14, green: 0.24, blue: 0.27, alpha: 1),
               ending: NSColor(srgbRed: 0.075, green: 0.13, blue: 0.16, alpha: 1))!.draw(in: box, angle: -70)
    NSColor(srgbRed: 0.72, green: 0.87, blue: 0.83, alpha: 1).setStroke()
    let flake = NSBezierPath(); flake.lineWidth = 29; flake.lineCapStyle = .round; flake.lineJoinStyle = .round
    for i in 0..<6 {
        let angle = Double(i) * .pi / 3 + .pi / 6
        let dx = cos(angle), dy = sin(angle)
        flake.move(to: NSPoint(x: 512, y: 512)); flake.line(to: NSPoint(x: 512 + dx * 263, y: 512 + dy * 263))
        for side in [-1.0, 1.0] {
            let branch = angle + side * .pi / 3
            let x = 512 + dx * 161, y = 512 + dy * 161
            flake.move(to: NSPoint(x: x, y: y)); flake.line(to: NSPoint(x: x + cos(branch) * 100, y: y + sin(branch) * 100))
        }
    }
    flake.stroke()
    image.unlockFocus()
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("icon_\(name).png"))
}
